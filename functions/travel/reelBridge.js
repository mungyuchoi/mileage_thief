/* eslint-disable require-jsdoc, max-len */
"use strict";
const {onRequest} = require("firebase-functions/v2/https");
const admin = require("firebase-admin");
const {CLIP_LIMIT} = require("./model");
const {claimJob, finishJob} = require("./reelJobs");
const {reserveFreeReel, publishFreeReel, cancelFreeReel} = require("./reelPublish");
const {scheduleExpiry, TEMP_REEL_BUCKET} = require("./reelExpiry");
const identity = "travel-reel-worker@mileagethief.iam.gserviceaccount.com";
const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;

// Private Cloud Run IAM invocation only. The dedicated renderer has no direct
// Firestore, storage, or task queue role. Never accept a uid from the worker.
function unpack(req) {
  const id = req.get("x-reel-id") || "";
  const action = req.get("x-reel-action");
  const length = Number(req.get("x-reel-header"));
  const raw = req.rawBody;
  if (req.method !== "POST" || !uuid.test(id) || req.get("content-type") !== "application/octet-stream" ||
      !["claim", "publish", "failed"].includes(action) || !Buffer.isBuffer(raw) ||
      !Number.isSafeInteger(length) || length < 2 || length > 65536 || raw.length < length ||
      raw.length - length > CLIP_LIMIT || (action !== "publish" && raw.length !== length)) return null;
  try {
    const header = JSON.parse(raw.toString("utf8", 0, length));
    if (!header || Array.isArray(header) || typeof header !== "object") return null;
    return {id, action, header, bytes: raw.subarray(length)};
  } catch (_) {
    return null;
  }
}

async function handle({db, bucket, schedule = scheduleExpiry}, {id, action, header, bytes}) {
  if (action === "claim") {
    const job = await claimJob(db, id);
    if (!job) return {};
    return {url: job.url};
  }
  const request = await db.doc("tripOwners/reelJobs/requests/" + id).get();
  const uid = request.get("uid");
  if (!uid || !["running", "done"].includes(request.get("state")) ||
      request.get("reapAtMs") <= Date.now()) return {ready: false};
  const context = {db, bucket, uid, id};
  if (action === "failed") {
    await cancelFreeReel(context);
    await finishJob(db, id, {state: "failed", message: header.message});
    return {};
  }
  const reserved = await reserveFreeReel(context);
  const result = reserved.reused ? reserved : await publishFreeReel({...context, plan: header.plan, bytes});
  await schedule(uid, result);
  await finishJob(db, id, {state: "done", reelExpiresAtMs: result.reelExpiresAtMs});
  return {ready: true};
}

const travelReelWorker = onRequest({
  region: "asia-northeast3", invoker: [identity], timeoutSeconds: 90, cors: false,
  memory: "512MiB", maxInstances: 5, concurrency: 2,
}, async (req, res) => {
  res.set("Cache-Control", "private, no-store");
  const command = unpack(req);
  if (!command) {
    res.status(400).end();
    return;
  }
  try {
    res.json(await handle({db: admin.firestore(), bucket: admin.storage().bucket(TEMP_REEL_BUCKET)}, command));
  } catch (error) {
    const code = String(error.code || "");
    console.error("travel-reel bridge", command.action, /^[a-z0-9/-]{1,60}$/i.test(code) ? code : "internal");
    res.status(503).end();
  }
});
module.exports = {travelReelWorker, unpack, handle};
