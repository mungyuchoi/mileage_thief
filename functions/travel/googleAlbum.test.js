/* eslint-disable require-jsdoc, max-len */
"use strict";
const {test} = require("node:test");
const assert = require("node:assert/strict");
const sharp = require("sharp");
const {albumUrl, imageUrl, listAlbum, coordinates, photoBytes} = require("./googleAlbum");
const {locate, resize} = require("./albumImport");
const {normalizeTrip, publicProjection} = require("./model");

const short = "https://photos.app.goo.gl/synthetic";
const direct = "https://photos.google.com/share/album-example?key=exampleKey";
const image = "https://lh3.googleusercontent.com/pw/" + "x".repeat(88);
const row = (id) => [id, [image], Date.UTC(2025, 11, 1), null, 7200000];
const page = (ids, token = null, count = 3) => {
  const album = ["album-example", "synthetic"];
  album[21] = count;
  return [null, ids.map(row), token, album];
};
const first = (data) => new Response("AF_initDataCallback({key: 'ds:1', data:" + JSON.stringify(data) + ", sideChannel: {}});");
const more = (data) => new Response(")]}'\n\n27\n" + JSON.stringify([["wrb.fr", "snAcKc", JSON.stringify(data)]]));

test("only shared album URLs and fixed image hosts are accepted", () => {
  assert.equal(albumUrl(short + "?tracking=test"), short);
  assert.equal(albumUrl(direct + "&x=1"), direct);
  for (const bad of ["http://photos.app.goo.gl/synthetic", short + "/photo", short.replace(".gl", ".gl.example"),
    "https://photos.google.com/share/exampleid", "https://a@photos.app.goo.gl/synthetic",
    "https://localhost/example", "https://photos.app.goo.gl:9443/synthetic", 9]) {
    assert.throws(() => albumUrl(bad));
  }
  assert.throws(() => imageUrl(image.replace("lh3.", "evil.")));
  assert.throws(() => imageUrl(image + "?dest=anything"));
  assert.equal(imageUrl(image), image);
});

test("redirects cannot send the request outside shared albums", async () => {
  let requests = 0;
  await assert.rejects(listAlbum(short, undefined, async (_, options) => {
    requests++;
    assert.equal(options.redirect, "manual");
    return new Response("", {status: 302, headers: {location: "https://example.org/other"}});
  }));
  assert.equal(requests, 1);
});

test("follow continuation, de-duplicate, count only the shared view", async () => {
  const album = await listAlbum(short, undefined, async (url, opts) => {
    if (url === short) return new Response("", {status: 302, headers: {location: direct}});
    if (url === direct) return first(page(["a", "b"], "next", 5));
    assert.equal(opts.method, "POST");
    assert.equal(opts.credentials, "omit");
    assert.ok(opts.body.get("f.req").includes("next"));
    return more(page(["b", "c"], null, 5));
  });
  assert.equal(album.total, 3);
  assert.equal(album.listedTotal, 5);
  assert.deepEqual(album.items.map((i) => i.id), ["a", "b", "c"]);
});

test("refuse incomplete, cyclic, oversized and unexpected album responses", async () => {
  for (const payload of [page(["a"], null, 10001), page(["a"], "loop"), "unrelated"]) {
    await assert.rejects(listAlbum(direct, undefined, async (url) => url === direct ? first(payload) : more(payload)));
  }
});
test("EXIF read uses bounded byte range, JPEG outputs strip metadata", async () => {
  const original = await sharp({create: {width: 1000, height: 900, channels: 3, background: "green"}})
      .withExif({IFD0: {Artist: "only-in-original"}}).jpeg().toBuffer();
  const result = await coordinates(image, async (url, opts) => {
    assert.equal(opts.headers.Range, "bytes=0-65535");
    return new Response(original, {headers: {"Content-Type": "image/jpeg"}});
  });
  assert.equal(result, null);
  const thumb = await resize(original, 480, 80000);
  assert.ok(thumb.length <= 80000);
  const meta = await sharp(thumb).metadata();
  assert.equal(meta.exif, undefined);
  assert.equal(meta.width, 480);
  await assert.rejects(photoBytes(image, async () => new Response("no", {headers: {"Content-Type": "image/jpeg"}})));
});
test("stop on throttling and report missing locations without fabricating a trip", async () => {
  await assert.rejects(coordinates(image, async () => new Response("", {status: 429})), {throttled: true});
  await assert.rejects(locate([{source: image}, {video: true}], async () => {}, async () => null), /촬영 위치/);
});

test("public exact dates never include times, raw sources or unselected photos", () => {
  const stop = {id: "first", countryId: "ch", lat: 46, lng: 7, name: "Lake", visitDate: "2025-09-27", visitTime: "14:35", candidates: [{source: image}]};
  const input = {id: "sample", title: "Holiday", year: 2025, month: 9, precision: "range",
    startDate: "2025-09-27", endDate: "2025-09-28", stops: [stop], photos: [{id: "one", stopId: "first"}]};
  const trip = normalizeTrip(input, "alice", {stops: [stop]});
  assert.equal(trip.stops[0].visitTime, "14:35");
  assert.ok(!JSON.stringify(trip).includes(image));
  assert.equal(normalizeTrip(input, "alice").stops[0].visitDate, undefined);
  const redacted = publicProjection(trip, [], {});
  assert.equal(redacted.stops[0].visitDate, undefined);
  assert.equal(redacted.photos.length, 0);
  const exact = publicProjection(trip, ["exactDates"], {});
  assert.equal(exact.stops[0].visitDate, stop.visitDate);
  assert.equal(exact.stops[0].visitTime, undefined);
});
