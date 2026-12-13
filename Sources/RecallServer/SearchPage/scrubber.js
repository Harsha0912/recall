import { debounce, el, formatTime, message } from "./dom.js";
import { getImageURL, getJSON } from "./api.js";

const WINDOW_MS = 5 * 60_000;

export async function showFrames(area, time, isCurrent) {
  area.replaceChildren(message("Looking for the screen at this time…"));
  const list = await getJSON("/v1/frames", {
    since: new Date(time - WINDOW_MS).toISOString(),
    until: new Date(time.getTime() + WINDOW_MS).toISOString(),
    limit: 1000,
  });
  if (!isCurrent()) return;
  if (list.frames.length === 0) {
    area.replaceChildren(message(
      "No picture of the screen was saved near this time. The visual record may be off, "
      + "or Screen Recording may not be allowed."));
    return () => {};
  }
  return new Scrubber(area, list.frames, nearestIndex(list.frames, time)).stop;
}

export function nearestIndex(frames, time) {
  let best = 0;
  frames.forEach((frame, index) => {
    const gap = Math.abs(new Date(frame.capturedAt) - time);
    if (gap < Math.abs(new Date(frames[best].capturedAt) - time)) best = index;
  });
  return best;
}

class Scrubber {
  constructor(area, frames, index) {
    this.frames = frames;
    this.request = 0;
    this.objectURL = null;
    this.image = el("img", { alt: "The screen at this time", class: "frame" });
    this.label = el("p", { class: "frame-label", "aria-live": "polite" });
    this.text = el("div", { class: "frame-text" });
    this.slider = el("input", {
      type: "range", min: 0, max: frames.length - 1, value: index,
      "aria-label": "Frame", oninput: () => this.showSoon(),
    });
    const previous = el("button", { type: "button", text: "Previous frame", onclick: () => this.step(-1) });
    const next = el("button", { type: "button", text: "Next frame", onclick: () => this.step(1) });
    area.replaceChildren(
      el("div", { class: "scrubber" }, [
        el("figure", {}, [this.image, el("figcaption", {}, [this.label])]),
        el("div", { class: "frame-controls" }, [previous, this.slider, next]),
      ]),
      el("h4", { text: "Screen text saved nearest this frame" }),
      this.text,
    );
    this.showSoon = debounce(() => this.show(), 150);
    this.stop = () => {
      this.stopped = true;
      this.release();
    };
    this.show();
  }

  step(delta) {
    const value = Number(this.slider.value) + delta;
    if (value < 0 || value >= this.frames.length) return;
    this.slider.value = value;
    this.show();
  }

  async show() {
    if (this.stopped) return;
    const frame = this.frames[Number(this.slider.value)];
    const request = ++this.request;
    const capturedAt = new Date(frame.capturedAt);
    this.label.textContent =
      `${formatTime(capturedAt)}, frame ${Number(this.slider.value) + 1} of ${this.frames.length}`;
    try {
      const [url, context] = await Promise.all([
        getImageURL("/v1/frame", { id: frame.id }),
        getJSON("/v1/context", { at: frame.capturedAt, span: 1 }),
      ]);
      if (this.stopped || request !== this.request) {
        URL.revokeObjectURL(url);
        return;
      }
      this.release();
      this.objectURL = url;
      this.image.src = url;
      this.text.replaceChildren(momentView(context.moment));
    } catch (error) {
      if (!this.stopped && request === this.request) this.text.replaceChildren(message(error.message, "error"));
    }
  }

  release() {
    if (this.objectURL) URL.revokeObjectURL(this.objectURL);
    this.objectURL = null;
  }
}

function momentView(moment) {
  if (!moment) return message("No screen text was saved before this frame.");
  return el("div", {}, [
    el("p", { class: "result-meta" }, [
      el("time", { datetime: moment.startedAt, text: formatTime(new Date(moment.startedAt)) }),
      el("span", { class: "who", text: moment.app ?? "" }),
    ]),
    moment.windowTitle ? el("p", { class: "title", text: moment.windowTitle }) : null,
    el("p", { class: "moment-text", text: moment.text }),
    moment.truncated ? message("Long text, cut to the first 2,000 characters.") : null,
  ]);
}
