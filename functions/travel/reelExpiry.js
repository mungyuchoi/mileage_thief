/* eslint-disable require-jsdoc, max-len */
"use strict";

const FREE_REEL_TTL_MS = 72 * 60 * 60 * 1000;
// Only expendable, automatically generated films go into this bucket. Its
// 3-day lifecycle backstops task delivery without retaining soft-deleted files.
const TEMP_REEL_BUCKET = "mileagethief-travel-reels-72h";
const {validId} = require("./model");
const reelPath = (uid, id) => `tripMedia/${uid}/${id}/reel/v1.mp4`;
// The Storage SDK uses a number when pinning reads to a generation.
const validGeneration = (value) => typeof value === "string" &&
  /^[1-9]\d{0,15}$/.test(value) && Number.isSafeInteger(Number(value));

// Only the renderer publishes these fields, once the final upload has succeeded.
function freeReelFields(generation, readyAtMs = Date.now()) {
  const reelGeneration = String(generation);
  const reelExpiresAtMs = readyAtMs + FREE_REEL_TTL_MS;
  if (!validGeneration(reelGeneration) || !Number.isSafeInteger(reelExpiresAtMs) || readyAtMs <= 0) {
    throw new Error("Invalid reel generation or completion time");
  }
  return {reelReady: true, reelGeneration, reelExpiresAtMs};
}

// Keep the original deadline across edits. Never take these fields from a client.
function savedReelFields(old) {
  const fields = {};
  for (const key of ["reelReady", "reelGeneration", "reelExpiresAtMs"]) {
    if (old[key] !== undefined) fields[key] = old[key];
  }
  if (usesTempBucket(old)) fields.reelStorage = "temporary";
  return fields;
}

function timedReel(trip) {
  return validGeneration(trip.reelGeneration) &&
    Number.isSafeInteger(trip.reelExpiresAtMs) && trip.reelExpiresAtMs > 0;
}

function usesTempBucket(trip) {
  return !!trip && trip.reelStorage === "temporary" && timedReel(trip);
}

function canReadReel(trip, nowMs = Date.now()) {
  if (!trip || trip.reelReady !== true) return false;
  // The original private demo predates both fields. Partial records fail closed.
  if (trip.reelGeneration === undefined && trip.reelExpiresAtMs === undefined) return true;
  return timedReel(trip) && nowMs < trip.reelExpiresAtMs;
}

// Called by the existing orphan sweep for this one exact object, never a prefix.
async function cleanupReel(file, {trip, ref, updateTime}, nowMs = Date.now()) {
  const generation = String(file.metadata.generation);
  const uid = ref.parent.parent.id;
  if (file.name !== reelPath(uid, ref.id) || !validGeneration(generation)) return;
  if (trip && (trip.uid !== uid || trip.id !== ref.id)) return;
  if (trip && trip.reelReady === true) {
    if (!timedReel(trip) || nowMs < trip.reelExpiresAtMs ||
        generation !== trip.reelGeneration || !updateTime) return;
    // A concurrent edit, extension or replacement invalidates this snapshot.
    try {
      await ref.update({reelReady: false}, {lastUpdateTime: updateTime});
    } catch (error) {
      if (error.code === 5 || error.code === 9) return; // NOT_FOUND or FAILED_PRECONDITION
      throw error;
    }
  }
  // An orphan or a previous failed delete is retryable. A replacement uploaded
  // after this listing cannot be deleted by a stale sweep.
  try {
    await file.delete({ignoreNotFound: true, ifGenerationMatch: generation});
  } catch (error) {
    if (error.code !== 412) throw error;
  }
}

// A delayed task targets the deadline. The daily orphan sweep remains a backup
// if task delivery fails, is delayed or races an edit. Never queue media URLs.
async function scheduleExpiry(uid, {id, reelExpiresAtMs}, queue) {
  if (!validId(uid) || !validId(id) || !Number.isSafeInteger(reelExpiresAtMs)) throw Error("Invalid deadline");
  if (!queue) {
    queue = require("firebase-admin/functions").getFunctions()
        .taskQueue("locations/asia-northeast3/functions/expireTripReel");
  }
  const options = {id: "expire-" + id, scheduleTime: new Date(reelExpiresAtMs)};
  try {
    await queue.enqueue({uid, id, reelExpiresAtMs}, options);
  } catch (e) {
    if (e.code !== "functions/task-already-exists") throw e;
  }
}

async function expireReel(db, bucket, data, nowMs = Date.now()) {
  const {uid, id, reelExpiresAtMs} = data || {};
  if (!validId(uid) || !validId(id) || !Number.isSafeInteger(reelExpiresAtMs)) return;
  const snapshot = await db.doc(`users/${uid}/trips/${id}`).get();
  const trip = snapshot.data();
  if (!trip || trip.uid !== uid || trip.id !== id || !timedReel(trip) ||
      trip.reelExpiresAtMs !== reelExpiresAtMs) return;
  if (nowMs < reelExpiresAtMs) throw Error("Early task delivery");
  const storage = typeof bucket === "function" ? bucket(trip) : bucket;
  const file = storage.file(reelPath(uid, id));
  try {
    await file.getMetadata();
  } catch (e) {
    if (e.code === 404) {
      // The bucket lifecycle might have run before this task.
      if (trip.reelReady && snapshot.updateTime) {
        await snapshot.ref.update({reelReady: false}, {lastUpdateTime: snapshot.updateTime});
      }
      return;
    }
    throw e;
  }
  if (String(file.metadata.generation) !== trip.reelGeneration) return;
  await cleanupReel(file, {trip, ref: snapshot.ref, updateTime: snapshot.updateTime}, nowMs);
}

module.exports = {TEMP_REEL_BUCKET, usesTempBucket, FREE_REEL_TTL_MS, reelPath, freeReelFields, savedReelFields,
  canReadReel, cleanupReel, scheduleExpiry, expireReel};
