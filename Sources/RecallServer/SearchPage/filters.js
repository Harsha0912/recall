// The filter controls: time range, mode, kind, app and speaker.

import { el } from "./dom.js";
import { getJSON } from "./api.js";

const HOUR = 3_600_000;

// The since and until times (ISO strings, or undefined) for a "When" choice.
export function timeRange(choice, fromValue, toValue, now = new Date()) {
  const midnight = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const iso = (date) => date.toISOString();
  switch (choice) {
    case "hour":
      return { since: iso(new Date(now - HOUR)) };
    case "today":
      return { since: iso(midnight) };
    case "yesterday":
      return { since: iso(new Date(midnight - 24 * HOUR)), until: iso(midnight) };
    case "week":
      return { since: iso(new Date(now - 7 * 24 * HOUR)) };
    case "custom":
      // datetime-local values are local times; Date reads them that way.
      return {
        since: fromValue ? iso(new Date(fromValue)) : undefined,
        until: toValue ? iso(new Date(toValue)) : undefined,
      };
    default:
      return {};
  }
}

// Reads the form into the parameters of GET /v1/search.
export function searchParameters(form) {
  const field = (name) => form.elements[name].value.trim();
  const kind = field("kind");
  return {
    q: field("q"),
    mode: field("mode"),
    kind,
    // An app only applies to screen text and a speaker only to audio.
    app: kind === "audio" ? "" : field("app"),
    speaker: kind === "screen" ? "" : field("speaker"),
    ...timeRange(field("when"), field("from"), field("to")),
    limit: 100,
  };
}

// Fills the app and speaker lists and turns off modes that cannot run.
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

// Shows the From and To boxes only for a custom range, and turns off the
// app or speaker filter that the chosen kind leaves out.
export function syncControls(form) {
  const custom = form.elements.when.value === "custom";
  for (const label of form.querySelectorAll(".custom-time")) label.hidden = !custom;
  const kind = form.elements.kind.value;
  form.elements.app.disabled = kind === "audio";
  form.elements.speaker.disabled = kind === "screen";
}
