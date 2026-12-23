import { createPrivateKey, createPublicKey, generateKeyPairSync, sign } from "node:crypto";
import { existsSync, readFileSync, writeFileSync } from "node:fs";

const [action, keyFile, target] = process.argv.slice(2);
if (!existsSync(keyFile)) {
  const { privateKey } = generateKeyPairSync("ed25519");
  writeFileSync(keyFile, privateKey.export({ type: "pkcs8", format: "pem" }), { mode: 0o600 });
}
const key = createPrivateKey(readFileSync(keyFile));
if (action === "public") {
  const raw = createPublicKey(key).export({ type: "spki", format: "der" }).subarray(-32);
  console.log(raw.toString("base64"));
} else if (action === "archive") {
  console.log(sign(null, readFileSync(target), key).toString("base64"));
} else if (action === "feed") {
  const body = readFileSync(target);
  const signature = sign(null, body, key).toString("base64");
  const trailer = `<!-- sparkle-signatures:\nedSignature: ${signature}\nlength: ${body.length}\n-->\n`;
  writeFileSync(target, Buffer.concat([body, Buffer.from(trailer)]));
}
