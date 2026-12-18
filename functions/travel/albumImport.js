/* eslint-disable require-jsdoc, max-len */
"use strict";
const {createHash, randomUUID} = require("node:crypto");
const {HttpsError} = require("firebase-functions/v2/https");
const {AlbumError, albumUrl, listAlbum, coordinates, photoBytes} = require("./googleAlbum");
const {planAlbum} = require("./albumPlan");
const {normalizeTrip, PHOTO_LIMIT, THUMB_LIMIT} = require("./model");
const stamp = () => require("firebase-admin").firestore.FieldValue.serverTimestamp();
const hash = (s) => createHash("sha256").update(s).digest("hex");
const expired = "가져오기 시간이 지났어요. 다시 시도해 주세요.";
const failed = "앨범을 저장하지 못했어요. 잠시 후 다시 시도해 주세요.";
const noGPS = "촬영 위치를 찾지 못했어요. 위치가 기록된 사진이 있는 공유 앨범으로 시도해 주세요.";
const lease = 29 * 60 * 1000;
const jobFor = (db, uid) => db.doc("tripOwners/albumImports/accounts/" + uid);
const active = (job) => job.state === "running" && Date.now() - job.started < lease;
const stale = (job) => job.state === "running" && !active(job);

async function status(db, uid) {
  const job = (await jobFor(db, uid).get()).data();
  if (!job) return {state: "idle"};
  if (stale(job)) return {state: "failed", message: expired};
  const {id, total, checked, located, photos, stops, message, state} = job;
  if (state === "done" && !(await db.doc("users/" + uid + "/trips/" + id).get()).exists) return {state: "idle"};
  return {id, total, checked, located, photos, stops, message, state};
}

async function workers(items, count, work) {
  let next = 0;
  let failure;
  async function run() {
    while (!failure && next < items.length) {
      const index = next++;
      try {
        await work(items[index], index);
      } catch (error) {
        failure = error;
      }
    }
  }
  await Promise.all(Array.from({length: Math.min(items.length, count)}, run));
  if (failure) throw failure;
}

async function resize(bytes, size, limit) {
  const sharp = require("sharp");
  const image = sharp(bytes, {limitInputPixels: 12000000, failOn: "warning"}).rotate();
  for (const quality of [84, 70, 52, 40]) {
    // No keepMetadata/withMetadata. Both copies must drop EXIF and GPS.
    const encoded = await image.clone().resize({width: size, height: size, fit: "inside", withoutEnlargement: true})
        .jpeg({quality}).toBuffer();
    if (encoded.length <= limit) return encoded;
    size = Math.floor(size * 0.86);
  }
  throw new AlbumError("대표 사진을 압축하지 못했어요.");
}

async function saveImages({plan, uid, id, bucket, notify, read = photoBytes}) {
  const selection = new Map();
  for (const stop of plan.stops) selection.set(stop.id, []);
  const count = {photos: 0, stops: plan.stops.length};
  await notify(count, true);
  await workers(plan.stops, 4, async (stop) => {
    const chosen = selection.get(stop.id);
    for (const item of stop.candidates) {
      let full;
      let thumb;
      try {
        const bytes = await read(item.source);
        full = await resize(bytes, 1920, PHOTO_LIMIT);
        thumb = await resize(bytes, 480, THUMB_LIMIT);
      } catch (e) {
        if (e.throttled) throw e;
        continue; // Try a different representative, never the original file.
      }
      const photoId = randomUUID();
      for (const [variant, bytes] of [["full", full], ["thumb", thumb]]) {
        await bucket.file(`tripMedia/${uid}/${id}/${photoId}/${variant}.jpg`).save(bytes, {
          resumable: false, preconditionOpts: {ifGenerationMatch: 0},
          metadata: {contentType: "image/jpeg", cacheControl: "private, no-store"},
        });
      }
      chosen.push({id: photoId, stopId: stop.id, time: item.time});
      count.photos++;
      await notify(count);
      if (chosen.length === 5) break;
    }
  });
  if (!count.photos) throw new AlbumError("앨범에서 대표 사진을 가져올 수 없어요. 링크 공유를 확인해 주세요.");
  return Array.from(selection.values()).flatMap((rows) => rows.sort((a, b) => a.time - b.time));
}

async function locate(items, notify, read = coordinates) {
  const count = {total: items.length, checked: 0, located: 0};
  await notify(count, true);
  let errors = 0;
  await workers(items, 10, async (item) => {
    if (!item.video) {
      let position;
      try {
        position = await read(item.source);
      } catch (e) {
        if (e.throttled) throw e;
        if (++errors > Math.max(4, Math.min(80, items.length / 10))) {
          throw new AlbumError("앨범의 사진을 읽을 수 없어요. 링크의 공유 상태를 확인해 주세요.");
        }
      }
      if (position) {
        Object.assign(item, position);
        count.located++;
      }
    }
    count.checked++;
    await notify(count);
  });
  await notify(count, true);
  if (!count.located) throw new AlbumError(noGPS);
}

function record(plan, photos, uid, id) {
  const {title, startDate, endDate, stops} = plan;
  const input = {id, title, precision: "range", startDate, endDate, year: Number(startDate.slice(0, 4)),
    month: Number(startDate.slice(5, 7)), stops, route: [], photos};
  // Whitelist through the ordinary trip model, including server-only times.
  // No Google URLs, EXIF, filenames, raw album metadata or unselected points.
  const trip = normalizeTrip(input, uid, {stops});
  return {...trip, revision: 1, isHidden: false, visibility: "private", publishFields: [],
    createdAt: stamp(), updatedAt: stamp()};
}

async function runImport({db, bucket, uid, data, source = listAlbum, gps = coordinates, read = photoBytes}) {
  if (data && data.action === "status") return status(db, uid);
  let url;
  try {
    url = albumUrl(data && data.url);
  } catch (e) {
    throw new HttpsError("invalid-argument", e.message);
  }
  const job = jobFor(db, uid);
  const id = randomUUID();
  const ref = db.doc(`users/${uid}/trips/${id}`);
  const started = Date.now();
  const result = {id, total: 0, checked: 0, located: 0, photos: 0, stops: 0, reused: false};
  const running = new HttpsError("already-exists", "앨범에서 여행을 만들고 있어요.");
  const key = job.collection("links").doc(hash(url));
  const findExisting = async (tx, marker) => {
    const found = (await tx.get(marker)).data();
    if (found && (await tx.get(db.doc(`users/${uid}/trips/${found.id}`))).exists) return {...found, reused: true};
    return null;
  };
  const cached = await db.runTransaction(async (tx) => {
    const old = (await tx.get(job)).data() || {};
    if (active(old)) throw running;
    const existing = await findExisting(tx, key);
    if (existing) {
      tx.set(job, {...existing, state: "done", message: ""}, {merge: true});
      return existing;
    }
    const recent = (old.recent || []).filter((t) => t > started - 86400000);
    if (recent.length >= 10) throw new HttpsError("resource-exhausted", "오늘의 앨범 가져오기 횟수를 모두 사용했어요. 내일 다시 시도해 주세요.");
    tx.set(job, {...result, state: "running", recent: [...recent, started], started, message: ""});
    return null;
  });
  if (cached) return cached;

  let last = 0;
  const notify = async (fields, force = false) => {
    Object.assign(result, fields);
    if (Date.now() - started > lease - 60000) throw new AlbumError(expired);
    if (!force && Date.now() - last < 4000) return;
    last = Date.now();
    const update = {...result};
    await db.runTransaction(async (tx) => {
      if ((await tx.get(job)).get("id") !== id) throw new AlbumError(expired);
      tx.update(job, update);
    });
  };
  let uploading = false;
  try {
    const album = await source(url, (total) => notify({total}));
    // Canonical album ID also handles a short link pasted as its expanded URL.
    const canonical = job.collection("links").doc(hash("album:" + album.id));
    const duplicate = await db.runTransaction(async (tx) => {
      const found = await findExisting(tx, canonical);
      if (!found) return null;
      if ((await tx.get(job)).get("id") !== id) throw new AlbumError(expired);
      tx.set(key, found);
      tx.update(job, {...found, state: "done"});
      return found;
    });
    if (duplicate) return duplicate;
    await locate(album.items, notify, gps);
    const plan = planAlbum(album);
    uploading = true;
    const photos = await saveImages({plan, uid, id, bucket, notify, read});
    const trip = record(plan, photos, uid, id);
    const owner = db.doc("tripOwners/" + id);
    await db.runTransaction(async (tx) => {
      const [state, account] = await tx.getAll(job, db.doc("users/" + uid));
      if (state.get("id") !== id || !active(state.data())) throw new AlbumError(expired);
      if (account.get("isBanned")) throw new AlbumError("이용이 제한된 계정이에요.");
      tx.create(owner, {uid, retiredClipIds: []});
      tx.create(ref, trip);
      tx.set(key, result);
      tx.set(canonical, result);
      tx.update(job, {...result, state: "done"});
    });
    return result;
  } catch (e) {
    const message = e instanceof AlbumError ? e.message : failed;
    // Never remove media on an ambiguous commit (a network timeout after commit).
    const saved = await db.runTransaction(async (tx) => {
      const [own, state] = await tx.getAll(ref, job);
      if (own.exists) return true;
      if (state.get("id") === id) tx.update(job, {state: "failed", message});
      return false;
    });
    if (saved) return result;
    if (uploading) await bucket.deleteFiles({prefix: `tripMedia/${uid}/${id}/`}).catch(() => {});
    if (!(e instanceof AlbumError)) console.warn("Album import failed", {stage: uploading ? "photos" : "scan", kind: e.name});
    throw new HttpsError("failed-precondition", message);
  }
}
module.exports = {runImport, locate, saveImages, record, resize};
