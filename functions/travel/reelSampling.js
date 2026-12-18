/* eslint-disable require-jsdoc, max-len */
"use strict";

// Reel-only budget, independent of the full album importer. Each call to the
// injected coordinates(source) reads a prefix, never a resized photo for use in
// the reel. Retries and album-list pagination are separate transport costs.
const MAX_PROBES = 96;
const BATCH = 6;
const HOUR = 3600000;

function valid(point) {
  return point && Number.isFinite(point.lat) && Number.isFinite(point.lng) &&
    Math.abs(point.lat) <= 90 && Math.abs(point.lng) <= 180 && (point.lat !== 0 || point.lng !== 0);
}

function day(item) {
  const offset = Number.isFinite(item.offset) && Math.abs(item.offset) <= 14 * HOUR ? item.offset : 0;
  return new Date(item.time + offset).toISOString().slice(0, 10);
}

function anchors(last, budget) {
  // Breadth first. Even when both ends have the same GPS (a round trip),
  // keep exploring the interior before assigning extra budget to movement.
  const picks = new Set([0, last]);
  const queue = [[0, last]];
  for (const [left, right] of queue) {
    if (picks.size >= Math.min(17, budget)) break;
    if (right - left < 2) continue;
    const mid = Math.floor((left + right) / 2);
    picks.add(mid);
    queue.push([left, mid], [mid, right]);
  }
  return [...picks].slice(0, budget);
}

function missingDays(photos, checked, limit) {
  // Album index alone would overlook days with only one or two photos.
  const covered = new Set();
  const days = new Map();
  photos.forEach((photo, i) => {
    const key = day(photo);
    if (valid(photo)) covered.add(key);
    if (checked.has(i)) return;
    if (!days.has(key)) days.set(key, []);
    days.get(key).push(i);
  });
  const picks = [];
  for (const [key, indices] of days) {
    if (!covered.has(key)) picks.push(indices[Math.floor(indices.length / 2)]);
  }
  if (picks.length <= limit) return picks;
  return Array.from({length: limit}, (_, i) => picks[Math.floor((i + 0.5) * picks.length / limit)]);
}

function motion(a, b) {
  if (!valid(a) || !valid(b)) return 1.4;
  // Haversine chord, with the same 1.5 km threshold as albumPlan.
  const rad = Math.PI / 180;
  const hav = (d) => Math.sin(d * rad / 2) ** 2;
  const distance = hav(b.lat - a.lat) + Math.cos(a.lat * rad) * Math.cos(b.lat * rad) * hav(b.lng - a.lng);
  return distance > Math.sin(1.5 / 12742) ** 2 ? 2 : 1;
}

function refine(photos, checked) {
  const indices = [...checked].sort((a, b) => a - b);
  const gaps = [];
  for (let i = 1; i < indices.length; i++) {
    const left = indices[i - 1];
    const right = indices[i];
    if (right - left < 2) continue;
    const a = photos[left];
    const b = photos[right];
    // Give movement and longer periods more weight, but cap both bonuses
    // so a single flight or overnight gap cannot consume the whole budget.
    const time = 1 + Math.min(1, (b.time - a.time) / (6 * HOUR));
    gaps.push({index: Math.floor((left + right) / 2), score: (right - left) * time * motion(a, b)});
  }
  return gaps.sort((a, b) => b.score - a.score).slice(0, BATCH).map((gap) => gap.index);
}

async function sampleReelLocations(rows, coordinates, {maxProbes = MAX_PROBES} = {}) {
  if (!Number.isSafeInteger(maxProbes) || maxProbes < 0) throw new RangeError("Invalid probe budget");
  // Never pass an unprobed location to the template, even on a repeated run.
  const items = rows.map(({lat, lng, ...row}) => row);
  const seen = new Set();
  const photos = items.filter((row) => {
    if (row.video || !row.source || !Number.isFinite(row.time) ||
      row.time < -2208988800000 || row.time > 7289654400000 || seen.has(row.source)) return false;
    seen.add(row.source);
    return true;
  }).sort((a, b) => a.time - b.time);
  const budget = Math.min(MAX_PROBES, maxProbes, photos.length);
  const checked = new Set();
  let located = 0;
  async function probe(indices) {
    for (let start = 0; start < indices.length && checked.size < budget; start += BATCH) {
      const batch = indices.slice(start, start + Math.min(BATCH, budget - checked.size));
      await Promise.all(batch.map(async (index) => {
        checked.add(index);
        const photo = photos[index];
        const point = await coordinates(photo.source);
        if (valid(point)) {
          photo.lat = point.lat;
          photo.lng = point.lng;
          located++;
        }
      }));
    }
  }
  if (budget) await probe(anchors(photos.length - 1, budget));
  if (checked.size < budget) {
    // Airport screenshots and edited covers often have no metadata. Try
    // their immediate neighbours without scanning a long GPS-free prefix.
    const near = new Set();
    if (!valid(photos[0])) near.add(1);
    if (!valid(photos[photos.length - 1])) near.add(photos.length - 2);
    await probe([...near].filter((i) => !checked.has(i)));
  }
  if (checked.size < budget) await probe(missingDays(photos, checked, budget - checked.size));
  while (checked.size < budget) {
    const next = refine(photos, checked);
    if (!next.length) break;
    await probe(next);
  }
  return {items, eligible: photos.length, checked: checked.size, located};
}

module.exports = {sampleReelLocations, MAX_PROBES};
