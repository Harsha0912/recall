import { el, formatTime, message } from "./dom.js";
import { getJSON } from "./api.js";

const ambiguousResults = new WeakSet();
const excerptsByResult = new WeakMap();
const firstTextByResult = new WeakMap();

export function rememberAmbiguousResults(results) {
  const groups = new Map();
  for (const result of results) {
    if (result.kind !== "audio" || !result.snippet) continue;
    const { startedAt, endedAt, stream, speaker, snippet } = result;
    const key = JSON.stringify([startedAt, endedAt, stream, speaker]);
    if (!groups.has(key)) groups.set(key, new Map());
    const group = groups.get(key);
    const excerpt = excerptText(snippet);
    const previous = group.get(excerpt);
    if (previous) {
      ambiguousResults.add(previous);
      ambiguousResults.add(result);
    }
    group.set(excerpt, result);
    excerptsByResult.set(result, group);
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
  let hit = transcriptHit(context.transcript, result);
  if (hit) {
    const text = hit.text.normalize().trim();
    const first = firstTextByResult.get(result);
    if (first === undefined) firstTextByResult.set(result, text);
    else if (first !== text) hit = undefined;
  }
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
  const hit = excerpts[0];
  if (!hit) return;

  const group = excerptsByResult.get(result);
  if (!group || group.size === 1) return hit;
  const exact = group.get(hit.text.normalize().trim());
  if (exact) return exact === result ? hit : undefined;
  for (const other of group.values()) {
    if (other !== result && matchesExcerpt(hit.text, other.snippet)) return;
  }
  return hit;
}

function excerptText(snippet) {
  return snippet.replaceAll("**", "").normalize().trim();
}

function matchesExcerpt(text, snippet) {
  const speech = text.normalize().trim();
  const excerpt = excerptText(snippet);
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
