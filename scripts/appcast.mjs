import { createHash, createPublicKey, verify } from "node:crypto";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { basename, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

export const SPARKLE_NAMESPACE = "http://www.andymatuschak.org/xml-namespaces/sparkle";
export const DEFAULT_REPOSITORY = "Harsha0912/recall";
export const BUNDLE_IDENTIFIER = "io.github.harsha0912.recall";
export const MINIMUM_SYSTEM_VERSION = [14, 0, 0];
export const UPDATE_SCHEMA = 10;

const MAX_FEED_BYTES = 1024 * 1024;
const MAX_ARCHIVE_BYTES = 2 ** 31;
const KEY = /^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$/;
const SIGNATURE = /^[A-Za-z0-9+/]{85}[AQgw]==$/;
const REPOSITORY = /^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})\/[A-Za-z0-9._-]{1,100}$/;
const TAG = /^(?!latest$)[A-Za-z0-9][A-Za-z0-9._-]{0,99}$/;
const ASSET = /^Recall-[A-Za-z0-9][A-Za-z0-9._-]{0,63}\.zip$/;
const BUILD_VERSION = /^[0-9]{1,9}(?:\.[0-9]{1,9}){0,3}$/;
const DISPLAY_VERSION = /^[0-9A-Za-z][0-9A-Za-z.+-]{0,31}$/;
const SYSTEM_VERSION = /^[0-9]{1,3}(?:\.[0-9]{1,3}){0,2}$/;
const LENGTH = /^[1-9][0-9]{0,9}$/;
const SHA256 = /^[0-9a-f]{64}$/;
const HTTPS = /^https:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?(?:\/[A-Za-z0-9._~%+\/-]*)?$/;
const TRAILER = /<!-- sparkle-signatures:\nedSignature: ([^\n]*)\nlength: (0|[1-9][0-9]{0,7})\n-->\n?$/;
const NAME = "[A-Za-z_][A-Za-z0-9._-]*(?::[A-Za-z_][A-Za-z0-9._-]*)?";
const ATTRIBUTE = `\\s+${NAME}\\s*=\\s*(?:"[^"<]*"|'[^'<]*')`;
const ENTITIES = new Map([["amp", "&"], ["lt", "<"], ["gt", ">"], ["quot", '"'], ["apos", "'"]]);
const RSS_ATTRIBUTES = new Set(["version", "xmlns:sparkle", "xmlns:dc"]);
const CHANNEL_CHILDREN = new Set(["title", "link", "description", "language", "item", "sparkle:bundleIdentifier"]);
const ITEM_CHILDREN = new Set([
  "title",
  "link",
  "pubDate",
  "sparkle:version",
  "sparkle:shortVersionString",
  "sparkle:minimumSystemVersion",
  "sparkle:hardwareRequirements",
  "enclosure",
]);
const REQUIRED_ITEM_CHILDREN = ["sparkle:version", "sparkle:shortVersionString", "sparkle:minimumSystemVersion", "enclosure"];
const ENCLOSURE_ATTRIBUTES = new Set(["url", "length", "type", "sparkle:edSignature"]);

export class AppcastError extends Error {}

function fail(message) {
  throw new AppcastError(message);
}

export function feedURL(repository = DEFAULT_REPOSITORY) {
  return `https://github.com/${repository}/releases/latest/download/appcast.xml`;
}

export function downloadPrefix(repository, tag) {
  return `https://github.com/${repository}/releases/download/${tag}/`;
}

export function publicKey(encoded) {
  if (typeof encoded !== "string" || !KEY.test(encoded) || /^A{43}=$/.test(encoded)) {
    fail("the public key is not canonical Base64 of a 32-byte Ed25519 key");
  }
  const x = Buffer.from(encoded, "base64").toString("base64url");
  return createPublicKey({ key: { kty: "OKP", crv: "Ed25519", x }, format: "jwk" });
}

function signature(encoded, what) {
  if (typeof encoded !== "string" || !SIGNATURE.test(encoded)) {
    fail(`the ${what} signature is not canonical Base64 of 64 bytes`);
  }
  return Buffer.from(encoded, "base64");
}

function decode(text) {
  return text.replace(/&([^;&<]{0,10});|&/g, (match, body) => {
    if (body === undefined) fail("the appcast has an unescaped ampersand");
    if (ENTITIES.has(body)) return ENTITIES.get(body);
    const numeric = /^#(?:([0-9]{1,7})|x([0-9A-Fa-f]{1,6}))$/.exec(body);
    if (!numeric) fail("the appcast uses an undefined entity");
    const code = numeric[1] === undefined ? parseInt(numeric[2], 16) : Number(numeric[1]);
    if ((code < 0x20 && code !== 0x9 && code !== 0xa && code !== 0xd) || code > 0x10ffff ||
        (code >= 0xd800 && code <= 0xdfff)) {
      fail("the appcast uses an invalid character reference");
    }
    return String.fromCodePoint(code);
  });
}

function parseAttributes(source) {
  const attributes = new Map();
  const pattern = new RegExp(`\\s+(${NAME})\\s*=\\s*(?:"([^"<]*)"|'([^'<]*)')`, "y");
  while (pattern.lastIndex < source.length) {
    const match = pattern.exec(source);
    if (!match) fail("the appcast has a malformed attribute");
    if (attributes.has(match[1])) fail(`the appcast repeats the ${match[1]} attribute`);
    attributes.set(match[1], decode(match[2] ?? match[3]));
  }
  return attributes;
}

export function parseXML(text) {
  const declaration = /^<\?xml\s[^?<>]*\?>/.exec(text);
  if (!declaration) fail("the appcast does not start with an XML declaration");
  if (/<!DOCTYPE|<!ENTITY|<!\[CDATA\[|<\?/i.test(text.slice(declaration[0].length))) {
    fail("the appcast has a DOCTYPE, entity, CDATA section or processing instruction");
  }
  const token = new RegExp(
    `<!--([\\s\\S]*?)-->|<(${NAME})((?:${ATTRIBUTE})*)\\s*(\\/?)>|<\\/(${NAME})\\s*>|([^<]+)`,
    "y",
  );
  const root = { name: "", attributes: new Map(), children: [], text: "" };
  const stack = [root];
  token.lastIndex = declaration[0].length;
  while (token.lastIndex < text.length) {
    const match = token.exec(text);
    if (!match) fail("the appcast is not well-formed XML");
    const [, comment, open, attributes, selfClosing, close, characters] = match;
    const top = stack[stack.length - 1];
    if (comment !== undefined) {
      if (comment.includes("--") || comment.endsWith("-")) fail("the appcast has a malformed comment");
    } else if (open !== undefined) {
      if (stack.length === 1 && root.children.length > 0) fail("the appcast has more than one root element");
      const node = { name: open, attributes: parseAttributes(attributes), children: [], text: "" };
      top.children.push(node);
      if (!selfClosing) stack.push(node);
    } else if (close !== undefined) {
      if (stack.length === 1 || top.name !== close) fail("the appcast has mismatched tags");
      stack.pop();
    } else if (stack.length === 1) {
      if (characters.trim() !== "") fail("the appcast has text outside its root element");
    } else {
      top.text += decode(characters);
    }
  }
  if (stack.length !== 1 || root.children.length !== 1) fail("the appcast is not well-formed XML");
  return root.children[0];
}

function leaf(node) {
  if (node.children.length > 0 || node.attributes.size > 0) fail(`the appcast ${node.name} element must be plain text`);
  const value = node.text.trim();
  if (value === "" || value.length > 256 || /[\u0000-\u001f\u007f]/.test(value)) {
    fail(`the appcast ${node.name} element has an invalid value`);
  }
  return value;
}

function container(node, allowed) {
  if (node.text.trim() !== "") fail(`the appcast ${node.name} element has stray text`);
  for (const child of node.children) {
    if (!allowed.has(child.name)) fail(`the appcast has an unexpected ${child.name} element in ${node.name}`);
  }
}

function only(node, name) {
  const matches = node.children.filter((child) => child.name === name);
  if (matches.length !== 1) fail(`each appcast ${node.name} needs exactly one ${name}`);
  return matches[0];
}

function systemVersion(value) {
  const parts = value.split(".").map(Number);
  while (parts.length < 3) parts.push(0);
  return parts;
}

function atLeast(version, minimum) {
  for (let index = 0; index < 3; index += 1) {
    if (version[index] !== minimum[index]) return version[index] > minimum[index];
  }
  return true;
}

function checkItem(item, repository) {
  container(item, ITEM_CHILDREN);
  for (const name of ITEM_CHILDREN) {
    if (item.children.filter((child) => child.name === name).length > 1) fail(`an appcast item repeats ${name}`);
  }
  for (const name of REQUIRED_ITEM_CHILDREN) only(item, name);
  const values = new Map();
  for (const child of item.children) {
    if (child.name !== "enclosure") values.set(child.name, leaf(child));
  }
  const version = values.get("sparkle:version");
  const shortVersion = values.get("sparkle:shortVersionString");
  const minimumSystemVersion = values.get("sparkle:minimumSystemVersion");
  if (!BUILD_VERSION.test(version)) fail("an appcast item has an invalid sparkle:version");
  if (!DISPLAY_VERSION.test(shortVersion)) fail("an appcast item has an invalid sparkle:shortVersionString");
  if (!SYSTEM_VERSION.test(minimumSystemVersion) ||
      !atLeast(systemVersion(minimumSystemVersion), MINIMUM_SYSTEM_VERSION)) {
    fail("an appcast item allows a macOS version Recall does not support");
  }
  if (values.has("sparkle:hardwareRequirements") && values.get("sparkle:hardwareRequirements") !== "arm64") {
    fail("an appcast item has unexpected hardware requirements");
  }
  if (values.has("link") && !HTTPS.test(values.get("link"))) fail("an appcast item link is not https");

  const enclosure = only(item, "enclosure");
  if (enclosure.children.length > 0 || enclosure.text.trim() !== "") fail("the appcast enclosure must be empty");
  for (const name of enclosure.attributes.keys()) {
    if (!ENCLOSURE_ATTRIBUTES.has(name)) fail(`the appcast enclosure has an unexpected ${name} attribute`);
  }
  for (const name of ENCLOSURE_ATTRIBUTES) {
    if (!enclosure.attributes.has(name)) fail(`the appcast enclosure is missing ${name}`);
  }
  if (enclosure.attributes.get("type") !== "application/octet-stream") fail("the appcast enclosure type is not application/octet-stream");
  const length = enclosure.attributes.get("length");
  if (!LENGTH.test(length) || Number(length) > MAX_ARCHIVE_BYTES) fail("the appcast enclosure length is invalid");
  const edSignature = enclosure.attributes.get("sparkle:edSignature");
  signature(edSignature, "archive");
  const url = enclosure.attributes.get("url");
  const prefix = `https://github.com/${repository}/releases/download/`;
  const rest = url.startsWith(prefix) ? url.slice(prefix.length).split("/") : [];
  if (rest.length !== 2 || !TAG.test(rest[0]) || !ASSET.test(rest[1])) {
    fail("the appcast enclosure is not an immutable https release asset of this repository");
  }
  return {
    version,
    shortVersion,
    minimumSystemVersion,
    tag: rest[0],
    asset: rest[1],
    url,
    length: Number(length),
    signature: edSignature,
  };
}

export function checkAppcast(feed, { publicKey: encodedKey, repository = DEFAULT_REPOSITORY } = {}) {
  const key = publicKey(encodedKey);
  if (!REPOSITORY.test(repository)) fail("the repository is not owner/name");
  if (!Buffer.isBuffer(feed)) fail("the appcast must be bytes");
  if (feed.length > MAX_FEED_BYTES) fail("the appcast is larger than 1 MiB");
  if (feed.subarray(0, 3).equals(Buffer.from([0xef, 0xbb, 0xbf]))) fail("the appcast starts with a byte order mark");
  let text;
  try {
    text = new TextDecoder("utf-8", { fatal: true }).decode(feed);
  } catch {
    fail("the appcast is not UTF-8");
  }

  const trailer = TRAILER.exec(text);
  if (!trailer) fail("the appcast is not signed: its sparkle-signatures block is missing or malformed");
  const signedLength = Number(trailer[2]);
  if (signedLength !== feed.length - Buffer.byteLength(trailer[0])) fail("the appcast signature covers the wrong length");
  const signed = feed.subarray(0, signedLength);
  if (!verify(null, signed, key, signature(trailer[1], "appcast"))) {
    fail("the appcast signature does not match the public key");
  }
  const body = text.slice(0, trailer.index);
  if (!body.endsWith("</rss>") || body.includes("sparkle-signatures")) fail("the appcast has content after its signed body");

  const rss = parseXML(body);
  if (rss.name !== "rss") fail("the appcast root element is not rss");
  for (const name of rss.attributes.keys()) {
    if (!RSS_ATTRIBUTES.has(name)) fail(`the appcast rss element has an unexpected ${name} attribute`);
  }
  if (rss.attributes.get("version") !== "2.0" || rss.attributes.get("xmlns:sparkle") !== SPARKLE_NAMESPACE) {
    fail("the appcast is not RSS 2.0 with the Sparkle namespace");
  }
  container(rss, new Set(["channel"]));
  const channel = only(rss, "channel");
  container(channel, CHANNEL_CHILDREN);
  for (const child of channel.children) {
    if (child.name === "item") continue;
    const value = leaf(child);
    if (child.name === "link" && !HTTPS.test(value)) fail("the appcast channel link is not https");
    if (child.name === "sparkle:bundleIdentifier" && value !== BUNDLE_IDENTIFIER) {
      fail("the appcast is for a different bundle identifier");
    }
  }
  const items = channel.children.filter((child) => child.name === "item").map((item) => checkItem(item, repository));
  if (items.length === 0) fail("the appcast has no items");
  const versions = new Set(items.map((item) => item.version));
  if (versions.size !== items.length) fail("the appcast repeats a sparkle:version");
  return { feedBytes: feed.length, signedBytes: signedLength, items };
}

export function checkArchive(summary, archive, name, { publicKey: encodedKey, tag, sha256, version, shortVersion } = {}) {
  const key = publicKey(encodedKey);
  const matches = summary.items.filter((item) => item.asset === name);
  if (matches.length !== 1) fail("the appcast has no single item for the archive");
  const [item] = matches;
  if (tag !== undefined && item.tag !== tag) fail("the archive item is not in the expected release tag");
  if (version !== undefined && item.version !== version) fail("the archive item has a different sparkle:version");
  if (shortVersion !== undefined && item.shortVersion !== shortVersion) {
    fail("the archive item has a different sparkle:shortVersionString");
  }
  if (archive.length !== item.length) fail("the archive length does not match the appcast");
  if (!verify(null, archive, key, signature(item.signature, "archive"))) {
    fail("the archive signature does not match the public key");
  }
  const digest = createHash("sha256").update(archive).digest("hex");
  if (sha256 !== undefined && digest !== sha256) fail("the archive SHA-256 does not match the release");
  return { asset: name, tag: item.tag, version: item.version, shortVersion: item.shortVersion, bytes: archive.length, sha256: digest };
}

export function checkAppInfo(info, item, { publicKey: encodedKey, feedURL: expectedFeedURL }) {
  const expected = [
    ["CFBundleIdentifier", BUNDLE_IDENTIFIER],
    ["CFBundleVersion", item.version],
    ["CFBundleShortVersionString", item.shortVersion],
    ["LSMinimumSystemVersion", item.minimumSystemVersion],
    ["SUFeedURL", expectedFeedURL],
    ["SUPublicEDKey", encodedKey],
    ["SUVerifyUpdateBeforeExtraction", true],
    ["SURequireSignedFeed", true],
    ["SUEnableAutomaticChecks", false],
    ["SUAutomaticallyUpdate", false],
    ["SUSignedFeedFailureExpirationInterval", 0],
    ["RecallSchemaVersion", UPDATE_SCHEMA],
  ];
  if (info && "SUEnableJavaScript" in info) expected.push(["SUEnableJavaScript", false]);
  for (const [field, value] of expected) {
    if (info?.[field] !== value) fail(`the app's ${field} does not match the appcast`);
  }
}

function readAppInfo(path) {
  const plutil = (...args) => execFileSync("/usr/bin/plutil", [...args, resolve(path)], {
    encoding: "utf8",
    stdio: ["ignore", "pipe", "ignore"],
  });
  let info;
  try {
    info = JSON.parse(plutil("-convert", "json", "-o", "-"));
  } catch {
    fail("the app Info.plist cannot be read");
  }
  if (info === null || typeof info !== "object" || Array.isArray(info)) fail("the app Info.plist cannot be read");
  let interval = null;
  try {
    interval = plutil("-extract", "SUSignedFeedFailureExpirationInterval", "raw", "-expect", "integer").trim();
  } catch {}
  return { ...info, SUSignedFeedFailureExpirationInterval: /^-?[0-9]+$/.test(interval ?? "") ? Number(interval) : null };
}

function readInput(path, what, limit) {
  try {
    const bytes = readFileSync(path);
    if (bytes.length > limit) fail(`the ${what} is too large`);
    return bytes;
  } catch (error) {
    if (error instanceof AppcastError) throw error;
    fail(`the ${what} cannot be read`);
  }
}

const USAGE = `usage: node scripts/appcast.mjs check <appcast.xml> --public-key <base64>
         [--repository <owner/name>] [--feed-url <url>]
         [--archive <zip> [--tag <tag>] [--sha256 <hex>] [--version <build>]
          [--short-version <version>] [--app-plist <Info.plist>]]
`;

export function main(argv, { stdout = process.stdout, stderr = process.stderr } = {}) {
  let parsed;
  try {
    parsed = parseArgs({
      args: argv,
      allowPositionals: true,
      strict: true,
      options: {
        "public-key": { type: "string" },
        repository: { type: "string" },
        "feed-url": { type: "string" },
        archive: { type: "string" },
        tag: { type: "string" },
        sha256: { type: "string" },
        version: { type: "string" },
        "short-version": { type: "string" },
        "app-plist": { type: "string" },
      },
    });
  } catch {
    stderr.write(USAGE);
    return 2;
  }
  const { values, positionals } = parsed;
  const archiveOnly = ["tag", "sha256", "version", "short-version", "app-plist"];
  if (positionals.length !== 2 || positionals[0] !== "check" || values["public-key"] === undefined ||
      (values.archive === undefined && archiveOnly.some((name) => values[name] !== undefined))) {
    stderr.write(USAGE);
    return 2;
  }
  try {
    const repository = values.repository ?? DEFAULT_REPOSITORY;
    const expectedFeedURL = values["feed-url"] ?? feedURL(repository);
    if (!HTTPS.test(expectedFeedURL)) fail("the feed URL is not https");
    if (values.tag !== undefined && !TAG.test(values.tag)) fail("the release tag is invalid");
    if (values.sha256 !== undefined && !SHA256.test(values.sha256)) fail("the expected SHA-256 is not lowercase hex");
    const options = { publicKey: values["public-key"], repository };
    const summary = checkAppcast(readInput(positionals[1], "appcast", MAX_FEED_BYTES), options);
    const result = { appcast: summary };
    if (values.archive !== undefined) {
      const name = basename(values.archive);
      result.archive = checkArchive(summary, readInput(values.archive, "archive", MAX_ARCHIVE_BYTES), name, {
        ...options,
        tag: values.tag,
        sha256: values.sha256,
        version: values.version,
        shortVersion: values["short-version"],
      });
      if (values["app-plist"] !== undefined) {
        const item = summary.items.find((candidate) => candidate.asset === name);
        checkAppInfo(readAppInfo(values["app-plist"]), item, { ...options, feedURL: expectedFeedURL });
        result.app = { checked: true };
      }
    }
    stdout.write(`${JSON.stringify(result, null, 2)}\n`);
    return 0;
  } catch (error) {
    if (!(error instanceof AppcastError)) throw error;
    stderr.write(`error: ${error.message}\n`);
    return 1;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main(process.argv.slice(2));
}
