'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {planAlbum, planReelAlbum} = require('../../functions/travel/albumPlan');
const {createCut, reelSelection, MAX_IMAGES} = require('./template');

const icn = [37.46,126.45], seoul = [37.57,126.98], jeju = [33.5,126.49];
const osaka = [34.69,135.5], kyoto = [35.01,135.77], nara = [34.68,135.8];
const bern = [46.95,7.44], luzern = [47.05,8.31], zurich = [47.38,8.54];
const london = [51.5,-.12], la = [34.05,-118.24], nyc = [40.71,-74.01];
const hour = 3600000;

function album(points, title = 'Our holiday') {
  // All decisions must follow capture order irrespective of album order.
  const items = points.map(([h,[lat,lng]],i) => ({
    id: 'test'+i, source: 'unpublished-'+i, lat,lng, time: Date.UTC(2025,8,23)+h*hour,
  })).reverse();
  return {items,title};
}

function edit(input, skip) {
  const {plan,journey} = planReelAlbum(input);
  const selection = reelSelection(plan,journey);
  const usable = selection.queue.filter(row => row.photo.id !== skip);
  assert.ok(selection.queue.length <= MAX_IMAGES);
  assert.equal(new Set(selection.queue.map(row=>row.photo.source)).size,selection.queue.length);
  const {cut} = createCut(plan,selection,usable);
  assert.equal(cut.legs.length,cut.route.length-1);
  assert(!JSON.stringify(cut).includes('unpublished-'));
  return cut;
}

test('leave Korea from the last Korean stop, even on a nearby Japan trip or round trip', () => {
  const cut = edit(album([[0,seoul],[1,icn],[4,osaka],[6,kyoto],[10,nara],[24,icn]]));
  assert.equal(cut.longHaul,true);
  assert.deepEqual(cut.transit.map(x=>x.code),['KR','JP']);
  assert.equal(cut.destination,'JAPAN');
  assert.equal(cut.route.length,3);
});

test('flight evidence survives airport trimming but stays out of the saved destination map', () => {
  const input = album([[0,icn],[14,bern],[15,bern],[16,bern],[17,bern],
    [38,luzern],[39,luzern],[40,luzern],[41,luzern],[62,zurich],[63,zurich],[64,zurich],[65,zurich],[80,icn]],'스위스 캠핑카 여행');
  const {plan,journey} = planReelAlbum(input);
  assert.deepEqual(plan,planAlbum(input));
  assert.equal(journey[0].countryId,'kr');
  assert.deepEqual(plan.stops.map(s=>s.countryId),['ch','ch','ch']);
  const cut = edit(input);
  assert.equal(cut.longHaul,true);
  assert.deepEqual(cut.legs,['camper','camper']);
  const fallback = edit(input,'test0');
  assert.equal(fallback.longHaul,false);
  assert.deepEqual(fallback.transit.map(x=>x.code),['CH','CH']);
});

test('no airplane for overseas-only routes, arrival in Korea, Korea in the middle, domestic or uncertain crossings', () => {
  for (const input of [
    album([[0,la],[7,nyc]]),
    album([[0,london],[12,nyc]],'인천 출발'),
    album([[0,osaka],[3,icn]]),
    album([[0,osaka],[12,icn],[33,bern]]),
    album([[0,seoul],[10,jeju]],'렌터카'),
    album([[0,icn],[80,osaka]]),
    album([[0,icn],[6,osaka]],'오사카 페리 여행'),
    album([[0,icn],[1,london]]),
    album([[0,icn],[6,[15,159]],[14,nyc]]),
  ]) {
    const cut = edit(input);
    assert.equal(cut.longHaul,false);
    assert.equal(cut.vehicle,'pin');
  }
});

test('camper requires explicit evidence and ordinary car and walking captions do not carry over', () => {
  const itinerary = [[0,bern],[20,luzern],[40,zurich]];
  for (const [title, expected] of [
    ['스위스 캠핑 여행','pin'],['Swiss hiking','pin'],['캠핑 카 여행','camper'],
    ['Swiss motorhome','camper'],['Road Trip','car'],['렌터카','car'],
    ['렌트카 없이 뚜벅이','pin'],['렌트카와 기차','pin'],['Swiss RV','camper'],
  ]) {
    const cut = edit(album(itinerary,title));
    assert.equal(cut.longHaul,false);
    assert.deepEqual(cut.legs,[expected,expected], title);
  }
});

test('two plausible consecutive legs may suggest a car, isolated or fast jumps never do', () => {
  const itinerary = [[0,bern],[1.5,luzern],[2.5,zurich],[4,london]];
  assert.deepEqual(edit(album(itinerary)).legs,['car','car','pin']);
  assert.deepEqual(edit(album(itinerary,'기차 여행')).legs,['pin','pin','pin']);
  assert.equal(edit(album(itinerary.slice(0,2))).vehicle,'pin');
  assert.equal(edit(album([[0,bern],[.1,luzern]],'캠핑카')).vehicle,'pin');
  assert.equal(edit(album([[0,seoul],[3,[37.574,126.979]]],'렌트카')).vehicle,'pin');
});

test('a short walking detour does not erase the named camper between highlights', () => {
  const input = album([[0,bern],[3,[46.951,7.441]],[6,luzern]], '캠핑카');
  const cut = edit(input,'test1');
  assert.deepEqual(cut.legs,['camper']);
});
