/* eslint-disable require-jsdoc, max-len */
"use strict";

// Anonymous, read-only shared album adapter. These are *web page* fields, not
// the Google Photos API. Never evaluate page JS, follow arbitrary redirects,
// forward cookies, or log URLs (including the errors thrown by fetch).
const {setTimeout: wait} = require("node:timers/promises");
const LIMIT = 10000;
const HTML_LIMIT = 8000000;
const PAGE_LIMIT = 3000000;
const HEADER_SIZE = 65536;
const SOURCE_ERROR = "앨범을 읽을 수 없어요. Google 포토에서 링크 공유가 켜져 있는지 확인해 주세요.";
class AlbumError extends Error {}
const invalid = () => new AlbumError("Google 포토의 앨범 공유 링크를 붙여 넣어 주세요.");
const changed = () => new AlbumError("앨범의 전체 목록을 확인하지 못했어요. 잠시 후 다시 시도해 주세요.");
const overLimit = () => new AlbumError("사진과 동영상을 합쳐 1만 개 이하인 앨범을 선택해 주세요.");

function asUrl(value) {
  if (typeof value !== "string" || value.length > 2048 || /[\s\\]/.test(value.trim())) throw invalid();
  let url;
  try {
    url = new URL(value.trim());
  } catch (_) {
    throw invalid();
  }
  if (url.protocol !== "https:" || url.username || url.password || url.port) throw invalid();
  return url;
}
function albumUrl(value) {
  const url = asUrl(value);
  const path = url.pathname.replace(/\/$/, "");
  if (url.hostname === "photos.app.goo.gl" && /^\/[a-zA-Z0-9_-]{6,150}$/.test(path)) {
    return url.origin + path;
  }
  const key = url.searchParams.get("key");
  if (url.hostname === "photos.google.com" && /^\/share\/[a-zA-Z0-9_-]{8,180}$/.test(path) &&
      key && /^[a-zA-Z0-9_-]{6,180}$/.test(key)) return url.origin + path + "?key=" + key;
  throw invalid();
}
function imageUrl(value) {
  const url = asUrl(value);
  if (!/^lh[1-6]\.googleusercontent\.com$/.test(url.hostname) ||
      !/^\/(?:[a-zA-Z0-9_-]{1,30}\/)?[a-zA-Z0-9_-]{20,1500}$/.test(url.pathname) ||
      url.search || url.hash) throw changed();
  return url.href;
}

async function readBody(response, limit, prefix) {
  const reader = response.body.getReader();
  const chunks = [];
  let length = 0;
  try {
    for (;;) {
      const {done, value} = await reader.read();
      if (done) break;
      if (length + value.length > limit && !prefix) throw changed();
      chunks.push(value.subarray(0, limit - length));
      length += chunks[chunks.length - 1].length;
      if (prefix && length >= limit) break;
    }
  } finally {
    await reader.cancel().catch(() => {});
  }
  return Buffer.concat(chunks, length);
}

async function load(url, {limit, body, prefix, short, image, fetcher = fetch}) {
  for (let attempt = 0; attempt < 3; attempt++) {
    try {
      const response = await fetcher(url, {method: body ? "POST" : "GET", body,
        redirect: "manual", credentials: "omit", signal: AbortSignal.timeout(18000),
        headers: prefix ? {Range: "bytes=0-" + (limit - 1)} : {}});
      if (short && [301, 302, 303, 307, 308].includes(response.status)) {
        await response.body.cancel();
        const target = albumUrl(response.headers.get("location"));
        if (target.startsWith("https://photos.google.com/")) return target;
        throw invalid();
      }
      if (response.status === 429) {
        await response.body.cancel();
        throw Object.assign(new AlbumError("Google 포토 요청이 일시적으로 제한됐어요. 잠시 후 다시 시도해 주세요."), {throttled: true});
      }
      if (response.status !== 200 && !(prefix && response.status === 206)) {
        if (response.body) await response.body.cancel();
        if (response.status >= 500) throw new Error();
        throw new AlbumError(SOURCE_ERROR);
      }
      if (short || (image && !/^image\//i.test(response.headers.get("content-type") || ""))) {
        await response.body.cancel();
        throw new AlbumError(SOURCE_ERROR);
      }
      return await readBody(response, limit, prefix);
    } catch (error) {
      if (error instanceof AlbumError) throw error;
      if (attempt < 2) await wait(350 * (attempt + 1));
    }
  }
  throw new AlbumError(SOURCE_ERROR);
}

function parseFirst(html) {
  for (const line of html.split("AF_initDataCallback(")) {
    const start = line.indexOf("data:[");
    const end = line.indexOf(", sideChannel:", start);
    if (start < 0 || end < 0) continue;
    try {
      const data = JSON.parse(line.slice(start + 5, end));
      if (Array.isArray(data[3]) && typeof data[3][0] === "string" &&
          (Array.isArray(data[1]) || data[3][21] === 0)) return data;
    } catch (_) {/* Ignore unrelated UI payloads. */}
  }
  throw new AlbumError(SOURCE_ERROR);
}

function parseMore(text) {
  for (const line of text.split("\n")) {
    if (!line.startsWith("[[")) continue;
    try {
      const entry = JSON.parse(line).find((row) => row[1] === "snAcKc" && typeof row[2] === "string");
      if (entry) return JSON.parse(entry[2]);
    } catch (_) {/* Refuse incomplete pages below. */}
  }
  throw changed();
}

function parseItem(row) {
  if (!Array.isArray(row) || typeof row[0] !== "string" || !Array.isArray(row[1]) ||
    !Number.isSafeInteger(row[2]) || row[2] < -2208988800000 || row[2] > 7289654400000) throw changed();
  const offset = Number.isSafeInteger(row[4]) && Math.abs(row[4]) <= 14 * 3600000 ? row[4] : 0;
  const video = !!(row[9] && row[9]["76647426"]);
  return {id: row[0], source: video ? null : imageUrl(row[1][0]), time: row[2], offset, video};
}

async function listAlbum(value, progress = async () => {}, fetcher = fetch) {
  let link = albumUrl(value);
  if (link.startsWith("https://photos.app.goo.gl/")) {
    link = await load(link, {short: true, fetcher});
  }
  const address = new URL(link);
  const id = address.pathname.split("/")[2];
  const key = address.searchParams.get("key");
  let page = parseFirst((await load(link, {limit: HTML_LIMIT, fetcher})).toString("utf8"));
  const meta = page[3];
  const total = meta[21];
  if (meta[0] !== id || !Number.isInteger(total) || total < 0) throw changed();
  if (total > LIMIT) throw overLimit();
  if (total === 0) throw new AlbumError("사진이 있는 앨범을 선택해 주세요.");
  const items = new Map();
  const tokens = new Set();
  let rows = 0;
  for (;;) {
    if (!page || !Array.isArray(page[1]) || !page[1].length ||
        (page[3] && page[3][0] !== id)) throw changed();
    for (const row of page[1]) {
      rows++;
      const item = parseItem(row);
      if (!items.has(item.id)) items.set(item.id, item);
      if (rows > LIMIT) throw overLimit();
    }
    await progress(total, rows);
    const token = page[2];
    if (!token) break;
    if (typeof token !== "string" || token.length > 2048 || tokens.has(token) || tokens.size >= 60) throw changed();
    tokens.add(token);
    // The next-page operation used by the public, link-only viewer.
    const args = JSON.stringify([id, token, null, key]);
    const body = new URLSearchParams({"f.req": JSON.stringify([[["snAcKc", args, null, "generic"]]])});
    const response = await load("https://photos.google.com/_/PhotosUi/data/batchexecute?rpcids=snAcKc&rt=c",
        {body, limit: PAGE_LIMIT, fetcher});
    page = parseMore(response.toString("utf8"));
  }
  // A shared view can contain fewer rows than the owner's album count.
  // Keep following tokens to the terminal page, and report only visible IDs.
  if (!items.size || rows > total) throw changed();
  return {id, title: typeof meta[1] === "string" ? meta[1].trim().slice(0, 100) : "",
    listedTotal: total, rows, total: items.size, items: Array.from(items.values())};
}

async function coordinates(source, fetcher = fetch) {
  const bytes = await load(imageUrl(source) + "=d", {limit: HEADER_SIZE, prefix: true, image: true, fetcher});
  if (bytes[0] !== 255 || bytes[1] !== 216) return null;
  try {
    const point = await require("exifr").gps(bytes);
    if (point && Number.isFinite(point.latitude) && Number.isFinite(point.longitude) &&
      Math.abs(point.latitude) <= 90 && Math.abs(point.longitude) <= 180 &&
      (point.latitude || point.longitude)) return {lat: point.latitude, lng: point.longitude};
  } catch (_) {/* Not every shared photo has a complete EXIF block. */}
  return null;
}

async function photoBytes(source, fetcher = fetch) {
  const bytes = await load(imageUrl(source) + "=w1920-h1920", {limit: 8000000, image: true, fetcher});
  if (bytes[0] !== 255 || bytes[1] !== 216) throw new AlbumError(SOURCE_ERROR);
  return bytes;
}

module.exports = {AlbumError, albumUrl, imageUrl, listAlbum, coordinates, photoBytes};
