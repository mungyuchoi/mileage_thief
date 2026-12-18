/* eslint-disable require-jsdoc, max-len */
"use strict";
const {test} = require("node:test");
const assert = require("node:assert/strict");
const {freeReelFields, savedReelFields, canReadReel, cleanupReel, reelPath} = require("./reelExpiry");
const start = 1797379200123;
const expiry = start + 259200000;
const gen = "1797379200123123";

test("72 hours start at completion, never at a subsequent view or edit", () => {
  const fields = freeReelFields(gen, start);
  assert.deepEqual(fields, {reelReady: true, reelGeneration: gen, reelExpiresAtMs: expiry});
  assert.equal(canReadReel(fields, expiry - 1), true);
  assert.equal(canReadReel(fields, expiry), false);
  assert.equal(canReadReel(fields, expiry + 1), false);
  assert.deepEqual(savedReelFields({...fields, title: "edited"}), fields);
  assert.equal(canReadReel({reelReady: true}, expiry + 1), true);
  assert.equal(canReadReel({...fields, reelReady: false}, start), false);
});

test("malformed private fields never turn into an unlimited export", () => {
  for (const invalid of [undefined, null, -1, 0, "", Infinity, NaN, 1.25, "bogus"]) {
    const fields = freeReelFields(gen, start);
    assert.equal(canReadReel(savedReelFields({...fields, reelGeneration: invalid}), start), false);
    assert.equal(canReadReel(savedReelFields({...fields, reelExpiresAtMs: invalid}), start), false);
    assert.throws(() => freeReelFields(invalid, start));
  }
});

test("temporary storage requires the server marker and a complete timed film, even after edits", () => {
  const {TEMP_REEL_BUCKET, usesTempBucket} = require("./reelExpiry");
  assert.equal(TEMP_REEL_BUCKET, "mileagethief-travel-reels-72h");
  const original = freeReelFields(gen, start);
  const temporary = {...original, reelStorage: "temporary"};
  assert.equal(usesTempBucket(temporary), true);
  assert.deepEqual(savedReelFields({...temporary, title: "new title"}), temporary);
  // A retry after reelReady was cleared must target the same file.
  assert.equal(usesTempBucket({...temporary, reelReady: false}), true);
  for (const trip of [original, {reelReady: true}, {reelReady: true, reelStorage: "temporary"},
    {...temporary, reelStorage: "unknown"}, {...temporary, reelGeneration: null},
    {...temporary, reelExpiresAtMs: -1}]) {
    assert.equal(usesTempBucket(trip), false);
  }
});

function fixture(t, fields = freeReelFields(gen, start)) {
  const trip = {id: "one", uid: "alice", ...fields};
  const ref = {id: trip.id, parent: {parent: {id: trip.uid}}, update: t.mock.fn(async () => {})};
  const file = {name: reelPath(trip.uid, trip.id), metadata: {generation: gen}, delete: t.mock.fn(async () => {})};
  return {file, entry: {trip, ref, updateTime: "original"}};
}

test("cleanup skips legacy, active, stale, malformed and unrelated objects", async (t) => {
  for (const fields of [{reelReady: true}, freeReelFields(gen, start + 1), freeReelFields("987", start),
    {reelReady: true, reelExpiresAtMs: expiry}]) {
    const {file, entry} = fixture(t, fields);
    await cleanupReel(file, entry, expiry);
    assert.equal(entry.ref.update.mock.callCount(), 0);
    assert.equal(file.delete.mock.callCount(), 0);
  }
  const {file, entry} = fixture(t);
  for (const path of ["reel/full.jpg", "reel/clip.mp4", "photo/thumb.jpg", "reel/v2.mp4"]) {
    file.name = "tripMedia/alice/one/" + path;
    await cleanupReel(file, entry, expiry);
  }
  assert.equal(file.delete.mock.callCount(), 0);
});

test("concurrent renewal, deletion and replacement cannot lose the new object", async (t) => {
  for (const code of [5, 9]) {
    const {file, entry} = fixture(t);
    entry.ref.update.mock.mockImplementation(async () => {
      throw Object.assign(new Error("stale snapshot"), {code});
    });
    await cleanupReel(file, entry, expiry);
    assert.equal(file.delete.mock.callCount(), 0);
  }
  const {file, entry} = fixture(t);
  file.delete.mock.mockImplementation(async () => {
    throw Object.assign(new Error("new generation"), {code: 412});
  });
  await cleanupReel(file, entry, expiry);
  assert.deepEqual(entry.ref.update.mock.calls[0].arguments, [{reelReady: false}, {lastUpdateTime: "original"}]);
  assert.deepEqual(file.delete.mock.calls[0].arguments, [{ignoreNotFound: true, ifGenerationMatch: gen}]);
});

test("failed deletes can be retried without reviving the video", async (t) => {
  const {file, entry} = fixture(t);
  file.delete.mock.mockImplementationOnce(async () => {
    throw new Error("storage unavailable");
  });
  await assert.rejects(cleanupReel(file, entry, expiry), /storage unavailable/);
  entry.trip.reelReady = false;
  await cleanupReel(file, entry, expiry + 1);
  assert.equal(file.delete.mock.callCount(), 2);
  assert.equal(entry.ref.update.mock.callCount(), 1);
});

test("worker queues a single deadline without the link, even on a completed retry", async (t) => {
  const {scheduleExpiry} = require("./reelExpiry");
  const queue = {enqueue: t.mock.fn(async () => {})};
  const result = {id: "one", reelExpiresAtMs: expiry, reused: false, url: "do not queue"};
  await scheduleExpiry("alice", result, queue);
  assert.deepEqual(queue.enqueue.mock.calls[0].arguments, [
    {uid: "alice", id: "one", reelExpiresAtMs: expiry},
    {id: "expire-one", scheduleTime: new Date(expiry)},
  ]);
  const fail = (code) => async () => {
    throw Object.assign(Error("task"), {code});
  };
  await scheduleExpiry("alice", result, {enqueue: fail("functions/task-already-exists")});
  await assert.rejects(scheduleExpiry("alice", result, {enqueue: fail("unavailable")}));
});

test("delayed delete checks server deadline and file generation before deleting a film", async (t) => {
  const {expireReel} = require("./reelExpiry");
  const {file, entry} = fixture(t);
  file.getMetadata = t.mock.fn(async () => [file.metadata]);
  const db = {doc: () => ({get: async () => ({...entry, data: () => entry.trip})})};
  const bucket = {file: () => file};
  const task = {uid: "alice", id: "one", reelExpiresAtMs: expiry};
  await assert.rejects(expireReel(db, bucket, task, expiry - 1), /Early/);
  await expireReel(db, bucket, {...task, reelExpiresAtMs: expiry - 1000}, expiry);
  await expireReel(db, bucket, {...task, uid: "other"}, expiry);
  assert.equal(file.getMetadata.mock.callCount(), 0);
  file.metadata.generation = "111";
  await expireReel(db, bucket, task, expiry);
  assert.equal(file.delete.mock.callCount(), 0);
  file.metadata.generation = gen;
  await expireReel(db, bucket, task, expiry);
  assert.equal(file.delete.mock.callCount(), 1);
});

test("expiry chooses only the stored bucket, ignoring a forged task bucket and preserving the original demo", async (t) => {
  const {usesTempBucket, expireReel} = require("./reelExpiry");
  for (const temporary of [true, false]) {
    const {entry, file} = fixture(t);
    if (temporary) entry.trip.reelStorage = "temporary";
    const db = {doc: () => ({get: async () => ({...entry, data: () => entry.trip})})};
    file.getMetadata = async () => [file.metadata];
    const select = t.mock.fn((trip) => {
      assert.equal(usesTempBucket(trip), temporary);
      return {file: () => file};
    });
    const task = {uid: "alice", id: "one", reelExpiresAtMs: expiry, reelStorage: temporary ? "default" : "temporary"};
    await expireReel(db, select, task, expiry);
    assert.equal(select.mock.callCount(), 1);
    assert.equal(file.delete.mock.callCount(), 1);
    entry.trip = {id: "one", uid: "alice", reelReady: true};
    await expireReel(db, select, task, expiry);
    assert.equal(select.mock.callCount(), 1);
    assert.equal(file.delete.mock.callCount(), 1);
  }
});

test("an earlier bucket cleanup lets the task retire only the expired record", async (t) => {
  const {expireReel} = require("./reelExpiry");
  const {entry, file} = fixture(t);
  entry.trip.reelStorage = "temporary";
  const db = {doc: () => ({get: async () => ({...entry, data: () => entry.trip})})};
  const task = {uid: "alice", id: "one", reelExpiresAtMs: expiry};
  file.getMetadata = async () => {
    throw Object.assign(Error("expired"), {code: 404});
  };
  const bucket = {file: () => file};
  await expireReel(db, bucket, task, expiry);
  assert.deepEqual(entry.ref.update.mock.calls[0].arguments,
      [{reelReady: false}, {lastUpdateTime: "original"}]);
  entry.trip.reelReady = false;
  await expireReel(db, bucket, task, expiry + 1);
  assert.equal(entry.ref.update.mock.callCount(), 1);
  assert.equal(file.delete.mock.callCount(), 0);
});
