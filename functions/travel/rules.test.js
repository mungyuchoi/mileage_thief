/* eslint-disable require-jsdoc, max-len */
const {test, before, after} = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const {initializeTestEnvironment, assertSucceeds, assertFails} = require("@firebase/rules-unit-testing");
const {ref, uploadBytes, getDownloadURL} = require("firebase/storage");
let env;
before(async () => {
  if (!process.env.FIRESTORE_EMULATOR_HOST || !process.env.FIREBASE_STORAGE_EMULATOR_HOST) throw new Error("Run with local Firestore + Storage emulators");
  env = await initializeTestEnvironment({projectId: "demo-milecatch-travel", firestore: {
    rules: fs.readFileSync(path.join(__dirname, "../../security/firestore.travel-release.rules"), "utf8"),
  }, storage: {rules: fs.readFileSync(path.join(__dirname, "../../security/storage.travel-release.rules"), "utf8")}});
  await env.withSecurityRulesDisabled(async (ctx) => {
    await ctx.firestore().doc("users/alice/trips/one").set({memo: "private"});
    await ctx.firestore().doc("publicTrips/one").set({isHidden: false, title: "public"});
    await ctx.firestore().doc("publicTrips/hidden").set({isHidden: true});
    await ctx.firestore().doc("reports/trips/trips/one_bob").set({status: "pending"});
    await ctx.firestore().doc("users/bob/reports/trip_one").set({status: "pending"});
    await ctx.firestore().doc("users/list-owner/reports/trip_one").set({status: "pending"});
    await ctx.firestore().doc("users/list-owner/reports/legacy_report").set({status: "pending"});
    await ctx.firestore().doc("travelHandles/guide").set({uid: "alice", handle: "guide"});
    await ctx.firestore().doc("travelProfiles/alice").set({uid: "alice", handle: "guide"});
    await ctx.firestore().doc("posts/2025-09-01/posts/legacy-guide").set({
      boardId: "free", isDeleted: false, postId: 123, likesCount: 10, createdAt: new Date(),
      author: {uid: "alice"},
    });
    await ctx.firestore().doc("posts/2025-09-01/posts/legacy-guide/comments/reply").set({uid: "alice"});
  });
});
after(async () => {
  if (env) await env.cleanup();
});
test("anonymous Guide, community and post detail collection-group queries keep working", async () => {
  const db = env.unauthenticatedContext().firestore();
  const posts = db.collectionGroup("posts");
  const guide = await assertSucceeds(posts.where("boardId", "==", "free")
      .where("isDeleted", "==", false).orderBy("createdAt", "desc").limit(8).get());
  assert.deepEqual(guide.docs.map((d) => d.id), ["legacy-guide"]);
  await assertSucceeds(posts.where("isDeleted", "==", false).orderBy("likesCount", "desc").limit(10).get());
  await assertSucceeds(posts.where("postId", "in", [123]).where("isDeleted", "==", false).get());
  await assertSucceeds(posts.get());
});
test("an author can query their own posts and comments to update effects", async () => {
  const db = env.authenticatedContext("alice").firestore();
  const posts = await assertSucceeds(db.collectionGroup("posts").where("author.uid", "==", "alice").get());
  assert.equal(posts.size, 1);
  const comments = await assertSucceeds(db.collectionGroup("comments").where("uid", "==", "alice").get());
  assert.equal(comments.size, 1);
  await assertFails(db.collectionGroup("comments").where("uid", "==", "bob").get());
});
test("report owners can list their mixed legacy and travel mirrors, other users cannot", async () => {
  const own = env.authenticatedContext("list-owner").firestore();
  const stranger = env.authenticatedContext("alice").firestore();
  const reports = await assertSucceeds(own.collection("users/list-owner/reports").get());
  assert.deepEqual(reports.docs.map((d) => d.id).sort(), ["legacy_report", "trip_one"]);
  await assertFails(stranger.collection("users/list-owner/reports").get());
});
test("no group queries permit browsing private journeys, identities or reports", async () => {
  const db = env.unauthenticatedContext().firestore();
  for (const group of ["trips", "savedTrips", "hiddenTripAuthors", "tripOwners", "travelHandles",
    "travelProfiles", "publicTrips", "reports"]) {
    await assertFails(db.collectionGroup(group).get());
  }
  await assertFails(db.collection("users/alice/trips").get());
  await assertFails(db.doc("users/alice/trips/one/posts/forged").set({}));
  await assertFails(db.doc("publicTrips/hidden/comments/forged").set({}));
});
test("a handle resolves publicly but only the owner can retrieve their reverse mapping", async () => {
  const anon = env.unauthenticatedContext().firestore();
  const own = env.authenticatedContext("alice").firestore();
  const stranger = env.authenticatedContext("bob").firestore();
  await assertSucceeds(anon.doc("travelHandles/guide").get());
  await assertSucceeds(own.doc("travelProfiles/alice").get());
  await assertFails(anon.doc("travelProfiles/alice").get());
  await assertFails(stranger.doc("travelProfiles/alice").get());
  for (const collection of ["travelHandles", "travelProfiles"]) {
    await assertFails(anon.collection(collection).get());
    await assertFails(own.collection(collection).get());
    await assertFails(own.doc(`${collection}/forged`).set({uid: "alice", handle: "forged"}));
    await assertFails(own.doc(`${collection}/forged/private/data`).set({}));
  }
  await assertFails(own.doc("travelHandles/guide").delete());
  await assertFails(own.doc("travelProfiles/alice").update({handle: "changed"}));
});
test("private journeys stay owner-only despite the legacy fallback", async () => {
  const own = env.authenticatedContext("alice").firestore();
  const stranger = env.authenticatedContext("bob").firestore();
  const anon = env.unauthenticatedContext().firestore();
  await assertSucceeds(own.doc("users/alice/trips/one").get());
  await assertFails(stranger.doc("users/alice/trips/one").get());
  await assertFails(anon.doc("users/alice/trips/one").get());
  await assertFails(own.doc("users/alice/trips/one").set({memo: "bypass"}));
  await assertFails(own.doc("users/alice/trips/one/notes/private").set({}));
  await assertFails(anon.doc("tripOwners/one").set({uid: "bob"}));
  await assertFails(anon.doc("publicTrips/one/reports/bob").set({}));
});
test("public reading and filtered discovery work; forgery and hidden reads fail", async () => {
  const db = env.unauthenticatedContext().firestore();
  await assertSucceeds(db.doc("publicTrips/one").get());
  await assertFails(db.doc("publicTrips/hidden").get());
  await assertFails(db.doc("publicTrips/forged").set({isHidden: false}));
  await assertSucceeds(db.collection("publicTrips").where("isHidden", "==", false).get());
  await assertFails(db.collection("publicTrips").get());
});
test("bookmarks and hidden authors are private and bookmarks reject extra data", async () => {
  const own = env.authenticatedContext("alice").firestore();
  const bob = env.authenticatedContext("bob").firestore();
  await assertSucceeds(own.doc("users/alice/savedTrips/one").set({tripId: "one", savedAt: new Date()}));
  await assertFails(own.doc("users/alice/savedTrips/one").set({tripId: "one", injected: true}));
  await assertFails(bob.doc("users/alice/savedTrips/one").get());
  await assertSucceeds(own.doc("users/alice/hiddenTripAuthors/bob").set({hiddenAt: new Date()}));
  await assertFails(bob.doc("users/alice/hiddenTripAuthors/bob").get());
});
test("moderation uses signed admin claims, never client-writable profile roles", async () => {
  const bob = env.authenticatedContext("bob").firestore();
  const admin = env.authenticatedContext("moderator", {admin: true}).firestore();
  await bob.doc("users/bob").set({roles: ["admin"]});
  await assertFails(bob.doc("reports/trips/trips/one_bob").get());
  await assertSucceeds(admin.doc("reports/trips/trips/one_bob").get());
  await assertSucceeds(admin.doc("reports/trips/trips/one_bob").update({status: "resolved"}));
  await assertSucceeds(admin.doc("users/bob/reports/trip_one").update({status: "resolved", action: "hidden"}));
  await assertFails(bob.doc("users/bob/reports/trip_one").update({status: "resolved"}));
  await assertSucceeds(bob.doc("users/bob/reports/trip_one").get());
});
test("JPEG photo ownership, both size limits, and direct URL denial are enforced", async () => {
  const alice = env.authenticatedContext("alice").storage();
  const bob = env.authenticatedContext("bob").storage();
  const full = "tripPhotos/alice/one/photo/full.jpg";
  const thumb = "tripPhotos/alice/one/photo/thumb.jpg";
  await assertSucceeds(uploadBytes(ref(alice, full), new Uint8Array(2000000), {contentType: "image/jpeg"}));
  await assertFails(uploadBytes(ref(alice, full), new Uint8Array(2000001), {contentType: "image/jpeg"}));
  await assertSucceeds(uploadBytes(ref(alice, thumb), new Uint8Array(80000), {contentType: "image/jpeg"}));
  await assertFails(uploadBytes(ref(alice, thumb), new Uint8Array(80001), {contentType: "image/jpeg"}));
  await assertFails(uploadBytes(ref(alice, thumb), new Uint8Array(5), {contentType: "image/png"}));
  await assertFails(uploadBytes(ref(bob, thumb), new Uint8Array(5), {contentType: "image/jpeg"}));
  await assertFails(uploadBytes(ref(alice, "tripMedia/alice/one/photo/full.jpg"), new Uint8Array(5), {contentType: "image/jpeg"}));
  await assertFails(getDownloadURL(ref(alice, full)));
  await assertFails(getDownloadURL(ref(env.unauthenticatedContext().storage(), thumb)));
});
test("existing non-travel paths retain their prior policy", async () => {
  const db = env.unauthenticatedContext().firestore();
  await assertSucceeds(db.doc("existingItems/example").set({preserved: true}));
  await assertSucceeds(db.doc("users/existing/posts/post").set({preserved: true}));
  await assertSucceeds(uploadBytes(ref(env.unauthenticatedContext().storage(), "existingPhotos/one.jpg"), new Uint8Array(5)));
});

test("only the owner may stage MP4 clips up to 25 MB and neither raw path is readable", async () => {
  const alice = env.authenticatedContext("alice").storage();
  const bob = env.authenticatedContext("bob").storage();
  const anon = env.unauthenticatedContext().storage();
  const clip = "tripPhotos/alice/one/clip-a/clip.mp4";
  const final = "tripMedia/alice/one/clip-a/clip.mp4";
  const mp4 = {contentType: "video/mp4"};
  const bytes = new Uint8Array(64);
  await assertFails(uploadBytes(ref(bob, clip), bytes, mp4));
  await assertFails(uploadBytes(ref(anon, clip), bytes, mp4));
  await assertFails(uploadBytes(ref(alice, clip), bytes, {contentType: "video/quicktime"}));
  await assertFails(uploadBytes(ref(alice, clip), bytes, {contentType: "image/jpeg"}));
  await assertFails(uploadBytes(ref(alice, clip.replace("clip.mp4", "full.jpg")), bytes, mp4));
  await assertFails(uploadBytes(ref(alice, final), bytes, mp4));
  await assertSucceeds(uploadBytes(ref(alice, clip), new Uint8Array(25000000), mp4));
  await assertFails(uploadBytes(ref(alice, clip), new Uint8Array(25000001), mp4));
  await assertFails(getDownloadURL(ref(alice, clip)));
  await assertFails(getDownloadURL(ref(anon, clip)));
  await assertFails(getDownloadURL(ref(alice, final)));
});
test("album jobs and link hashes under tripOwners stay server only", async () => {
  for (const ctx of [env.unauthenticatedContext(), env.authenticatedContext("alice"), env.authenticatedContext("other")]) {
    const db = ctx.firestore();
    for (const path of ["albumImports/accounts/alice", "albumImports/accounts/alice/links/hash",
      "reelJobs/accounts/alice", "reelJobs/requests/one"]) {
      const job = db.doc("tripOwners/" + path);
      await assertFails(job.get());
      await assertFails(job.set({state: "done"}));
    }
  }
});
test("the rendered MP4 path is reserved for server access, including for owners", async () => {
  for (const ctx of [env.authenticatedContext("alice"), env.unauthenticatedContext()]) {
    const file = ref(ctx.storage(), "tripMedia/alice/one/reel/v1.mp4");
    await assertFails(uploadBytes(file, new Uint8Array(16), {contentType: "video/mp4"}));
    await assertFails(getDownloadURL(file));
  }
});
