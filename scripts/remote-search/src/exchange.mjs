import { lstat, readFile, rename, unlink, writeFile } from "node:fs/promises"
import { join } from "node:path"
import { setTimeout as delay } from "node:timers/promises"

function requireFixture(ok) {
  if (!ok) throw Error("Generated search is unavailable.")
}
async function info(path, maxBytes) {
  const st = await lstat(path)
  requireFixture(
    st.isFile() &&
      st.size <= maxBytes &&
      (st.mode & 0o077) === 0 &&
      st.uid === process.getuid() &&
      st.nlink === 1,
  )
  return JSON.parse(await readFile(path, "utf8"))
}
export async function fixture(folder) {
  requireFixture(/^\/private\/tmp\/recall-search-[a-f0-9]{16}$/.test(folder))
  const directory = await lstat(folder)
  requireFixture(
    directory.isDirectory() &&
      directory.uid === process.getuid() &&
      (directory.mode & 0o777) === 0o700,
  )
  const manifest = await info(join(folder, "ready.json"), 8192)
  requireFixture(
    manifest.synthetic === true && manifest.model === false && manifest.grant === false &&
      typeof manifest.speechEnabled === "boolean" && Array.isArray(manifest.queries),
  )
  const expected = [
    ["screen", "checkout", "screen"],
    ["masked", "migration", "screen"],
    ["excluded", "cobalt", "screen"],
    ["speechOnly", "windward", "screen"],
    ["speech", "windward", "audio"],
  ]
  requireFixture(manifest.queries?.length === expected.length)
  const fixtures = expected.map(([name, q, kind], i) => {
    const found = manifest.queries[i]
    const args = found?.arguments
    requireFixture(
      found?.name === name &&
        args?.q === q &&
        args?.kind === kind &&
        args?.mode === "keyword" &&
        args?.limit === 5 &&
        Object.keys(args).length === 4,
    )
    return { name, args: { q, kind, mode: "keyword", limit: 5 } }
  })
  let id = 0,
    answered = 0,
    refused = 0,
    available = true,
    turn = Promise.resolve(),
    queued = 0
  async function rpc(method, params) {
    const sequence = ++id
    requireFixture(available && sequence <= 64)
    const request = join(folder, "request-" + sequence + ".json")
    const reply = join(folder, "reply-" + sequence + ".json")
    const contents = JSON.stringify({ jsonrpc: "2.0", id: sequence, method, params })
    requireFixture(Buffer.byteLength(contents) < 4096)
    try {
      await writeFile(request + ".partial", contents, { flag: "wx", mode: 0o600 })
      await rename(request + ".partial", request)
      const end = performance.now() + 3500
      let result
      while (performance.now() < end) {
        try {
          result = await info(reply, 65536)
          break
        } catch (e) {
          if (e.code !== "ENOENT") throw e
        }
        await delay(12)
      }
      requireFixture(
        result?.jsonrpc === "2.0" && result?.id === sequence && result?.result && !result.error,
      )
      await Promise.all([request, reply].map((file) => unlink(file)))
      return result.result
    } catch {
      available = false
      throw Error("The test library disconnected.")
    }
  }
  const setup = await rpc("initialize", {
    protocolVersion: "2025-11-25",
    clientInfo: { name: "Recall generated gateway", version: "1" },
    capabilities: {},
  })
  requireFixture(setup.protocolVersion === "2025-11-25")
  const listing = await rpc("tools/list", {})
  const search = listing.tools.find((x) => x.name === "search")
  requireFixture(
    search &&
      ["q", "kind", "mode", "limit"].every((field) => search.inputSchema?.properties?.[field]),
  )
  const tool = {
    name: search.name,
    description:
      "Search fictional Recall records. Try checkout, migration, cobalt or windward. No live user history.",
    annotations: { readOnlyHint: true, openWorldHint: false, destructiveHint: false },
    inputSchema: {
      type: "object",
      additionalProperties: false,
      required: ["q"],
      anyOf: [
        { properties: { kind: { const: "screen" } } },
        { properties: { q: { const: "windward" } } },
      ],
      properties: {
        q: { type: "string", enum: ["checkout", "migration", "cobalt", "windward"] },
        kind: {
          type: "string",
          enum: ["screen", "audio"],
          default: "screen",
          description: "Only windward has a generated audio example.",
        },
        mode: { type: "string", enum: ["keyword"], default: "keyword" },
        limit: { type: "integer", enum: [5], default: 5 },
      },
    },
  }
  return {
    tool,
    manifest,
    localToolCount: listing.tools.length,
    get calls() {
      return id - 2
    },
    get responses() {
      return { answered, refused }
    },
    get online() {
      return available
    },
    async call(params, allowed) {
      if (params?.name !== "search" || !allowed() || !available || queued >= 2) return
      const args = params.arguments
      if (
        !args ||
        typeof args !== "object" ||
        Array.isArray(args) ||
        !Object.keys(args).every((k) => ["q", "kind", "mode", "limit"].includes(k))
      )
        return
      const query = { kind: "screen", mode: "keyword", limit: 5, ...args }
      const entry = fixtures.find((e) => Object.entries(e.args).every(([k, v]) => query[k] === v))
      if (!entry) return
      queued++
      const action = turn.then(async () => {
        if (!allowed() || !available) return
        const value = await rpc("tools/call", { name: "search", arguments: entry.args })
        answered++
        if (value.isError) refused++
        if (!allowed() || !available) return
        const text = value.content?.[0]?.text
        requireFixture(
          typeof text === "string" &&
            value.content?.length === 1 &&
            value.content[0].type === "text",
        )
        if (value.isError)
          return {
            isError: true,
            content: [{ type: "text", text: "Generated speech search is disabled." }],
          }
        return { content: [{ type: "text", text }] }
      })
      turn = action.catch(() => {})
      try {
        return await action
      } finally {
        queued--
      }
    },
  }
}
