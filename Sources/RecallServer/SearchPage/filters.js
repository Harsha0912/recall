import { el } from "./dom.js";
import { getJSON } from "./api.js";

const HOUR = 3_600_000;

export function timeRange(choice, fromValue, toValue, now = new Date()) {
  const midnight = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const iso = (date) => date.toISOString();
  switch (choice) {
    case "hour":
      return { since: iso(new Date(now - HOUR)) };
    case "today":
      return { since: iso(midnight) };
    case "yesterday":
      return {
        since: iso(new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1)),
        until: iso(midnight),
      };
    case "week":
      return {
        since: iso(
          new Date(
            now.getFullYear(),
            now.getMonth(),
            now.getDate() - 7,
            now.getHours(),
            now.getMinutes(),
            now.getSeconds(),
            now.getMilliseconds(),
          ),
        ),
      };
    case "custom":
      return {
        since: fromValue ? iso(new Date(fromValue)) : undefined,
        until: toValue ? iso(new Date(toValue)) : undefined,
      };
    default:
      return {};
  }
}

export function searchParameters(form) {
  const field = (name) => form.elements[name].value.trim();
  const kind = field("kind");
  return {
    q: field("q"),
    mode: field("mode"),
    kind,
    app: kind === "audio" ? "" : field("app"),
    speaker: kind === "screen" ? "" : field("speaker"),
    ...timeRange(field("when"), field("from"), field("to")),
    limit: 100,
  };
}

export async function loadFilterChoices(form) {
  const [apps, speakers, modes] = await Promise.all([
    getJSON("/v1/apps"),
    getJSON("/v1/speakers"),
    getJSON("/v1/search/modes"),
  ]);
  fillSelect(form.elements.app, apps.names);
  fillSelect(form.elements.speaker, speakers.names);
  for (const option of form.elements.mode.options) {
    option.disabled = !modes.modes.includes(option.value);
  }
  const note = document.getElementById("mode-note");
  if (modes.meaningNote) {
    note.textContent = `Meaning search is off: ${modes.meaningNote}`;
    note.hidden = false;
  }
}

function fillSelect(select, names) {
  for (const name of names) {
    select.append(el("option", { value: name, text: name }));
  }
}

export function syncControls(form) {
  const custom = form.elements.when.value === "custom";
  for (const label of form.querySelectorAll(".custom-time")) label.hidden = !custom;
  const kind = form.elements.kind.value;
  form.elements.app.disabled = kind === "audio";
  form.elements.speaker.disabled = kind === "screen";
}
