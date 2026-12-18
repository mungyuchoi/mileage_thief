/* eslint-disable require-jsdoc, max-len */
"use strict";
// Internal worker API. Only an authenticated queue producer supplies the uid
// and server-generated UUID. Neither the reservation nor the bytes are callable.
const {createHash} = require("node:crypto");
const {validId} = require("./model");
const {validMp4} = require("./clips");
const {record} = require("./albumImport");
const {reelPath, freeReelFields, canReadReel, TEMP_REEL_BUCKET} = require("./reelExpiry");
const jobId = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const conflict = () => new Error("Reel job unavailable");

function references(db, uid, id) {
  if (!validId(uid) || !validId(id) || !jobId.test(id)) throw conflict();
  return [db.doc(`tripOwners/${id}`), db.doc(`users/${uid}/trips/${id}`),
    db.doc(`users/${uid}`), db.doc(`publicTrips/${id}`)];
}

function inspect([owner, saved, account, published], uid, id) {
  if (!account.exists || account.get("isBanned")) throw conflict();
  if (!owner.exists && !saved.exists && !published.exists) return null;
  if (owner.get("uid") !== uid || owner.get("deleted") || owner.get("reelJobId") !== id) throw conflict();
  if (!saved.exists && !published.exists && !owner.get("reelGeneration")) return {id, reused: false};
  const trip = saved.data();
  if (!trip || trip.uid !== uid || trip.id !== id || !trip.reelGeneration ||
      owner.get("reelGeneration") !== trip.reelGeneration || !canReadReel(trip)) throw conflict();
  return {id, reused: true, reelExpiresAtMs: trip.reelExpiresAtMs};
}

async function reserveFreeReel({db, uid, id}) {
  const refs = references(db, uid, id);
  return db.runTransaction(async (tx) => {
    const previous = inspect(await tx.getAll(...refs), uid, id);
    if (previous) return previous;
    tx.create(refs[0], {uid, reelJobId: id, retiredClipIds: []});
    return {id, reused: false};
  });
}

// Call only after retries are exhausted. A tombstone prevents resurrection.
// The existing 24h orphan sweep handles any interrupted upload.
async function cancelFreeReel({db, uid, id}) {
  const [owner, trip] = references(db, uid, id);
  return db.runTransaction(async (tx) => {
    const [reservation, saved] = await tx.getAll(owner, trip);
    if (saved.exists || reservation.get("uid") !== uid || reservation.get("reelJobId") !== id ||
        reservation.get("reelGeneration") || reservation.get("deleted")) return false;
    tx.set(owner, {uid, deleted: true});
    return true;
  });
}

async function upload(file, id, bytes, reused) {
  let info;
  try {
    [info] = await file.getMetadata();
  } catch (error) {
    if (error.code !== 404 || reused) throw error;
    try {
      await file.save(bytes, {resumable: false, preconditionOpts: {ifGenerationMatch: 0},
        metadata: {contentType: "video/mp4", cacheControl: "private, no-store", metadata: {mcjob: id}}});
    } catch (error) {
      if (error.code !== 412) throw error;
    }
    [info] = await file.getMetadata();
  }
  if (info.contentType !== "video/mp4" || info.cacheControl !== "private, no-store" ||
      (info.contentEncoding && info.contentEncoding !== "identity") ||
      !info.metadata || info.metadata.mcjob !== id || info.metadata.firebaseStorageDownloadTokens ||
      Number(info.size) !== bytes.length || info.md5Hash !== createHash("md5").update(bytes).digest("base64")) {
    throw conflict();
  }
  return info;
}

async function publishFreeReel({db, bucket, uid, id, plan, bytes}) {
  const refs = references(db, uid, id);
  if (!Buffer.isBuffer(bytes) || !validMp4(bytes)) throw new Error("Invalid reel MP4");
  const trip = record(plan, [], uid, id);
  if (trip.stops.some((stop) => stop.clipId || stop.videoUrl)) throw conflict();
  const job = inspect(await db.getAll(...refs), uid, id);
  if (!job) throw conflict();
  const info = await upload(bucket.file(reelPath(uid, id)), id, bytes, job.reused);
  // Derive the deadline from the immutable upload time, even on worker retries.
  const completed = Date.parse(info.timeCreated);
  const fields = freeReelFields(info.generation, completed);
  if (bucket.name === TEMP_REEL_BUCKET) fields.reelStorage = "temporary";
  return db.runTransaction(async (tx) => {
    const snapshots = await tx.getAll(...refs);
    const current = inspect(snapshots, uid, id);
    if (!current) throw conflict();
    if (current.reused) {
      if (snapshots[1].get("reelGeneration") !== fields.reelGeneration) throw conflict();
      return current;
    }
    // Older uncommitted uploads can already be in the daily orphan sweep.
    if (completed <= Date.now() - 86400000) throw conflict();
    tx.update(refs[0], {reelGeneration: fields.reelGeneration});
    tx.create(refs[1], {...trip, ...fields});
    return {id, reused: false, reelExpiresAtMs: fields.reelExpiresAtMs};
  });
}

module.exports = {reserveFreeReel, publishFreeReel, cancelFreeReel};
