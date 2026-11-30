// Talks to the Recall server: gets the token once, then sends it with
// every request.
//
// `recall ui` opens this page as /ui/#ticket=<one-time ticket>. The part
// after # is never sent to the server or written to its log. The page
// trades the ticket for the token, keeps the token in sessionStorage
// (this tab only, gone when the tab closes) and removes the ticket from
// the address bar. The token itself never appears in an address.

const TOKEN_KEY = "recall-token";

// Thrown with a message to show on the page instead of results.
export class PageError extends Error {
  constructor(kind, text) {
    super(text);
    this.kind = kind;
  }
}

const unreachable = () =>
  new PageError("unreachable",
    "Cannot reach the Recall server. Is Recall.app, or `recall ui --serve`, still running?");

// Returns the token, trading a ticket from the address for it first.
export async function startSession() {
  const ticket = new URLSearchParams(location.hash.slice(1)).get("ticket");
  if (location.hash) {
    history.replaceState(null, "", location.pathname + location.search);
  }
  if (ticket) {
    let response;
    try {
      response = await fetch("/v1/ui/session", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ ticket }),
      });
    } catch {
      throw unreachable();
    }
    if (!response.ok) {
      throw new PageError("ticket",
        "This link was already used or is more than two minutes old. Run `recall ui` again.");
    }
    const { token } = await response.json();
    sessionStorage.setItem(TOKEN_KEY, token);
  }
  const token = sessionStorage.getItem(TOKEN_KEY);
  if (!token) {
    throw new PageError("no-token",
      "Open this page with `recall ui` in a terminal. Each link works once, so a bookmark "
      + "or an old link cannot open it.");
  }
  return token;
}

// GET with the token. Returns the Response, or throws a PageError.
async function send(path, params, signal) {
  const query = new URLSearchParams();
  for (const [name, value] of Object.entries(params)) {
    if (value !== undefined && value !== null && value !== "") query.set(name, value);
  }
  const text = query.toString();
  const address = text ? `${path}?${text}` : path;
  let response;
  try {
    response = await fetch(address, {
      headers: { Authorization: `Bearer ${sessionStorage.getItem(TOKEN_KEY)}` },
      signal,
    });
  } catch (error) {
    if (error.name === "AbortError") throw error;
    throw unreachable();
  }
  if (response.status === 401) {
    sessionStorage.removeItem(TOKEN_KEY);
    throw new PageError("unauthorized",
      "The server did not accept this page's token. It may have been rotated. "
      + "Run `recall ui` again.");
  }
  if (!response.ok) {
    const body = await response.json().catch(() => ({}));
    throw new PageError("server", body.error?.message ?? `The server answered ${response.status}.`);
  }
  return response;
}

export async function getJSON(path, params = {}, signal) {
  return (await send(path, params, signal)).json();
}

// An image as a blob: URL, which the page's security policy allows. A
// plain <img src> could not send the token header.
export async function getImageURL(path, params = {}, signal) {
  const blob = await (await send(path, params, signal)).blob();
  return URL.createObjectURL(blob);
}
