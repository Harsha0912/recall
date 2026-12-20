export const callbacks = Object.freeze([
  "http://127.0.0.1:8091/recall-demo",
  "http://127.0.0.1:8092/recall-demo",
])

export function resourceFor(origin) {
  const url = new URL(origin)
  if (url.origin !== origin || url.protocol !== "http:" || url.hostname !== "127.0.0.1" || !url.port)
    throw Error("The rehearsal requires an ephemeral loopback origin.")
  return new URL("/mcp", url)
}
