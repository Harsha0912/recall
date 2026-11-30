// The result list: grouped by day, one button per result.

import { el, formatDay, formatTime } from "./dom.js";

// The server marks matching words with ** on each side, as in
// "the **budget** review". Odd pieces of the split are the matches. Each
// piece goes in as text, so a snippet with "<script>" shows those
// characters instead of running anything.
export function snippetNodes(snippet) {
  return snippet.split("**").map((piece, index) =>
    index % 2 === 1 ? el("mark", { text: piece }) : piece);
}

// Only web addresses become links. Anything else, such as javascript:,
// is shown as plain text.
export function safeLink(url) {
  try {
    const parsed = new URL(url);
    if (parsed.protocol === "http:" || parsed.protocol === "https:") {
      return el("a", { href: parsed.href, target: "_blank", rel: "noopener noreferrer", text: url });
    }
  } catch {
    // Not a URL at all; fall through to plain text.
  }
  return el("span", { text: url });
}

// Replaces the contents of `container` with `results`, under one heading
// per day, newest day first. Inside a day they keep the server's order,
// best match first.
export function renderResults(container, results, onOpen) {
  const days = new Map();
  for (const result of results) {
    const time = new Date(result.startedAt);
    const dayStart = new Date(time.getFullYear(), time.getMonth(), time.getDate()).getTime();
    if (!days.has(dayStart)) days.set(dayStart, []);
    days.get(dayStart).push(result);
  }
  const newestFirst = [...days.keys()].sort((a, b) => b - a);
  container.replaceChildren(...newestFirst.map((dayStart) =>
    el("section", { class: "day" }, [
      el("h3", { text: formatDay(new Date(dayStart)) }),
      el("ul", { class: "result-list" },
        days.get(dayStart).map((result) => resultItem(result, onOpen))),
    ])));
}

function resultItem(result, onOpen) {
  const time = new Date(result.startedAt);
  const who = result.kind === "audio" ? (result.speaker ?? "Unknown speaker") : result.app;
  const button = el("button", { type: "button", class: "result", onclick: () => onOpen(result, button) }, [
    el("span", { class: "result-meta" }, [
      el("time", { datetime: result.startedAt, text: formatTime(time) }),
      el("span", { class: `badge ${result.kind}`, text: result.kind === "audio" ? "Audio" : "Screen" }),
      el("span", { class: "who", text: who ?? "" }),
    ]),
    result.windowTitle ? el("span", { class: "title", text: result.windowTitle }) : null,
    el("span", { class: "snippet" }, snippetNodes(result.snippet)),
  ]);
  return el("li", {}, [button, result.url ? el("p", { class: "url" }, [safeLink(result.url)]) : null]);
}

// Up and down arrows move between results; Enter opens one (it is a button).
export function enableArrowKeys(container) {
  container.addEventListener("keydown", (event) => {
    if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
    const buttons = [...container.querySelectorAll("button.result")];
    const index = buttons.indexOf(document.activeElement);
    if (index === -1) return;
    event.preventDefault();
    const next = event.key === "ArrowDown" ? index + 1 : index - 1;
    buttons[Math.max(0, Math.min(buttons.length - 1, next))].focus();
  });
}
