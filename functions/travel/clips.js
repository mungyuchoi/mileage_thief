/* eslint-disable require-jsdoc, max-len */
"use strict";
const {pipeline} = require("node:stream/promises");
const {HttpsError} = require("firebase-functions/v2/https");
const {CLIP_LIMIT} = require("./model");

// Walk actual ISO BMFF boxes instead of looking for signatures in arbitrary
// payload bytes. Buffer slices share the original allocation, including mdat.
function* boxes(bytes) {
  let count = 0;
  for (let offset = 0; offset < bytes.length;) {
    if (++count > 100000 || bytes.length - offset < 8) throw new Error("Invalid box");
    let size = bytes.readUInt32BE(offset);
    const type = bytes.toString("latin1", offset + 4, offset + 8);
    let header = 8;
    if (size === 1) {
      if (bytes.readUInt32BE(offset + 8) !== 0) throw new Error("Oversize box");
      size = bytes.readUInt32BE(offset + 12);
      header = 16;
    } else if (size === 0) {
      size = bytes.length - offset;
    }
    if (size < header || size > bytes.length - offset) throw new Error("Invalid box length");
    yield {type, data: bytes.subarray(offset + header, offset + size)};
    offset += size;
  }
}

function hasVideoTrack(movie) {
  for (const track of boxes(movie)) {
    if (track.type !== "trak") continue;
    for (const media of boxes(track.data)) {
      if (media.type !== "mdia") continue;
      for (const handler of boxes(media.data)) {
        if (handler.type === "hdlr" && handler.data.toString("latin1", 8, 12) === "vide") return true;
      }
    }
  }
  return false;
}

function validMp4(bytes) {
  if (bytes.length > CLIP_LIMIT || bytes.toString("latin1", 4, 8) !== "ftyp") return false;
  let format = false;
  let video = false;
  let payload = false;
  try {
    for (const box of boxes(bytes)) {
      if (box.type === "ftyp") {
        const brand = box.data.toString("latin1", 0, 4);
        format = box.data.length >= 8 && /^(?:isom|iso[2-9]|mp4[12]|avc1|hvc1|M4V |MSNV|dash)$/.test(brand);
      }
      if (box.type === "moov") video = hasVideoTrack(box.data);
      if (box.type === "mdat" && box.data.length) payload = true;
    }
  } catch (_) {
    return false;
  }
  return format && video && payload;
}

async function metadata(file) {
  try {
    return (await file.getMetadata())[0];
  } catch (error) {
    if (error.code === 404) return null;
    throw error;
  }
}

function validMetadata(info) {
  return info && Number(info.size) > 0 && Number(info.size) <= CLIP_LIMIT &&
    info.contentType === "video/mp4" && (!info.contentEncoding || info.contentEncoding === "identity");
}

function invalidClip() {
  return new HttpsError("invalid-argument", "25MB 이하의 MP4 동영상을 선택해주세요.");
}

function reusedClip() {
  return new HttpsError("failed-precondition", "이미 사용한 동영상 ID예요. 영상을 다시 선택해주세요.");
}

async function validateClips(bucket, trip, previous) {
  const old = new Map((previous.stops || []).filter((s) => s.clipId).map((s) => [s.clipId, s.id]));
  const clips = trip.stops.filter((stop) => stop.clipId);
  // One bounded clip in memory per request. Fresh writes never inherit an
  // uploader-supplied download token, encoding, ACL or filename.
  for (const {id, clipId} of clips) {
    if (old.has(clipId) && old.get(clipId) !== id) throw reusedClip();
    const path = `${trip.uid}/${trip.id}/${clipId}/clip.mp4`;
    const staged = bucket.file("tripPhotos/" + path);
    const source = await metadata(staged);
    if (!source && old.has(clipId)) continue;
    if (source && !validMetadata(source)) throw invalidClip();
    const final = bucket.file("tripMedia/" + path);
    let info = await metadata(final);
    if (!info) {
      if (!source) throw new HttpsError("failed-precondition", "동영상 업로드를 완료한 후 저장해주세요.");
      const pinned = bucket.file(staged.name, {generation: source.generation});
      const [bytes] = await pinned.download({decompress: false});
      if (bytes.length !== Number(source.size) || !validMp4(bytes)) throw invalidClip();
      try {
        await final.save(bytes, {resumable: false, preconditionOpts: {ifGenerationMatch: 0},
          metadata: {contentType: "video/mp4", cacheControl: "private, no-store",
            metadata: {mcstop: id}}});
      } catch (error) {
        if (error.code !== 412) throw error;
      }
      info = await metadata(final);
    }
    if (!validMetadata(info) || !info.metadata || info.metadata.firebaseStorageDownloadTokens) {
      throw new HttpsError("failed-precondition", "동영상을 안전하게 저장하지 못했어요.");
    }
    // Retries may stage the same bytes again. Never replace bytes under a
    // previously shared URL, even if the caller supplies the same clip ID.
    if (info.metadata.mcstop !== id || (source && (!source.md5Hash || source.md5Hash !== info.md5Hash))) {
      throw reusedClip();
    }
    if (source) await staged.delete({ignoreNotFound: true, ifGenerationMatch: source.generation});
  }
}

// A player can probe the first bytes, seek, or request the file suffix.
function byteRange(header, size) {
  const match = /^bytes=(\d*)-(\d*)$/i.exec(header.trim());
  if (!match || (!match[1] && !match[2])) return null;
  const first = Number(match[1]);
  const last = Number(match[2]);
  if (!Number.isSafeInteger(first) || !Number.isSafeInteger(last)) return null;
  const start = match[1] ? first : Math.max(0, size - last);
  const end = match[1] && match[2] ? Math.min(size - 1, last) : size - 1;
  return start <= end ? {start, end} : null;
}

async function sendClip(req, res, file) {
  const info = await metadata(file);
  if (!validMetadata(info) || (info.metadata && info.metadata.firebaseStorageDownloadTokens)) {
    res.sendStatus(404); return;
  }
  const size = Number(info.size);
  const header = req.get("Range");
  const range = header ? byteRange(header, size) : null;
  res.set("Access-Control-Expose-Headers", "Accept-Ranges, Content-Range, Content-Length");
  res.set("Accept-Ranges", "bytes");
  if (header && !range) {
    res.set("Content-Range", `bytes */${size}`).status(416).end(); return;
  }
  const length = range ? range.end - range.start + 1 : size;
  if (range) {
    res.status(206).set("Content-Range", `bytes ${range.start}-${range.end}/${size}`);
  }
  res.type("video/mp4").set("Content-Length", String(length));
  if (req.method === "HEAD") {
    res.end(); return;
  }
  // Gen 2 functions permit 10 MB streamed and 32 MB non-streamed responses.
  // Stream small ranges, and send larger requests in one bounded response.
  const options = {...(range || {}), decompress: false};
  if (length <= 8000000) {
    await pipeline(file.createReadStream(options), res);
  } else {
    const [bytes] = await file.download(options);
    if (bytes.length !== length) throw new Error("Incomplete clip response");
    res.end(bytes);
  }
}

module.exports = {validMp4, byteRange, validateClips, reusedClip, sendClip};
