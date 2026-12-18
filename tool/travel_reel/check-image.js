// Build-time smoke test. No album, cloud credentials, or runtime job needed.
'use strict';
const path = require('node:path');
const assert = require('node:assert/strict');
const {createRequire} = require('node:module');
const fromFunctions = createRequire(require.resolve('../../functions/package.json'));
const sharp = fromFunctions('sharp');
const {GlobalFonts, createCanvas} = require('@napi-rs/canvas');
const fs = require('node:fs');
const {execFileSync} = require('node:child_process');

// Exercise both intros inside the Linux image before allowing a rollout.
async function checkFrames() {
  const {renderAlbum} = require('./job');
  const image = await sharp({create:{width:96,height:120,channels:3,background:'#abcdee'}}).jpeg().toBuffer();
  const local = [[34.69,135.5], [35.01,135.77], [34.68,135.8]];
  for (const outbound of [false,true]) {
    const points = outbound ? [[37.46,126.45], ...local] : local;
    const items = points.map((_, i) => ({source:'shot'+i, id:'id'+i, time:Date.UTC(2025,5,i+1)}));
    await renderAlbum('https://photos.app.goo.gl/BuildTest', {
      source: async () => ({title:outbound ? 'Road trip' : 'Walking', items}),
      gps: async key => {
        const [lat,lng] = points[Number(key.slice(4))];
        return {lat,lng};
      },
      read: async () => image,
      encoder: async dir => {
        const cut = JSON.parse(fs.readFileSync(path.join(dir,'cut.json')));
        assert.equal(cut.longHaul, outbound);
        assert.equal(cut.vehicle, outbound ? 'car' : 'pin');
        execFileSync(process.execPath, [path.join(__dirname,'render.js'),'proof','2.5','3.3','5','23'],
          {env:{...process.env, REEL_INPUT:dir}});
        const meta = await sharp(path.join(dir, 'proof.jpg')).metadata();
        assert.equal(meta.width, 1350);
        return Buffer.alloc(0);
      },
    });
  }
}

async function main() {
  const assets = process.env.REEL_ASSETS;
  const korean = process.env.REEL_KOREAN_FONT;
  require('./job');
  require('../../functions/travel/reelPublish');
  for (const pkg of ['firebase-admin/functions', 'firebase-admin/firestore', 'firebase-admin/storage',
    'exifr', 'cities.json', '@rapideditor/country-coder']) fromFunctions(pkg);
  const map = await sharp(path.join(assets, 'geo/alps.jpg')).metadata();
  assert.equal(map.width, 7168);
  assert.equal(map.height, 8192);
  for (const font of ['Anton','Plus','Caveat','Yellowtail']) {
    assert.ok(GlobalFonts.registerFromPath(path.join(assets, font + '.ttf'), font), font);
  }
  assert.ok(GlobalFonts.registerFromPath(korean, 'Korean'));
  const context = createCanvas(200, 100).getContext('2d');
  context.font = '28px Korean';
  assert.ok(context.measureText('여행 기록').width > 50);
  assert.equal(context.canvas.data().length, 200 * 100 * 4);
  await checkFrames();
}
main().catch(error => { console.error(error); process.exitCode = 1; });
