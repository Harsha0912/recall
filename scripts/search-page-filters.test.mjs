process.env.TZ = "America/New_York";

import assert from "node:assert/strict";
import test from "node:test";

const { timeRange } = await import("../Sources/RecallServer/SearchPage/filters.js");

test("yesterday starts at local midnight after clocks fall back", () => {
  const range = timeRange("yesterday", "", "", new Date(2026, 10, 2, 12));
  assert.equal(range.since, new Date(2026, 10, 1).toISOString());
  assert.equal(range.until, new Date(2026, 10, 2).toISOString());
  assert.equal(range.since, "2026-11-01T04:00:00.000Z");
});

test("yesterday starts at local midnight after clocks spring forward", () => {
  const range = timeRange("yesterday", "", "", new Date(2026, 2, 9, 12));
  assert.equal(range.since, new Date(2026, 2, 8).toISOString());
  assert.equal(range.until, new Date(2026, 2, 9).toISOString());
});

test("last week keeps the same local time of day across a clock change", () => {
  const range = timeRange("week", "", "", new Date(2026, 10, 4, 12));
  assert.equal(range.since, new Date(2026, 9, 28, 12).toISOString());
});
