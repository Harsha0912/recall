import assert from "node:assert/strict"
import { readFile } from "node:fs/promises"
import test from "node:test"
import { callbacks, resourceFor } from "../src/loopback.mjs"
import { fixture } from "../src/exchange.mjs"

test("only loopback origins and fixed local callbacks are used", () => {
  const origin = "http://127.0.0.1:9123"
  assert.equal(resourceFor(origin).href, origin + "/mcp")
  for (const invalid of ["http://0.0.0.0:9123", "https://example.invalid", origin + "/other",
    "http://127.0.0.1:9123@example.invalid", "http://localhost:9123"]) {
    assert.throws(() => resourceFor(invalid))
  }
  assert.equal(new Set(callbacks).size, 2)
  for (const callback of callbacks) {
    assert.match(callback, /^http:\/\/127\.0\.0\.1:\d+\/recall-demo$/)
  }
})

test("the exchange refuses missing or non-fixture paths before reading", async () => {
  for (const path of [undefined, "", ".", "/tmp", "/private/tmp/recall-search-../"]) {
    await assert.rejects(fixture(path), /Generated search is unavailable/)
  }
})

test("locked dependencies use the public npm registry with integrity pins", async () => {
  const read = async (name) => JSON.parse(await readFile(new URL("../" + name, import.meta.url)))
  const { packages } = await read("package-lock.json")
  const { dependencies } = await read("package.json")
  assert.deepEqual(packages[""].dependencies, dependencies)
  for (const [name, version] of Object.entries(dependencies)) {
    assert.equal(packages["node_modules/" + name].version, version)
  }
  for (const [name, entry] of Object.entries(packages)) {
    if (!name) continue
    assert.match(entry.resolved, /^https:\/\/registry\.npmjs\.org\/[^?#]+\.tgz$/)
    assert.match(entry.integrity, /^sha512-[A-Za-z0-9+/]{86}==$/)
  }
})
