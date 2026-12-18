/* eslint-disable require-jsdoc, max-len */
"use strict";
const {onCall, onRequest, HttpsError} = require("firebase-functions/v2/https");
const {onSchedule} = require("firebase-functions/v2/scheduler");
const {onTaskDispatched} = require("firebase-functions/v2/tasks");
const crypto = require("crypto");
const {isDeepStrictEqual} = require("node:util");
const admin = require("firebase-admin");
const {FieldValue} = require("firebase-admin/firestore");
const {PHOTO_LIMIT, THUMB_LIMIT, validId, normalizeTrip, publicProjection,
  canReadPhoto, canReadClip, normalizeHandle, publicationFields} = require("./model");
const {validateClips, reusedClip, sendClip} = require("./clips");
const {reelPath, savedReelFields, canReadReel, cleanupReel, expireReel,
  TEMP_REEL_BUCKET, usesTempBucket} = require("./reelExpiry");
const region = "asia-northeast3";
const db = () => admin.firestore();
const bucket = () => admin.storage().bucket("mileagethief.firebasestorage.app");
const reelBucket = (trip) => usesTempBucket(trip) ? admin.storage().bucket(TEMP_REEL_BUCKET) : bucket();
const stamp = () => FieldValue.serverTimestamp();
const tripRef = (uid, id) => db().doc(`users/${uid}/trips/${id}`);
const publicRef = (id) => db().doc(`publicTrips/${id}`);
const notFound = () => new HttpsError("not-found", "공개되지 않았거나 삭제된 여행이에요.");

async function user(request) {
  if (!request.auth) throw new HttpsError("unauthenticated", "로그인이 필요해요.");
  const doc = await db().doc(`users/${request.auth.uid}`).get();
  if (doc.get("isBanned")) throw new HttpsError("permission-denied", "이용이 제한된 계정이에요.");
  return {uid: request.auth.uid, profile: doc.data() || {}};
}

exports.importTripAlbum = onCall({region, timeoutSeconds: 1800, memory: "2GiB",
  maxInstances: 5, concurrency: 4}, async (request) => {
  const {uid} = await user(request);
  const {runImport} = require("./albumImport");
  return runImport({db: db(), bucket: bucket(), uid, data: request.data});
});

exports.createTravelReel = onCall({region, timeoutSeconds: 60, memory: "256MiB",
  maxInstances: 10, concurrency: 30}, async (request) => {
  const auth = request.auth;
  if (!auth || (auth.token && auth.token.firebase && auth.token.firebase.sign_in_provider === "anonymous")) {
    throw new HttpsError("unauthenticated", "로그인이 필요해요.");
  }
  try {
    return await require("./reelJobs").requestReel({db: db(), uid: auth.uid, data: request.data,
      dispatch: (id) => require("./reelDispatch").dispatch(id)});
  } catch (error) {
    if (error instanceof HttpsError) throw error;
    throw new HttpsError("unavailable", "영상을 준비하지 못했어요. 잠시 후 다시 시도해 주세요.");
  }
});

exports.claimTravelHandle = onCall({region}, async (request) => {
  const {uid} = await user(request);
  let handle;
  try {
    handle = normalizeHandle(request.data && request.data.handle);
  } catch (error) {
    throw new HttpsError("invalid-argument", error.message);
  }
  const profile = db().doc(`travelProfiles/${uid}`);
  const address = db().doc(`travelHandles/${handle}`);
  await db().runTransaction(async (tx) => {
    const [own, claimed] = await tx.getAll(profile, address);
    if (own.exists && own.get("handle") !== handle) {
      throw new HttpsError("failed-precondition", "이미 여행 주소를 만들었어요. 주소는 변경할 수 없어요.");
    }
    if (claimed.exists && claimed.get("uid") !== uid) {
      throw new HttpsError("already-exists", "이미 사용 중인 여행 주소예요.");
    }
    if (!own.exists) tx.create(profile, {uid, handle});
    if (!claimed.exists) tx.create(address, {uid, handle});
  });
  return {uid, handle};
});

async function validatePhotos(trip, previous) {
  // Retained media is immutable and server-owned. Bound work on first import
  // so a large journey doesn't allocate every JPEG in memory at once.
  const retained = new Set((previous.photos || []).map((photo) => photo.id));
  const pending = trip.photos.filter((photo) => !retained.has(photo.id));
  const validate = async (photo) => {
    for (const [key, limit, variant] of [["fullPath", PHOTO_LIMIT, "full"], ["thumbPath", THUMB_LIMIT, "thumb"]]) {
      const destination = bucket().file(photo[key]);
      const staging = bucket().file(`tripPhotos/${trip.uid}/${trip.id}/${photo.id}/${variant}.jpg`);
      let metadata;
      try {
        [metadata] = await destination.getMetadata();
      } catch (error) {
        if (error.code !== 404) throw error;
        try {
          [metadata] = await staging.getMetadata();
        } catch (_) {
          throw new HttpsError("failed-precondition", "사진 업로드가 완료되지 않았어요. 다시 저장해주세요.");
        }
        if (Number(metadata.size) > limit || metadata.contentType !== "image/jpeg") {
          throw new HttpsError("invalid-argument", "사진 용량 또는 형식을 확인해주세요.");
        }
        const [bytes] = await staging.download();
        if (bytes.length > limit || bytes.length < 4 || bytes[0] !== 255 || bytes[1] !== 216 ||
            bytes[bytes.length - 2] !== 255 || bytes[bytes.length - 1] !== 217) {
          throw new HttpsError("invalid-argument", "사진 용량 또는 JPEG 형식을 확인해주세요.");
        }
        // Firebase uploads can carry permanent download tokens. Write fresh bytes
        // with the GCS API into a server-only path; never copy upload metadata.
        await destination.save(bytes, {resumable: false,
          preconditionOpts: {ifGenerationMatch: 0},
          metadata: {contentType: "image/jpeg", cacheControl: "private, no-store"}})
            .catch((error) => {
              if (error.code !== 412) throw error;
            });
        [metadata] = await destination.getMetadata();
      }
      if (Number(metadata.size) > limit || metadata.contentType !== "image/jpeg" ||
          (metadata.metadata && metadata.metadata.firebaseStorageDownloadTokens)) {
        throw new HttpsError("failed-precondition", "사진을 안전하게 저장하지 못했어요. 사진을 다시 선택해주세요.");
      }
      await staging.delete({ignoreNotFound: true});
    }
  };
  for (let i = 0; i < pending.length; i += 4) {
    await Promise.all(pending.slice(i, i + 4).map(validate));
  }
}

function retainedPublicationFields(trip, old) {
  const original = new Map((old.stops || []).map((stop) => [stop.id, stop]));
  const changedVideos = new Set();
  for (const stop of trip.stops) {
    const previous = original.get(stop.id) || {};
    if (stop.videoUrl !== previous.videoUrl) changedVideos.add(`video:${stop.id}`);
    if (stop.clipId !== previous.clipId) changedVideos.add(`clip:${stop.id}`);
  }
  return publicationFields(trip, old.publishFields).filter((field) =>
    !changedVideos.has(field) && (field !== "route" || isDeepStrictEqual(old.route, trip.route)));
}

exports.saveTrip = onCall({region, timeoutSeconds: 300, memory: "512MiB", concurrency: 2}, async (request) => {
  const owner = await user(request);
  const {id, mutationId} = request.data || {};
  if (!validId(id) || !validId(mutationId)) throw new HttpsError("invalid-argument", "여행과 저장 요청 ID를 확인해주세요.");
  const ref = tripRef(owner.uid, id);
  const before = (await ref.get()).data() || {};
  let trip;
  try {
    trip = normalizeTrip(request.data, owner.uid, before);
  } catch (error) {
    throw new HttpsError("invalid-argument", error.message);
  }
  await validatePhotos(trip, before);
  await validateClips(bucket(), trip, before);
  const reservation = db().doc(`tripOwners/${trip.id}`);
  const mutationHash = crypto.createHash("sha256").update(JSON.stringify(trip)).digest("hex");
  await db().runTransaction(async (tx) => {
    const previous = await tx.get(ref);
    const reserved = await tx.get(reservation);
    if (reserved.exists && reserved.get("uid") !== owner.uid) {
      throw new HttpsError("already-exists", "새로운 여행으로 다시 시도해주세요.");
    }
    if (reserved.exists && reserved.get("deleted")) {
      throw new HttpsError("not-found", "삭제한 여행이에요. 새로운 기록을 만들어주세요.");
    }
    if (reserved.get("reelJobId") && !previous.exists) {
      throw new HttpsError("failed-precondition", "여행 영상을 준비하고 있어요.");
    }
    const old = previous.data() || {};
    if (old.lastMutationId === mutationId && old.lastMutationHash === mutationHash) return;
    if (previous.exists && (request.data.revision !== old.revision || before.revision !== old.revision)) {
      throw new HttpsError("aborted", "다른 기기에서 변경됐어요. 여행을 다시 열어주세요.");
    }
    const published = old.visibility === "public" && !old.isHidden;
    const publishFields = retainedPublicationFields(trip, old);
    // Never recycle the URL for a deleted clip, even after orphan cleanup.
    const activeIds = new Set(trip.stops.map((s) => s.clipId).filter(Boolean));
    const retired = (old.stops || []).map((s) => s.clipId).filter((clipId) => clipId && !activeIds.has(clipId));
    if (!reserved.exists) {
      tx.create(reservation, {uid: owner.uid, retiredClipIds: retired});
    } else {
      if ((reserved.get("retiredClipIds") || []).some((clipId) => activeIds.has(clipId))) throw reusedClip();
      if (retired.length) tx.update(reservation, {retiredClipIds: FieldValue.arrayUnion(...retired)});
    }
    tx.set(ref, {...trip, visibility: old.visibility || "private",
      publishFields, isHidden: !!old.isHidden,
      // This is a completed private export, independent of later trip edits.
      ...savedReelFields(old),
      ...(old.publishedAt ? {publishedAt: old.publishedAt} : {}),
      revision: (old.revision || 0) + 1,
      lastMutationId: mutationId, lastMutationHash: mutationHash,
      createdAt: old.createdAt || stamp(), updatedAt: stamp()});
    if (published) {
      tx.set(publicRef(trip.id), {
        ...publicProjection(trip, publishFields, owner.profile),
        publishedAt: old.publishedAt || stamp(), updatedAt: stamp(),
      });
    }
  });
  return {id: trip.id};
});

exports.setTripVisibility = onCall({region}, async (request) => {
  const owner = await user(request);
  const {tripId, visibility, fields, revision} = request.data || {};
  if (!validId(tripId) || !["public", "private"].includes(visibility)) {
    throw new HttpsError("invalid-argument", "공개 설정을 확인해주세요.");
  }
  await db().runTransaction(async (tx) => {
    const ref = tripRef(owner.uid, tripId);
    const snapshot = await tx.get(ref);
    if (!snapshot.exists) throw notFound();
    const trip = snapshot.data();
    if (visibility === "public" && revision != null && revision !== trip.revision) {
      throw new HttpsError("aborted", "여행이 변경됐어요. 공개할 내용을 다시 확인해주세요.");
    }
    if (trip.isHidden && visibility === "public") {
      throw new HttpsError("permission-denied", "관리자가 숨긴 여행은 공개할 수 없어요.");
    }
    const safeFields = publicationFields(trip, fields);
    const publishedAt = trip.publishedAt || stamp();
    tx.update(ref, {visibility, publishFields: safeFields, publishedAt,
      revision: (trip.revision || 0) + 1, updatedAt: stamp()});
    if (visibility === "public") {
      tx.set(publicRef(tripId), {...publicProjection(trip, safeFields, owner.profile),
        publishedAt, updatedAt: stamp()});
    } else {
      tx.delete(publicRef(tripId));
    }
  });
  return {visibility};
});

exports.deleteTrip = onCall({region}, async (request) => {
  const owner = await user(request);
  const id = request.data && request.data.tripId;
  if (!validId(id)) throw notFound();
  const temporaryGeneration = await db().runTransaction(async (tx) => {
    const ref = tripRef(owner.uid, id);
    const own = await tx.get(ref);
    if (!own.exists) return;
    tx.delete(ref);
    tx.delete(publicRef(id));
    tx.set(db().doc(`tripOwners/${id}`), {uid: owner.uid, deleted: true});
    if (usesTempBucket(own.data())) return own.get("reelGeneration");
  });
  // Deletion is already committed; orphan cleanup can retry physical file removal.
  if (temporaryGeneration) {
    await admin.storage().bucket(TEMP_REEL_BUCKET).file(reelPath(owner.uid, id))
        .delete({ignoreNotFound: true, ifGenerationMatch: temporaryGeneration})
        .catch(() => console.warn("Temporary video cleanup deferred"));
  }
  for (const folder of ["tripPhotos", "tripMedia"]) {
    await bucket().deleteFiles({prefix: `${folder}/${owner.uid}/${id}/`})
        .catch(() => console.warn("Trip media cleanup deferred"));
  }
  return {deleted: true};
});

exports.reportTrip = onCall({region}, async (request) => {
  const owner = await user(request);
  const id = request.data && request.data.tripId;
  if (!validId(id)) throw notFound();
  const trip = await publicRef(id).get();
  if (!trip.exists || trip.get("isHidden")) throw notFound();
  const reportId = `${id}_${owner.uid}`;
  const ref = db().doc(`reports/trips/trips/${reportId}`);
  const userPath = `users/${owner.uid}/reports/trip_${id}`;
  const record = {type: "trip", targetId: id, title: trip.get("title"),
    detailPath: `publicTrips/${id}`, reporterUid: owner.uid,
    authorUid: trip.get("uid"), userReportPath: userPath,
    reason: String(request.data.reason || "부적절한 여행 기록").slice(0, 500),
    status: "pending", reportedAt: stamp(), updatedAt: stamp()};
  await db().runTransaction(async (tx) => {
    const old = await tx.get(ref);
    if (old.exists) return;
    tx.create(ref, record);
    tx.set(db().doc(userPath), record);
  });
  return {reported: true};
});

exports.moderateTrip = onCall({region}, async (request) => {
  await user(request);
  // Existing profile documents are client-writable. Only server-issued claims
  // can authorize moderation of the new private feature.
  const claims = request.auth.token;
  if (claims.admin !== true && !(Array.isArray(claims.roles) &&
      claims.roles.some((role) => ["admin", "owner"].includes(role)))) {
    throw new HttpsError("permission-denied", "관리자만 처리할 수 있어요.");
  }
  const id = request.data && request.data.tripId;
  if (!validId(id)) throw notFound();
  await db().runTransaction(async (tx) => {
    const snapshot = await tx.get(publicRef(id));
    if (!snapshot.exists) {
      const reserved = await tx.get(db().doc(`tripOwners/${id}`));
      if (reserved.exists) {
        const previous = await tx.get(tripRef(reserved.get("uid"), id));
        if (previous.exists && previous.get("isHidden")) return;
      }
      throw notFound();
    }
    tx.update(tripRef(snapshot.get("uid"), id),
        {isHidden: true, visibility: "private", revision: FieldValue.increment(1), updatedAt: stamp()});
    tx.delete(publicRef(id));
  });
  return {hidden: true};
});

function mediaUnavailable(res) {
  if (res.destroyed || res.headersSent) {
    res.destroy(); return;
  }
  res.removeHeader("Content-Range");
  res.removeHeader("Content-Length");
  res.removeHeader("Content-Type");
  res.sendStatus(404);
}

// A rendered reel can include private photos even when the trip is public.
// Never use publicTrips or a URL token as an alternate authorization path.
exports.tripReel = onRequest({region, cors: true, memory: "512MiB", concurrency: 4}, async (req, res) => {
  res.set("Cache-Control", "private, no-store");
  res.set("X-Content-Type-Options", "nosniff");
  const {tripId} = req.query;
  const bearer = /^Bearer (\S+)$/i.exec(req.get("Authorization") || "");
  if (!["GET", "HEAD"].includes(req.method) || !validId(tripId) || !bearer) {
    res.sendStatus(404); return;
  }
  try {
    const {uid} = await admin.auth().verifyIdToken(bearer[1]);
    const trip = (await tripRef(uid, tripId).get()).data();
    if (!trip || trip.uid !== uid || trip.id !== tripId || !canReadReel(trip)) {
      res.sendStatus(404); return;
    }
    const options = trip.reelGeneration ? {generation: trip.reelGeneration} : {};
    await sendClip(req, res, reelBucket(trip).file(reelPath(uid, tripId), options));
  } catch (_) {
    mediaUnavailable(res);
  }
});

// Recheck access for every photo, video range, and HEAD request.
exports.tripMedia = onRequest({region, cors: true, memory: "512MiB", concurrency: 4}, async (req, res) => {
  res.set("Cache-Control", "private, no-store");
  res.set("X-Content-Type-Options", "nosniff");
  const {tripId, photoId, variant} = req.query;
  if (!["GET", "HEAD"].includes(req.method) || !validId(tripId) || !validId(photoId) ||
    !["thumb", "full", "clip"].includes(variant)) {
    res.sendStatus(404); return;
  }
  let trip;
  try {
    const token = (req.get("Authorization") || "").replace(/^Bearer /, "");
    if (token) {
      try {
        const auth = await admin.auth().verifyIdToken(token);
        const own = await tripRef(auth.uid, tripId).get();
        if (own.exists) trip = {...own.data(), isHidden: false};
      } catch (_) {/* Public access still requires a current publication. */}
    }
    if (!trip) trip = (await publicRef(tripId).get()).data();
    if (variant === "clip") {
      if (!canReadClip(trip, photoId)) {
        res.sendStatus(404); return;
      }
      const file = bucket().file(`tripMedia/${trip.uid}/${tripId}/${photoId}/clip.mp4`);
      await sendClip(req, res, file);
      return;
    }
    if (!canReadPhoto(trip, photoId)) {
      res.sendStatus(404); return;
    }
    const file = bucket().file(`tripMedia/${trip.uid}/${tripId}/${photoId}/${variant}.jpg`);
    const [bytes] = await file.download();
    res.type("image/jpeg").send(bytes);
  } catch (_) {
    mediaUnavailable(res);
  }
});

const escape = (value) => String(value || "").replace(/[&<>"']/g,
    (character) => ({"&": "&amp;", "<": "&lt;", ">": "&gt;",
      "\"": "&quot;", "'": "&#39;"}[character]));

exports.publicTripPage = onRequest({region}, async (req, res) => {
  res.set("Cache-Control", "private, no-store");
  const id = req.path.split("/").filter(Boolean).pop();
  if (!validId(id)) {
    res.status(404).send("여행을 찾을 수 없어요."); return;
  }
  const snapshot = await publicRef(id).get();
  const trip = snapshot.data();
  if (!trip || trip.isHidden) {
    res.status(404).send("공개되지 않았거나 삭제된 여행이에요."); return;
  }
  const mediaRoot = `https://${region}-${process.env.GCLOUD_PROJECT}.cloudfunctions.net/tripMedia`;
  const image = trip.photos[0] ? `${mediaRoot}?tripId=${id}&photoId=${trip.photos[0].id}&variant=thumb` : "";
  // The fixed SPA shell is bundled from the web build, never fetched from a user URL.
  const fs = require("fs");
  const path = require("path");
  const shellPath = path.join(__dirname, "web-shell.html");
  if (!fs.existsSync(shellPath)) {
    res.status(503).send("공유 페이지를 준비하고 있어요."); return;
  }
  const head = `<title>${escape(trip.title)} · 마일캐치</title>` +
    `<meta property="og:title" content="${escape(trip.title)}">` +
    `<meta property="og:description" content="${escape(trip.authorName)}님의 여행 · 당신의 여행을 남겨주세요">` +
    `<meta property="og:image" content="${escape(image)}">` +
    `<meta property="og:url" content="https://milecatch.com/trips/${id}">` +
    `<link rel="canonical" href="https://milecatch.com/trips/${id}">`;
  const shell = fs.readFileSync(shellPath, "utf8").replace(/<title>[\s\S]*?<\/title>/, "")
      .replace(/<meta[^>]+(?:property|name)=["'](?:og:|twitter:)[^>]*>/gi, "")
      .replace(/<link[^>]+rel=["']canonical["'][^>]*>/gi, "");
  res.type("html").send(shell.replace("</head>", `${head}</head>`));
});

// Task queues are private by default. Preserve the project's existing IAM
// bindings for authenticated dispatch, without assigning public invocation.
exports.expireTripReel = onTaskDispatched({region,
  retryConfig: {maxAttempts: 6, minBackoffSeconds: 15},
  rateLimits: {maxConcurrentDispatches: 4}}, (request) => expireReel(db(), reelBucket, request.data));

// Failed uploads and replaced media become unreachable immediately and are reclaimed later.
exports.cleanupTripPhotos = onSchedule({region, schedule: "every 24 hours",
  timeoutSeconds: 540}, async () => {
  await require("./reelJobs").cleanupJobs(db()).catch(() => console.warn("Reel job cleanup deferred"));
  const staged = await bucket().getFiles({prefix: "tripPhotos/"});
  const stored = await bucket().getFiles({prefix: "tripMedia/"});
  const files = [...staged[0], ...stored[0]];
  const cutoff = Date.now() - 24 * 60 * 60 * 1000;
  const trips = new Map();
  for (const file of files) {
    if (Date.parse(file.metadata.timeCreated) > cutoff) continue;
    const [, uid, id, mediaId, variant] = file.name.split("/");
    if (!validId(uid) || !validId(id)) continue;
    const key = `${uid}/${id}`;
    if (!trips.has(key)) {
      const snapshot = await tripRef(uid, id).get();
      trips.set(key, {trip: snapshot.data(), ref: snapshot.ref, updateTime: snapshot.updateTime});
    }
    const entry = trips.get(key);
    if (file.name === reelPath(uid, id)) {
      await cleanupReel(file, entry);
      continue;
    }
    const {trip} = entry;
    let referenced = false;
    if (trip) {
      referenced = variant === "clip.mp4" ?
        trip.stops.some((stop) => stop.clipId === mediaId) :
        trip.photos.some((photo) => photo.id === mediaId);
    }
    if (file.name.startsWith("tripPhotos/") || !referenced) {
      await file.delete({ignoreNotFound: true});
    }
  }
});

exports.travelReelWorker = require("./reelBridge").travelReelWorker;
