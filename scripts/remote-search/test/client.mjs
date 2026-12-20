import assert from "node:assert/strict"
import { randomBytes, createHash } from "node:crypto"
import { Client } from "@modelcontextprotocol/sdk/client/index.js"
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js"
import { scope } from "../src/access.mjs"
const timeout = () => AbortSignal.timeout(7000)
const post = (url, fields) =>
  fetch(url, {
    method: "POST",
    body: new URLSearchParams(fields),
    signal: timeout(),
    redirect: "manual",
  })
const nonce = () => randomBytes(32).toString("base64url")
const digest = (s) => createHash("sha256").update(s).digest("base64url")
export async function pair(base, redirectUri, label) {
  const url = new URL("/mcp", base)
  const probe = await fetch(url, {
    method: "POST",
    signal: timeout(),
    headers: { Accept: "application/json, text/event-stream", "Content-Type": "application/json" },
    body: '{"id":1,"method":"tools/list","jsonrpc":"2.0"}',
  })
  assert.equal(probe.status, 401)
  const expected = base + "/.well-known/oauth-protected-resource/mcp"
  assert.ok(probe.headers.get("www-authenticate")?.includes(expected))
  const meta = await (await fetch(expected, { signal: timeout() })).json()
  assert.equal(meta.resource, url.href)
  assert.equal(new URL(meta.authorization_servers[0]).origin, base)
  const issuer = await (
    await fetch(base + "/.well-known/oauth-authorization-server", { signal: timeout() })
  ).json()
  for (const key of [
    "registration_endpoint",
    "authorization_endpoint",
    "token_endpoint",
    "revocation_endpoint",
  ]) {
    assert.equal(new URL(issuer[key]).origin, base)
  }
  const registered = await fetch(issuer.registration_endpoint, {
    method: "POST",
    signal: timeout(),
    redirect: "manual",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      client_name: label,
      redirect_uris: [redirectUri],
      token_endpoint_auth_method: "none",
      grant_types: ["authorization_code"],
      response_types: ["code"],
    }),
  })
  assert.equal(registered.status, 201)
  const client = await registered.json()
  const verifier = nonce(),
    state = nonce()
  const authFields = {
    client_id: client.client_id,
    state,
    scope,
    resource: url.href,
    code_challenge: digest(verifier),
    code_challenge_method: "S256",
    redirect_uri: redirectUri,
    response_type: "code",
  }
  const response = await fetch(
    issuer.authorization_endpoint + "?" + new URLSearchParams(authFields),
    { signal: timeout(), redirect: "manual" },
  )
  assert.equal(response.status, 303)
  const target = new URL(response.headers.get("location"))
  assert.ok(
    target.origin + target.pathname === redirectUri &&
      state === target.searchParams.get("state") &&
      target.searchParams.get("code"),
  )
  const token = await post(issuer.token_endpoint, {
    client_id: client.client_id,
    code: target.searchParams.get("code"),
    grant_type: "authorization_code",
    code_verifier: verifier,
    resource: url.href,
    redirect_uri: redirectUri,
  })
  assert.equal(token.status, 200)
  const access = await token.json()
  assert.ok(access.access_token && access.scope === scope)
  const headers = { Authorization: "Bearer " + access.access_token }
  const sdk = new Client({ name: label, version: "0.1.0" })
  const transport = new StreamableHTTPClientTransport(url, { requestInit: { headers } })
  await sdk.connect(transport, { timeout: 5000 })
  const listing = await sdk.listTools()
  assert.deepEqual(
    listing.tools.map((x) => x.name),
    ["search"],
  )
  return {
    toolCount: listing.tools.length,
    async expectRevoked() {
      const r = await fetch(url, {
        method: "POST",
        signal: timeout(),
        headers: {
          ...headers,
          Accept: "application/json, text/event-stream",
          "Content-Type": "application/json",
        },
        body: '{"id":45,"method":"tools/list","jsonrpc":"2.0"}',
      })
      assert.equal(r.status, 401)
    },
    async revoke() {
      const r = await post(issuer.revocation_endpoint, {
        client_id: client.client_id,
        token: access.access_token,
        token_type_hint: "access_token",
      })
      assert.equal(r.status, 200)
    },
    async call(args) {
      return sdk.callTool({ name: "search", arguments: args }, undefined, { timeout: 7000 })
    },
    async close() {
      await sdk.close()
    },
  }
}
