'use strict';
const {cities} = require('../../asset/travel/places.json');
const world = require('../../asset/travel/world.json');
const R = Math.PI / 180;
const delta = (x, origin) => ((x - origin + 540) % 360) - 180;
const north = lat => -Math.asinh(Math.tan(Math.min(85, Math.max(-85, lat)) * R));
const span = values => Math.max(...values) - Math.min(...values);
const centre = values => (Math.max(...values) + Math.min(...values)) / 2;

// No map API per frame. Reuse the Swiss relief where it covers the route;
// elsewhere the bundled Natural Earth polygons form a lightweight vector map.
function layout(cut, stops, relief) {
  const scenes = cut.route.map(([i]) => stops.find(s => s.i === i));
  const origin = scenes[0].lng;
  const x = scenes.map(s => delta(s.lng, origin) * R);
  const y = scenes.map(s => north(s.lat));
  const longitude = origin + centre(x) / R;
  const latitude = centre(y);
  const scale = relief ? 262144 / (2 * Math.PI) :
    Math.min(950 / Math.max(.0001, span(x)), 1050 / Math.max(.0001, span(y)), 2000000);
  const project = relief ?
    (lng, lat) => [(lng + 180) / 360 * 262144 - 260 * 512, (north(lat) / (2 * Math.PI) + .5) * 262144 - 172 * 512] :
    (lng, lat) => [delta(lng, longitude) * R * scale, (north(lat) - latitude) * scale];
  const points = scenes.map(s => project(s.lng, s.lat));
  const bounds = [0, 1].map(axis => points.map(p => p[axis]));
  const overview = bounds.map(centre);
  const overviewZoom = Math.min(.91, 732 / span(bounds[0]), 850 / span(bounds[1]));
  const labels = [
    ...scenes.map((s, i) => [cut.route[i][1], ...points[i]]),
    ...cities.map(s => [s.nameEn, ...project(s.lng, s.lat)]),
  ];
  return {project, overview, overviewZoom, labels, scale};
}

// Keep path construction outside the frame loop. Unwrap each ring at the
// antimeridian so coastlines never draw horizontal stripes across the route.
function vectorMap(map, Path2D) {
  const rings = [];
  const wrap = Math.PI * 2 * map.scale;
  for (const ring of world) {
    let last;
    const points = ring.map(point => {
      let [x, y] = map.project(...point);
      if (last !== undefined) x += Math.round((last - x) / wrap) * wrap;
      last = x;
      return [x, y];
    });
    for (const offset of [-wrap, 0, wrap]) {
      if (points.every(([x]) => x + offset < -3500) || points.every(([x]) => x + offset > 3500) ||
          points.every(([,y]) => y < -3500) || points.every(([,y]) => y > 3500)) continue;
      const shape = new Path2D();
      points.forEach(([x, y], i) => i ? shape.lineTo(x + offset, y) : shape.moveTo(x + offset, y));
      shape.closePath();
      rings.push(shape);
    }
  }
  return (c, left, top, k) => {
    c.save();
    c.fillStyle = '#8accd4';
    c.fillRect(0, 0, 1080, 1920);
    c.scale(k, k);
    c.translate(-left, -top);
    c.lineWidth = 4 / k;
    c.strokeStyle = '#fff6d9';
    const colour = c.createLinearGradient(-720, -800, 920, 1200);
    colour.addColorStop(0, '#b9d7b3');
    colour.addColorStop(.55, '#e3e8bc');
    colour.addColorStop(1, '#bedfc0');
    c.fillStyle = colour;
    for (const ring of rings) { c.stroke(ring); c.fill(ring); }
    c.restore();
  };
}
module.exports = {layout, vectorMap};
