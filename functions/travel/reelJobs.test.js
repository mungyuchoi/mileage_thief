/* eslint-disable require-jsdoc, max-len */
"use strict";
const {test, before, after} = require("node:test");
const assert = require("node:assert/strict");
const admin = require("firebase-admin");
const {requestReel, claimJob, finishJob, cleanupJobs} = require("./reelJobs");
const {freeReelFields} = require("./reelExpiry");
let db;
let callable;
const url = "https://photos.app.goo.gl/TestAlbum";
const owner = (uid) => db.doc("tripOwners/reelJobs/accounts/" + uid);
const request = (id) => db.doc("tripOwners/reelJobs/requests/" + id);
const trip = (uid, id) => db.doc("users/" + uid + "/trips/" + id);
const profile = (uid) => db.doc("users/" + uid);
const start = (uid, link = url, dispatch = async () => {}) => requestReel({db, uid, data: {url: link}, dispatch});
const status = (uid) => callable.run({auth: {uid}, data: {action: "status"}});
before(() => {
  if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("Requires Firestore emulator");
  admin.initializeApp({projectId: "demo-milecatch-travel"});
  db = admin.firestore();
  callable = require("./index").createTravelReel;
});
after(async () => {
  await admin.app().delete();
});

test("reel requests require a signed-in registered account and a valid Google album link", async () => {
  const uid = "queueAuth";
  const auth = {uid, token: {firebase: {sign_in_provider: "anonymous"}}};
  await assert.rejects(callable.run({data: {url}}), {code: "unauthenticated"});
  await assert.rejects(callable.run({auth, data: {url}}), {code: "unauthenticated"});
  await assert.rejects(start(uid), {code: "permission-denied"});
  await profile(uid).set({isBanned: true});
  await assert.rejects(start(uid), {code: "permission-denied"});
  await profile(uid).set({});
  await assert.rejects(callable.run({auth: {uid}, data: {url: "https://example.com/secret"}}),
      (e) => e.code === "invalid-argument" && !e.message.includes("secret"));
  assert.deepEqual(await status(uid), {state: "idle"});
});

test("one concurrent dispatch and one claim, scoped status, no link in arguments, failure or history", async () => {
  const uid = "queueOwner";
  await profile(uid).set({});
  await profile("queueOther").set({});
  const sent = [];
  const dispatch = async (...args) => sent.push(args);
  const [one, two] = await Promise.all([start(uid, url, dispatch), start(uid, url + "?utm=foo", dispatch)]);
  assert.deepEqual(one, two);
  const id = one.id;
  assert.match(id, /^[\da-f-]{36}$/);
  assert.deepEqual(sent, [[id]]);
  assert.deepEqual(one, {state: "queued", id});
  assert.deepEqual(await status(uid), one);
  assert.deepEqual(await callable.run({auth: {uid: "queueOther"}, data: {action: "status", uid, id}}), {state: "idle"});
  assert.equal((await request(id).get()).get("url"), url);
  assert.equal(JSON.stringify((await owner(uid).get()).data()).includes("TestAlbum"), false);
  await assert.rejects(start(uid, url + "another"), {code: "already-exists"});
  const claims = await Promise.all([claimJob(db, id), claimJob(db, id)]);
  assert.deepEqual(claims.filter(Boolean), [{uid, url}]);
  assert.equal((await request(id).get()).get("url"), undefined);
  assert.deepEqual(await status(uid), {state: "running", id});
  assert.deepEqual(await start(uid), {state: "running", id});
  await finishJob(db, id, {state: "failed", message: "fetch failed: " + url});
  assert.equal((await status(uid)).state, "failed");
  assert.equal(JSON.stringify((await request(id).get()).data()).includes("TestAlbum"), false);
  assert.equal(await claimJob(db, id), null);
});

test("published reel overrides missing or failed completion, dedupe across albums stops after expiry/deletion", async () => {
  const uid = "queueReady";
  await profile(uid).set({});
  const {id} = await start(uid);
  await claimJob(db, id);
  const fields = freeReelFields("123456789");
  await trip(uid, id).set({uid, id, ...fields});
  const done = {state: "done", id, reelExpiresAtMs: fields.reelExpiresAtMs};
  assert.deepEqual(await status(uid), done);
  await finishJob(db, id, {state: "failed", message: "postprocessing error"});
  assert.deepEqual(await status(uid), done);
  const next = await start(uid, url + "B");
  await claimJob(db, next.id);
  await finishJob(db, next.id, {state: "done", reelExpiresAtMs: fields.reelExpiresAtMs});
  assert.equal((await status(uid)).state, "failed");
  assert.deepEqual(await start(uid, url, assert.fail), done);
  assert.deepEqual(await status(uid), done);
  await trip(uid, id).update({reelExpiresAtMs: Date.now() - 1});
  assert.deepEqual(await status(uid), {state: "idle"});
  const again = await start(uid);
  assert.notEqual(again.id, id);
  await claimJob(db, again.id);
  await trip(uid, again.id).set({uid, id: again.id, ...fields});
  await finishJob(db, again.id, {state: "done"});
  await trip(uid, again.id).delete();
  assert.deepEqual(await status(uid), {state: "idle"});
});

test("failed dispatch refunds a start, claimed failures count toward rolling quota, stale URLs are scrubbed", async () => {
  const uid = "queueQuota";
  await profile(uid).set({});
  const lost = await start(uid, url, async () => {
    throw new Error(url);
  });
  assert.equal(lost.state, "failed");
  assert.equal(JSON.stringify(lost).includes(url), false);
  assert.equal((await request(lost.id).get()).get("url"), undefined);
  assert.equal((await owner(uid).get()).get("history").length, 0);
  assert.equal(await claimJob(db, lost.id), null);
  const claimed = await start(uid, url, async (id) => {
    await claimJob(db, id);
    throw new Error("timeout after dispatch");
  });
  assert.equal(claimed.state, "running");
  const message = "선택한 사진에서 위치 정보를 찾지 못했어요.";
  await finishJob(db, claimed.id, {state: "failed", message});
  assert.deepEqual(await status(uid), {id: claimed.id, state: "failed", message});
  const late = await start(uid);
  await request(late.id).update({reapAtMs: 1});
  assert.equal((await status(uid)).state, "failed");
  assert.equal((await request(late.id).get()).get("url"), undefined);
  const unsent = await start(uid);
  await request(unsent.id).update({reapAtMs: 1});
  await cleanupJobs(db);
  assert.equal((await request(unsent.id).get()).exists, false);
  await assert.rejects(start(uid), {code: "resource-exhausted"});
  const history = (await owner(uid).get()).get("history");
  history[0].at -= 86400001;
  await owner(uid).update({history});
  assert.equal((await start(uid)).state, "queued");
  assert.equal((await owner(uid).get()).get("history").length, 4);
});

test("unclaimed requests after ban, timeout or supersession cannot start the worker", async () => {
  for (const reason of ["ban", "timeout", "supersession"]) {
    const uid = "queueReject" + reason;
    await profile(uid).set({});
    const {id} = await start(uid);
    if (reason === "ban") await profile(uid).update({isBanned: true});
    if (reason === "timeout") await request(id).update({reapAtMs: 0});
    if (reason === "supersession") await owner(uid).update({latest: "replacement"});
    assert.equal(await claimJob(db, id), null);
    assert.equal((await request(id).get()).get("url"), undefined);
  }
});
