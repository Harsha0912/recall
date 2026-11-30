// Builds page elements without ever parsing HTML.
//
// Everything Recall shows came from your screen or your microphone, so any
// of it could look like HTML, even "<script>". Text only ever goes in as
// text (textContent, or a string child), never as markup. No file of the
// page parses HTML strings, and SearchPageTests checks every file for the
// ways a script could do that.

// el("p", { class: "note", text: "Hello" }, [child, "more text"])
export function el(tag, attributes = {}, children = []) {
  const node = document.createElement(tag);
  for (const [name, value] of Object.entries(attributes)) {
    if (value === undefined || value === null || value === false) continue;
    if (name === "text") {
      node.textContent = value;
    } else if (name.startsWith("on")) {
      node.addEventListener(name.slice(2), value);
    } else {
      node.setAttribute(name, value === true ? "" : String(value));
    }
  }
  for (const child of [].concat(children)) {
    if (child === undefined || child === null || child === false) continue;
    // append() turns a string into a text node, never into markup.
    node.append(child);
  }
  return node;
}

// A paragraph for an empty or error state.
export function message(text, kind = "note") {
  return el("p", { class: kind, text });
}

// Waits until calls stop for `ms` milliseconds, then runs `work` once.
export function debounce(work, ms) {
  let timer;
  return (...args) => {
    clearTimeout(timer);
    timer = setTimeout(() => work(...args), ms);
  };
}

export function formatTime(date) {
  return date.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", second: "2-digit" });
}

export function formatDay(date, now = new Date()) {
  const day = (d) => new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
  const daysAgo = Math.round((day(now) - day(date)) / 86_400_000);
  if (daysAgo === 0) return "Today";
  if (daysAgo === 1) return "Yesterday";
  return date.toLocaleDateString([], { weekday: "long", month: "long", day: "numeric", year: "numeric" });
}
