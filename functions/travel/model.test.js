/* eslint-disable require-jsdoc, max-len */
const test = require("node:test");
const assert = require("node:assert/strict");
const {normalizeTrip, publicProjection, canReadPhoto, canReadClip, normalizeHandle} = require("./model");
const {validMp4, byteRange} = require("./clips");
const input = () => ({id: "trip-1", precision: "year", year: 2025,
  state: "completed", stops: [{id: "ch", countryId: "ch", countryName: "스위스", name: "스위스", lat: 46.7, lng: 7.4}],
  photos: [{id: "photo-1", fullPath: "someone/else.jpg"}], memo: "비공개 메모",
  companions: "가족 이름", links: [{title: "여행", url: "https://example.com"}]});
test("approximate dates retain precision and photo paths are owner controlled", () => {
  const trip = normalizeTrip(input(), "alice");
  assert.equal(trip.month, null);
  assert.equal(trip.startDate, null);
  assert.equal(trip.photos[0].fullPath, "tripMedia/alice/trip-1/photo-1/full.jpg");
});
test("public projection excludes all optional private values and storage paths", () => {
  const trip = normalizeTrip(input(), "alice");
  const pub = publicProjection(trip, ["photo:photo-1"], {displayName: "여행자"});
  for (const key of ["memo", "companions", "links", "revision", "publishFields", "sortKey"]) assert.equal(key in pub, false);
  assert.deepEqual(pub.photos, [{id: "photo-1", stopId: null}]);
  assert.equal(canReadPhoto(pub, "photo-2"), false);
  assert.equal(canReadPhoto({...pub, isHidden: true}, "photo-1"), false);
  assert.equal(canReadPhoto(null, "photo-1"), false);
});
test("exact dates are removed unless explicitly published", () => {
  const trip = normalizeTrip({...input(), precision: "range", month: 12,
    startDate: "2025-12-23", endDate: "2025-12-29"}, "alice");
  const pub = publicProjection(trip, ["memo"], {});
  assert.equal(pub.precision, "month"); assert.equal(pub.startDate, null);
  assert.equal(pub.memo, "비공개 메모");
  assert.equal(publicProjection(trip, ["exactDates"], {}).startDate, "2025-12-23");
});
test("invalid dates, locations, duplicate stops and excess photos are rejected", () => {
  assert.throws(() => normalizeTrip({...input(), precision: "range", month: 2,
    startDate: "2025-02-30", endDate: "2025-03-01"}, "alice"));
  assert.throws(() => normalizeTrip({...input(), stops: [{...input().stops[0], lat: 100}]}, "alice"));
  assert.throws(() => normalizeTrip({...input(), stops: [...input().stops, ...input().stops]}, "alice"));
  assert.throws(() => normalizeTrip({...input(), photos: ["a", "b", "c"].map((id) => ({id}))}, "alice"));
  assert.throws(() => normalizeTrip({...input(), links: [{url: "javascript:alert(1)"}]}, "alice"));
});

const timeline = () => ({...input(),
  route: [{lat: 46.7, lng: 7.4, deviceId: "private"}, {lat: 47.2, lng: 8.3, breakBefore: true}],
  stops: [{...input().stops[0], routeIndex: 0, videoUrl: "https://youtu.be/dQw4w9WgXcQ?si=private"},
    {...input().stops[0], id: "stop2", routeIndex: 1, lat: 47.2, lng: 8.3,
      videoUrl: "https://www.instagram.com/reel/Ab_123-c/?igsh=private"}]});

test("timeline, videos and photos require independent publication", () => {
  const trip = normalizeTrip(timeline(), "alice");
  assert.deepEqual(trip.route, [{lat: 46.7, lng: 7.4}, {lat: 47.2, lng: 8.3, breakBefore: true}]);
  assert.equal(trip.stops[0].videoUrl, "https://www.youtube.com/watch?v=dQw4w9WgXcQ");
  assert.equal(trip.stops[1].videoUrl, "https://www.instagram.com/reel/Ab_123-c/");
  const privateRoute = publicProjection(trip, ["video:stop2"], {});
  assert.equal("route" in privateRoute, false);
  assert.equal("routeIndex" in privateRoute.stops[0], false);
  assert.equal("videoUrl" in privateRoute.stops[0], false);
  assert.equal(privateRoute.stops[1].videoUrl, trip.stops[1].videoUrl);
  assert.deepEqual(privateRoute.photos, []);
  const sharedRoute = publicProjection(trip, ["route"], {});
  assert.deepEqual(sharedRoute.route, trip.route);
  assert.equal(sharedRoute.stops[0].routeIndex, 0);
  assert.equal("videoUrl" in sharedRoute.stops[1], false);
});

test("invalid coordinates, indices, associations and unsafe video hosts are rejected", () => {
  for (const route of [null, [{}], [{lat: null, lng: 8}], [{lat: 40, lng: -181}],
    [{lat: 1, lng: 2, breakBefore: "true"}], Array(6001).fill({lat: 1, lng: 2})]) {
    assert.throws(() => normalizeTrip({...input(), route}, "alice"));
  }
  for (const routeIndex of [-1, 1, 2, "0", 0.1]) {
    assert.throws(() => normalizeTrip({...timeline(), stops: [{...input().stops[0], routeIndex}]}, "alice"));
  }
  for (const videoUrl of ["javascript:alert(0)", "https://evil.com/path", "https://www.youtube.com.evil.com/watch?v=dQw4w9WgXcQ",
    "https://youtu.be@evil.com/dQw4w9WgXcQ", "https://foo@youtu.be/dQw4w9WgXcQ",
    "https://youtu.be/dQw4w9WgXcQ/more", "http://youtube.com/watch?v=dQw4w9WgXcQ",
    "https://youtube.com/embed/dQw4w9WgXcQ", "https://www.instagram.com/p/Abcde/",
    "https://instagram.com/reel/abc/other", "https://m.youtube.com/watch?v=1234"]) {
    assert.throws(() => normalizeTrip({...input(), stops: [{...input().stops[0], videoUrl}]}, "alice"));
  }
  for (const url of ["https://www.youtube.com/watch?v=dQw4w9WgXcQ", "https://m.youtube.com/shorts/dQw4w9WgXcQ?feature=share",
    "https://youtube.com/live/dQw4w9WgXcQ", "https://youtu.be/dQw4w9WgXcQ"]) {
    const trip = normalizeTrip({...input(), stops: [{...input().stops[0], videoUrl: url}]}, "alice");
    assert.equal(trip.stops[0].videoUrl, "https://www.youtube.com/watch?v=dQw4w9WgXcQ");
  }
  assert.throws(() => normalizeTrip({...input(), photos: [{id: "p", stopId: "missing"}]}, "alice"));
});

test("five photos per stop plus two unassigned, including more than 20 published items", () => {
  const stops = Array.from({length: 30}, (_, i) => ({...input().stops[0], id: "stop-" + i}));
  const photos = [...stops.map((s) => s.id), null].flatMap((stopId) =>
    Array.from({length: stopId ? 5 : 2}, (_, i) => ({id: `photo-${stopId}-${i}`, stopId})));
  const trip = normalizeTrip({...input(), stops, photos}, "alice");
  assert.equal(publicProjection(trip, photos.map((p) => "photo:" + p.id), {}).photos.length, 152);
  assert.throws(() => normalizeTrip({...input(), stops, photos: [...photos.slice(0, 5),
    {id: "too-many", stopId: stops[0].id}]}, "alice"));
});

test("a stop clip is separate from a linked video, preserved on omission and explicitly removable", () => {
  const original = timeline();
  original.stops[0].clipId = "clip-id";
  const trip = normalizeTrip(original, "alice");
  const videoOnly = publicProjection(trip, ["video:ch"], {});
  assert.equal(videoOnly.stops[0].videoUrl, trip.stops[0].videoUrl);
  assert.equal("clipId" in videoOnly.stops[0], false);
  assert.equal(canReadClip(videoOnly, "clip-id"), false);
  const clipOnly = publicProjection(trip, ["clip:ch"], {});
  assert.equal("videoUrl" in clipOnly.stops[0], false);
  assert.equal(canReadClip(clipOnly, "clip-id"), true);
  assert.equal(canReadClip({...clipOnly, isHidden: true}, "clip-id"), false);
  assert.equal(canReadPhoto(clipOnly, "clip-id"), false);
  assert.equal(canReadClip(clipOnly, "photo-1"), false);
  assert.equal(normalizeTrip(timeline(), "alice", trip).stops[0].clipId, "clip-id");
  const removed = timeline();
  removed.stops[0].clipId = null;
  assert.equal(normalizeTrip(removed, "alice", trip).stops[0].clipId, undefined);
  for (const id of ["clip-id", "../clip", "", 123, true, ["clip-id"]]) {
    original.stops[1].clipId = id;
    assert.throws(() => normalizeTrip(original, "alice"));
  }
});

test("invalid MP4 headers, fake signatures and truncated box lengths fail closed", () => {
  for (const bytes of [Buffer.alloc(0), Buffer.from("....ftypisom..moov..trak..vide..mdat"),
    Buffer.from([0, 0, 0, 1, 102, 116, 121, 112]), Buffer.from([0, 0, 0, 4, 102, 116, 121, 112]),
    Buffer.from([0, 0, 0, 64, 102, 116, 121, 112])]) assert.equal(validMp4(bytes), false);
});

test("clip byte ranges use inclusive boundaries and reject unsatisfiable requests", () => {
  assert.deepEqual(byteRange("bytes=0-0", 10), {start: 0, end: 0});
  assert.deepEqual(byteRange("bytes=2-20", 10), {start: 2, end: 9});
  assert.deepEqual(byteRange("bytes=7-", 10), {start: 7, end: 9});
  assert.deepEqual(byteRange("bytes=-3", 10), {start: 7, end: 9});
  assert.deepEqual(byteRange("bytes=-30", 10), {start: 0, end: 9});
  for (const header of ["bytes=12-", "bytes=-0", "bytes=4-2", "bytes=-",
    "bytes=0-3,7-9", "other=0-2", "bytes=x-y"]) assert.equal(byteRange(header, 10), null);
});

test("travel handles normalize consistently and reject reserved and malformed addresses", () => {
  assert.equal(normalizeHandle("  Vory_1-x "), "vory_1-x");
  for (const handle of ["admin", "OFFICIAL", "new", "me", "profile", "a/b", "dot.name", "a b", "__reserved__", "a".repeat(31)]) {
    assert.throws(() => normalizeHandle(handle));
  }
});
