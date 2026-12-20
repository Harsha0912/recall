import { createServer } from "node:http"
import { once } from "node:events"
import { execFile } from "node:child_process"
import { promisify } from "node:util"
import { fileURLToPath } from "node:url"
import { writeFile } from "node:fs/promises"
import { join } from "node:path"
import assert from "node:assert/strict"
import { createDemo } from "../src/service.mjs"
import { pair } from "./client.mjs"
import { callbacks } from "../src/loopback.mjs"
import { fixture } from "../src/exchange.mjs"

const folder = process.argv[2]
const data = await fixture(folder)
const { manifest } = data
const results = { synthetic: true, speech: manifest.speechEnabled, passed: false, cases: [] }
const server = createServer()
server.listen(0, "127.0.0.1")
await once(server, "listening")
const localOrigin = "http://127.0.0.1:" + server.address().port
let approvals = 0,
  killDuring = false,
  offset = 0
const options = {
  data,
  localOrigin,
  approve: async () => {
    approvals++
    return true
  },
  now: () => Date.now() + offset,
  afterRead: () => {
    if (killDuring) hub.disconnect()
  },
}
const clients = []
async function authorized(index) {
  const connection = await pair(localOrigin, callbacks[index], "generated-client-" + index)
  clients.push(connection)
  return connection
}
const hub = createDemo(options)
server.on("request", hub.app)
try {
  const python = fileURLToPath(new URL("../.proof-venv/bin/python", import.meta.url))
  const script = fileURLToPath(new URL("./python-client.py", import.meta.url))
  const run = await promisify(execFile)(
    python,
    ["-IB", script, hub.resource.href, manifest.speechEnabled ? "yes" : "no"],
    { timeout: 28000, maxBuffer: 8192 },
  ).catch((e) => {
    throw Error("The Python SDK test could not complete.")
  })
  results.python = JSON.parse(run.stdout)
  assert.ok(results.python.passed)
  const one = await authorized(0)
  const two = await authorized(1)
  for (const test of manifest.queries) {
    const resp = await one.call(test.arguments)
    assert.equal(!!resp.isError, test.isError)
    const output = resp.content[0].text
    assert.ok(
      test.contains.every((x) => output.includes(x)) &&
        !test.absent.some((x) => output.includes(x)),
    )
    if (!resp.isError) assert.equal(JSON.parse(output).results.length, test.hits)
    results.cases.push({ name: test.name, count: test.hits, refused: !!resp.isError })
  }
  const args = { q: "checkout" }
  const hits = async (client) => {
    const r = await client.call(args)
    return !r.isError && JSON.parse(r.content[0].text).results.length === 1
  }
  assert.ok(await hits(two))
  await one.revoke()
  await one.expectRevoked()
  assert.ok(await hits(two))
  results.independentRevocation = true
  const n = hub.data.calls
  assert.ok((await two.call({ q: "not a demo" })).isError)
  assert.equal(hub.data.calls, n)
  results.outOfScopeStoppedBeforeQuery = true
  killDuring = true
  const withheld = await two.call(args)
  assert.ok(withheld.isError && !withheld.content[0].text.includes("retry queue"))
  await two.expectRevoked()
  results.revokedBeforeDelivery = true
  killDuring = false
  const three = await authorized(1)
  assert.ok(await hits(three))
  results.reapproved = true
  offset += 181000
  await three.expectRevoked()
  results.expired = true
  const four = await authorized(0)
  assert.ok(await hits(four))
  const completed = hub.data.responses
  assert.equal(completed.answered, hub.data.calls)
  assert.equal(completed.refused, manifest.speechEnabled ? 0 : 2)
  await writeFile(join(folder, "stop"), "", { flag: "wx", mode: 0o600 })
  const offline = await four.call(args)
  assert.ok(offline.isError && !offline.content[0].text.includes("retry queue"))
  const reads = hub.data.calls
  assert.ok((await four.call(args)).isError)
  assert.equal(hub.data.calls, reads)
  results.hostOffline = true
  results.localToolCount = hub.data.localToolCount
  results.remoteToolCount = one.toolCount
  assert.equal(results.python.discovered, 1)
  results.initializedClients = clients.length + 1
  assert.equal(approvals, 5)
  assert.equal(reads, completed.answered + 1)
  assert.deepEqual(hub.data.responses, completed)
  results.backend = {
    attempted: reads,
    answered: completed.answered,
    refused: completed.refused,
    successfulSearches: completed.answered - completed.refused,
    unansweredOffline: reads - completed.answered,
  }
  results.passed = true
} finally {
  hub.disconnect()
  try {
    await Promise.all(clients.map((c) => c.close()))
  } finally {
    const closed = once(server, "close")
    server.close()
    server.closeAllConnections()
    await closed
  }
}
console.log(JSON.stringify(results))
