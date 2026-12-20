import { randomBytes } from "node:crypto"
import {
  InvalidClientMetadataError,
  InvalidGrantError,
  InvalidScopeError,
  InvalidTokenError,
} from "@modelcontextprotocol/sdk/server/auth/errors.js"

export const scope = "recall.demo.search"
const nonce = () => randomBytes(32).toString("base64url")

export function demoAccess({ resource, callbacks, approve, now = Date.now }) {
  const issuances = new Map()
  const codes = new Map()
  const clients = new Map()
  const openUntil = now() + 10 * 60_000
  let generation = 0
  const active = () => now() < openUntil
  const allowed = (client, token) => {
    const value = issuances.get(token)
    return !!(
      active() &&
      value &&
      value.client === client &&
      now() < value.expires &&
      value.generation === generation
    )
  }
  function disconnect() {
    generation++
    clients.clear()
    codes.clear()
    issuances.clear()
  }
  function lookup(client, code) {
    const value = codes.get(code)
    if (!active() || !value || value.client !== client.client_id || now() >= value.expires)
      throw new InvalidGrantError("Request a new demo connection.")
    return value
  }
  const provider = {
    clientsStore: {
      getClient(id) {
        return active() ? clients.get(id) : undefined
      },
      registerClient(client) {
        if (
          !active() ||
          clients.size >= 12 ||
          client.token_endpoint_auth_method !== "none" ||
          client.redirect_uris?.length !== 1 ||
          !callbacks.has(client.redirect_uris[0])
        ) {
          throw new InvalidClientMetadataError("Select a configured demo callback.")
        }
        clients.set(client.client_id, client)
        return client
      },
    },
    async authorize(client, params, res) {
      const before = generation
      if (
        params.resource?.href !== resource.href ||
        params.scopes?.length !== 1 ||
        params.scopes[0] !== scope
      ) {
        throw new InvalidScopeError("Generated search only.")
      }
      if (
        !active() ||
        !clients.has(client.client_id) ||
        !params.state ||
        params.state.length > 512 ||
        !callbacks.has(params.redirectUri) ||
        !client.redirect_uris.includes(params.redirectUri) ||
        !/^[A-Za-z0-9_-]{43}$/.test(params.codeChallenge) ||
        codes.size >= 16 ||
        !(await approve?.({ client: client.client_id, callback: params.redirectUri, scope })) ||
        before !== generation ||
        !active()
      )
        throw new InvalidGrantError("The test owner did not authorize this connection.")
      const code = nonce()
      codes.set(code, { client: client.client_id, expires: now() + 60_000, params })
      const url = new URL(params.redirectUri)
      url.searchParams.set("code", code)
      url.searchParams.set("state", params.state)
      res.redirect(303, url.href)
    },
    async challengeForAuthorizationCode(client, code) {
      return lookup(client, code).params.codeChallenge
    },
    async exchangeAuthorizationCode(client, code, verifier, redirect, audience) {
      const req = lookup(client, code)
      if (audience?.href !== resource.href || req.params.redirectUri !== redirect)
        throw new InvalidGrantError("Invalid destination.")
      codes.delete(code)
      const token = nonce()
      const expires = Math.min(now() + 180_000, openUntil)
      issuances.set(token, { client: client.client_id, generation, expires })
      return {
        access_token: token,
        token_type: "Bearer",
        expires_in: Math.floor((expires - now()) / 1000),
        scope,
      }
    },
    async exchangeRefreshToken() {
      throw new InvalidGrantError("Reconnect for another temporary test.")
    },
    async verifyAccessToken(token) {
      const value = issuances.get(token)
      if (!value || !allowed(value.client, token))
        throw new InvalidTokenError("Authorize a new demo connection.")
      return {
        clientId: value.client,
        token,
        scopes: [scope],
        resource,
        expiresAt: Math.floor(value.expires / 1000),
      }
    },
    async revokeToken(client, { token }) {
      if (allowed(client.client_id, token)) issuances.delete(token)
    },
  }
  return { provider, allowed, disconnect }
}
