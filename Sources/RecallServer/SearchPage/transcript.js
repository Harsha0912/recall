// What was said about a minute either side of a result, with speaker
// labels. For an audio result, its own segment is highlighted.

import { el, formatTime, message } from "./dom.js";
import { getJSON } from "./api.js";

export async function showTranscript(area, result) {
  area.replaceChildren(message("Loading what was said…"));
  const context = await getJSON("/v1/context", { at: result.startedAt, span: 60 });
  const entries = context.transcript.entries;
  if (entries.length === 0) {
    area.replaceChildren(message("Nothing was transcribed within a minute of this time."));
    return;
  }
  const hitTime = new Date(result.startedAt).getTime();
  const isHit = (entry) =>
    result.kind === "audio" && new Date(entry.startedAt).getTime() === hitTime;
  area.replaceChildren(el("ol", { class: "transcript" }, entries.map((entry) =>
    el("li", { class: isHit(entry) ? "hit" : null, "aria-current": isHit(entry) ? "true" : null }, [
      el("time", { datetime: entry.startedAt, text: formatTime(new Date(entry.startedAt)) }),
      el("span", { class: "speaker", text: entry.speaker ?? "Unknown speaker" }),
      el("span", { class: "said", text: entry.text }),
    ]))));
}
