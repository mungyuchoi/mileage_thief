'use strict';
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const {promisify} = require('node:util');
const execFile = promisify(require('node:child_process').execFile);
const {createRequire} = require('node:module');
const sharp = createRequire(require.resolve('../../functions/package.json'))('sharp');
const {albumUrl, listAlbum, coordinates, photoBytes, AlbumError} = require('../../functions/travel/googleAlbum');
const {planReelAlbum} = require('../../functions/travel/albumPlan');
const {resize} = require('../../functions/travel/albumImport');
const {sampleReelLocations} = require('../../functions/travel/reelSampling');
const {validMp4} = require('../../functions/travel/clips');
const {PHOTO_LIMIT} = require('../../functions/travel/model');
const {reelSelection, createCut, TEMPLATE} = require('./template');
const defaultAssets = path.resolve(__dirname, '../../.dart_tool/travel-release/reel');

// Score the actual portrait crop. Prefer clear sky and low detail behind the
// lettering, and a subject with tonal range below it. No extra photo requests.
async function scoreCover(jpeg) {
  const width = 36, height = 64;
  const pixels = await sharp(jpeg).resize(width, height, {fit: 'cover'}).raw().toBuffer();
  let sky = 0, noise = 0, sum = 0, squares = 0, count = 0;
  for (let y = 0; y < height; y++) {
    let prev;
    for (let x = 0; x < width; x++) {
      const i = (y * width + x) * 3;
      const r = pixels[i], g = pixels[i+1], b = pixels[i+2];
      const light = .3 * r + .6 * g + .1 * b;
      if (y < 23) {
        if (b > 110 && b > g + 10 && b > r + 30) sky++;
        if (x) noise += Math.abs(prev - light);
      } else {
        sum += light;
        squares += light * light;
        count++;
      }
      prev = light;
    }
  }
  const contrast = Math.sqrt(Math.max(0, squares / count - (sum / count) ** 2));
  return (sky * 60 - noise * 1.5) / (width * 23) + Math.min(50, contrast);
}

// One ephemeral directory per run. No links, source names or coordinates in logs.
// Keep requests in small batches and drain siblings before cleaning the directory.
async function prepare(url, dir, {source = listAlbum, gps = coordinates, read = photoBytes} = {}) {
  const start = Date.now();
  const album = await source(albumUrl(url));
  const listed = Date.now();
  const sample = await sampleReelLocations(album.items, async key => {
    try { return await gps(key); }
    catch (e) { if (e.throttled || !(e instanceof AlbumError)) throw e; return null; }
  });
  const probed = Date.now();
  if (!sample.located) throw new AlbumError('선택한 사진에서 위치 정보를 찾지 못했어요.');
  const {plan, journey} = planReelAlbum({...album, items: sample.items});
  const selection = reelSelection(plan, journey);
  const usable = [];
  for (let i = 0; i < selection.queue.length; i += 4) {
    const batch = selection.queue.slice(i, i + 4);
    const results = await Promise.allSettled(batch.map(async row => {
      let raw;
      try { raw = await read(row.photo.source); }
      catch (e) { if (e.throttled || !(e instanceof AlbumError)) throw e; return null; }
      let jpg;
      try { jpg = await resize(raw, 1920, PHOTO_LIMIT); }
      catch { return null; }
      await fs.writeFile(path.join(dir, 'p' + row.key + '.jpg'), jpg, {mode: 0o600});
      return {...row, coverScore: await scoreCover(jpg)};
    }));
    for (const r of results) {
      if (r.status === 'rejected') throw r.reason;
      if (r.value) usable.push(r.value);
    }
  }
  const {cut, stops} = createCut(plan, selection, usable);
  await fs.writeFile(path.join(dir, 'cut.json'), JSON.stringify(cut), {mode: 0o600});
  await fs.writeFile(path.join(dir, 'stops.json'), JSON.stringify(stops), {mode: 0o600});
  // Only selected stops survive in the private record. No Google URLs or raw EXIF.
  const used = new Set(usable.map(x => x.stop));
  const privatePlan = {...plan, stops: plan.stops.filter(s => used.has(s)).map(({candidates, ...rest}) => rest)};
  return {plan: privatePlan, stats: {template: TEMPLATE, listed: album.items.length,
    checked: sample.checked, located: sample.located, imageRequests: selection.queue.length,
    photos: usable.length, scenes: cut.route.length, listMs: listed - start,
    gpsMs: probed - listed, prepareMs: Date.now() - start}};
}

async function encode(dir, assets) {
  const file = path.join(dir, 'film.mp4');
  await execFile('bash', [path.join(__dirname, 'encode.sh')], {
    cwd: __dirname, env: {...process.env, REEL_INPUT: dir, REEL_ASSETS: assets,
      REEL_OUTPUT_DIR: dir, REEL_FILENAME: 'film.mp4', REEL_TITLE: 'MileCatch Travel'},
  });
  const {stdout} = await execFile('ffprobe', ['-v','error','-show_entries',
    'stream=codec_name,width,height,duration,nb_frames,r_frame_rate','-of','json',file]);
  const [video, audio] = JSON.parse(stdout).streams;
  const bytes = await fs.readFile(file);
  if (!(validMp4(bytes) && video?.codec_name === 'h264' && video.width === 1080 &&
      video.height === 1920 && video.r_frame_rate === '30/1' && Number(video.nb_frames) === 720 &&
      Number(video.duration) === 24 && audio?.codec_name === 'aac' && Math.abs(Number(audio.duration) - 24) < .03)) {
    throw Error('Invalid output');
  }
  return bytes;
}

async function renderAlbum(url, {assets = process.env.REEL_ASSETS || defaultAssets,
  tmp = os.tmpdir(), encoder = encode, ...io} = {}) {
  const dir = await fs.mkdtemp(path.join(tmp, 'mc-reel-'));
  const start = Date.now();
  try {
    const {plan, stats} = await prepare(url, dir, io);
    const bytes = await encoder(dir, path.resolve(assets));
    return {plan, bytes, stats: {...stats, bytes: bytes.length, totalMs: Date.now() - start}};
  } finally {
    await fs.rm(dir, {recursive: true, force: true});
  }
}

// Called only by trusted queue code with a server-generated ID and authenticated UID.
// Do not expose this interface to browsers. No automatic Cloud Run deployment.
async function runFreeJob({db, bucket, uid, id, url}) {
  const {reserveFreeReel, publishFreeReel} = require('../../functions/travel/reelPublish');
  const {scheduleExpiry} = require('../../functions/travel/reelExpiry');
  const reservation = await reserveFreeReel({db, uid, id});
  if (reservation.reused) {
    await scheduleExpiry(uid, reservation);
    return reservation;
  }
  const {plan, bytes, stats} = await renderAlbum(url);
  const result = await publishFreeReel({db, bucket, uid, id, plan, bytes});
  await scheduleExpiry(uid, result);
  return {...result, stats};
}

if (require.main === module) {
  // Read a single private share link via stdin. Never echo the URL or put it in argv.
  (async () => {
    let url = '';
    for await (const chunk of process.stdin) {
      url += chunk;
      if (url.length > 2050) throw Error('Invalid input');
    }
    const {bytes, stats} = await renderAlbum(url.trim());
    const dir = path.resolve(__dirname, '../../build/travel-reel');
    await fs.mkdir(dir, {recursive:true, mode:0o700});
    const name = 'Postcards-' + Date.now() + '.mp4';
    await fs.writeFile(path.join(dir, name), bytes, {mode:0o600,flag:'wx'});
    console.log(JSON.stringify({file:name, ...stats}));
  })().catch(e => {
    console.error(e instanceof AlbumError ? e.message : '여행 영상을 만들지 못했습니다.');
    process.exitCode = 1;
  });
}
module.exports = {renderAlbum, runFreeJob, scoreCover};
