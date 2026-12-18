'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {execFile} = require('node:child_process');
const {promisify} = require('node:util');
const fs = require('node:fs/promises');
const path = require('node:path');
const os = require('node:os');
const sharp = require('../../functions/node_modules/sharp');
const {renderAlbum} = require('./job');
const {createCut, reelSelection, MAX_IMAGES, TEMPLATE} = require('./template');
const {layout} = require('./map');
const url = 'https://photos.app.goo.gl/fictionalTravelTest';
const positions = [[37.57,126.98],[37.75,128.89],[36.35,127.38],[35.82,127.15],
  [35.16,126.85],[35.18,129.07],[35.87,128.60],[37.44,126.70]];
const rows = Array.from({length:5500}, (_, i) => ({id:'x'+i, time:Date.UTC(2025,8,26) +
  Math.floor(i*8/5500) * 86400000 + i*1000, source:'private-photo-'+i}));
const source = async () => ({items:rows, title:'사진 여행'});
const gps = async key => {
  const [lat,lng]=positions[Math.floor(Number(key.slice(14))*8/5500)];
  return {lat,lng};
};
async function fixture(t) {
  const tmp = await fs.mkdtemp(path.join(os.tmpdir(), 'mc-job-test-'));
  t.after(() => fs.rm(tmp, {recursive:true, force:true}));
  return tmp;
}

test('5500 rows to one private film, capped probes, metadata stripped and working files removed', async t => {
  const tmp = await fixture(t);
  const jpeg = await sharp({create:{width:85,height:92,channels:3,background:'#a6d8d9'}})
      .withMetadata({orientation:6}).jpeg().toBuffer();
  const requests = new Set();
  const read = async key => {
    assert(!requests.has(key));
    requests.add(key);
    return jpeg;
  };
  const encoder = async (dir, assets) => {
    const cut = JSON.parse(await fs.readFile(path.join(dir, 'cut.json')));
    assert.equal(cut.template,TEMPLATE);
    assert.equal(cut.swiss,false);
    assert.equal(cut.days,8);
    assert.equal(cut.route.length,8);
    assert(!JSON.stringify(cut).includes('private-photo'));
    for (const key of [...cut.flash, ...cut.opener, ...cut.transit.map(s=>s.picture), ...cut.route.flatMap(s=>s[4])]) {
      const meta = await sharp(path.join(dir, 'p'+key+'.jpg')).metadata();
      assert.equal(meta.exif,undefined);
    }
    if (process.env.REEL_PROOF) {
      await promisify(execFile)(process.execPath, [path.join(__dirname,'render.js'),'proof','0.1','2.4','4.7','13.4','23.5'],
          {env:{...process.env,REEL_INPUT:dir,REEL_ASSETS:assets}});
      await fs.copyFile(path.join(dir,'proof.jpg'),process.env.REEL_PROOF);
    }
    return Buffer.from('synthetic film');
  };
  const {plan,stats} = await renderAlbum(url,{source,gps,read,encoder,tmp});
  assert.equal(stats.checked,96);
  assert.equal(stats.photos,MAX_IMAGES);
  assert.equal(requests.size,MAX_IMAGES);
  assert(!JSON.stringify(plan).includes('private-photo'));
  assert.equal(plan.stops.length,8);
  assert.deepEqual(await fs.readdir(tmp),[]);
});

test('no sampled GPS never falls back to a full scan or image downloads', async t => {
  const tmp = await fixture(t);
  let count=0;
  await assert.rejects(renderAlbum(url, {source,tmp,gps:async () => {count++;return null;},
    read:assert.fail, encoder:assert.fail}),/위치/);
  assert.equal(count,96);
  assert.deepEqual(await fs.readdir(tmp),[]);
});

test('encoder failure also clears photos and coordinates', async t => {
  const tmp=await fixture(t);
  const jpg=await sharp({create:{width:64,height:64,channels:3,background:'#333333'}}).jpeg().toBuffer();
  await assert.rejects(renderAlbum(url,{tmp,source,gps,read:async()=>jpg,
    encoder:async()=>{throw Error('test encode failure');}}),/test encode/);
  assert.deepEqual(await fs.readdir(tmp),[]);
});

test('two stops crossing the date line use a local overview and no Swiss labels', () => {
  const stops = [179.85,-179.9].map((lng,i) => ({lat:-16,lng,visitDate:'2025-12-30',name:'Island',
    countryId:'fj',countryName:'피지',candidates:[{time:i,source:'photo'+i}]}));
  const plan={startDate:'2025-12-30',endDate:'2025-12-30',stops};
  const choice=reelSelection(plan);
  const edit=createCut(plan, choice, choice.queue);
  const {cut}=edit;
  assert.equal(cut.swiss,false);
  assert.equal(cut.route.length,2);
  assert.equal(cut.days,1);
  const view=layout(cut,edit.stops,false);
  assert(Math.abs(view.project(179.85,-16)[0]-view.project(-179.9,-16)[0])<980);
  assert(Number.isFinite(view.overviewZoom));
});

test('short connections at either end stay out of the Swiss camper route', () => {
  const visits = [
    ['kr',37,127],['be',50.8,4.3],['ch',46.9,7.4],['ch',46.2,6.9],
    ['ch',46,7.75],['ch',46.6,7.8],['ch',47.05,8.3],['de',50.1,8.6],['kr',37,127],
  ].map(([countryId,lat,lng], i) => ({
    countryId, name:'Visit '+i, lat,lng, countryName:countryId,
    visitDate:'2025-10-0'+(i+1),candidates:Array.from({length:countryId==='ch'?3:1},
        (_,j) => ({source:i+'-'+j,time:Date.UTC(2025,9,i+1)+1000*j})),
  }));
  const plan={stops:visits,startDate:'2025-10-01',endDate:'2025-10-09'};
  const selection=reelSelection(plan);
  assert.deepEqual(selection.travel.map(s=>s.countryId),['kr','be']);
  assert.deepEqual(selection.scenes.map(s=>s.countryId),Array(5).fill('ch'));
  const {cut}=createCut(plan,selection,selection.queue);
  assert(cut.swiss && cut.longHaul);
  assert.deepEqual(cut.transit.map(s=>s.title),['SOUTH KOREA','BELGIUM']);
  assert.equal(cut.days,9);
  visits[4].countryId='it';
  assert(reelSelection(plan).scenes.includes(visits[4]));
});

test('portrait opener prefers a calm sky and detailed foreground to a flat crop', async () => {
  const {scoreCover}=require('./job');
  const jpg=colour=>sharp({create:{width:90,height:160,channels:3,background:colour}}).jpeg().toBuffer();
  const sky=await jpg('#338cdd');
  const grey=await jpg('#888888');
  assert(await scoreCover(sky)>await scoreCover(grey));
});
