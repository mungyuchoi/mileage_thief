/* eslint-disable require-jsdoc, max-len */
"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const {sampleReelLocations, MAX_PROBES} = require("./reelSampling");
const {planAlbum} = require("./albumPlan");
const {coordinates} = require("./googleAlbum");

const start = Date.UTC(2025, 8, 26, 8);
const day = 86400000;
const bern = {lat: 46.948, lng: 7.447};
const luzern = {lat: 47.05, lng: 8.31};
const row = (i, time = start + i * 1000) => ({source: "p" + i, id: "id" + i, time});
const album = (n) => Array.from({length: n}, (_, i) => row(i));

test("sample first, last, middle and quarters in capture order even if endpoints match", async () => {
  const rows = album(9);
  rows.push({...rows[1]}, {...row(10), video: true}, {...row(11), source: null});
  const original = Object.freeze(rows.reverse().map((item) => Object.freeze(item)));
  const calls = [];
  const {items, checked, located, eligible} = await sampleReelLocations(original, async (key) => {
    calls.push(key);
    return key === "p2" ? luzern : bern;
  }, {maxProbes: 5});
  assert.deepEqual(calls, ["p0", "p8", "p4", "p2", "p6"]);
  assert.deepEqual([checked, located, eligible], [5, 5, 9]);
  assert.deepEqual(items.map((i) => i.id), original.map((i) => i.id));
  assert.equal(items.find((i) => i.source === "p2").lat, luzern.lat);
  assert.ok(original.every((i) => !i.lat));
});

test("5,500 photos never exceed 96 unique probes, even on a large burst with a one-shot day", async () => {
  const rows = album(5500);
  for (let i = 4100; i < rows.length; i++) rows[i].time += (i === 4100 ? 1 : 2) * day;
  rows.push({...row(5500, start + 3 * day), video: true});
  const seen = new Set();
  const {items, checked, located} = await sampleReelLocations(rows, async (source) => {
    seen.add(source);
    return source === "p4100" ? luzern : bern;
  }, {maxProbes: 5500});
  assert.equal(MAX_PROBES, 96);
  assert.deepEqual([seen.size, checked, located], [96, 96, 96]);
  assert.ok(seen.has("p4100"));
  const plan = planAlbum({items});
  assert.equal(plan.endDate, "2025-09-29"); // Preserve dates even for videos.
  assert.equal(plan.stops.length, 3);
  assert.equal(plan.stops[1].lng, luzern.lng);
  assert.ok(plan.stops.every((s) => s.candidates.every((c) => seen.has(c.source))));
});

test("reserve extra probes for movement after the initial index coverage", async () => {
  const calls = [];
  await sampleReelLocations(album(257), async (source) => {
    calls.push(source);
    return source === "p256" ? luzern : bern;
  }, {maxProbes: 18});
  assert.equal(calls[17], "p248");
});

test("missing endpoints try neighbours, and no GPS is invented or inherited for other rows", async () => {
  const rows = album(500).map((item) => ({...item, ...bern}));
  const {items, checked, located} = await sampleReelLocations(rows, async (source) => {
    if (source === "p1" || source === "p498") return luzern;
    if (source === "p0") return {lat: 0, lng: 0};
    if (source === "p499") return {lat: 91, lng: NaN};
    return null;
  });
  assert.deepEqual([checked, located], [96, 2]);
  assert.deepEqual(items.filter((p) => p.lat).map((p) => p.source), ["p1", "p498"]);
});

test("empty, small and capped albums make no repeated or unbudgeted requests", async () => {
  for (const n of [0, 1, 2, 8, 16, 17, 18, 29, 100, 10000]) {
    for (const maxProbes of [0, 1, 9, 18, 96]) {
      const calls = [];
      const result = await sampleReelLocations(album(n), async (source) => calls.push(source) && null, {maxProbes});
      assert.equal(calls.length, Math.min(n, maxProbes));
      assert.equal(new Set(calls).size, calls.length);
      assert.equal(result.located, 0);
    }
  }
  await assert.rejects(sampleReelLocations([], null, {maxProbes: -1}), RangeError);
});

test("429 stops further batches without retrying a throttled coordinate lookup", async () => {
  const throttle = Object.assign(new Error("429"), {throttled: true});
  const calls = [];
  await assert.rejects(sampleReelLocations(album(500), async (key) => {
    calls.push(key);
    if (key === "p0") throw throttle;
    return null;
  }), throttle);
  assert.ok(calls.length <= 6);
});

test("real coordinate adapter requests only 64 KiB prefixes, with no fallback to full images", async () => {
  const rows = album(5500).map((p) => ({...p, source: "https://lh3.googleusercontent.com/synthetic_image_path_" + p.source}));
  const requests = [];
  const prefix = async (url, options) => {
    requests.push([url, options.headers.Range]);
    return new Response(new Uint8Array([0, 1]), {status: 206, headers: {"content-type": "image/jpeg"}});
  };
  const result = await sampleReelLocations(rows, (src) => coordinates(src, prefix));
  assert.equal(requests.length, 96);
  assert.ok(requests.every(([url, range]) => url.endsWith("=d") && range === "bytes=0-65535"));
  assert.equal(result.located, 0);
});
