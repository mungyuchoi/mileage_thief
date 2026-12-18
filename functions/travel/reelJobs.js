/* eslint-disable require-jsdoc, max-len */
"use strict";
// A public callable accepts an album link. Only a random job ID crosses the
// Cloud Run boundary. The link is consumed once in an atomic server-only claim.
const {createHash, randomUUID} = require("node:crypto");
const {HttpsError} = require("firebase-functions/v2/https");
const {validId} = require("./model");
const {albumUrl} = require("./googleAlbum");
const {canReadReel} = require("./reelExpiry");

const ROOT = "tripOwners/reelJobs/";
const DAY = 86400000;
const LEASE = 15 * 60000;
const MAX_STARTS = 3;
const requestRef = (db, id) => db.doc(ROOT + "requests/" + id);
const accountRef = (db, uid) => db.doc(ROOT + "accounts/" + uid);
const tripRef = (db, uid, id) => db.doc("users/" + uid + "/trips/" + id);
const allowed = (account) => account.exists && !account.get("isBanned");
const idle = () => ({state: "idle"});
const notStarted = "여행 영상 제작을 시작하지 못했어요. 잠시 후 다시 시도해 주세요.";
const timedOut = "영상 제작 시간이 지났어요. 다시 시도해 주세요.";
const failure = "여행 영상을 만들지 못했어요. 잠시 후 다시 시도해 주세요.";
// Keep personal details, network errors, and URLs out of status records.
const safeMessages = new Set([
  notStarted, timedOut,
  "앨범을 읽을 수 없어요. Google 포토에서 링크 공유가 켜져 있는지 확인해 주세요.",
  "앨범의 전체 목록을 확인하지 못했어요. 잠시 후 다시 시도해 주세요.",
  "사진과 동영상을 합쳐 1만 개 이하인 앨범을 선택해 주세요.",
  "사진이 있는 앨범을 선택해 주세요.",
  "Google 포토 요청이 일시적으로 제한됐어요. 잠시 후 다시 시도해 주세요.",
  "선택한 사진에서 위치 정보를 찾지 못했어요.",
  "두 곳 이상에서 촬영한 위치 사진이 필요해요.",
  "영상을 만들 수 있는 여행지가 부족해요.",
]);
const safe = (message) => safeMessages.has(message) ? message : failure;
const failed = (uid, message) => ({uid, state: "failed", message: safe(message), reapAtMs: Date.now() + DAY});

function completed(uid, id, trip) {
  return trip && trip.uid === uid && trip.id === id && trip.reelExpiresAtMs && canReadReel(trip) ?
    {state: "done", id, reelExpiresAtMs: trip.reelExpiresAtMs} : null;
}

async function current(tx, db, uid, id) {
  if (!id) return idle();
  // The film can commit before an interrupted worker has reported completion.
  const [request, trip] = await tx.getAll(requestRef(db, id), tripRef(db, uid, id));
  const ready = completed(uid, id, trip.data());
  if (ready) return ready;
  if (request.get("uid") !== uid) return idle();
  const state = request.get("state");
  if (state === "failed") return {state, id, message: safe(request.get("message"))};
  if (state !== "queued" && state !== "running") return idle();
  if (request.get("reapAtMs") <= Date.now()) return {state: "stale", id};
  return {state, id};
}

// A dispatch timeout may be ambiguous. Only an unclaimed request can be
// refunded; a concurrent claim wins and its work must not be started twice.
async function dispatchFailed(db, uid, id) {
  return db.runTransaction(async (tx) => {
    const [request, owner] = await tx.getAll(requestRef(db, id), accountRef(db, uid));
    if (request.get("state") !== "queued" || request.get("uid") !== uid) return current(tx, db, uid, id);
    tx.set(request.ref, failed(uid, notStarted));
    if (owner.exists) tx.update(owner.ref, {history: owner.get("history").filter((h) => h.id !== id)});
    return {state: "failed", id, message: notStarted};
  });
}

async function requestReel({db, uid, data, dispatch}) {
  if (!validId(uid)) throw new HttpsError("unauthenticated", "로그인이 필요해요.");
  const statusOnly = data && data.action === "status";
  let url;
  if (!statusOnly) {
    try {
      url = albumUrl(data && data.url);
    } catch (_) {
      throw new HttpsError("invalid-argument", "Google 포토의 앨범 공유 링크를 붙여 넣어 주세요.");
    }
  }
  const id = statusOnly ? null : randomUUID();
  const key = statusOnly ? null : createHash("sha256").update(url).digest("hex");
  const result = await db.runTransaction(async (tx) => {
    const [profile, owner] = await tx.getAll(db.doc("users/" + uid), accountRef(db, uid));
    if (!allowed(profile)) throw new HttpsError("permission-denied", "로그인한 계정을 확인해 주세요.");
    const latest = await current(tx, db, uid, owner.get("latest"));
    const now = Date.now();
    const history = (owner.get("history") || []).filter((h) => h.at > now - 4 * DAY);
    if (latest.state === "queued" || latest.state === "running") {
      if (!statusOnly && !history.some((h) => h.id === latest.id && h.key === key)) {
        throw new HttpsError("already-exists", "이미 다른 여행 영상을 만들고 있어요.");
      }
      return latest;
    }
    // Delay writes until all transaction reads, including deduplication, finish.
    let reuse;
    if (!statusOnly) {
      for (const h of history.filter((h) => h.key === key).reverse()) {
        reuse = completed(uid, h.id, (await tx.get(tripRef(db, uid, h.id))).data());
        if (reuse) break;
      }
    }
    if (latest.state === "stale") {
      tx.set(requestRef(db, latest.id), failed(uid, timedOut));
      if (statusOnly) return {state: "failed", id: latest.id, message: timedOut};
    }
    if (statusOnly) return latest;
    if (reuse) {
      if (reuse.id !== latest.id) tx.update(owner.ref, {latest: reuse.id});
      return reuse;
    }
    if (history.filter((h) => h.at > now - DAY).length >= MAX_STARTS) {
      throw new HttpsError("resource-exhausted", "여행 영상은 24시간 동안 3번까지 만들 수 있어요.");
    }
    tx.set(owner.ref, {latest: id, history: [...history, {key, id, at: now}], reapAtMs: now + 4 * DAY});
    tx.create(requestRef(db, id), {uid, state: "queued", url, reapAtMs: now + LEASE});
    return {state: "queued", id};
  });
  if (result.state !== "queued" || result.id !== id) return result;
  try {
    await dispatch(id);
    return result;
  } catch (_) {
    return dispatchFailed(db, uid, id);
  }
}

async function claimJob(db, id) {
  if (!validId(id)) return null;
  return db.runTransaction(async (tx) => {
    const request = await tx.get(requestRef(db, id));
    if (request.get("state") !== "queued") return null;
    const uid = request.get("uid");
    const [profile, owner] = await tx.getAll(db.doc("users/" + uid), accountRef(db, uid));
    if (!allowed(profile) || owner.get("latest") !== id || request.get("reapAtMs") <= Date.now()) {
      tx.set(request.ref, failed(uid, timedOut));
      return null;
    }
    tx.set(request.ref, {uid, state: "running", reapAtMs: Date.now() + LEASE});
    return {uid, url: request.get("url")};
  });
}

async function finishJob(db, id, result) {
  if (!validId(id)) return;
  return db.runTransaction(async (tx) => {
    const request = await tx.get(requestRef(db, id));
    if (request.get("state") !== "running") return;
    const uid = request.get("uid");
    const ready = completed(uid, id, (await tx.get(tripRef(db, uid, id))).data());
    // Derive readiness and deadline from the committed record, not a retry.
    tx.set(request.ref, ready ? {uid, state: "done", reapAtMs: ready.reelExpiresAtMs} :
      failed(uid, result && result.message));
  });
}

// Purge queued links that were never claimed, and clean up bounded history.
// A worker claim or new request during a sweep invalidates the delete snapshot.
async function cleanupJobs(db) {
  const now = Date.now();
  for (const name of ["requests", "accounts"]) {
    const query = db.collection(ROOT + name).where("reapAtMs", "<=", now).limit(100);
    for (;;) {
      const page = await query.get();
      await Promise.all(page.docs.map(async (doc) => {
        try {
          await doc.ref.delete({lastUpdateTime: doc.updateTime});
        } catch (error) {
          if (error.code !== 5 && error.code !== 9) throw error;
        }
      }));
      if (page.size < 100) break;
    }
  }
}

module.exports = {requestReel, claimJob, finishJob, cleanupJobs};
