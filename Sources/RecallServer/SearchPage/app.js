import { el, message, formatDay, formatTime } from "./dom.js";
import { PageError, getJSON, startSession } from "./api.js";
import { loadFilterChoices, searchParameters, syncControls } from "./filters.js";
import { enableArrowKeys, renderResults } from "./results.js";
import { showFrames } from "./scrubber.js";
import { showTranscript } from "./transcript.js";

const form = document.getElementById("search-form");
const status = document.getElementById("status");
const results = document.getElementById("results");
const detail = document.getElementById("detail");

let searchAbort = null;
let stopFrames = () => {};
let openedFrom = null;
let searched = false;

function showProblem(error) {
  status.textContent = "";
  results.replaceChildren(message(error.message, "error"));
  if (error instanceof PageError && error.kind !== "server") {
    for (const control of form.elements) control.disabled = true;
  }
}

async function search() {
  const parameters = searchParameters(form);
  if (!parameters.q) return;
  searched = true;
  searchAbort?.abort();
  searchAbort = new AbortController();
  status.textContent = "Searching…";
  try {
    const answer = await getJSON("/v1/search", parameters, searchAbort.signal);
    renderResults(results, answer.results, openResult);
    const count = answer.results.length;
    const note = answer.note ? ` ${answer.note}` : "";
    status.textContent = count === 0
      ? `Nothing found for "${parameters.q}". Try fewer words, another mode, or a wider time range.${note}`
      : `${count} result${count === 1 ? "" : "s"}.${note}`;
  } catch (error) {
    if (error.name !== "AbortError") showProblem(error);
  }
}

async function openResult(result, button) {
  openedFrom = button;
  stopFrames();
  const time = new Date(result.startedAt);
  const heading = document.getElementById("detail-heading");
  const who = result.kind === "audio" ? (result.speaker ?? "Unknown speaker") : result.app;
  heading.textContent = `${formatDay(time)}, ${formatTime(time)}, ${who ?? ""}`;
  detail.hidden = false;
  heading.focus();
  const frameArea = document.getElementById("frame-area");
  const transcriptArea = document.getElementById("transcript-area");
  const [frames, transcript] = await Promise.allSettled([
    showFrames(frameArea, time),
    showTranscript(transcriptArea, result),
  ]);
  if (frames.status === "fulfilled") stopFrames = frames.value;
  else frameArea.replaceChildren(message(frames.reason.message, "error"));
  if (transcript.status === "rejected") {
    transcriptArea.replaceChildren(message(transcript.reason.message, "error"));
  }
}

function closeDetail() {
  stopFrames();
  stopFrames = () => {};
  detail.hidden = true;
  openedFrom?.focus();
}

async function start() {
  try {
    await startSession();
    await loadFilterChoices(form);
  } catch (error) {
    showProblem(error);
    return;
  }
  syncControls(form);
  status.textContent = "Type a word or a description and press Enter.";
  document.getElementById("query").focus();
  showRecentSearches();
}

async function showRecentSearches() {
  let answer;
  try {
    answer = await getJSON("/v1/searches", { limit: 8 });
  } catch {
    return;
  }
  if (searched || answer.searches.length === 0) return;
  const query = document.getElementById("query");
  const pick = (text) => {
    query.value = text;
    query.focus();
    search();
  };
  results.replaceChildren(
    el("section", { class: "recent", "aria-labelledby": "recent-heading" }, [
      el("h3", { id: "recent-heading", text: "Your web searches from the last day" }),
      el(
        "ul",
        {},
        answer.searches.map((item) =>
          el("li", {}, el("button", { type: "button", text: item.query, onclick: () => pick(item.query) })),
        )
      ),
    ])
  );
}

form.addEventListener("submit", (event) => {
  event.preventDefault();
  search();
});
form.addEventListener("change", (event) => {
  syncControls(form);
  if (event.target.name !== "q") search();
});
document.getElementById("detail-close").addEventListener("click", closeDetail);
document.addEventListener("keydown", (event) => {
  if (event.key === "Escape" && !detail.hidden) closeDetail();
  const typing = event.target.closest("input, select, textarea");
  if (event.key === "/" && !typing && !event.metaKey && !event.ctrlKey && !event.altKey) {
    event.preventDefault();
    const query = document.getElementById("query");
    query.focus();
    query.select();
  }
});
window.addEventListener("hashchange", () => {
  if (location.hash.includes("ticket=")) location.reload();
});
enableArrowKeys(results);
start();
