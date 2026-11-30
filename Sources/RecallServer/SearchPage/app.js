// The search page: starts the session, runs searches and opens results.

import { message, formatDay, formatTime } from "./dom.js";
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

// Shows a problem in place of the results and turns the form off when the
// page cannot do anything until you run `recall ui` again.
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
});
// A new `recall ui` link opened in this same tab only changes the part
// after #, which does not reload the page. Reload so it trades the ticket.
window.addEventListener("hashchange", () => {
  if (location.hash.includes("ticket=")) location.reload();
});
enableArrowKeys(results);
start();
