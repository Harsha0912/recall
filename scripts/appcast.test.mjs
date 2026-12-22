import assert from "node:assert/strict";
import { createHash, generateKeyPairSync, sign } from "node:crypto";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { AppcastError, checkAppcast, checkAppInfo, checkArchive, feedURL, main } from "./appcast.mjs";

const script = fileURLToPath(new URL("./appcast.mjs", import.meta.url));
const keys = generateKeyPairSync("ed25519");
const otherKeys = generateKeyPairSync("ed25519");
const encodedKey = encode(keys.publicKey);
const otherEncodedKey = encode(otherKeys.publicKey);
const archive = Buffer.from("synthetic update archive bytes");
const archiveSignature = sign(null, archive, keys.privateKey).toString("base64");
const releaseURL = "https://github.com/Harsha0912/recall/releases/download/v7.0.1/Recall-7.0.1.zip";

function encode(publicKey) {
  return Buffer.from(publicKey.export({ format: "jwk" }).x, "base64url").toString("base64");
}

function enclosure({
  url = releaseURL,
  length = String(archive.length),
  type = "application/octet-stream",
  signature = archiveSignature,
  extra = "",
} = {}) {
  return `<enclosure url="${url}" length="${length}" type="${type}" sparkle:edSignature="${signature}"${extra}/>`;
}

function item({
  version = "7.0.1",
  shortVersion = "7.0.1",
  minimumSystemVersion = "14.0",
  body = enclosure(),
  extra = "",
} = {}) {
  return `        <item>
            <title>${shortVersion}</title>
            <pubDate>Fri, 18 Dec 2026 22:00:00 +0000</pubDate>
            <sparkle:version>${version}</sparkle:version>
            <sparkle:shortVersionString>${shortVersion}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>${minimumSystemVersion}</sparkle:minimumSystemVersion>
            ${extra}${body}
        </item>`;
}

function feedBody({ items = [item()], channel = "", rss = "" } = {}) {
  return `<?xml version="1.0" encoding="utf-8" standalone="yes"?>
<!-- sparkle-sign-warning:
IMPORTANT: This file was signed by Sparkle. Any modifications to this file requires re-signing this file with generate_appcast or sign_update! The signed signature will be embedded at the end of this file.
-->
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"${rss}>
    <channel>
        <title>Recall</title>
${channel}${items.join("\n")}
    </channel>
</rss>`;
}

function signFeed(body, privateKey = keys.privateKey) {
  const bytes = Buffer.isBuffer(body) ? body : Buffer.from(body);
  const signature = sign(null, bytes, privateKey).toString("base64");
  return Buffer.concat([bytes, Buffer.from(`<!-- sparkle-signatures:\nedSignature: ${signature}\nlength: ${bytes.length}\n-->\n`)]);
}

function rejects(feed, message, options = {}) {
  assert.throws(() => checkAppcast(feed, { publicKey: encodedKey, ...options }), (error) => {
    assert.ok(error instanceof AppcastError, error.stack);
    assert.match(error.message, message);
    return true;
  });
}

function rejectsBody(options, message) {
  rejects(signFeed(feedBody(options)), message);
}

test("a signed feed with one immutable release asset passes", () => {
  const feed = signFeed(feedBody());
  const summary = checkAppcast(feed, { publicKey: encodedKey });
  assert.equal(summary.items.length, 1);
  assert.deepEqual(summary.items[0], {
    version: "7.0.1",
    shortVersion: "7.0.1",
    minimumSystemVersion: "14.0",
    tag: "v7.0.1",
    asset: "Recall-7.0.1.zip",
    url: releaseURL,
    length: archive.length,
    signature: archiveSignature,
  });
  assert.equal(summary.feedBytes, feed.length);
  const archived = checkArchive(summary, archive, "Recall-7.0.1.zip", { publicKey: encodedKey, tag: "v7.0.1", version: "7.0.1" });
  assert.equal(archived.bytes, archive.length);
  assert.match(archived.sha256, /^[0-9a-f]{64}$/);
  checkArchive(summary, archive, "Recall-7.0.1.zip", { publicKey: encodedKey, sha256: archived.sha256 });
});

test("several releases, an https link, arm64 and the bundle identifier pass", () => {
  const older = item({
    version: "7.0.0",
    shortVersion: "7.0.0",
    body: enclosure({ url: "https://github.com/Harsha0912/recall/releases/download/v7.0.0/Recall-7.0.0.zip" }),
  });
  const newer = item({
    extra: "<link>https://github.com/Harsha0912/recall</link>\n<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>\n",
  });
  const channel = "        <sparkle:bundleIdentifier>io.github.harsha0912.recall</sparkle:bundleIdentifier>\n        <!-- note &amp; more -->\n";
  const summary = checkAppcast(signFeed(feedBody({ items: [older, newer], channel })), { publicKey: encodedKey });
  assert.deepEqual(summary.items.map((entry) => entry.tag), ["v7.0.0", "v7.0.1"]);
});

test("the feed signature must cover exactly the body and match the key", () => {
  const feed = signFeed(feedBody());
  rejects(Buffer.from(feedBody()), /not signed/);
  rejects(signFeed(feedBody(), otherKeys.privateKey), /does not match the public key/);
  assert.doesNotThrow(() => checkAppcast(signFeed(feedBody(), otherKeys.privateKey), { publicKey: otherEncodedKey }));

  const tampered = Buffer.from(feed);
  tampered[tampered.indexOf("7.0.1")] = "8".charCodeAt(0);
  rejects(tampered, /does not match the public key/);

  const text = feed.toString();
  rejects(Buffer.from(text.replace(/length: \d+/, (match) => `length: ${Number(match.slice(8)) - 1}`)), /wrong length/);
  rejects(Buffer.from(text.replace(/length: \d+/, "length: 0")), /wrong length/);
  rejects(Buffer.from(text.replace("edSignature: ", "edSignature:  ")), /signature is not canonical/);
  rejects(Buffer.from(text.replace(/==\nlength/, "=A\nlength")), /signature is not canonical/);
  rejects(Buffer.from(`${text}\n`), /not signed/);
  rejects(Buffer.from(text.replace(/\n-->\n$/, "\n--> \n")), /not signed/);
  rejects(Buffer.from(text.replace("length:", "Length:")), /not signed/);
  rejects(Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), feed]), /byte order mark/);
  rejects(signFeed(Buffer.concat([Buffer.from(feedBody()), Buffer.from([0xff])])), /not UTF-8/);
  rejects(signFeed(`${feedBody()}<!-- sparkle-signatures:\nedSignature: x\nlength: 1\n-->\n</rss>`), /content after its signed body/);
  rejects(signFeed(`${feedBody()}\n`), /content after its signed body/);
  rejects(signFeed(feedBody().padEnd(1024 * 1024 + 1, " ")), /larger than 1 MiB/);
});

test("unsafe XML is rejected even when it is signed", () => {
  const body = feedBody();
  rejects(signFeed(body.replace("<rss", '<!DOCTYPE rss [<!ENTITY x "y">]>\n<rss')), /DOCTYPE/);
  rejects(signFeed(body.replace("<title>Recall</title>", "<title><![CDATA[Recall]]></title>")), /CDATA/);
  rejects(signFeed(body.replace("<rss", '<?xml-stylesheet href="x"?><rss')), /processing instruction/);
  rejects(signFeed(body.replace("<title>Recall</title>", "<title>R&eacute;call</title>")), /undefined entity/);
  rejects(signFeed(body.replace("<title>Recall</title>", "<title>R & D</title>")), /unescaped ampersand/);
  rejects(signFeed(body.replace("<title>Recall</title>", "<title>R&#0;</title>")), /invalid character reference/);
  rejects(signFeed(body.replace("<title>Recall</title>", "<title>Recall</name>")), /mismatched tags/);
  rejects(signFeed(body.replace("<!-- sparkle-sign-warning:", "<!-- a -- b")), /malformed comment/);
  rejects(signFeed(body.replace("<rss", "<other/>\n<rss")), /more than one root/);
  rejects(signFeed(body.replace("<rss", "text\n<rss")), /outside its root/);
  rejects(signFeed(body.replace("<title>Recall</title>", "<title a=b>Recall</title>")), /not well-formed/);
  rejects(signFeed(body.replace('version="2.0"', 'version="2.0" version="2.0"')), /repeats the version attribute/);
  rejects(signFeed(body.replace("<?xml", "<?xmlfoo")), /XML declaration/);
});

test("the feed structure is limited to what Recall publishes", () => {
  rejectsBody({ rss: ' xmlns:x="https://example.org"' }, /unexpected xmlns:x attribute/);
  rejects(signFeed(feedBody().replace('version="2.0"', 'version="0.92"')), /RSS 2.0/);
  rejects(signFeed(feedBody().replace("andymatuschak", "example")), /RSS 2.0/);
  rejectsBody({ items: [] }, /no items/);
  rejectsBody({ channel: "        <sparkle:bundleIdentifier>com.example.other</sparkle:bundleIdentifier>\n" }, /different bundle identifier/);
  rejectsBody({ channel: "        <link>http://example.org</link>\n" }, /channel link is not https/);
  rejectsBody({ channel: "        <ttl>60</ttl>\n" }, /unexpected ttl element in channel/);
  for (const extra of [
    "<description>notes</description>",
    "<sparkle:releaseNotesLink>https://example.org/notes.html</sparkle:releaseNotesLink>",
    "<sparkle:fullReleaseNotesLink>https://example.org/notes.html</sparkle:fullReleaseNotesLink>",
    "<sparkle:channel>beta</sparkle:channel>",
    "<sparkle:deltas></sparkle:deltas>",
    "<sparkle:criticalUpdate/>",
    "<sparkle:informationalUpdate/>",
    "<sparkle:phasedRolloutInterval>86400</sparkle:phasedRolloutInterval>",
  ]) {
    rejectsBody({ items: [item({ extra })] }, /unexpected .* element in item/);
  }
  rejectsBody({ items: [item({ extra: "<pubDate>again</pubDate>" })] }, /repeats pubDate/);
  rejectsBody({ items: [item({ extra: "<link>http://example.org</link>" })] }, /link is not https/);
  rejectsBody({ items: [item({ extra: "<sparkle:hardwareRequirements>x86_64</sparkle:hardwareRequirements>" })] }, /hardware/);
  rejectsBody({ items: [item({ body: "" })] }, /exactly one enclosure/);
  rejectsBody({ items: [item({ body: enclosure() + enclosure() })] }, /repeats enclosure/);
  rejectsBody({ items: [item({ version: "" })] }, /invalid value/);
  rejectsBody({ items: [item({ version: "7.0.1-beta" })] }, /invalid sparkle:version/);
  rejectsBody({ items: [item({ shortVersion: "seven point oh" })] }, /invalid sparkle:shortVersionString/);
  for (const minimumSystemVersion of ["13.6", "10.15.7", "14.0.0.1", "fourteen"]) {
    rejectsBody({ items: [item({ minimumSystemVersion })] }, /macOS version Recall does not support/);
  }
  checkAppcast(signFeed(feedBody({ items: [item({ minimumSystemVersion: "15" })] })), { publicKey: encodedKey });
  rejectsBody({ items: [item(), item({ shortVersion: "7.0.1b" })] }, /repeats a sparkle:version/);
});

test("enclosures must be signed, sized, immutable https release assets", () => {
  for (const url of [
    "http://github.com/Harsha0912/recall/releases/download/v7.0.1/Recall-7.0.1.zip",
    "https://github.com/Harsha0912/recall/releases/latest/download/Recall-7.0.1.zip",
    "https://github.com/Harsha0912/recall/releases/download/latest/Recall-7.0.1.zip",
    "https://github.com/someone/recall/releases/download/v7.0.1/Recall-7.0.1.zip",
    "https://github.com/Harsha0912/recall/releases/download/v7.0.1/Recall-7.0.1.dmg",
    "https://github.com/Harsha0912/recall/releases/download/v7.0.1/Other-7.0.1.zip",
    "https://github.com/Harsha0912/recall/releases/download/v7.0.1/Recall-7.0.1.zip?x=1",
    "https://github.com/Harsha0912/recall/releases/download/v7.0.1/sub/Recall-7.0.1.zip",
    "https://github.com/Harsha0912/recall/releases/download/../Recall-7.0.1.zip",
    "https://example.org/Harsha0912/recall/releases/download/v7.0.1/Recall-7.0.1.zip",
  ]) {
    rejectsBody({ items: [item({ body: enclosure({ url }) })] }, /immutable https release asset/);
  }
  for (const length of ["0", "01", "-1", "1.5", "", "2147483649"]) {
    rejectsBody({ items: [item({ body: enclosure({ length }) })] }, /length is invalid/);
  }
  rejectsBody({ items: [item({ body: enclosure({ type: "application/x-apple-diskimage" }) })] }, /type is not/);
  rejectsBody({ items: [item({ body: enclosure({ signature: `${archiveSignature.slice(0, 85)}B==` }) })] }, /archive signature is not canonical/);
  rejectsBody({ items: [item({ body: enclosure({ extra: ' sparkle:installationType="package"' }) })] }, /unexpected sparkle:installationType/);
  rejectsBody({ items: [item({ body: enclosure({ extra: ' sparkle:os="windows"' }) })] }, /unexpected sparkle:os/);
  rejectsBody({ items: [item({ body: enclosure().replace(` type="application/octet-stream"`, "") })] }, /missing type/);
  rejectsBody({ items: [item({ body: enclosure().replace("/>", ">x</enclosure>") })] }, /enclosure must be empty/);
  const forked = signFeed(feedBody({
    items: [item({ body: enclosure({ url: "https://github.com/example-org/recall-fork/releases/download/v7.0.1/Recall-7.0.1.zip" }) })],
  }));
  assert.equal(checkAppcast(forked, { publicKey: encodedKey, repository: "example-org/recall-fork" }).items.length, 1);
  rejects(forked, /immutable https release asset/);
  rejects(forked, /owner\/name/, { repository: "../x" });
});

test("the archive must be the signed bytes the feed names", () => {
  const summary = checkAppcast(signFeed(feedBody()), { publicKey: encodedKey });
  const archiveRejects = (bytes, name, options, message) =>
    assert.throws(() => checkArchive(summary, bytes, name, { publicKey: encodedKey, ...options }), message);
  archiveRejects(archive, "Recall-7.0.2.zip", {}, /no single item/);
  archiveRejects(Buffer.concat([archive, Buffer.from("x")]), "Recall-7.0.1.zip", {}, /length does not match/);
  const swapped = Buffer.from(archive);
  swapped[0] ^= 1;
  archiveRejects(swapped, "Recall-7.0.1.zip", {}, /archive signature does not match/);
  archiveRejects(archive, "Recall-7.0.1.zip", { tag: "v7.0.2" }, /expected release tag/);
  archiveRejects(archive, "Recall-7.0.1.zip", { version: "7.0.2" }, /different sparkle:version/);
  archiveRejects(archive, "Recall-7.0.1.zip", { shortVersion: "7.0.2" }, /different sparkle:shortVersionString/);
  archiveRejects(archive, "Recall-7.0.1.zip", { sha256: "0".repeat(64) }, /SHA-256 does not match/);
  assert.throws(() => checkArchive(summary, archive, "Recall-7.0.1.zip", { publicKey: otherEncodedKey }), /archive signature does not match/);
});

test("the app in the archive must carry the feed's key, URL and versions", () => {
  const [entry] = checkAppcast(signFeed(feedBody()), { publicKey: encodedKey }).items;
  const info = {
    CFBundleIdentifier: "io.github.harsha0912.recall",
    CFBundleVersion: "7.0.1",
    CFBundleShortVersionString: "7.0.1",
    LSMinimumSystemVersion: "14.0",
    SUFeedURL: feedURL(),
    SUPublicEDKey: encodedKey,
    SUVerifyUpdateBeforeExtraction: true,
    SURequireSignedFeed: true,
    SUEnableAutomaticChecks: false,
    SUAutomaticallyUpdate: false,
    SUSignedFeedFailureExpirationInterval: 0,
    RecallSchemaVersion: 10,
  };
  const options = { publicKey: encodedKey, feedURL: feedURL() };
  checkAppInfo(info, entry, options);
  for (const [field, value] of [
    ["CFBundleIdentifier", "com.example.other"],
    ["CFBundleVersion", "7.0.0"],
    ["CFBundleShortVersionString", "7.0.0"],
    ["LSMinimumSystemVersion", "13.0"],
    ["SUFeedURL", "https://example.org/appcast.xml"],
    ["SUPublicEDKey", otherEncodedKey],
    ["SUVerifyUpdateBeforeExtraction", false],
    ["SURequireSignedFeed", undefined],
    ["SUEnableAutomaticChecks", undefined],
    ["SUEnableAutomaticChecks", "NO"],
    ["SUAutomaticallyUpdate", undefined],
    ["SUAutomaticallyUpdate", true],
    ["SUEnableJavaScript", "YES"],
    ["SUSignedFeedFailureExpirationInterval", undefined],
    ["SUSignedFeedFailureExpirationInterval", null],
    ["SUSignedFeedFailureExpirationInterval", 1728000],
    ["SUSignedFeedFailureExpirationInterval", false],
    ["RecallSchemaVersion", undefined],
    ["RecallSchemaVersion", 9],
    ["RecallSchemaVersion", 11],
    ["RecallSchemaVersion", "10"],
  ]) {
    assert.throws(() => checkAppInfo({ ...info, [field]: value }, entry, options), new RegExp(`app's ${field} does not match`));
  }
  assert.equal(feedURL(), "https://github.com/Harsha0912/recall/releases/latest/download/appcast.xml");
});

test("public keys must be canonical Ed25519 keys", () => {
  const feed = signFeed(feedBody());
  for (const publicKey of [undefined, "", "A".repeat(43) + "=", encodedKey.slice(0, -1), `${encodedKey}=`, "AQ==", ` ${encodedKey}`]) {
    rejects(feed, /public key is not canonical/, { publicKey });
  }
});

test("the command line checks files offline and reports without paths", (t) => {
  const folder = mkdtempSync(join(tmpdir(), "appcast-test-"));
  t.after(() => rmSync(folder, { recursive: true, force: true }));
  const feedPath = join(folder, "appcast.xml");
  const archivePath = join(folder, "Recall-7.0.1.zip");
  const plistPath = join(folder, "Info.plist");
  writeFileSync(feedPath, signFeed(feedBody()));
  writeFileSync(archivePath, archive);
  writeFileSync(plistPath, `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>io.github.harsha0912.recall</string>
    <key>CFBundleVersion</key><string>7.0.1</string>
    <key>CFBundleShortVersionString</key><string>7.0.1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>SUFeedURL</key><string>${feedURL()}</string>
    <key>SUPublicEDKey</key><string>${encodedKey}</string>
    <key>SUVerifyUpdateBeforeExtraction</key><true/>
    <key>SURequireSignedFeed</key><true/>
    <key>SUEnableAutomaticChecks</key><false/>
    <key>SUAutomaticallyUpdate</key><false/>
    <key>SUSignedFeedFailureExpirationInterval</key><integer>0</integer>
    <key>RecallSchemaVersion</key><integer>10</integer>
</dict>
</plist>
`);
  const run = (...args) => spawnSync(process.execPath, [script, ...args], { encoding: "utf8" });

  const passed = run("check", feedPath, "--public-key", encodedKey, "--archive", archivePath, "--tag", "v7.0.1",
    "--version", "7.0.1", "--short-version", "7.0.1", "--app-plist", plistPath);
  assert.equal(passed.status, 0, passed.stderr);
  const result = JSON.parse(passed.stdout);
  assert.equal(result.archive.asset, "Recall-7.0.1.zip");
  assert.equal(result.app.checked, true);
  assert.ok(!passed.stdout.includes(folder));

  const failed = run("check", feedPath, "--public-key", otherEncodedKey);
  assert.equal(failed.status, 1);
  assert.equal(failed.stderr, "error: the appcast signature does not match the public key\n");
  assert.equal(failed.stdout, "");

  const wrongPlist = run("check", feedPath, "--public-key", encodedKey, "--archive", archivePath, "--app-plist", feedPath);
  assert.equal(wrongPlist.status, 1);
  assert.match(wrongPlist.stderr, /^error: the app/);

  const missing = run("check", join(folder, "absent.xml"), "--public-key", encodedKey);
  assert.equal(missing.status, 1);
  assert.equal(missing.stderr, "error: the appcast cannot be read\n");

  assert.equal(run("check", feedPath, "--public-key", encodedKey, "--archive", archivePath, "--tag", "latest").status, 1);
  assert.equal(run("check", feedPath, "--public-key", encodedKey, "--archive", archivePath, "--sha256", "ABC").status, 1);
  assert.equal(run("check", feedPath, "--public-key", encodedKey, "--feed-url", "http://example.org/a.xml").status, 1);
  for (const args of [
    [],
    ["check"],
    ["make", feedPath, "--public-key", encodedKey],
    ["check", feedPath],
    ["check", feedPath, "extra", "--public-key", encodedKey],
    ["check", feedPath, "--public-key", encodedKey, "--tag", "v7.0.1"],
    ["check", feedPath, "--public-key", encodedKey, "--unknown"],
  ]) {
    const usage = run(...args);
    assert.equal(usage.status, 2, args.join(" "));
    assert.match(usage.stderr, /^usage:/);
  }
  const quiet = [];
  assert.equal(main(["check", feedPath, "--public-key", encodedKey], { stdout: { write: (text) => quiet.push(text) }, stderr: process.stderr }), 0);
  assert.equal(JSON.parse(quiet.join("")).appcast.items[0].tag, "v7.0.1");
});

test("make-appcast.sh publishes only a feed that passes the offline check", (t) => {
  const folder = mkdtempSync(join(tmpdir(), "make-appcast-test-"));
  t.after(() => rmSync(folder, { recursive: true, force: true }));
  const maker = fileURLToPath(new URL("./make-appcast.sh", import.meta.url));
  const resolved = JSON.parse(readFileSync(new URL("../Package.resolved", import.meta.url), "utf8"));
  const sparkleVersion = resolved.pins.find((pin) => pin.identity === "sparkle").state.version;
  const account = "io.github.harsha0912.recall.updates";
  const tools = join(folder, "sparkle", "bin");
  const release = join(folder, "release");
  const app = join(folder, "stage", "Recall.app", "Contents");
  const zip = join(release, "updates", "Recall-7.0.1.zip");
  mkdirSync(tools, { recursive: true });
  mkdirSync(join(release, "updates"), { recursive: true });
  mkdirSync(app, { recursive: true });
  const changelog = (version) => writeFileSync(join(folder, "sparkle", "CHANGELOG"), `# ${version}\n\n* Synthetic notes\n\n# 1.0.0\n`);
  changelog(sparkleVersion);
  const manifest = (files, overrides = {}) => ({
    format: 1, version: "7.0.1", build: "7.0.1", revision: "a".repeat(40), schema: 10, minimumSystemVersion: "14.0",
    architectures: ["arm64"], bundleIdentifier: "io.github.harsha0912.recall", teamIdentifier: "ABCDE12345",
    designatedRequirement: "synthetic requirement", cdhash: "c".repeat(40), files, notarized: true, stapled: true,
    driveSignIn: false, sparkle: true, ...overrides,
  });
  const pack = (expiry = "<integer>0</integer>", schema = "<integer>10</integer>", overrides = {}) => {
    writeFileSync(join(app, "Info.plist"), `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>io.github.harsha0912.recall</string>
    <key>CFBundleVersion</key><string>7.0.1</string>
    <key>CFBundleShortVersionString</key><string>7.0.1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>SUFeedURL</key><string>${feedURL()}</string>
    <key>SUPublicEDKey</key><string>${encodedKey}</string>
    <key>SUVerifyUpdateBeforeExtraction</key><true/>
    <key>SURequireSignedFeed</key><true/>
    <key>SUEnableAutomaticChecks</key><false/>
    <key>SUAutomaticallyUpdate</key><false/>
    ${expiry === "" ? "" : `<key>SUSignedFeedFailureExpirationInterval</key>${expiry}`}
    ${schema === "" ? "" : `<key>RecallSchemaVersion</key>${schema}`}
</dict>
</plist>
`);
    rmSync(zip, { force: true });
    assert.equal(spawnSync("/usr/bin/ditto", ["-c", "-k", "--keepParent", join(folder, "stage", "Recall.app"), zip]).status, 0);
    const bytes = readFileSync(zip);
    const sha = createHash("sha256").update(bytes).digest("hex");
    const image = Buffer.from("synthetic disk image");
    writeFileSync(join(release, "Recall-7.0.1.dmg"), image);
    const files = [
      { name: "Recall-7.0.1.dmg", kind: "dmg", bytes: image.length, sha256: createHash("sha256").update(image).digest("hex") },
      { name: "updates/Recall-7.0.1.zip", kind: "update-zip", bytes: bytes.length, sha256: sha },
    ];
    writeFileSync(join(release, "release.json"), `${JSON.stringify(manifest(files, overrides), null, 2)}\n`);
    writeFileSync(join(release, "SHA256SUMS"), files.map((file) => `${file.sha256}  ${file.name}\n`).join(""));
    return { bytes, sha, files };
  };
  const { bytes: zipBytes, sha: digest, files: releaseFiles } = pack();
  const previous = (overrides) => {
    const path = join(folder, "previous", "release.json");
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, JSON.stringify(manifest(releaseFiles.map((file) => ({
      ...file, name: file.name.replace("7.0.1", overrides.version ?? "7.0.1"),
    })), { revision: "b".repeat(40), ...overrides })));
    return path;
  };

  const helps = {
    generate_appcast: [
      "  --account <account>     The account name in your keychain associated with",
      "  --ed-key-file <private-EdDSA-key-file>",
      "  --download-url-prefix <url>",
      "  --maximum-versions <maximum-versions>",
      "  --maximum-deltas <maximum-deltas>",
      "  -o <output-path>        Path to filename for the generated appcast (allowed",
    ],
    sign_update: [
      "USAGE: sign-update [--account <account>] [--verify] [--ed-key-file <private-key-file>] [-p] <file-path>",
      "  --account <account>     The account name in your keychain associated with",
      "  -f, --ed-key-file <private-key-file>",
      "  -p                      Only prints the signature when signing a file without",
    ],
  };
  const writeHelp = (tool, lines) => writeFileSync(join(tools, `help-${tool}`), `OPTIONS:\n${lines.join("\n")}\n  -h, --help              Show help information.\n`);
  const writeHelps = () => Object.entries(helps).forEach(([tool, lines]) => writeHelp(tool, lines));
  writeHelps();

  writeFileSync(join(tools, "private.pem"), keys.privateKey.export({ format: "pem", type: "pkcs8" }));
  writeFileSync(join(tools, "fake.mjs"), `
import { sign, createPrivateKey } from "node:crypto";
import { readFileSync, readdirSync, writeFileSync, appendFileSync } from "node:fs";
import { join } from "node:path";
const here = new URL(".", import.meta.url).pathname;
const [tool, ...args] = process.argv.slice(2);
if (args.length === 1 && args[0] === "--help") {
  process.stdout.write(readFileSync(join(here, "help-" + tool), "utf8"));
  process.exit(0);
}
const key = createPrivateKey(readFileSync(join(here, "private.pem")));
const mode = readFileSync(join(here, "mode"), "utf8").trim();
appendFileSync(join(here, "calls"), tool + " " + args.join(" ") + "\\n");
const trailer = (bytes) => "<!-- sparkle-signatures:\\nedSignature: " + sign(null, bytes, key).toString("base64") + "\\nlength: " + bytes.length + "\\n-->\\n";
if (tool === "generate_appcast") {
  const prefix = args[args.indexOf("--download-url-prefix") + 1];
  const output = args[args.indexOf("-o") + 1];
  const folder = args[args.length - 1];
  const [name] = readdirSync(folder);
  const archive = readFileSync(join(folder, name));
  const body = Buffer.from(${JSON.stringify(feedBody({ items: [item({ body: "ENCLOSURE" })] }))}.replace("ENCLOSURE",
    '<enclosure url="' + prefix + name + '" length="' + archive.length + '" type="application/octet-stream" sparkle:edSignature="' + sign(null, archive, key).toString("base64") + '"/>'));
  writeFileSync(output, mode === "unsigned" ? body : Buffer.concat([body, Buffer.from(trailer(body))]));
} else if (tool === "sign_update") {
  const path = args[args.length - 1];
  const body = readFileSync(path);
  writeFileSync(path, Buffer.concat([body, Buffer.from(trailer(body))]));
}
`);
  for (const tool of ["generate_appcast", "sign_update"]) {
    writeFileSync(join(tools, tool), `#!/bin/bash\nexec "${process.execPath}" "${join(tools, "fake.mjs")}" ${tool} "$@"\n`, { mode: 0o755 });
  }
  const env = { ...process.env, PATH: `${dirname(process.execPath)}:/usr/bin:/bin` };
  const run = (out, overrides = {}) => {
    const options = { release, tag: "v7.0.1", key: encodedKey, sequence: ["--first-release"], ...overrides };
    return spawnSync("/bin/bash", [maker, "--release", options.release, "--tag", options.tag, "--public-key", options.key,
      "--sparkle-bin", tools, "--out", out, ...options.sequence], { encoding: "utf8", env });
  };

  for (const mode of ["signed", "unsigned"]) {
    writeFileSync(join(tools, "mode"), mode);
    writeFileSync(join(tools, "calls"), "");
    const out = join(folder, `out-${mode}`);
    const made = run(out);
    assert.equal(made.status, 0, made.stderr);
    const feed = readFileSync(join(out, "appcast.xml"));
    const [entry] = checkAppcast(feed, { publicKey: encodedKey }).items;
    assert.equal(entry.url, "https://github.com/Harsha0912/recall/releases/download/v7.0.1/Recall-7.0.1.zip");
    checkArchive({ items: [entry] }, zipBytes, "Recall-7.0.1.zip", { publicKey: encodedKey, sha256: digest });
    const calls = readFileSync(join(tools, "calls"), "utf8").trim().split("\n");
    assert.match(calls[0], /^generate_appcast --account io\.github\.harsha0912\.recall\.updates --download-url-prefix https:\/\/github\.com\/Harsha0912\/recall\/releases\/download\/v7\.0\.1\/ --maximum-deltas 0 --maximum-versions 1 -o /);
    assert.equal(calls.length, mode === "unsigned" ? 2 : 1);
    if (mode === "unsigned") assert.match(calls[1], /^sign_update --account io\.github\.harsha0912\.recall\.updates \S+appcast\.xml$/);
    for (const call of calls) {
      assert.equal(call.split(" ").filter((word) => word === "--account").length, 1);
      assert.ok(call.includes(`--account ${account} `), call);
      assert.doesNotMatch(call, /(^| )(--ed-key-file|-[sfkn])( |$)/);
      assert.ok(!call.includes(release), "Sparkle must read a private copy of the release");
    }
    assert.equal(run(out).status, 1);
  }

  writeFileSync(join(tools, "mode"), "signed");
  const refused = (overrides, message) => {
    const out = join(folder, "refused");
    const result = run(out, overrides);
    assert.equal(result.status, 1, result.stderr);
    assert.match(result.stderr, message);
    assert.ok(!existsSync(out));
  };
  writeFileSync(join(tools, "calls"), "");
  for (const version of ["2.11.0", "", `${sparkleVersion}-beta.1`]) {
    changelog(version);
    refused({}, new RegExp(`not from the Sparkle ${sparkleVersion.replaceAll(".", "\\.")} distribution`));
  }
  rmSync(join(folder, "sparkle", "CHANGELOG"));
  refused({}, /not from the Sparkle .* distribution/);
  changelog(sparkleVersion);
  for (const [tool, option] of [
    ["generate_appcast", "--account"],
    ["generate_appcast", "--maximum-deltas"],
    ["generate_appcast", "-o"],
    ["sign_update", "--account"],
  ]) {
    writeHelp(tool, helps[tool].filter((line) => !line.startsWith(`  ${option} `)));
    refused({}, new RegExp(`Sparkle's ${tool} does not offer ${option}$`, "m"));
    writeHelps();
  }
  assert.equal(readFileSync(join(tools, "calls"), "utf8"), "", "a refused tool check must not run Sparkle");
  for (const expiry of ["", "<integer>1728000</integer>", "<real>0</real>", "<false/>", "<string>0</string>"]) {
    pack(expiry);
    refused({}, /app's SUSignedFeedFailureExpirationInterval does not match/);
  }
  for (const schema of ["", "<integer>9</integer>", "<integer>11</integer>", "<string>10</string>"]) {
    pack(undefined, schema);
    refused({}, /app's RecallSchemaVersion does not match/);
  }
  pack(undefined, "<integer>11</integer>", { schema: 11 });
  refused({}, /release\.json is not a schema 10 release/);
  pack(undefined, undefined, { build: "7.0.2" });
  refused({}, /different sparkle:version/);
  pack();

  refused({ sequence: [] }, /pass --previous <last release>\/release\.json, or --first-release/);
  const both = run(join(folder, "refused"), { sequence: ["--first-release", "--previous", previous({ version: "7.0.0", build: "7.0.0" })] });
  assert.equal(both.status, 2);
  refused({ sequence: ["--previous", previous({})] }, /continuity: build 7\.0\.1 must be higher/);
  refused({ sequence: ["--previous", previous({ build: "7.0.0" })] }, /continuity: version 7\.0\.1 must be higher/);
  refused({ sequence: ["--previous", previous({ version: "7.0.0", build: "7.0.0", schema: 9 })] }, /release\.json is not a schema 10 release/);
  refused({ sequence: ["--previous", previous({ version: "7.0.0", build: "7.0.0", teamIdentifier: "ZYXWV98765" })] }, /continuity: the signing identity/);
  refused({ sequence: ["--previous", release] }, /continuity: build 7\.0\.1 must be higher/);
  writeFileSync(join(tools, "calls"), "");
  const next = run(join(folder, "out-next"), { sequence: ["--previous", previous({ version: "7.0.0", build: "7.0.0" })] });
  assert.equal(next.status, 0, next.stderr);
  assert.match(readFileSync(join(tools, "calls"), "utf8"), /^generate_appcast /);

  refused({ key: otherEncodedKey }, /signature does not match the public key/);
  refused({ tag: "latest" }, /invalid release tag/);
  refused({ tag: "v7.0.1/../x" }, /invalid release tag/);
  refused({ release: folder }, /exactly one updates\/Recall-\*\.zip/);
  const sums = readFileSync(join(release, "SHA256SUMS"), "utf8");
  writeFileSync(join(release, "SHA256SUMS"), sums.replace(/^[0-9a-f]{64}(?=  updates\/)/m, "0".repeat(64)));
  refused({}, /checksums: SHA256SUMS does not match release\.json/);
  writeFileSync(join(release, "SHA256SUMS"), sums.replace("updates/Recall-7.0.1.zip", "Recall-7.0.1.zip"));
  refused({}, /checksums: SHA256SUMS does not match release\.json/);
  writeFileSync(join(release, "SHA256SUMS"), sums);
  assert.equal(spawnSync("/bin/bash", [maker, "--release", release], { encoding: "utf8", env }).status, 2);
});
