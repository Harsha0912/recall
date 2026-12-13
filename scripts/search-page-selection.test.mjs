import assert from "node:assert/strict";
import test from "node:test";

class Element {
  children = [];
  listeners = {};
  value = "";
  textContent = "";
  focus() {}
  querySelectorAll() { return []; }
  addEventListener(name, handler) { this.listeners[name] = handler; }
  setAttribute(name, value) { this[name] = value; }
  append(child) { this.children.push(child); }
  replaceChildren(...children) { this.children = children; }
  get text() {
    return this.textContent + this.children.map(child => child.text ?? child).join("");
  }
}

const ids = new Map();
function byId(id) {
  if (!ids.has(id)) ids.set(id, new Element());
  return ids.get(id);
}

const buttons = [];
globalThis.document = Object.assign(new Element(), {
  getElementById: byId,
  createElement(tag) {
    const node = new Element();
    if (tag === "button") buttons.push(node);
    return node;
  },
});
globalThis.window = new Element();
globalThis.location = { hash: "" };
globalThis.sessionStorage = { getItem: () => "test" };
byId("search-form").elements = {
  mode: { options: [] }, app: {}, speaker: {}, when: {}, kind: {},
};

const windows = ["First", "Second"].map((app, i) => ({
  app, firstSeen: 100000 * (i + 1), lastSeen: 100000 * (i + 1),
}));
const pending = new Map();
let imageResponse;
globalThis.fetch = (address) => {
  const path = address.split("?")[0];
  if (path === "/v1/frame") return imageResponse ?? new Response("image");
  if (address.endsWith("span=1")) return Response.json({ moment: null });
  if (path === "/v1/frames" || path === "/v1/context") {
    const request = Promise.withResolvers();
    pending.set(path, request);
    return request.promise;
  }
  return Response.json({ names: [], windows, searches: [] });
};

await import("../Sources/RecallServer/SearchPage/app.js");
await new Promise(resolve => setImmediate(resolve));
const [first, second] = buttons.filter(button => button.class === "result");

function select(button) {
  const done = button.listeners.click();
  const frames = pending.get("/v1/frames");
  const transcript = pending.get("/v1/context");
  pending.clear();
  const startedAt = windows[button === first ? 0 : 1].firstSeen;
  return (text, status = 200) => {
    const list = button === first ? [{ id: 1, capturedAt: startedAt }] : [];
    frames.resolve(Response.json({ frames: list, error: { message: text } }, { status }));
    const entries = [{ startedAt, text }];
    transcript.resolve(Response.json({ transcript: { entries }, error: { message: text } }, { status }));
    return done;
  };
}

for (const status of [200, 500]) {
  test(`a late ${status} response leaves the newer selection intact`, async () => {
    const finishFirst = select(first);
    await select(second)("second transcript", 200);
    await finishFirst("first response", status);
    assert.match(byId("detail-heading").text, /Second/);
    assert.match(byId("transcript-area").text, /second transcript/);
    assert.match(byId("frame-area").text, /No picture/);
  });
}

test("closing detail discards a pending response", async () => {
  const finish = select(first);
  byId("detail-close").listeners.click();
  await finish("closed response", 500);
  assert.equal(byId("detail").hidden, true);
  assert.doesNotMatch(byId("frame-area").text, /closed response/);
  assert.doesNotMatch(byId("transcript-area").text, /closed response/);
});

test("current errors remain visible", async () => {
  await select(second)("current error", 500);
  assert.match(byId("frame-area").text, /current error/);
  assert.match(byId("transcript-area").text, /current error/);
});

test("closing the scrubber discards a pending image", async () => {
  const image = Promise.withResolvers();
  imageResponse = image.promise;
  await select(first)("current transcript");
  assert.match(byId("frame-area").text, /frame 1 of 1/);
  byId("detail-close").listeners.click();
  image.resolve(new Response("image"));
  await new Promise(resolve => setImmediate(resolve));
  assert.doesNotMatch(byId("frame-area").text, /No screen text/);
});
