/* eslint-disable require-jsdoc, max-len */
"use strict";

const HOUR = 3600000;
const LIMIT = 30;
const RADIUS_KM = 1.5;
const RAD = Math.PI / 180;
const countryNames = new Intl.DisplayNames(["ko"], {type: "region"});
const last = (list) => list[list.length - 1];
const day = (shot) => shot.local.slice(0, 10);
const deltaLng = (a, b) => (a.lng - b.lng + 540) % 360 - 180;

function km(a, b) {
  const hav = (degrees) => Math.sin(degrees * RAD / 2) ** 2;
  const square = hav(a.lat - b.lat) +
    Math.cos(a.lat * RAD) * Math.cos(b.lat * RAD) * hav(a.lng - b.lng);
  return 12742 * Math.asin(Math.min(1, Math.sqrt(square)));
}

function getShots(items) {
  const shots = [];
  const seen = new Set();
  let startDate;
  let endDate;
  for (const item of items) {
    if (!item || !Number.isFinite(item.time)) continue;
    const offset = Number.isFinite(item.offset) && Math.abs(item.offset) <= 14 * HOUR ? item.offset : 0;
    const date = new Date(item.time + offset);
    if (!(date.getUTCFullYear() >= 1900 && date.getUTCFullYear() <= 2200)) continue;
    const local = date.toISOString();
    const dateKey = local.slice(0, 10);
    // Also include the dates of videos and photos without GPS in the album range.
    if (!startDate || dateKey < startDate) startDate = dateKey;
    if (!endDate || dateKey > endDate) endDate = dateKey;
    const {lat, lng, time, id} = item;
    if (item.video || !Number.isFinite(lat) || !Number.isFinite(lng) ||
        Math.abs(lat) > 90 || Math.abs(lng) > 180 || (!lat && !lng) || seen.has(id)) continue;
    if (id) seen.add(id);
    shots.push({lat, lng, time, local, item});
  }
  if (!shots.length) throw new Error("촬영 위치와 시각이 있는 사진을 찾지 못했어요. 사진에 위치가 기록된 앨범을 선택해주세요.");
  shots.sort((a, b) => a.time - b.time);
  return {startDate, endDate, shots};
}

function cluster(shots) {
  const visits = [];
  for (const shot of shots) {
    const prev = last(visits);
    if (!prev || day(prev.first) !== day(shot) || shot.time - prev.end.time > 2 * HOUR ||
        km(prev.first, shot) > RADIUS_KM) {
      visits.push({first: shot, end: shot, shots: [shot]});
    } else {
      prev.end = shot;
      prev.shots.push(shot);
    }
  }
  return visits;
}

function group(shots) {
  const visits = cluster(shots);
  // Remove isolated GPS spikes (including bursts) between two plausible fixes.
  const kept = visits.filter(({first, end}, i) => {
    if (i === 0 || i === visits.length - 1) return true;
    const a = visits[i - 1].end;
    const b = visits[i + 1].first;
    const jump = Math.min(km(a, first), km(end, b));
    if (jump < 3 || km(a, b) > jump / 2) return true;
    const speed = km(a, b) < 3 ? 300 : 1000;
    return jump <= speed * Math.max(first.time - a.time, b.time - end.time) / HOUR;
  });
  return kept.length === visits.length ? visits : cluster(kept.flatMap((v) => v.shots));
}

function destination(visits) {
  // A long-haul flight bracketed by a few airport photos can zoom a local
  // itinerary out to a world map. Keep multi-destination trips intact.
  const count = (list) => list.reduce((sum, v) => sum + v.shots.length, 0);
  const total = count(visits);
  const parts = [[]];
  for (const visit of visits) {
    const prev = last(last(parts));
    if (prev && km(prev.end, visit.first) > 1500) parts.push([]);
    last(parts).push(visit);
  }
  if (parts.length === 1) return visits;
  const main = parts.find((p) => count(p) >= total * 0.8);
  if (!main || new Set(main.map((v) => day(v.first))).size < 3) return visits;
  const before = visits.slice(0, visits.indexOf(main[0]));
  const after = visits.slice(visits.indexOf(last(main)) + 1);
  const brief = (v) => !v.length || last(v).end.time - v[0].first.time <= 15 * HOUR;
  return brief(before) && brief(after) ? main : visits;
}

function selectVisits(visits) {
  if (visits.length <= LIMIT) return visits;
  const weight = (v) => Math.log2(v.shots.length + 1) + Math.min(2, (v.end.time - v.first.time) / HOUR);
  const days = new Map();
  for (const v of visits) {
    const key = day(v.first);
    if (!days.has(key) || weight(v) > weight(days.get(key))) days.set(key, v);
  }
  // Reserve a highlight per local day, then fill the remaining slots with
  // well-photographed places, favoring geographic variety over repeat stops.
  const highlights = [...days.values()];
  if (highlights.length >= LIMIT) {
    return Array.from({length: LIMIT}, (_, i) => highlights[Math.round(i * (highlights.length - 1) / (LIMIT - 1))]);
  }
  const selected = new Set(highlights);
  for (const v of [visits[0], last(visits)]) {
    if (selected.size < LIMIT) selected.add(v);
  }
  const ranked = visits.map((v) => ({v, weight: weight(v), distance: 20}));
  const update = (stop) => {
    for (const row of ranked) {
      row.distance = Math.min(row.distance, km(row.v.first, stop.first));
    }
  };
  for (const stop of selected) update(stop);
  while (selected.size < LIMIT) {
    let best;
    let score = -1;
    for (const row of ranked) {
      if (selected.has(row.v)) continue;
      const value = row.weight + Math.log2(1 + row.distance);
      if (value > score) {
        score = value;
        best = row.v;
      }
    }
    selected.add(best);
    update(best);
  }
  return visits.filter((v) => selected.has(v));
}

function representatives({first, end, shots}) {
  // Use a real capture as the pin. Unwrap around the first shot at the date line.
  const center = {
    lat: shots.reduce((sum, s) => sum + s.lat, 0) / shots.length,
    lng: first.lng + shots.reduce((sum, s) => sum + deltaLng(s, first), 0) / shots.length,
  };
  const mid = (first.time + end.time) / 2;
  const span = Math.max(end.time - first.time, 1);
  const cost = (s) => km(s, center) + 0.25 * Math.abs(s.time - mid) / span;
  const chosen = [shots.reduce((a, b) => cost(a) <= cost(b) ? a : b)];
  // Greedy farthest-first keeps the first 1–5 picks useful even in a burst.
  const distance = new Map(shots.map((s) => [s, Infinity]));
  while (chosen.length < Math.min(shots.length, 8)) {
    const prev = last(chosen);
    distance.delete(prev);
    let best;
    let max = -1;
    for (const [s, old] of distance) {
      const score = Math.min(old, Math.abs(s.time - prev.time) / span + 0.25 * km(s, prev) / RADIUS_KM);
      distance.set(s, score);
      if (score > max) {
        best = s;
        max = score;
      }
    }
    chosen.push(best);
  }
  return chosen;
}

// GeoNames via cities.json (https://www.geonames.org/, CC BY 4.0).
// Load only for an actual import. Coordinates never leave the service.
let cities;
function label(point) {
  if (!cities) {
    cities = new Map();
    for (const city of require("cities.json")) {
      if (!cities.has(city.country)) cities.set(city.country, []);
      cities.get(city.country).push(city);
    }
  }
  const {iso1A2Code} = require("@rapideditor/country-coder");
  const code = iso1A2Code([point.lng, point.lat], {level: "territory"}) || "ZZ";
  const countryName = code === "ZZ" ? "국가 미확인" : countryNames.of(code);
  let name = countryName;
  let distance = 30;
  for (const city of cities.get(code) || []) {
    if (Math.abs(city.lat - point.lat) > 0.3) continue;
    const d = km(city, point);
    if (d < distance) {
      name = d <= 2 ? city.name : `${city.name} 인근`;
      distance = d;
    }
  }
  return {name, countryName, countryId: code.toLowerCase()};
}

function buildPlan({title, items}, includeJourney) {
  const {startDate, endDate, shots} = getShots(items);
  const visits = group(shots);
  const selected = selectVisits(destination(visits));
  const describe = (visit) => {
    const picks = representatives(visit);
    const point = picks[0];
    return {
      ...label(point), lat: point.lat, lng: point.lng,
      visitDate: day(point), visitTime: point.local.slice(11, 16),
      candidates: picks.map((shot) => shot.item),
    };
  };
  const stops = selected.map((visit, i) => ({id: `place-${i + 1}`, ...describe(visit)}));
  const album = typeof title === "string" ? title.replace(/\s+/g, " ").trim().slice(0, 100) : "";
  const plan = {title: album || `${stops[0].countryName} 여행`, startDate, endDate, stops};
  if (!includeJourney) return {plan};
  // A short departure is intentionally trimmed from the destination map.
  // Keep sampled visits for the reel editor only, sharing stop identities so
  // an opening photo never costs a second request or enters the saved plan.
  const chosen = new Map(selected.map((visit, i) => [visit, stops[i]]));
  return {plan, journey: visits.map((visit) => chosen.get(visit) || describe(visit))};
}

const planAlbum = (album) => buildPlan(album, false).plan;
const planReelAlbum = (album) => buildPlan(album, true);
module.exports = {planAlbum, planReelAlbum};
