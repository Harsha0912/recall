import { el, formatDay, formatTime } from "./dom.js";

export function snippetNodes(snippet) {
  return snippet.split("**").map((piece, index) =>
    index % 2 === 1 ? el("mark", { text: piece }) : piece);
}

export function safeLink(url) {
  try {
    const parsed = new URL(url);
    if (parsed.protocol === "http:" || parsed.protocol === "https:") {
      return el("a", { href: parsed.href, target: "_blank", rel: "noopener noreferrer", text: url });
    }
  } catch {
  }
  return el("span", { text: url });
}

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
      ...[...groupBy(days.get(dayStart)).values()].map((group) =>
        el("section", { class: "app-group" }, [
          el("h4", { text: whoOf(group[0]) }),
          el("ul", { class: "result-list" }, group.map((result) => resultItem(result, onOpen))),
        ])),
    ])));
}

function groupBy(results) {
  const groups = new Map();
  for (const item of results) {
    const name = `${item.kind} ${whoOf(item)}`;
    if (!groups.has(name)) groups.set(name, []);
    groups.get(name).push(item);
  }
  return groups;
}

function whoOf(result) {
  return result.kind === "audio" ? (result.speaker ?? "Unknown speaker") : (result.app ?? "Unknown app");
}

export function resultItem(result, onOpen) {
  const time = new Date(result.startedAt);
  const button = el("button", { type: "button", class: "result", onclick: () => onOpen(result, button) }, [
    el("span", { class: "result-meta" }, [
      el("time", { datetime: result.startedAt, text: formatTime(time) }),
      el("span", { class: `badge ${result.kind}`, text: result.kind === "audio" ? "Audio" : "Screen" }),
      el("span", { class: "who", text: whoOf(result) }),
    ]),
    result.windowTitle ? el("span", { class: "title", text: result.windowTitle }) : null,
    el("span", { class: "snippet" }, snippetNodes(result.snippet)),
  ]);
  return el("li", {}, [button, result.url ? el("p", { class: "url" }, [safeLink(result.url)]) : null]);
}

export function enableArrowKeys(container, searchBox) {
  searchBox.addEventListener("keydown", (event) => {
    const first = container.querySelector("button.result");
    const modified = event.shiftKey || event.metaKey || event.ctrlKey || event.altKey;
    if (event.key !== "ArrowDown" || modified || event.isComposing || !first) return;
    event.preventDefault();
    first.focus();
  });
  container.addEventListener("keydown", (event) => {
    if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
    const buttons = [...container.querySelectorAll("button.result")];
    const index = buttons.indexOf(document.activeElement);
    if (index === -1) return;
    event.preventDefault();
    const next = event.key === "ArrowDown" ? index + 1 : index - 1;
    if (next < 0) {
      searchBox.focus();
      return;
    }
    buttons[Math.max(0, Math.min(buttons.length - 1, next))].focus();
  });
}
