/* eslint-disable require-jsdoc, max-len */
"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const {planAlbum} = require("./albumPlan");
const {normalizeTrip} = require("./model");

const MINUTE = 60000;
const DAY = 24 * 60;
const baseTime = Date.UTC(2025, 3, 10, 8);
const zermatt = [46.02, 7.75];
const luzern = [47.05, 8.31];
const tokyo = [35.68, 139.74];
function shot(minute, [lat, lng] = zermatt, other = {}) {
  return Object.freeze({id: `frame-${minute}`, time: baseTime + minute * MINUTE,
    lat, lng, offset: 120 * MINUTE, ...other});
}

test("local dates and times are per shot, not server time or upload order", () => {
  const items = Object.freeze([
    shot(DAY, luzern),
    shot(-9 * 60, zermatt),
    {time: baseTime + 2 * DAY * MINUTE},
    shot(-DAY, tokyo, {video: true}),
  ]);
  const plan = planAlbum({title: "  기차로\n  떠나는 여행   ", items});
  assert.equal(plan.title, "기차로 떠나는 여행");
  assert.equal(plan.startDate, "2025-04-09");
  assert.equal(plan.endDate, "2025-04-12");
  assert.equal(plan.stops.length, 2);
  const [a, b] = plan.stops;
  assert.equal(a.visitDate, "2025-04-10");
  assert.equal(a.visitTime, "01:00");
  assert.equal(a.countryName, "스위스");
  assert.match(a.name, /Zermatt/);
  assert.match(b.name, /Luzern/);
  assert.equal(b.countryId, "ch");
  assert.equal(b.visitDate, "2025-04-11");
  assert.equal(b.visitTime, "10:00");
  const trip = normalizeTrip({...plan, id: "abc", year: 2025, month: 4, precision: "range"}, "owner");
  assert.deepEqual(trip.countryIds, ["ch"]);
  assert.deepEqual(trip.route, []);
  assert.ok(!JSON.stringify(trip).includes("frame-"));
});

test("invalid coordinates and dates, (0,0), videos and absent GPS never become a pin", () => {
  const items = [null, {}, {time: baseTime}, shot(0, [0, 0]), shot(1, [91, 9]),
    shot(2, [5, -181]), shot(3, [Infinity, NaN]), shot(4, [null, "17"]),
    shot(5, tokyo, {video: true}), shot(6, luzern, {time: Number.MAX_VALUE})];
  assert.throws(() => planAlbum({items}), /촬영 위치/);
  const {stops, title} = planAlbum({items: [...items, shot(0, tokyo)]});
  assert.equal(stops.length, 1);
  assert.equal(stops[0].countryId, "jp");
  assert.equal(title, "일본 여행");
});

test("pick distinct candidates spread across a stop even with duplicate shots", () => {
  const burst = Array.from({length: 44}, (_, i) => shot(i));
  const items = [...burst, ...burst];
  const {stops} = planAlbum({items});
  assert.equal(stops.length, 1);
  const {candidates} = stops[0];
  assert.equal(new Set(candidates).size, 8);
  assert.ok(candidates.slice(0, 5).includes(burst[0]));
  assert.ok(candidates.slice(0, 5).includes(last(burst)));
  assert.equal(candidates[0].time, shot(21).time);
  assert.deepEqual(stops, planAlbum({items}).stops);
});

function last(list) {
  return list[list.length - 1];
}

test("nearby points across the antimeridian form one stop with a real pin", () => {
  const items = [shot(0, [-16.8, -179.999]), shot(5, [-16.8, 179.999])];
  const {stops} = planAlbum({items});
  assert.equal(stops.length, 1);
  assert.equal(Math.abs(stops[0].lng), 179.999);
  assert.equal(stops[0].lat, -16.8);
});

test("split revisits after long breaks and at local midnight even at the same spot", () => {
  const {stops} = planAlbum({items: [shot(0), shot(10), shot(140), shot(839), shot(841)]});
  assert.deepEqual(stops.map((v) => v.visitTime), ["10:00", "12:20", "23:59", "00:01"]);
  assert.equal(stops[3].visitDate, "2025-04-11");
});

test("isolated GPS spikes do not create a round trip, plausible return journeys remain", () => {
  const spikes = planAlbum({items: [shot(0), shot(1, tokyo), shot(2, tokyo), shot(3)]});
  assert.equal(spikes.stops.length, 1);
  assert.deepEqual(spikes.stops[0].candidates.map((f) => f.id), ["frame-0", "frame-3"]);
  assert.equal(planAlbum({items: [shot(0), shot(240, luzern), shot(500)]}).stops.length, 3);
});

test("omit short distant layovers from a multi-day destination but preserve the dates", () => {
  const center = Array.from({length: 12}, (_, i) => shot(i * 5 + DAY * Math.floor(i / 4)));
  const items = [shot(-DAY, tokyo), ...center, shot(4 * DAY, tokyo)];
  const plan = planAlbum({items});
  assert.equal(plan.stops.length, 3);
  assert.ok(plan.stops.every((s) => s.countryId === "ch"));
  assert.equal(plan.startDate, "2025-04-09");
  assert.equal(plan.endDate, "2025-04-14");
  const tripWithTwoCountries = planAlbum({items: [shot(-3 * DAY, tokyo), ...items]});
  assert.equal(tripWithTwoCountries.stops[0].countryId, "jp");
});

test("16-day large albums reserve visit slots across dates and have bounded storage", () => {
  const items = Array.from({length: 5600}, (_, i) =>
    shot(Math.floor(i / 350) * DAY + i % 350, [46.1 + Math.floor(i % 350 / 35) * 0.022, 7.7]));
  const {stops} = planAlbum({items});
  assert.equal(stops.length, 30);
  assert.equal(new Set(stops.map((s) => s.id)).size, 30);
  assert.equal(new Set(stops.map((s) => s.visitDate)).size, 16);
  assert.ok(stops.every((v) => v.candidates.length === 8));
  assert.ok(stops.every((v, i) => !i || v.candidates[0].time > stops[i - 1].candidates[0].time));
});

test("more than 30 days samples the whole trip including first and last", () => {
  const items = Array.from({length: 65}, (_, i) => shot(i * DAY));
  const {stops} = planAlbum({items});
  assert.equal(stops.length, 30);
  assert.equal(stops[0].candidates[0], items[0]);
  assert.equal(last(stops).candidates[0], last(items));
  assert.equal(new Set(stops.map((s) => s.visitDate)).size, 30);
});
