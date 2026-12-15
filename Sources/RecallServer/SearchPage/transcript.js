import { el, formatTime, message } from "./dom.js";
import { getJSON } from "./api.js";

const ambiguousResults = new WeakSet();

export function rememberAmbiguousResults(results) {
  const seen = new Map();
  for (const result of results) {
    if (result.kind !== "audio" || !result.snippet) continue;
    const { startedAt, endedAt, stream, speaker, snippet } = result;
    const key = JSON.stringify([startedAt, endedAt, stream, speaker, snippet.normalize().trim()]);
    const previous = seen.get(key);
    if (previous) {
      ambiguousResults.add(previous);
      ambiguousResults.add(result);
    }
    seen.set(key, result);
  }
}

export async function showTranscript(area, result, isCurrent) {
  area.replaceChildren(message("Loading what was said…"));
  const context = await getJSON("/v1/context", { at: result.startedAt, span: 60 });
  if (!isCurrent()) return;
  const entries = context.transcript.entries;
  if (entries.length === 0) {
    area.replaceChildren(message("Nothing was transcribed within a minute of this time."));
    return;
  }
  const hit = transcriptHit(context.transcript, result);
  area.replaceChildren(el("ol", { class: "transcript" }, entries.map((entry) =>
    el("li", { class: entry === hit ? "hit" : null, "aria-current": entry === hit ? "true" : null }, [
      el("time", { datetime: entry.startedAt, text: formatTime(new Date(entry.startedAt)) }),
      el("span", { class: "speaker", text: entry.speaker ?? "Unknown speaker" }),
      el("span", { class: "said", text: entry.text }),
    ]))));
}

function transcriptHit(page, result) {
  if (result.kind !== "audio" || !result.stream ||
      !result.startedAt || !result.endedAt || !result.snippet) return;
  if (ambiguousResults.has(result)) return;
  const matches = page.entries.filter(entry =>
    entry.kind === "audio" && entry.startedAt === result.startedAt &&
    entry.endedAt === result.endedAt && entry.stream === result.stream &&
    entry.speaker === result.speaker);
  const excerpts = matches.filter(entry => matchesExcerpt(entry.text, result.snippet));
  if (excerpts.length > 1) ambiguousResults.add(result);
  if (matches.length !== 1) return;
  if (page.hasMore && !(Date.parse(page.nextSince) > Date.parse(result.startedAt))) return;
  return excerpts[0];
}

function matchesExcerpt(text, snippet) {
  const speech = text.normalize().trim();
  const excerpt = snippet.normalize().replaceAll("**", "").trim();
  const fragment = excerpt.replace(/^…|…$/g, "").trim();
  if (!fragment) return false;
  if (speech === excerpt) return true;
  const left = excerpt.startsWith("…");
  const right = excerpt.endsWith("…");
  if (left && right) return speech.includes(fragment);
  if (left) return speech.endsWith(fragment);
  if (right) return snippet.includes("**") ? speech.startsWith(fragment) : speech.includes(fragment);
  return !snippet.includes("**") && speech.endsWith("\n" + fragment);
}
