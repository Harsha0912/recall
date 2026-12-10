const TOKEN_KEY = "recall-token";
const OPEN_AGAIN = "Choose Open search… in the Recall menu, or run `recall ui`.";

export class PageError extends Error {
  constructor(kind, text) {
    super(text);
    this.kind = kind;
  }
}

const unreachable = () =>
  new PageError("unreachable",
    "Cannot reach the Recall server. Is Recall.app, or `recall ui --serve`, still running?");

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
        "This link was already used or is more than two minutes old. " + OPEN_AGAIN);
    }
    const { token } = await response.json();
    sessionStorage.setItem(TOKEN_KEY, token);
  }
  const token = sessionStorage.getItem(TOKEN_KEY);
  if (!token) {
    throw new PageError("no-token",
      "Each link to this page works once, so a bookmark or an old link cannot open it. "
      + OPEN_AGAIN);
  }
  return token;
}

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
      + OPEN_AGAIN);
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

export async function getImageURL(path, params = {}, signal) {
  const blob = await (await send(path, params, signal)).blob();
  return URL.createObjectURL(blob);
}
