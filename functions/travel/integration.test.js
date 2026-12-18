/* eslint-disable require-jsdoc, max-len */
const {test, before, after} = require("node:test");
const assert = require("node:assert/strict");
const admin = require("firebase-admin");
let travel;
const auth = (uid) => ({uid, token: {uid}});
const data = (id, other = {}) => ({id, mutationId: `save-${id}`, revision: 0, precision: "year", year: 2025,
  stops: [{id: "ch", countryId: "ch", countryName: "스위스", name: "스위스", lat: 46.7, lng: 7.4}], photos: [], memo: "private", ...other});
const own = (id) => admin.firestore().doc(`users/alice/trips/${id}`);
const pub = (id) => admin.firestore().doc(`publicTrips/${id}`);
before(() => {
  if (!process.env.FIRESTORE_EMULATOR_HOST || !process.env.FIREBASE_STORAGE_EMULATOR_HOST) throw new Error("Local emulators required");
  admin.initializeApp({projectId: "demo-milecatch-travel"});
  travel = require("./index");
});
after(async () => {
  await admin.app().delete();
});
test("claiming a handle atomically reserves both directions, including concurrent claims", async () => {
  const claim = (uid, handle) => travel.claimTravelHandle.run({auth: uid ? auth(uid) : null, data: {handle}});
  await assert.rejects(claim(null, "vory"), {code: "unauthenticated"});
  await assert.rejects(claim("alice", "admin"), {code: "invalid-argument"});
  const results = await Promise.allSettled([claim("alice", "Vory"), claim("bob", "vory")]);
  assert.equal(results.filter((r) => r.status === "fulfilled").length, 1);
  assert.equal(results.find((r) => r.status === "rejected").reason.code, "already-exists");
  const owner = results.find((r) => r.status === "fulfilled").value;
  assert.equal(owner.handle, "vory");
  assert.deepEqual(await claim(owner.uid, "VORY"), owner);
  await assert.rejects(claim(owner.uid, "othername"), {code: "failed-precondition"});
  assert.deepEqual((await admin.firestore().doc("travelHandles/vory").get()).data(), owner);
  assert.deepEqual((await admin.firestore().doc(`travelProfiles/${owner.uid}`).get()).data(), owner);
});

test("legacy edits retain a timeline; changing a path or video revokes its publication", async () => {
  const id = "camper";
  const stop = data(id).stops[0];
  const route = [{lat: stop.lat, lng: stop.lng}, {lat: 47.1, lng: 8.1}];
  const videoUrl = "https://www.youtube.com/watch?v=dQw4w9WgXcQ";
  const save = (revision, extra) => travel.saveTrip.run({auth: auth("alice"),
    data: data(id, {revision, mutationId: `edit-${revision}`, ...extra})});
  await save(0, {route, stops: [{...stop, routeIndex: 0, videoUrl}]});
  assert.equal((await own(id).get()).get("visibility"), "private");
  assert.equal((await pub(id).get()).exists, false);
  await assert.rejects(travel.setTripVisibility.run({auth: auth("alice"), data: {tripId: id,
    revision: 0, visibility: "public", fields: ["route", "video:ch"]}}), {code: "aborted"});
  assert.equal((await pub(id).get()).exists, false);
  await travel.setTripVisibility.run({auth: auth("alice"), data: {tripId: id,
    revision: 1, visibility: "public", fields: ["route", "video:ch", "video:absent", "untrusted", "memo"]}});
  await save(2, {title: "Legacy title edit"});
  const updated = (await pub(id).get()).data();
  assert.deepEqual(updated.route, route);
  assert.equal(updated.stops[0].routeIndex, 0);
  assert.equal(updated.stops[0].videoUrl, videoUrl);
  await save(3, {route: [...route, {lat: 47.2, lng: 8.2}], stops: [{...stop, routeIndex: 0,
    videoUrl: "https://www.instagram.com/reel/Video123/"}]});
  const edited = (await pub(id).get()).data();
  assert.equal("route" in edited, false);
  assert.equal("routeIndex" in edited.stops[0], false);
  assert.equal("videoUrl" in edited.stops[0], false);
  assert.deepEqual((await own(id).get()).get("publishFields"), ["memo"]);
  await save(4, {route: [], stops: [{...stop, routeIndex: null, videoUrl: null}]});
  const cleared = (await own(id).get()).data();
  assert.deepEqual(cleared.route, []);
  assert.equal("videoUrl" in cleared.stops[0], false);
  assert.equal("routeIndex" in cleared.stops[0], false);
});

test("a maximum-size route persists in one journey with no raw timestamps", async () => {
  const route = Array.from({length: 6000}, (_, i) => ({lat: 46 + i / 100000, lng: 8, timestamp: "private"}));
  const id = "longroute";
  await travel.saveTrip.run({auth: auth("alice"), data: data(id, {route})});
  const saved = (await own(id).get()).get("route");
  assert.equal(saved.length, 6000);
  assert.deepEqual(saved[0], {lat: 46, lng: 8});
});

test("media claiming JPEG MIME must also contain JPEG markers", async () => {
  const file = admin.storage().bucket("mileagethief.firebasestorage.app").file("tripPhotos/alice/invalid/photo/full.jpg");
  await file.save(Buffer.from("invalid"), {resumable: false, metadata: {contentType: "image/jpeg"}});
  await assert.rejects(travel.saveTrip.run({auth: auth("alice"), data: data("invalid", {photos: [{id: "photo"}]})}),
      {code: "invalid-argument"});
  assert.equal((await own("invalid").get()).exists, false);
});
test("callable save retries are idempotent and stale writes are rejected", async () => {
  const request = {auth: auth("alice"), data: data("retry")};
  await Promise.all([travel.saveTrip.run(request), travel.saveTrip.run(request)]);
  assert.equal((await own("retry").get()).get("revision"), 1);
  await assert.rejects(travel.saveTrip.run({...request, data: {...request.data, mutationId: "different", memo: "changed"}}), {code: "aborted"});
  await assert.rejects(travel.saveTrip.run({auth: auth("bob"), data: data("retry")}), {code: "already-exists"});
});
test("publication never copies private fields and unpublishing removes projection", async () => {
  await travel.saveTrip.run({auth: auth("alice"), data: data("privacy")});
  await travel.setTripVisibility.run({auth: auth("alice"), data: {tripId: "privacy", visibility: "public", fields: []}});
  assert.equal((await pub("privacy").get()).get("memo"), undefined);
  const firstPublished = (await pub("privacy").get()).get("publishedAt").toMillis();
  await travel.saveTrip.run({auth: auth("alice"), data: data("privacy", {mutationId: "edit-privacy", revision: 2, title: "Updated title"})});
  assert.equal((await own("privacy").get()).get("publishedAt").toMillis(), firstPublished);
  assert.equal((await pub("privacy").get()).get("publishedAt").toMillis(), firstPublished);
  await travel.setTripVisibility.run({auth: auth("alice"), data: {tripId: "privacy", visibility: "private", fields: []}});
  assert.equal((await pub("privacy").get()).exists, false);
  await assert.rejects(travel.setTripVisibility.run({auth: auth("bob"), data: {tripId: "privacy", visibility: "public"}}), {code: "not-found"});
});
test("deleting a foreign ID does not delete its publication; delayed save cannot resurrect a deleted trip", async () => {
  const request = {auth: auth("alice"), data: data("delete")};
  await travel.saveTrip.run(request);
  await travel.setTripVisibility.run({auth: auth("alice"), data: {tripId: "delete", visibility: "public", fields: []}});
  await travel.deleteTrip.run({auth: auth("bob"), data: {tripId: "delete"}});
  assert.equal((await pub("delete").get()).exists, true);
  await travel.deleteTrip.run({auth: auth("alice"), data: {tripId: "delete"}});
  assert.equal((await pub("delete").get()).exists, false);
  await assert.rejects(travel.saveTrip.run(request), {code: "not-found"});
});
test("reports deduplicate and claim-authorized moderation revokes publication", async () => {
  await travel.saveTrip.run({auth: auth("alice"), data: data("report")});
  await travel.setTripVisibility.run({auth: auth("alice"), data: {tripId: "report", visibility: "public", fields: []}});
  const request = {auth: auth("bob"), data: {tripId: "report", reason: "신고"}};
  await Promise.all([travel.reportTrip.run(request), travel.reportTrip.run(request)]);
  assert.equal((await admin.firestore().collection("reports/trips/trips").where("targetId", "==", "report").get()).size, 1);
  await admin.firestore().doc("users/bob").set({roles: ["admin"]});
  await assert.rejects(travel.moderateTrip.run(request), {code: "permission-denied"});
  await travel.moderateTrip.run({...request, auth: {uid: "moderator", token: {admin: true}}});
  assert.equal((await pub("report").get()).exists, false);
  assert.equal((await own("report").get()).get("isHidden"), true);
  await travel.moderateTrip.run({...request, auth: {uid: "moderator", token: {admin: true}}});
  await assert.rejects(travel.setTripVisibility.run({auth: auth("alice"), data: {tripId: "report", visibility: "public"}}), {code: "permission-denied"});
});

test("media gateway revokes anonymous photo access immediately and strips download tokens", async () => {
  const bucket = admin.storage().bucket("mileagethief.firebasestorage.app");
  for (const variant of ["thumb", "full"]) {
    await bucket.file(`tripPhotos/alice/media/photo/${variant}.jpg`).save(Buffer.from([255, 216, 255, 217]),
        {resumable: false, metadata: {contentType: "image/jpeg", metadata: {firebaseStorageDownloadTokens: "must-be-removed"}}});
  }
  await travel.saveTrip.run({auth: auth("alice"), data: data("media", {photos: [{id: "photo"}]})});
  await travel.saveTrip.run({auth: auth("alice"), data: data("media",
      {mutationId: "assign", revision: 1, photos: [{id: "photo", stopId: "ch"}]})});
  assert.equal((await own("media").get()).get("photos")[0].stopId, "ch");
  const [metadata] = await bucket.file("tripMedia/alice/media/photo/full.jpg").getMetadata();
  assert.equal(metadata.metadata && metadata.metadata.firebaseStorageDownloadTokens, undefined);
  assert.equal((await bucket.file("tripPhotos/alice/media/photo/full.jpg").exists())[0], false);
  const express = require("express");
  const app = express(); app.get("/media", travel.tripMedia);
  const server = await new Promise((resolve) => {
    const s = app.listen(0, "127.0.0.1", () => resolve(s));
  });
  try {
    const url = `http://127.0.0.1:${server.address().port}/media?tripId=media&photoId=photo&variant=thumb`;
    assert.equal((await fetch(url)).status, 404);
    await travel.setTripVisibility.run({auth: auth("alice"), data: {tripId: "media", visibility: "public", fields: ["photo:photo"]}});
    const visible = await fetch(url);
    assert.equal(visible.status, 200);
    assert.match(visible.headers.get("cache-control"), /no-store/);
    await travel.setTripVisibility.run({auth: auth("alice"), data: {tripId: "media", visibility: "private", fields: []}});
    assert.equal((await fetch(url)).status, 404);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
});

function box(name, payload) {
  const header = Buffer.alloc(8);
  header.writeUInt32BE(payload.length + 8);
  header.write(name, 4);
  return Buffer.concat([header, payload]);
}

function clipBytes(length = 216, track = "vide") {
  const handler = box("hdlr", Buffer.concat([Buffer.alloc(8), Buffer.from(track)]));
  return Buffer.concat([box("ftyp", Buffer.from("isom0000mp42")), box("mdat", Buffer.alloc(length, 17)),
    box("moov", box("trak", box("mdia", handler)))]);
}

test("missing, mislabeled and audio-only clips cannot be saved", async () => {
  const bucket = admin.storage().bucket("mileagethief.firebasestorage.app");
  const trip = data("invalid-clip");
  trip.stops[0].clipId = "test";
  const save = () => travel.saveTrip.run({auth: auth("alice"), data: trip});
  const file = bucket.file("tripPhotos/alice/invalid-clip/test/clip.mp4");
  await assert.rejects(save, {code: "failed-precondition"});
  for (const [contentType, bytes] of [["video/quicktime", clipBytes()], ["video/mp4", Buffer.from("bad")],
    ["video/mp4", clipBytes(16, "soun")], ["video/mp4", clipBytes(0)]]) {
    await file.save(bytes, {resumable: false, metadata: {contentType}});
    await assert.rejects(save, {code: "invalid-argument"});
  }
  assert.equal((await own(trip.id).get()).exists, false);
  assert.equal((await bucket.file("tripMedia/alice/invalid-clip/test/clip.mp4").exists())[0], false);
});

test("private MP4 ranges, opt-in, immutable replacement and revocation survive cleanup", async (t) => {
  const bucket = admin.storage().bucket("mileagethief.firebasestorage.app");
  const file = (id, folder = "tripMedia") => bucket.file(`${folder}/alice/clips/${id}/clip.mp4`);
  const stage = (id, bytes) => file(id, "tripPhotos").save(bytes, {resumable: false,
    metadata: {contentType: "video/mp4", metadata: {firebaseStorageDownloadTokens: "never-copy"}}});
  const videoUrl = "https://www.youtube.com/watch?v=dQw4w9WgXcQ";
  const save = (revision, clipId) => travel.saveTrip.run({auth: auth("alice"),
    data: data("clips", {stops: [{...data("clips").stops[0], videoUrl, clipId}],
      revision, mutationId: `clip-save-${revision}`})});
  const publish = (fields, visibility = "public") => travel.setTripVisibility.run({auth: auth("alice"),
    data: {tripId: "clips", visibility, fields}});
  const bytes = clipBytes();
  await stage("first", bytes);
  await save(0, "first");
  await save(0, "first");
  assert.equal((await file("first", "tripPhotos").exists())[0], false);
  const [metadata] = await file("first").getMetadata();
  assert.equal(metadata.metadata.firebaseStorageDownloadTokens, undefined);
  assert.match(metadata.cacheControl, /no-store/);
  t.mock.method(admin.auth(), "verifyIdToken", async (token) => {
    if (!["alice", "bob"].includes(token)) throw new Error("invalid");
    return {uid: token};
  });
  const app = require("express")();
  app.get("/media", travel.tripMedia);
  const server = await new Promise((resolve) => {
    const s = app.listen(0, "127.0.0.1", () => resolve(s));
  });
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const get = (id, range, uid, method = "GET") =>
    fetch(`http://127.0.0.1:${server.address().port}/media?tripId=clips&photoId=${id}&variant=clip`,
        {method, headers: {...(uid && {Authorization: "Bearer " + uid}), ...(range && {Range: range})}});
  for (const uid of [null, "bob", "bad-token"]) {
    assert.equal((await get("first", "bytes=0-1", uid)).status, 404);
  }
  const head = await get("first", null, "alice", "HEAD");
  assert.equal(head.status, 200);
  assert.equal(head.headers.get("content-length"), String(bytes.length));
  assert.equal(head.headers.get("accept-ranges"), "bytes");
  assert.equal(head.headers.get("content-type"), "video/mp4");
  const partial = await get("first", "bytes=16-42", "alice");
  assert.equal(partial.status, 206);
  assert.equal(partial.headers.get("content-range"), `bytes 16-42/${bytes.length}`);
  assert.match(partial.headers.get("cache-control"), /no-store/);
  assert.deepEqual(Buffer.from(await partial.arrayBuffer()), bytes.subarray(16, 43));
  const rejectedRange = await get("first", "bytes=9999-", "alice");
  assert.equal(rejectedRange.status, 416);
  assert.equal(rejectedRange.headers.get("content-range"), `bytes */${bytes.length}`);
  await publish(["video:ch"]);
  assert.equal((await get("first")).status, 404);
  await publish(["video:ch", "clip:ch"]);
  const suffix = await get("first", "bytes=-5");
  assert.equal(suffix.status, 206);
  assert.deepEqual(Buffer.from(await suffix.arrayBuffer()), bytes.subarray(-5));
  await save(3, undefined);
  assert.equal((await pub("clips").get()).get("stops")[0].clipId, "first");
  await stage("first", clipBytes(426));
  await assert.rejects(save(4, "first"), {code: "failed-precondition"});
  assert.deepEqual(Buffer.from(await (await get("first")).arrayBuffer()), bytes);
  const large = clipBytes(10001000);
  await stage("second", large);
  await save(4, "second");
  const edited = (await pub("clips").get()).get("stops")[0];
  assert.equal(edited.videoUrl, videoUrl);
  assert.equal(edited.clipId, undefined);
  assert.equal((await get("first", null, "alice")).status, 404);
  assert.equal((await get("first")).status, 404);
  assert.equal((await get("second")).status, 404);
  const time = Date.now();
  const clock = t.mock.method(Date, "now", () => time + 25 * 60 * 60 * 1000);
  await travel.cleanupTripPhotos.run({});
  clock.mock.restore();
  assert.equal((await file("first").exists())[0], false);
  assert.equal((await file("second").exists())[0], true);
  await stage("first", bytes);
  await assert.rejects(save(5, "first"), {code: "failed-precondition"});
  await publish(["clip:ch"]);
  const complete = await get("second");
  assert.equal(complete.status, 200);
  assert.deepEqual(Buffer.from(await complete.arrayBuffer()), large);
  await publish([], "private");
  assert.equal((await get("second", "bytes=0-1")).status, 404);
  await publish(["clip:ch"]);
  await save(8, null);
  assert.equal((await get("second", "bytes=0-1", "alice")).status, 404);
  assert.equal((await get("second")).status, 404);
  await stage("third", bytes);
  await save(9, "third");
  await publish(["clip:ch"]);
  await travel.moderateTrip.run({auth: {uid: "moderator", token: {admin: true}}, data: {tripId: "clips"}});
  assert.equal((await get("third")).status, 404);
  assert.equal((await get("third", "bytes=0-1", "alice")).status, 206);
  await travel.deleteTrip.run({auth: auth("alice"), data: {tripId: "clips"}});
  assert.equal((await get("third", null, "alice")).status, 404);
  assert.equal((await file("third").exists())[0], false);
});
test("album import creates private trip once, allows withdrawal, reimport after deletion, cleans up failure", async () => {
  const {runImport} = require("./albumImport");
  const db = admin.firestore();
  const bucket = admin.storage().bucket("mileagethief.firebasestorage.app");
  const uid = "albumUser";
  const url = "https://photos.app.goo.gl/syntheticalbum";
  const opts = {db, bucket, uid, data: {url}};
  const status = () => runImport({...opts, data: {action: "status"}});
  assert.equal((await status()).state, "idle");
  await assert.rejects(travel.importTripAlbum.run({data: {url}}), {code: "unauthenticated"});
  await assert.rejects(travel.importTripAlbum.run({auth: auth(uid), data: {url: "https://example.com/"}}), {code: "invalid-argument"});
  let calls = 0;
  const jpeg = await require("sharp")({create: {width: 80, height: 60, channels: 3, background: "green"}}).jpeg().toBuffer();
  opts.source = async () => {
    calls++;
    assert.equal((await status()).state, "running");
    await assert.rejects(runImport(opts), {code: "already-exists"});
    return {title: "Album", id: "test-album", items: Array.from({length: 8}, (_, i) => ({
      id: "photo" + i, source: "secret-byte-url", time: Date.UTC(2025, 8, 27, 0, i), offset: 3600000}))};
  };
  opts.read = async () => jpeg;
  opts.gps = async () => ({lat: 46.7, lng: 7.4});
  const result = await runImport(opts);
  assert.equal(result.photos, 5);
  assert.equal(result.stops, 1);
  assert.equal(result.checked, 8);
  assert.equal((await status()).state, "done");
  const trip = (await db.doc("users/" + uid + "/trips/" + result.id).get()).data();
  assert.equal(trip.visibility, "private");
  assert.ok(trip.stops[0].visitTime);
  assert.ok(!JSON.stringify(trip).includes("secret-byte-url"));
  assert.equal((await pub(result.id).get()).exists, false);
  assert.equal((await runImport(opts)).id, result.id);
  assert.equal(calls, 1);
  const publish = (visibility) => travel.setTripVisibility.run({auth: auth(uid), data: {
    visibility, tripId: result.id, fields: visibility === "public" ? ["photo:" + trip.photos[0].id] : []}});
  await publish("public");
  const page = (await pub(result.id).get()).data();
  assert.equal(page.photos.length, 1);
  assert.ok(!JSON.stringify(page).includes("visitTime"));
  assert.ok(!JSON.stringify(page).includes("visitDate"));
  await publish("private");
  assert.equal((await pub(result.id).get()).exists, false);
  const del = (tripId) => travel.deleteTrip.run({auth: auth(uid), data: {tripId}});
  await del(result.id);
  assert.equal((await status()).state, "idle");
  await assert.rejects(runImport({...opts, gps: async () => null}), {code: "failed-precondition"});
  assert.equal((await status()).state, "failed");
  const fresh = await runImport(opts);
  assert.notEqual(fresh.id, result.id);
  await del(fresh.id);
});

test("rendered travel video is server-managed and remains owner-only on public trips", async (t) => {
  const id = "travel-reel";
  const owner = auth("alice");
  const file = admin.storage().bucket("mileagethief.firebasestorage.app")
      .file(`tripMedia/alice/${id}/reel/v1.mp4`);
  const bytes = clipBytes(8192);
  const save = (revision, reelReady) => travel.saveTrip.run({auth: owner, data: data(id, {
    revision, reelReady, title: "Edition " + revision, mutationId: "reel-" + revision,
  })});
  t.mock.method(admin.auth(), "verifyIdToken", async (token) => {
    if (token !== "alice" && token !== "bob") throw new Error("invalid");
    return {uid: token};
  });
  const app = require("express")();
  app.all("/reel", travel.tripReel);
  const server = await new Promise((resolve) => {
    const s = app.listen(0, "127.0.0.1", () => resolve(s));
  });
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const origin = "https://milecatch.com";
  const get = (token, options = {}) => fetch(`http://127.0.0.1:${server.address().port}/reel?tripId=${id}`, {
    method: options.method || "GET", headers: {Origin: origin, ...(token && {Authorization: "Bearer " + token}), ...options.headers},
  });
  await save(0, true);
  assert.equal((await own(id).get()).get("reelReady"), undefined);
  await file.save(bytes, {resumable: false, metadata: {contentType: "video/mp4", cacheControl: "private, no-store"}});
  assert.equal((await get("alice")).status, 404);
  await own(id).update({reelReady: true});
  const cors = await get(null, {method: "OPTIONS", headers: {"Access-Control-Request-Method": "GET",
    "Access-Control-Request-Headers": "authorization,range"}});
  assert.equal(cors.status, 204);
  assert.ok([origin, "*"].includes(cors.headers.get("access-control-allow-origin")));
  assert.match(cors.headers.get("access-control-allow-headers"), /authorization/i);
  assert.equal((await get("alice", {method: "POST"})).status, 404);
  assert.equal((await get(null, {headers: {Authorization: "alice"}})).status, 404);
  const head = await get("alice", {method: "HEAD"});
  assert.equal(head.status, 200);
  assert.equal(head.headers.get("content-type"), "video/mp4");
  assert.equal(head.headers.get("content-length"), String(bytes.length));
  assert.match(head.headers.get("cache-control"), /private, no-store/);
  assert.equal(head.headers.get("x-content-type-options"), "nosniff");
  await travel.setTripVisibility.run({auth: owner, data: {tripId: id, visibility: "public", fields: ["reelReady", "reel"]}});
  await save(2, false);
  assert.equal((await own(id).get()).get("reelReady"), true);
  assert.equal((await pub(id).get()).get("reelReady"), undefined);
  for (const token of [null, "bob", "invalid"]) {
    assert.equal((await get(token)).status, 404);
    assert.equal((await get(token, {method: "HEAD"})).status, 404);
    assert.equal((await get(token, {headers: {Range: "bytes=0-1"}})).status, 404);
  }
  const part = await get("alice", {headers: {Range: "bytes=11-28"}});
  assert.equal(part.status, 206);
  assert.deepEqual(Buffer.from(await part.arrayBuffer()), bytes.subarray(11, 29));
  const future = Date.now() + 25 * 60 * 60 * 1000;
  const clock = t.mock.method(Date, "now", () => future);
  await travel.cleanupTripPhotos.run({});
  clock.mock.restore();
  assert.deepEqual(Buffer.from(await (await get("alice")).arrayBuffer()), bytes);
  await travel.deleteTrip.run({auth: owner, data: {tripId: id}});
  assert.equal((await get("alice")).status, 404);
  assert.equal((await file.exists())[0], false);
});

test("free video cannot be renewed by a save, access stops at 72h and only this export is reclaimed", async (t) => {
  const {freeReelFields, reelPath} = require("./reelExpiry");
  const owner = auth("alice");
  const id = "free-travel-reel";
  const bucket = admin.storage().bucket("mileagethief.firebasestorage.app");
  const file = bucket.file(reelPath(owner.uid, id));
  const save = (revision) => travel.saveTrip.run({auth: owner, data: data(id, {
    revision, mutationId: "free-" + revision, photos: [{id: "reel"}],
    reelReady: true, reelGeneration: "98877", reelExpiresAtMs: Date.now() + 1000000000, reelStorage: "temporary",
  })});
  const jpg = Buffer.from([255, 216, 255, 217]);
  for (const variant of ["full", "thumb"]) {
    await bucket.file(`tripPhotos/alice/${id}/reel/${variant}.jpg`).save(jpg, {resumable: false,
      metadata: {contentType: "image/jpeg"}});
  }
  await save(0);
  assert.equal((await own(id).get()).get("reelExpiresAtMs"), undefined);
  assert.equal((await own(id).get()).get("reelStorage"), undefined);
  await file.save(clipBytes(), {resumable: false, metadata: {contentType: "video/mp4", cacheControl: "private, no-store"}});
  const fields = freeReelFields((await file.getMetadata())[0].generation);
  await own(id).update(fields);
  await travel.setTripVisibility.run({auth: owner, data: {tripId: id, visibility: "public", fields: ["reelExpiresAtMs"]}});
  await save(2);
  const saved = await own(id).get();
  const projection = await pub(id).get();
  assert.equal(saved.get("reelStorage"), undefined);
  for (const [key, value] of Object.entries(fields)) {
    assert.equal(saved.get(key), value);
    assert.equal(projection.get(key), undefined);
  }
  t.mock.method(admin.auth(), "verifyIdToken", async () => ({uid: owner.uid}));
  const app = require("express")();
  app.all("/reel", travel.tripReel);
  const server = await new Promise((resolve) => {
    const s = app.listen(0, "127.0.0.1", () => resolve(s));
  });
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const get = (method = "GET", partial = false) =>
    fetch(`http://127.0.0.1:${server.address().port}/reel?tripId=${id}`,
        {method, headers: {Authorization: "Bearer alice", ...(partial && {Range: "bytes=0-1"})}});
  let now = fields.reelExpiresAtMs - 1;
  const clock = t.mock.method(Date, "now", () => now);
  await travel.cleanupTripPhotos.run({});
  assert.equal((await get()).status, 200);
  now += 1;
  assert.equal((await get()).status, 404);
  assert.equal((await get("GET", true)).status, 404);
  assert.equal((await get("HEAD")).status, 404);
  assert.equal((await file.exists())[0], true);
  await travel.cleanupTripPhotos.run({});
  await travel.cleanupTripPhotos.run({});
  clock.mock.restore();
  assert.equal((await file.exists())[0], false);
  await save(3);
  assert.equal((await own(id).get()).get("reelReady"), false);
  assert.equal((await own(id).get()).get("reelExpiresAtMs"), fields.reelExpiresAtMs);
  assert.equal((await pub(id).get()).exists, true);
  for (const variant of ["full", "thumb"]) {
    assert.equal((await bucket.file(`tripMedia/alice/${id}/reel/${variant}.jpg`).exists())[0], true);
  }
});

test("trusted worker publishes one private MP4 and duplicate jobs never renew it", async (t) => {
  const {randomUUID} = require("node:crypto");
  const {reserveFreeReel, publishFreeReel, cancelFreeReel} = require("./reelPublish");
  const {reelPath, FREE_REEL_TTL_MS} = require("./reelExpiry");
  const uid = "reelOwner";
  const id = randomUUID();
  const db = admin.firestore();
  const bucket = admin.storage().bucket("mileagethief.firebasestorage.app");
  const plan = {title: "Road trip", startDate: "2025-10-02", endDate: "2025-10-04",
    stops: [{...data(id).stops[0], visitDate: "2025-10-02", candidates: [{source: "temporary URL"}]}]};
  const job = {db, bucket, uid, id, plan, bytes: clipBytes()};
  const file = bucket.file(reelPath(uid, id));
  const ref = db.doc(`users/${uid}/trips/${id}`);
  await db.doc("users/" + uid).set({isBanned: false});
  await db.doc("users/reelOther").set({isBanned: false});
  await assert.rejects(publishFreeReel(job));
  assert.deepEqual(await reserveFreeReel(job), {id, reused: false});
  await assert.rejects(reserveFreeReel({...job, uid: "reelOther"}));
  await assert.rejects(publishFreeReel({...job, uid: "reelOther"}));
  await assert.rejects(publishFreeReel({...job, bytes: Buffer.from("invalid")}));
  await assert.rejects(travel.saveTrip.run({auth: auth(uid), data: data(id)}), {code: "failed-precondition"});
  assert.equal((await file.exists())[0], false);
  const result = await publishFreeReel(job);
  const [info] = await file.getMetadata();
  const trip = (await ref.get()).data();
  assert.deepEqual(result, {id, reused: false, reelExpiresAtMs: Date.parse(info.timeCreated) + FREE_REEL_TTL_MS});
  assert.equal(trip.reelExpiresAtMs, result.reelExpiresAtMs);
  assert.equal(trip.reelGeneration, String(info.generation));
  assert.equal(trip.reelReady, true);
  assert.equal(trip.reelStorage, undefined);
  assert.equal(trip.visibility, "private");
  assert.equal((await pub(id).get()).exists, false);
  assert.deepEqual(trip.photos, []);
  assert.equal(trip.stops[0].visitDate, "2025-10-02");
  assert.ok(!JSON.stringify(trip).includes("temporary URL"));
  assert.equal(info.metadata.firebaseStorageDownloadTokens, undefined);
  assert.equal(info.cacheControl, "private, no-store");
  assert.equal((await bucket.getFiles({prefix: `tripMedia/${uid}/${id}/`}))[0].length, 1);
  const retry = {...result, reused: true};
  assert.deepEqual(await reserveFreeReel(job), retry);
  assert.deepEqual(await publishFreeReel(job), retry);
  assert.equal(await cancelFreeReel(job), false);
  await assert.rejects(publishFreeReel({...job, bytes: clipBytes(1234)}));
  assert.equal((await file.getMetadata())[0].generation, info.generation);
  const clock = t.mock.method(Date, "now", () => result.reelExpiresAtMs);
  await assert.rejects(reserveFreeReel(job));
  await assert.rejects(publishFreeReel(job));
  const task = {data: {uid, id, reelExpiresAtMs: result.reelExpiresAtMs}};
  await travel.expireTripReel.run(task);
  assert.equal((await file.exists())[0], false);
  assert.equal((await ref.get()).get("reelReady"), false);
  await travel.expireTripReel.run(task);
  await travel.cleanupTripPhotos.run({});
  await assert.rejects(publishFreeReel(job));
  clock.mock.restore();
  assert.equal((await file.exists())[0], false);
  await travel.deleteTrip.run({auth: auth(uid), data: {tripId: id}});
  await assert.rejects(reserveFreeReel(job));
  await assert.rejects(publishFreeReel(job));
});

test("reel jobs cannot claim existing trips or publish another generation, cancelled jobs or unsafe files", async () => {
  const {randomUUID} = require("node:crypto");
  const {reserveFreeReel, publishFreeReel, cancelFreeReel} = require("./reelPublish");
  const {reelPath} = require("./reelExpiry");
  const db = admin.firestore();
  const bucket = admin.storage().bucket("mileagethief.firebasestorage.app");
  const uid = "reelGuard";
  const id = randomUUID();
  const bytes = clipBytes();
  const plan = {title: "Demo", startDate: "2025-10-02", endDate: "2025-10-04", stops: data(id).stops};
  const job = {db, bucket, uid, id, plan, bytes};
  await db.doc("users/" + uid).set({isBanned: true});
  await assert.rejects(reserveFreeReel(job));
  await db.doc("users/" + uid).update({isBanned: false});
  await assert.rejects(reserveFreeReel({...job, id: "not-a-job"}));
  await assert.rejects(reserveFreeReel({...job, uid: "../bob"}));
  const previous = randomUUID();
  await travel.saveTrip.run({auth: auth(uid), data: data(previous)});
  await assert.rejects(reserveFreeReel({...job, id: previous}));
  await assert.rejects(publishFreeReel({...job, id: previous}));
  await reserveFreeReel(job);
  const file = bucket.file(reelPath(uid, id));
  const metadata = {contentType: "video/mp4", cacheControl: "private, no-store", metadata: {mcjob: id}};
  await file.save(bytes, {resumable: false, metadata: {...metadata,
    metadata: {mcjob: id, firebaseStorageDownloadTokens: "unsafe"}}});
  await assert.rejects(publishFreeReel(job));
  assert.equal((await db.doc(`users/${uid}/trips/${id}`).get()).exists, false);
  assert.equal(await cancelFreeReel(job), true);
  await assert.rejects(publishFreeReel(job));
  await assert.rejects(reserveFreeReel(job));
  const next = {...job, id: randomUUID()};
  await reserveFreeReel(next);
  await publishFreeReel(next);
  const replacement = bucket.file(reelPath(uid, next.id));
  const changed = {...metadata, metadata: {mcjob: next.id}};
  const [original] = await replacement.getMetadata();
  await replacement.save(bytes, {resumable: false, metadata: changed});
  assert.notEqual((await replacement.getMetadata())[0].generation, original.generation);
  await assert.rejects(publishFreeReel(next));
});

test("private bridge uses a single-use link and publishes only to the requesting owner", async () => {
  const {handle, unpack} = require("./reelBridge");
  const {requestReel} = require("./reelJobs");
  const {TEMP_REEL_BUCKET, reelPath} = require("./reelExpiry");
  const db = admin.firestore();
  const bucket = admin.storage().bucket(TEMP_REEL_BUCKET);
  const uid = "testBridge";
  await db.doc("users/" + uid).set({isBanned: false});
  const url = "https://photos.app.goo.gl/Example1234";
  const {id} = await requestReel({db, uid, data: {url}, dispatch: async () => {}});
  const plan = {title: "private", startDate: "2025-10-02", endDate: "2025-10-04",
    stops: [{...data(id).stops[0], visitDate: "2025-10-02"}]};
  const scheduled = [];
  const io = {db, bucket, schedule: async (user, result) => scheduled.push({user, result})};
  const claim = {id, action: "claim", header: {}};
  assert.deepEqual(await handle(io, claim), {url});
  assert.deepEqual(await handle(io, claim), {});
  const header = Buffer.from(JSON.stringify({plan, uid: "thirdparty"}));
  const rawBody = Buffer.concat([header, clipBytes()]);
  const request = {method: "POST", rawBody, get: (name) => ({
    "content-type": "application/octet-stream", "x-reel-id": id,
    "x-reel-action": "publish", "x-reel-header": String(header.length),
  }[name])};
  assert.equal(unpack({...request, rawBody: rawBody.subarray(0, 5)}), null);
  assert.equal(unpack({...request, method: "GET"}), null);
  const command = unpack(request);
  assert.deepEqual(command.bytes, clipBytes());
  assert.deepEqual(await handle(io, command), {ready: true});
  assert.deepEqual(await handle(io, command), {ready: true});
  assert.equal(scheduled[0].user, uid);
  assert.equal(scheduled[0].result.reelExpiresAtMs, scheduled[1].result.reelExpiresAtMs);
  assert.equal((await db.doc("users/thirdparty/trips/" + id).get()).exists, false);
  const job = await requestReel({db, uid, data: {action: "status"}});
  assert.equal(job.state, "done");
  assert.equal(job.reelExpiresAtMs, scheduled[0].result.reelExpiresAtMs);
  const ref = db.doc(`users/${uid}/trips/${id}`);
  assert.equal((await ref.get()).get("reelStorage"), "temporary");
  assert.equal((await bucket.file(reelPath(uid, id)).exists())[0], true);
  assert.equal((await admin.storage().bucket("mileagethief.firebasestorage.app").file(reelPath(uid, id)).exists())[0], false);
  await travel.saveTrip.run({auth: auth(uid), data: data(id, {revision: 1, reelStorage: "default"})});
  const saved = await ref.get();
  assert.equal(saved.get("reelStorage"), "temporary");
  assert.equal(saved.get("reelExpiresAtMs"), job.reelExpiresAtMs);
  await travel.deleteTrip.run({auth: auth(uid), data: {tripId: id}});
  assert.equal((await bucket.file(reelPath(uid, id)).exists())[0], false);
});
