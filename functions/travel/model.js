/* eslint-disable require-jsdoc, max-len */
"use strict";

const PHOTO_LIMIT = 2000000;
const THUMB_LIMIT = 80000;
const CLIP_LIMIT = 25000000;
const PHOTOS_PER_STOP = 5;
const UNASSIGNED_PHOTOS = 2;
const MAX_ROUTE_POINTS = 6000;
const reservedHandles = new Set(["admin", "administrator", "api", "auth", "edit",
  "help", "home", "import", "login", "logout", "me", "milecatch", "new", "official",
  "profile", "settings", "support", "travel", "trips"]);
const idPattern = /^[a-zA-Z0-9_-]{1,100}$/;
const text = (value, max = 500) =>
  typeof value === "string" ? value.trim().slice(0, max) : "";
const validId = (value) => typeof value === "string" && idPattern.test(value);

function requireValue(condition, message) {
  if (!condition) throw new Error(message);
}

function realDate(value) {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value)) {
    return false;
  }
  const date = new Date(`${value}T00:00:00Z`);
  return Number.isFinite(date.getTime()) &&
    date.toISOString().slice(0, 10) === value;
}

function normalizeHandle(value) {
  const handle = typeof value === "string" ? value.trim().toLowerCase() : "";
  requireValue(/^[a-z0-9_-]{3,30}$/.test(handle) && !/^__.*__$/.test(handle) &&
    !reservedHandles.has(handle), "사용 가능한 영문, 숫자, - 또는 _로 3~30자 주소를 입력해주세요.");
  return handle;
}

function normalizeVideo(value) {
  if (value == null || value === "") return "";
  const error = "유튜브 영상 또는 인스타그램 릴스의 https 링크를 입력해주세요.";
  requireValue(typeof value === "string" && value.length <= 2048, error);
  let url;
  try {
    url = new URL(value.trim());
  } catch (_) {
    throw new Error(error);
  }
  requireValue(url.protocol === "https:" && !url.username && !url.password && !url.port, error);
  const host = url.hostname;
  if (["www.instagram.com", "instagram.com"].includes(host)) {
    const reel = /^\/reel\/([a-zA-Z0-9_-]{5,30})\/?$/.exec(url.pathname);
    requireValue(reel, error);
    return `https://www.instagram.com/reel/${reel[1]}/`;
  }
  let id;
  if (host === "youtu.be") {
    const match = /^\/([^/]+)\/?$/.exec(url.pathname);
    id = match && match[1];
  } else if (["youtube.com", "www.youtube.com", "m.youtube.com"].includes(host)) {
    if (url.pathname === "/watch") {
      id = url.searchParams.get("v");
    } else {
      const match = /^\/(?:shorts|live)\/([^/]+)\/?$/.exec(url.pathname);
      id = match && match[1];
    }
  }
  requireValue(typeof id === "string" && /^[a-zA-Z0-9_-]{11}$/.test(id), error);
  return `https://www.youtube.com/watch?v=${id}`;
}

function normalizeRoute(value) {
  requireValue(Array.isArray(value) && value.length <= MAX_ROUTE_POINTS,
      "이동 경로는 최대 6,000개 좌표까지 저장할 수 있어요.");
  return value.map((point) => {
    requireValue(point && Number.isFinite(point.lat) && Math.abs(point.lat) <= 90 &&
        Number.isFinite(point.lng) && Math.abs(point.lng) <= 180 &&
        (point.breakBefore === undefined || typeof point.breakBefore === "boolean"),
    "이동 경로의 좌표를 확인해주세요.");
    // Never persist the original Timeline file, timestamps or device identifiers.
    return {lat: point.lat, lng: point.lng, ...(point.breakBefore ? {breakBefore: true} : {})};
  });
}

function normalizeTrip(input, uid, previous = {}) {
  requireValue(input && validId(input.id), "여행 ID가 올바르지 않습니다.");
  const precision = input.precision;
  requireValue(["year", "month", "range"].includes(precision),
      "여행 시기를 선택해주세요.");
  const year = Number(input.year);
  const month = precision === "year" ? null : Number(input.month);
  requireValue(Number.isInteger(year) && year >= 1900 && year <= 2200,
      "여행 연도를 확인해주세요.");
  if (precision !== "year") {
    requireValue(Number.isInteger(month) && month >= 1 && month <= 12,
        "여행 월을 확인해주세요.");
  }
  const startDate = precision === "range" ? input.startDate : null;
  const endDate = precision === "range" ? input.endDate : null;
  if (precision === "range") {
    requireValue(realDate(startDate) && realDate(endDate) &&
      startDate <= endDate && Number(startDate.slice(0, 4)) === year &&
      Number(startDate.slice(5, 7)) === month,
    "여행 시작일과 종료일을 확인해주세요.");
  }
  requireValue(Array.isArray(input.stops) && input.stops.length > 0 &&
    input.stops.length <= 30, "방문지는 1~30개까지 등록할 수 있어요.");
  // Original mobile clients omit Timeline fields when saving an updated title.
  // Explicit [] / null clears the route / individual associations.
  const route = normalizeRoute(input.route === undefined ? previous.route || [] : input.route);
  const previousStops = new Map((previous.stops || []).map((stop) => [stop.id, stop]));
  const seenStops = new Set();
  const seenClips = new Set();
  const stops = input.stops.map((stop) => {
    requireValue(stop && validId(stop.id) && !seenStops.has(stop.id),
        "방문지 ID가 중복되었거나 올바르지 않습니다.");
    seenStops.add(stop.id);
    requireValue(typeof stop.countryId === "string" && /^[a-z]{2}$/.test(stop.countryId), "국가를 선택해주세요.");
    const {lat, lng} = stop;
    requireValue(Number.isFinite(lat) && Math.abs(lat) <= 90 &&
      Number.isFinite(lng) && Math.abs(lng) <= 180 && text(stop.name, 100),
    "방문지 위치를 확인해주세요.");
    const old = previousStops.get(stop.id) || {};
    const routeIndex = stop.routeIndex === undefined && input.route === undefined &&
      old.lat === lat && old.lng === lng ? old.routeIndex : stop.routeIndex;
    const videoUrl = normalizeVideo(stop.videoUrl === undefined ? old.videoUrl : stop.videoUrl);
    const clipId = stop.clipId === undefined ? old.clipId : stop.clipId;
    if (clipId != null) {
      requireValue(validId(clipId) && !seenClips.has(clipId), "중복되거나 올바르지 않은 동영상 ID예요.");
      seenClips.add(clipId);
    }
    const normalized = {id: stop.id, countryId: stop.countryId,
      countryName: text(stop.countryName, 100), name: text(stop.name, 100),
      lat, lng, ...(videoUrl ? {videoUrl} : {}), ...(clipId ? {clipId} : {})};
    // Only preserve server-derived local capture times on unchanged locations.
    if (old.lat === lat && old.lng === lng && realDate(old.visitDate) &&
        precision === "range" && old.visitDate >= startDate && old.visitDate <= endDate) {
      normalized.visitDate = old.visitDate;
      if (/^([01]\d|2[0-3]):[0-5]\d$/.test(old.visitTime)) normalized.visitTime = old.visitTime;
    }
    if (routeIndex != null) {
      const point = route[routeIndex];
      requireValue(Number.isInteger(routeIndex) && point && point.lat === lat &&
        point.lng === lng, "방문지와 이동 경로의 위치가 일치하지 않아요.");
      normalized.routeIndex = routeIndex;
    }
    return normalized;
  });
  const photos = Array.isArray(input.photos) ? input.photos : [];
  const photoLimitMessage = "사진은 각 방문지에 5장, 여행 전체에 별도로 2장까지 등록할 수 있어요.";
  requireValue(photos.length <= stops.length * PHOTOS_PER_STOP + UNASSIGNED_PHOTOS, photoLimitMessage);
  const seenPhotos = new Set();
  const photosPerStop = new Map();
  const normalizedPhotos = photos.map((photo) => {
    requireValue(photo && validId(photo.id) && !seenPhotos.has(photo.id),
        "사진 ID를 확인해주세요.");
    seenPhotos.add(photo.id);
    const stopId = photo.stopId == null ? null : photo.stopId;
    requireValue(stopId === null || seenStops.has(stopId), "사진을 연결할 방문지를 확인해주세요.");
    const count = (photosPerStop.get(stopId) || 0) + 1;
    requireValue(count <= (stopId === null ? UNASSIGNED_PHOTOS : PHOTOS_PER_STOP), photoLimitMessage);
    photosPerStop.set(stopId, count);
    const base = `tripMedia/${uid}/${input.id}/${photo.id}`;
    return {id: photo.id, fullPath: `${base}/full.jpg`,
      thumbPath: `${base}/thumb.jpg`, stopId};
  });
  const links = (Array.isArray(input.links) ? input.links : []).slice(0, 5)
      .map((link) => {
        let url;
        try {
          url = new URL(link.url);
        } catch (_) {
          throw new Error("링크는 https:// 또는 http:// 주소로 입력해주세요.");
        }
        requireValue(["https:", "http:"].includes(url.protocol) &&
          !url.username && !url.password, "지원하지 않는 링크입니다.");
        return {title: text(link.title, 100) || url.hostname,
          url: url.href.slice(0, 2000)};
      });
  const state = ["planned", "completed", "cancelled"].includes(input.state) ?
    input.state : "completed";
  return {id: input.id, uid, title: text(input.title, 100) ||
      `${stops[0].name} 여행`, precision, year, month, startDate, endDate,
  sortKey: startDate || `${year}-${String(month || 1).padStart(2, "0")}-01`,
  state, stops, route, countryIds: [...new Set(stops.map((stop) => stop.countryId))],
  photos: normalizedPhotos,
  cover: ["spring", "summer", "autumn", "winter", "neutral"]
      .includes(input.cover) ? input.cover : "neutral",
  companions: text(input.companions, 200), memo: text(input.memo, 2000),
  airline: text(input.airline, 100), cabin: text(input.cabin, 100),
  miles: text(input.miles, 50), links};
}

function publicationFields(trip, fields) {
  const requested = new Set(Array.isArray(fields) ? fields : []);
  const available = ["exactDates", "companions", "memo", "airline", "cabin", "miles", "links",
    ...trip.photos.map((photo) => `photo:${photo.id}`),
    ...trip.stops.filter((s) => s.clipId).map((s) => `clip:${s.id}`),
    ...trip.stops.filter((s) => s.videoUrl).map((s) => `video:${s.id}`)];
  if (trip.route && trip.route.length) available.push("route");
  return available.filter((field) => requested.has(field));
}

function publicProjection(trip, fields, author) {
  const selected = publicationFields(trip, fields);
  const exact = selected.includes("exactDates");
  const includeRoute = selected.includes("route");
  const data = {
    id: trip.id, uid: trip.uid, title: trip.title, year: trip.year,
    month: trip.month, precision: exact ? trip.precision :
      (trip.month ? "month" : "year"),
    startDate: exact ? trip.startDate : null,
    endDate: exact ? trip.endDate : null,
    state: trip.state, countryIds: trip.countryIds,
    ...(includeRoute ? {route: trip.route} : {}),
    stops: trip.stops.map(({id, countryId, countryName, name, lat, lng, routeIndex, videoUrl, clipId, visitDate}) => ({
      id, countryId, countryName, name, lat, lng,
      ...(exact && realDate(visitDate) ? {visitDate} : {}),
      ...(includeRoute && routeIndex != null ? {routeIndex} : {}),
      ...(selected.includes(`video:${id}`) ? {videoUrl} : {}),
      ...(selected.includes(`clip:${id}`) ? {clipId} : {}),
    })),
    cover: trip.cover,
    // Private storage paths are never distributed to readers.
    photos: trip.photos.filter((photo) => selected.includes(`photo:${photo.id}`))
        .map((photo) => ({id: photo.id, stopId: photo.stopId})),
    authorName: text(author.displayName, 100) || "여행자",
    isHidden: false,
  };
  ["companions", "memo", "airline", "cabin", "miles", "links"]
      .forEach((key) => {
        if (selected.includes(key)) data[key] = trip[key];
      });
  return data;
}

function canReadPhoto(trip, photoId) {
  return !!trip && !trip.isHidden && Array.isArray(trip.photos) &&
    trip.photos.some((photo) => photo.id === photoId);
}

function canReadClip(trip, clipId) {
  return !!trip && !trip.isHidden && validId(clipId) && Array.isArray(trip.stops) &&
    trip.stops.some((stop) => stop.clipId === clipId);
}

module.exports = {PHOTO_LIMIT, THUMB_LIMIT, CLIP_LIMIT, validId, normalizeTrip, normalizeHandle,
  publicationFields, publicProjection, canReadPhoto, canReadClip};
