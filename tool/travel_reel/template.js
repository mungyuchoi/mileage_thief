// The approved "Alpine Postcards" cut. The edit contains no links or source IDs.
'use strict';
const {countries, cities} = require('../../asset/travel/places.json');
const DAY = 86400000;
const MAX_IMAGES = 26;
const TEMPLATE = 'alpine-postcards-v1';

function kilometres(a, b) {
  const rad = Math.PI / 180;
  const hav = d => Math.sin(d * rad / 2) ** 2;
  return 12742 * Math.asin(Math.min(1, Math.sqrt(hav(b.lat - a.lat) +
    Math.cos(a.lat * rad) * Math.cos(b.lat * rad) * hav(b.lng - a.lng))));
}

// Anchor the beginning and end and then fill gaps. Reward different days,
// different locations and well-covered visits without overweighting a flight.
function highlights(visits) {
  if (visits.length <= 8) return visits;
  const selected = new Set([0, visits.length - 1]);
  while (selected.size < 8) {
    let best, score = -1;
    visits.forEach((v, i) => {
      if (selected.has(i)) return;
      const prev = [...selected];
      const gap = Math.min(...prev.map(j => Math.abs(j - i)));
      const distance = Math.min(80, ...prev.map(j => kilometres(v, visits[j])));
      const newDay = prev.every(j => visits[j].visitDate !== v.visitDate);
      const rank = Math.log2(1 + gap) + Math.log2(1 + distance) * 0.46 +
        Math.log2(1 + v.candidates.length) * 0.45 + (newDay ? 1 : 0);
      if (rank > score) { best = i; score = rank; }
    });
    selected.add(best);
  }
  return visits.filter((_, i) => selected.has(i));
}

function country(stop) {
  return countries.find(c => c.id === stop.countryId)?.nameEn.toUpperCase() || 'TRAVEL';
}

const swissNames = new Map([
  ['Bern','베른'], ['Luzern','루체른'], ['Villeneuve','빌뇌브'], ['Zermatt','체르마트'],
  ['Kandersteg','칸더슈테크'], ['Lauterbrunnen','라우터브루넨'], ['Grindelwald','그린델발트'],
  ['Brienz','브리엔츠'], ['Interlaken','인터라켄'], ['Thun','툰'], ['Montreux','몽트뢰'],
  ['Zürich','취리히'], ['Lausanne','로잔'], ['Genève','제네바'],
]);

function label(stop) {
  const city = cities.find(c => c.countryId === stop.countryId && kilometres(c, stop) < 7);
  const name = stop.name.replace(/ 인근$/, '');
  const english = city?.nameEn || (/[a-z]/i.test(name) ? name : country(stop));
  const local = stop.countryId === 'ch' && swissNames.get(name);
  return [english.toUpperCase(), city?.nameKo || local || (/[가-힣]/.test(name) ? name : stop.countryName)];
}

function destinationVisits(visits) {
  // Connections and the first/last picture at home can outweigh an entire
  // country at the ends of a route. Keep genuine multi-country road trips.
  const groups = new Map();
  for (const visit of visits) {
    if (!groups.has(visit.countryId)) groups.set(visit.countryId, []);
    groups.get(visit.countryId).push(visit);
  }
  const count = list => list.reduce((sum, visit) => sum + visit.candidates.length, 0);
  const total = count(visits);
  for (const [code, group] of groups) {
    if (code === 'zz' || count(group) < .65 * total ||
        new Set(group.map(s => s.visitDate)).size < 3) continue;
    const start = visits.indexOf(group[0]), end = visits.indexOf(group.at(-1));
    const legs = [visits.slice(0, start), visits.slice(end + 1)];
    if (legs.some(leg => leg.length && Date.parse(leg.at(-1).visitDate) - Date.parse(leg[0].visitDate) > DAY)) continue;
    return visits.slice(start,end + 1);
  }
  return visits;
}

const HOUR = DAY / 24;
const known = s => /^[a-z]{2}$/.test(s.countryId) && s.countryId !== 'zz';
const sea = /크루즈|훼리|페리|배편|배 타고|배타고|여객선|선박|\b(?:cruise|ferry)\b/i;
const firstShot = stop => Math.min(...stop.candidates.map(p => p.time));
const lastShot = stop => Math.max(...stop.candidates.map(p => p.time));

// Only the initial, outbound crossing can introduce an airplane. In
// particular, the two ends of a multi-country album are not a flight.
function koreaDeparture(journey, title) {
  const i = journey.findIndex(stop => stop.countryId !== 'kr');
  if (i <= 0 || !known(journey[i]) || sea.test(title)) return null;
  const from = journey[i - 1], to = journey[i];
  const hours = (firstShot(to) - lastShot(from)) / HOUR;
  const distance = kilometres(from, to);
  if (!(hours > 0 && hours <= 48) || distance < 100 || distance / hours > 1250) return null;
  return [from, to];
}

function roadHint(title) {
  // Camper ownership/rental cannot be inferred from an itinerary or campsite.
  const compact = title.replaceAll(' ', '');
  if (sea.test(title) || /뚜벅|노렌트|(?:렌[트터]카?|차)없|도보|자전거|기차|열차|철도|대중교통|버스|트레킹|하이킹/.test(compact) ||
    /\b(?:rail|train|bike|cycling|walking|hiking|bus|car free|without a car)\b/i.test(title)) return 'pin';
  if (/캠핑카|캠퍼밴|모터홈|카라반/.test(compact) ||
    /\b(?:camper(?:van)?|camping car|motor ?home|caravan|rv|vanlife)\b/i.test(title)) return 'camper';
  if (/렌[트터]카|자가용|자동차|승용차|드라이브|로드트립|차박/.test(compact) ||
    /\b(?:road ?trip|car|driving|drive)\b/i.test(title)) return 'car';
  return null;
}

// Coarse land polygons are useful as a veto for long island/mainland
// crossings, not as a road network. Small islands may not be in this atlas.
function sameLand(a, b) {
  function inside({lng, lat}, ring) {
    let hit = false;
    for (let i = 0, j = ring.length-1; i < ring.length; j = i++) {
      const [x,y] = ring[i], [u,v] = ring[j];
      if ((y > lat) !== (v > lat) && lng < x + (u-x)*(lat-y)/(v-y)) hit = !hit;
    }
    return hit;
  }
  return require('../../asset/travel/world.json').some(ring => inside(a, ring) && inside(b, ring));
}

function roadSpan(a, b, explicit) {
  const distance = kilometres(a, b);
  const hours = (firstShot(b) - lastShot(a)) / HOUR;
  const speed = distance / hours;
  if (!(hours > 0) || !known(a) || a.countryId !== b.countryId ||
      (distance > 80 && !sameLand(a, b))) return false;
  return explicit ? distance >= 1.5 && distance <= 500 && speed <= 140 :
    distance >= 10 && distance <= 200 && hours <= 5 && speed >= 15 && speed <= 110;
}

function roadMarkers(scenes, journey, title) {
  const hint = roadHint(title);
  if (hint === 'pin') return scenes.slice(1).map(() => 'pin');
  // Without an explicit hint, require consecutive plausible legs among the
  // actual samples. A single gap in a highlights montage proves very little.
  const legs = hint ? [] : journey.slice(1).map((b, i) => roadSpan(journey[i], b, false));
  const supported = legs.map((ok, i) => ok && (legs[i-1] || legs[i+1]));
  return scenes.slice(1).map((to, i) => {
    const from = scenes[i], left = journey.indexOf(from), right = journey.indexOf(to);
    if (left < 0 || right <= left || !roadSpan(from, to, true)) return 'pin';
    // With a named vehicle, walking around one stop should not cancel a
    // whole day of driving. Still rule out hidden international/long jumps.
    if (hint) {
      const local = journey.slice(left+1, right+1).every((s, j) =>
        s.countryId === from.countryId && kilometres(journey[left+j], s) <= 500);
      return local ? hint : 'pin';
    }
    return supported.slice(left, right).every(Boolean) ? 'car' : 'pin';
  });
}

function reelSelection(plan, journey = plan.stops) {
  const visits = plan.stops.filter(s => s.candidates.length);
  if (visits.length < 2) throw Error('두 곳 이상에서 촬영한 위치 사진이 필요해요.');
  const title = (plan.title || '').normalize('NFKC').replace(/[\s_-]+/g, ' ').trim();
  const departure = koreaDeparture(journey, title);
  // Only separate a short transit leg when there is a substantial destination.
  const groups = [[]];
  for (const v of visits) {
    const previous = groups.at(-1).at(-1);
    if (previous && kilometres(previous, v) > 1200) groups.push([]);
    groups.at(-1).push(v);
  }
  const main = groups.find(g => g.length >= 3 && g.length >= visits.length * 0.65);
  let local = destinationVisits(main || visits);
  // Nearby destinations (e.g. Japan) also deserve a local map. Do not
  // include a brief Korean airport stop in the driving sequence.
  if (departure && local.includes(departure[0])) {
    const abroad = local.filter(s => s.countryId !== 'kr');
    if (abroad.length >= 2 && local.slice(local.indexOf(abroad[0]), local.indexOf(abroad.at(-1))+1)
        .every(s => s.countryId !== 'kr')) local = abroad;
  }
  const scenes = highlights(local);
  const travel = departure || scenes.slice(0, 2);
  const queue = [];
  const used = new Set();
  const add = (stop, index) => {
    const photo = stop.candidates[index];
    if (!photo || used.has(photo.source) || queue.length >= MAX_IMAGES) return;
    used.add(photo.source);
    queue.push({stop, photo, key: 's' + (queue.length + 1)});
  };
  // A single candidate from every scene comes before any extra close-ups.
  for (const v of [...scenes, ...travel]) add(v, 0);
  for (let j = 1; j < 5; j++) for (const v of scenes) add(v, j);
  return {scenes, travel, queue, journey, title, outbound: !!departure};
}

const dateStamp = d => new Date(d).toLocaleDateString('en-GB',
    {day: '2-digit', month: 'short', timeZone: 'UTC'}).toUpperCase();

function createCut(plan, selection, successful) {
  const photos = stop => successful.filter(row => row.stop === stop);
  const scenes = selection.scenes.filter(s => photos(s).length);
  if (scenes.length < 2) throw Error('영상을 만들 수 있는 여행지가 부족해요.');
  const flying = selection.outbound && selection.travel.every(s => photos(s).length);
  const travel = flying ? selection.travel : scenes.slice(0, 2);
  const legs = roadMarkers(scenes, selection.journey, selection.title);
  const vehicle = legs.find(mode => mode !== 'pin') || 'pin';
  const stops = [...new Set([...travel, ...scenes])];
  const id = stop => stops.indexOf(stop) + 1;
  const rows = stops.map(s => ({i: id(s), date: s.visitDate, lat: s.lat, lng: s.lng}));
  const route = scenes.map((v, i) => {
    const next = scenes[i + 1] || scenes[i - 1];
    const zoom = Math.max(1.1, Math.min(3.4, 83 / Math.max(1, kilometres(v, next))));
    const pics = photos(v).slice(0, 3).sort((a, b) => a.photo.time - b.photo.time).map(x => x.key);
    return [id(v), ...label(v), zoom, pics];
  });
  const all = scenes.flatMap(photos).sort((a, b) => a.photo.time - b.photo.time);
  const pick = fraction => all[Math.round((all.length - 1) * fraction)].key;
  const cover = all.reduce((a,b) => b.coverScore > a.coverScore ? b : a);
  const opener = [...new Set([cover.key, pick(.25), pick(.84), ...all.map(row => row.key)])].slice(0,3);
  if (opener.length < 3) opener.push(cover.key);
  const extra = all.filter(row => !route.some(s => s[4].includes(row.key)));
  const first = plan.startDate, end = plan.endDate;
  const countries = new Set(scenes.map(s => s.countryId));
  const destination = countries.size === 1 ? country(scenes[0]) : vehicle === 'pin' ? 'MY TRIP' : 'ON THE ROAD';
  const swiss = countries.size === 1 && countries.has('ch');
  const fromYear = first.slice(0,4) === end.slice(0,4) ? '' : ' ' + first.slice(0,4);
  const dates = (first === end ? '' : dateStamp(first) + fromYear + '  –  ') + dateStamp(end) + ' ' + end.slice(0,4);
  const cut = {
    template: TEMPLATE, first, dates, days: 1 + (Date.parse(end) - Date.parse(first)) / DAY,
    destination, swiss, title: swiss ? 'SWISS' : destination,
    opener,
    flight: travel.map(id), transit: travel.map(s => ({title: flying ? country(s) : label(s)[0], code: s.countryId.toUpperCase(),
      picture: photos(s)[0].key, day: 1 + (Date.parse(s.visitDate) - Date.parse(first)) / DAY})),
    longHaul: flying, vehicle, legs, route,
    flash: [0.12, .42, .63, .91].map((f, j) => extra[j]?.key || pick(f)),
  };
  return {cut, stops: rows};
}

module.exports = {TEMPLATE, MAX_IMAGES, highlights, reelSelection, createCut};
