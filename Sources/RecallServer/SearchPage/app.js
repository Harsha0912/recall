import { el, message, formatDay, formatTime } from "./dom.js";
import { PageError, getJSON, startSession } from "./api.js";
import { loadFilterChoices, searchParameters, syncControls } from "./filters.js";
import { enableArrowKeys, renderResults, resultItem } from "./results.js";
import { showFrames } from "./scrubber.js";
import { rememberAmbiguousResults, showTranscript } from "./transcript.js";

const form = document.getElementById("search-form");
const status = document.getElementById("status");
const results = document.getElementById("results");
const detail = document.getElementById("detail");

let searchAbort = null;
let detailGeneration = 0;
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
    rememberAmbiguousResults(answer.results);
    renderResults(results, answer.results, openResult);
    const count = answer.results.length;
    const note = answer.note ? ` ${answer.note}` : "";
    status.textContent = count === 0
      ? `Nothing found for "${parameters.q}". Try fewer words, another mode, or a wider time range.${note}`
      : `${count} result${count === 1 ? "" : "s"}. Press ↓ to browse.${note}`;
  } catch (error) {
    if (error.name !== "AbortError") showProblem(error);
  }
}

async function openResult(result, button) {
  const generation = ++detailGeneration;
  const isCurrent = () => generation === detailGeneration;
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
  const showError = (area, error) => {
    if (isCurrent()) area.replaceChildren(message(error.message, "error"));
  };
  await Promise.all([
    showFrames(frameArea, time, isCurrent).then(stop => {
      if (isCurrent()) stopFrames = stop;
      else stop?.();
    }, error => showError(frameArea, error)),
    showTranscript(transcriptArea, result, isCurrent).catch(error => showError(transcriptArea, error)),
  ]);
}

function closeDetail() {
  ++detailGeneration;
  stopFrames();
  stopFrames = () => {};
  detail.hidden = true;
  openedFrom?.focus();
}

function applyAt(value) {
  const at = new Date(/^\d+$/.test(value) ? Number(value) * 1000 : value);
  if (Number.isNaN(at.getTime())) return;
  const local = (ms) => new Date(ms - at.getTimezoneOffset() * 60_000).toISOString().slice(0, 16);
  form.elements.when.value = "custom";
  form.elements.from.value = local(at.getTime() - 30 * 60_000);
  form.elements.to.value = local(at.getTime() + 30 * 60_000);
}

async function start() {
  const at = new URLSearchParams(location.hash.slice(1)).get("at");
  try {
    await startSession();
    await loadFilterChoices(form);
  } catch (error) {
    showProblem(error);
    return;
  }
  if (at) applyAt(at);
  syncControls(form);
  status.textContent = "Type a word or a description and press Enter.";
  document.getElementById("query").focus();
  showStartingPoints();
}

async function showStartingPoints() {
  const [activity, searches, recording] = await Promise.allSettled([
    getJSON("/v1/activity", { limit: 30 }),
    getJSON("/v1/searches", { limit: 8 }),
    getJSON("/v1/recording"),
  ]);
  if (searched) return;
  const windows = activity.status === "fulfilled" ? lastPlaces(activity.value.windows) : [];
  const queries = searches.status === "fulfilled" ? searches.value.searches : [];
  const sections = [];
  if (windows.length > 0) sections.push(leftOff(windows));
  if (queries.length > 0) sections.push(recentSearches(queries));
  results.replaceChildren(...sections);
  if (recording.status === "fulfilled" && recording.value.paused) {
    status.textContent = "Recall is paused, so nothing new is saved. "
      + "Choose Resume Recording in the Recall menu to start again.";
  } else if (activity.status === "fulfilled" && activity.value.windows.length === 0
    && queries.length === 0) {
    status.textContent = "Nothing saved in the last 2 hours. Search to look further back.";
  }
}

function lastPlaces(windows) {
  const seen = new Set();
  return windows.filter((visit) => {
    if (visit.url?.startsWith(location.origin)) return false;
    const place = visit.url ? `${visit.app} ${visit.url.split(/[?#]/)[0]}` : visit.app;
    if (seen.has(place)) return false;
    seen.add(place);
    return true;
  }).slice(0, 5);
}

function leftOff(windows) {
  const items = windows.map((visit) => {
    const first = new Date(visit.firstSeen).getTime();
    const last = new Date(visit.lastSeen).getTime();
    return resultItem({
      kind: "screen",
      startedAt: new Date(Math.max(first, last - 10_000)).toISOString(),
      app: visit.app,
      windowTitle: visit.windowTitle,
      url: visit.url,
      snippet: "",
    }, openResult);
  });
  return el("section", { class: "day", "aria-labelledby": "left-off-heading" }, [
    el("h3", { id: "left-off-heading", text: "Pick up where you left off" }),
    el("ul", { class: "result-list" }, items),
  ]);
}

function recentSearches(queries) {
  const query = document.getElementById("query");
  const pick = (text) => {
    query.value = text;
    query.focus();
    search();
  };
  return el("section", { class: "recent", "aria-labelledby": "recent-heading" }, [
    el("h3", { id: "recent-heading", text: "Your web searches from the last day" }),
    el("ul", {}, queries.map((item) =>
      el("li", {}, el("button", { type: "button", text: item.query, onclick: () => pick(item.query) })))),
  ]);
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
enableArrowKeys(results, document.getElementById("query"));
start();
