/**
 * Alpine Postcards | original instrumental for a 24-second travel reel.
 * Render with Node: node tool/travel_reel/music.js [destination.wav]
 * 120 BPM in 4/4, D major, 12 bars. All sounds are oscillator/noise synthesis.
 * No samples, loops, MIDI files, instruments, or network access required.
 */
"use strict";
const fs = require("node:fs");
const path = require("node:path");
const output = process.argv[2] || ".dart_tool/travel-release/reel/music.wav";
const sr = 48000, bar = 2, length = 12 * bar * sr;
const tau = Math.PI * 2, sine = Math.sin, exp = Math.exp;
const hz = n => 440 * Math.pow(2, (n - 69) / 12);
const sat = x => Math.max(0, Math.min(1, x));
const bus = () => [new Float32Array(length), new Float32Array(length)];
const kit = bus(), bass = bus(), backing = bus(), comp = bus(), lead = bus(), effects = bus();
const kicks = [];
let seed = 11879;
const random = () => ((seed = Math.imul(seed, 1664525) + 1013904223 >>> 0) / 4294967296);
const noise = () => random() * 2 - 1;

// Positions in the score below are sixteenth notes. Keep downbeats frame-accurate.
const at = (b, s = 0) => b * bar + s * 0.125;
function voice(dest, start, seconds, gain, pan, osc) {
  const base = Math.round(start * sr), count = Math.ceil(seconds * sr);
  const left = gain * Math.sqrt(1 - pan), right = gain * Math.sqrt(1 + pan);
  const stop = Math.min(length - base, count);
  for (let i = 0; i < stop; i++) {
    const t = i / sr;
    const v = osc(t) * Math.min(1, (count - i) / 80);
    if (i + base >= 0) {
      dest[0][i + base] += v * left;
      dest[1][i + base] += v * right;
    }
  }
}
// One-pole filters work well on short, continuously changing percussive noises.
function lowpass(freq) {
  let prev = 0;
  const k = 1 - exp(-tau * freq / sr);
  return v => (prev += (v - prev) * k);
}
function band(low, high) {
  const lo = lowpass(low), hi = lowpass(high);
  return v => hi(v - lo(v));
}
function kick(t0, gain = 1) {
  kicks.push(t0);
  const tap = band(2100, 8100);
  voice(kit, t0, 0.36, 0.78 * gain, 0, t => {
    const p = tau * (49.4 * t + 2.45 * (1 - exp(-t * 35)) + 0.82 * (1 - exp(-t * 340)));
    const body = sine(p) * (exp(-t * 10) + 0.29 * exp(-t * 38));
    return Math.tanh(1.7 * body + 0.13 * sine(2 * p) * exp(-38 * t)) +
      0.28 * tap(noise()) * exp(-380 * t);
  });
}
function clap(t0, gain = 1) {
  // Dry snap in the center, four hand-like bursts surrounding it.
  const snare = band(1200, 10300);
  voice(kit, t0, 0.195, 0.27 * gain, 0, t => {
    const p = tau * (208 * t + 0.53 * (1 - exp(-110 * t)));
    return sat(1600 * t) * (0.66 * sine(p) * exp(-33*t) +
      0.31 * sine(p*1.66) * exp(-52*t) + 1.72 * snare(noise()) * exp(-23*t));
  });
  for (const [start, pan, amp, decay] of [[-0.009, -0.33, 0.38, 170], [0.003, 0.29, 0.39, 145],
    [0.013, -0.18, 0.41, 96], [0.020, 0.15, 0.34, 24], [0.035, -0.25, 0.13, 14]]) {
    const bp = band(730, 3840);
    voice(kit, t0 + start, 0.32, amp * gain, pan, t => bp(noise()) * exp(-decay * t));
  }
}
function hat(t0, amp, open, pan = 0.31) {
  const bp = band(open ? 6300 : 7500, 13600);
  let prev = 0;
  voice(kit, t0, open ? 0.22 : 0.088, amp, pan, t => {
    const v = noise(), n = bp(v - prev * 0.61);
    prev = v;
    return (n + 0.05 * sine(t * tau * 9615) + 0.043 * sine(t * tau * 7011)) *
      exp(-t * (open ? 17 : 61)) * sat(t * 1800);
  });
}
function shake(t0, amp) {
  const bp = band(4100, 10800);
  voice(kit, t0, 0.098, amp, -0.49, t => bp(noise()) * sat(60*t) * exp(-24*t));
}
function tom(t0, freq, pan) {
  voice(kit, t0, 0.22, 0.26, pan, t =>
    Math.tanh(1.3 * sine(tau * (freq * t + 0.6*(1 - exp(-115*t)))) * exp(-18*t)) +
      0.06 * noise() * exp(-135*t));
}
function air(t0, seconds, up, level) {
  for (const side of [-1, 1]) {
    let lo = 0, hi = 0;
    voice(effects, t0, seconds, level * 0.77, side * 0.78, t => {
      const k = up ? t / seconds : 1 - t / seconds;
      const cutoff = 400 + 13100 * k*k;
      lo += (noise() - lo) * (1 - exp(-tau * cutoff / sr));
      hi += (lo - hi) * 0.163;
      return (lo - hi) * k * k * sat(160*t) * sat(68*(seconds - t));
    });
  }
}
function sub(t0, n, duration, level, pickup = false) {
  const f = hz(n), seconds = duration * 0.125;
  voice(bass, t0, seconds + 0.065, level, 0, t => {
    const p = tau * f * (t + (pickup ? -0.0018 : 0.00047) * (1 - exp(-80*t)));
    const body = sine(p) + 0.40 * sine(2*p + 0.22) + 0.21 * sine(3*p);
    const bite = (0.19*sine(4*p) + 0.13*sine(5*p) + 0.08*sine(7*p)) * exp(-18*t);
    return Math.tanh(1.3*(body + bite)) * sat(t*250) * (0.71 + 0.29*exp(-21*t)) *
      exp(-Math.max(0, t-seconds)*65);
  });
}
function pad(t0, chord, duration, level) {
  for (let j=0; j<chord.length; j++) {
    const f = hz(chord[j]);
    for (const side of [-1,1]) {
      const phi = random() * tau;
      const omega = tau * f * (1 + side * 0.0031);
      voice(backing, t0, duration+0.32, level, side*0.59, t => {
        const p = omega*t + phi + 0.065 * sine(t*7 + j);
        const harmonics = sine(p) + 0.35*sine(p*2) + 0.21*sine(p*3) +
          0.13*sine(p*4) + 0.09*sine(p*5) + 0.055*sine(p*7);
        return harmonics * (1-exp(-12*t)) * exp(-Math.max(0,t-duration)*13);
      });
    }
  }
}
// A lightly chorused FM tine and a short muted string strum. Vary attack order.
function chordHit(t0, chord, len, level, muted = false) {
  const notes = (random() < 0.5) ? [...chord].reverse() : chord;
  for (let j=0; j<notes.length; j++) {
    const f = hz(notes[j]), pan = (j % 2 ? 1 : -1) * (0.23 + 0.35*random());
    const tap = band(1100, 6200);
    voice(comp, t0 + j * (muted ? 0.0052 : 0.0032), len+0.19, level, pan, t => {
      const p = tau*f*t;
      const env = sat(540*t) * exp(-(muted ? 15 : 3.2)*t) * exp(-Math.max(0,t-len)*23);
      const tine = sine(p + (muted ? 1.42 : 0.8)*exp(-12*t)*sine(2.003*p));
      const twang = (0.43*sine(2.001*p) + 0.18*sine(4.008*p) + 0.105*sine(6.015*p)) *
        exp(-10*t);
      return env * (tine + twang + 0.21*sine(0.996*p)) + (muted ? 0.53 : 0.1) * tap(noise()) * exp(-140*t);
    });
  }
}
// The hook blends soft marimba, bright bell transients, and a sustained reed.
function melody(t0, n, ticks, level, accent = false) {
  const f = hz(n), len = ticks*0.125;
  const envPan = Math.sin(t0*1.3) * 0.085;
  voice(lead, t0, len+0.21, level * (n > 78 ? 0.84 : 1), envPan, t => {
    const p = tau * f * (t - 0.00027*(1-exp(-105*t))) + 0.024*sine(31*t);
    const mallet = sine(p + 0.46 * sine(2*p) * exp(-21*t)) +
      (0.29*sine(2.001*p + 0.5) + 0.15*sine(3.018*p)) * exp(-6*t);
    const bell = 0.29*sine(4.012*p)*exp(-25*t) + 0.14*sine(5.92*p)*exp(-33*t);
    const reed = (sine(1.004*p) + 0.55*sine(1.998*p) + 0.2*sine(3.991*p))*0.26;
    return (mallet*(0.49 + 0.51*exp(-10*t)) + bell + reed) * sat(t*430) *
      exp(-Math.max(0,t-len)*30);
  });
  if (accent) {
    const o = tau * f / 2;
    voice(lead, t0 + 0.012, len+0.14, level * 0.54, -0.3, t =>
      (sine(o*t) + 0.38*sine(o*t*2.012)) * sat(90*t)*exp(-4*t)*exp(-Math.max(0,t-len)*31));
  }
}
function sparkle(t0, notes) {
  notes.forEach((n,i) => {
    const f = hz(n), pan = -0.54+i*1.08/notes.length;
    voice(lead, t0 + 0.0625*i, 0.52, 0.072, pan, t => {
      const p = tau*f*t;
      return (sine(p) + 0.22*sine(2.008*p)) * sat(620*t) * exp(-8*t);
    });
  });
}

const D = [54,57,61,64,66], G = [55,59,62,66,69], A = [57,61,64,66,71];
const F = [54,57,61,64,69], B = [54,57,61,62,66], E = [55,59,62,64,66];
const progression = [[38,D],[40,E],[31,G],[33,A],[30,F],[35,B],
  [31,G],[33,A],[30,F],[35,B],[40,E],[38,D]];
const hook = [
  [[0,74,2.4],[3,69,1.4],[6,78,3.1],[10,76,1.5],[12,74,2.2]],
  [[0,71,1.6],[2,74,2.4],[6,76,2.1],[11,73,0.8],[12,76,1.35],[14,81,1.5]],
  [[0,78,2.7],[3,76,1.35],[6,74,3],[10,71,1.5],[12,69,1.1],[14,71,1.3]],
  [[1,73,2.6],[4,71,1.3],[6,69,3.6],[11,76,1.1],[12.5,78,1.2],[14,76,1.3]],
  [[0,73,2.5],[3,69,1.35],[6,76,2.7],[10,73,1.3],[12,69,1.2],[14,73,1.2]],
  [[0,74,3.2],[4,73,1.2],[6,71,3.1],[10,66,1.1],[12,69,1.4]],
  [[0,78,2.4],[3,76,1.25],[6,74,3.1],[10,71,1.2],[12,74,1.2],[14,78,1.25]],
  [[0,81,2.6],[3,78,1.2],[6,76,3.8],[11,73,1.1],[12.5,76,1.1],[14,78,1.3]],
  [[0,73,2.5],[3,69,1.5],[6,76,2.7],[10,73,1.2],[12,69,1.1],[14,73,1.4]],
  [[0,74,3.2],[4,73,1.4],[6,71,3.3],[10,69,1.4],[12,71,1.3],[14,74,1.4]],
  [[0,76,2.2],[3,78,1.3],[6,79,1.65],[8,81,2.5],[11,76,1.5],[14,73,1.5]],
  [[0,74,3.9],[6,69,1.35],[8,74,1.6],[10,78,2.25]]
];
for (let b=0;b<12;b++) {
  const [root, notes] = progression[b];
  const intro = b<2, roll = b===1 || b===10, end = b===11;
  const chordAt = s => roll && s>=8 ? [55,57,61,64,66] : notes;
  pad(at(b), notes, roll ? 0.95 : end ? 1.25 : 1.93, intro ? 0.018 : 0.024);
  if (roll) pad(at(b,8),chordAt(8),0.86,0.021);
  for (const s of (intro ? [0,6,8,11] : end ? [0,6,10] : [0,3,6,8,11,14])) {
    if ((roll || b===5) && s>=11) continue;
    const mute = !intro && s%8!==0;
    chordHit(at(b,s)+0.002*noise(), chordAt(s), mute ? 0.082 : end ? 0.5 : 0.21,
        mute ? 0.059 : 0.082, mute);
  }
  for (const [s,n,len] of hook[b]) {
    melody(at(b,s),n,len,(s===0 ? 0.225 : 0.196)*(0.96+0.04*noise()),s===0 || s===6);
  }
  if (intro || end) {
    sub(at(b),root,4.8,0.39);
    sub(at(b,6),root + 12,1.1,0.24);
    sub(at(b,8),roll ? 33 : root,3.2,0.34);
  } else if (roll) {
    sub(at(b),root,4.5,0.44);
    sub(at(b,6),root+7,1.25,0.33);
    sub(at(b,8),33,3.3,0.41);
    sub(at(b,12),45,1.45,0.31);
    sub(at(b,15),37,0.66,0.33,true);
  } else {
    for (const [s,n,d,g] of [[0,0,2.8,0.44],[3,12,0.82,0.35],[5,0,1.85,0.42],[7,7,0.72,0.33],
      [8,0,2.4,0.45],[11,12,0.67,0.34],[12,7,1.55,0.32],[14,0,1.4,0.44]]) {
      if (b===5 && s>11) continue;
      sub(at(b,s),root + n,d,g,s===14);
    }
  }
  const downbeats = intro ? (b===0 ? [0,8] : [0,8,12]) : end ? [0,6,10] :
    roll || b===5 ? [0,4,8] : [0,4,8,12];
  downbeats.forEach(s=>kick(at(b,s),intro ? 0.82 : 1));
  if (!end) {
    clap(at(b,4)+0.006,intro ? 0.66 : 1);
    clap(at(b,12)+0.006,intro ? 0.74 : 1);
  }
  for (let s=0;s<16;s++) {
    if ((roll || b===5 || end) && s>=12) continue;
    const t = at(b,s)+(s%2 ? 0.010 : 0)+noise()*0.003;
    if ((s%4===2) && b>0) hat(t, intro ? 0.107 : 0.156, b>=2);
    else if (s%2===0) hat(t,0.070,false);
    else if (b>=2) shake(t,0.115+random()*0.024);
    if ((b===3 || b===7 || b===9) && s===15) hat(t,0.084,false,-0.18);
  }
}
for (const b of [1,5,10]) {
  tom(at(b,12),222,-0.38);
  tom(at(b,13.5),165,0.18);
  tom(at(b,14),147,0.3);
  tom(at(b,15),110,0.48);
}
for (const b of [2,6,11]) {
  air(at(b)-0.85,0.85,true,0.135);
  air(at(b),1.15,false,0.184);
}
air(0,0.54,false,0.15);
air(2,1.85,true,0.055);
// A short mechanical double-click on the first print and selected downbeats.
for (const start of [1,4,8,12,16,20,21,22]) {
  for (const [delay, pitch, amplitude] of [[0,1340,0.14],[0.068,750,0.10]]) {
    const snap = band(950,6750);
    voice(effects, start + delay, 0.08, amplitude, delay ? 0.17 : -0.17, t =>
      (1.55*snap(noise()) + 0.48*sine(tau*pitch*t)*exp(-105*t)) * exp(-68*t));
  }
}
sparkle(0,[74,78,81,85]);
sparkle(at(1,12),[73,76,81,85,88,90]);
sparkle(at(5,12),[71,74,78,81,83]);
sparkle(at(7,8),[69,73,76,81]);
sparkle(at(10,12),[69,73,76,81,85]);
sparkle(at(11,10),[74,78,81,85,90]);

// Stereo room with unequal comb lengths, diffuse late reflections and dark echoes.
const mix = bus();
function room(samples) {
  const delay = new Float32Array(samples);
  const lp = lowpass(5150);
  let k=0;
  return v => {
    const r = delay[k];
    delay[k] = v + 0.62*lp(r);
    if (++k>=samples) k=0;
    return r;
  };
}
const pump = new Float32Array(length);
for (const k of kicks) {
  for (let j=0; j<0.29*sr; j++) {
    const i = Math.floor(k*sr)+j;
    if (i<length) pump[i]=Math.max(pump[i],exp(-14*j/sr));
  }
}
for (let c=0;c<2;c++) {
  const rooms = (c ? [1499,1811,2069,2423,3433] : [1429,1741,2281,2797,3163]).map(room);
  const echo = band(330,4530), dr = band(240,6240), hp = lowpass(27);
  const first = sr*0.375, second = sr*0.75;
  for (let i=0;i<length;i++) {
    const e = echo((i>=first ? 0.18*lead[1-c][i-first] : 0) + (i>=second ? 0.095*lead[c][i-second] : 0));
    const input = dr(lead[c][i] + comp[c][i]*0.65 + kit[c][i]*0.22 + 0.3*backing[c][i]+ e);
    let reflections = 0;
    for(const comb of rooms) reflections += comb(input);
    const wet = e + reflections*0.073;
    const p = pump[i];
    const s = kit[c][i] + bass[c][i]*(1-p*0.95) + backing[c][i]*(1-p*0.86) +
      comp[c][i]*(1-p*0.44) + lead[c][i]*(1-p*0.22) + wet + effects[c][i];
    mix[c][i] = (s-hp(s))*sat((length-i)/(0.21*sr));
  }
}
// A shared gain detector prevents the stereo image from wandering.
const attack = 1-exp(-1/(0.006*sr)), release = 1-exp(-1/(0.13*sr));
let env = 0, peak = 0;
for (let i=0;i<length;i++) {
  const abs = Math.max(Math.abs(mix[0][i]), Math.abs(mix[1][i]));
  env += (abs-env)*(abs>env ? attack : release);
  const gain = 1.06*Math.pow(0.37/Math.max(0.37,env),0.30);
  for (const ch of mix) {
    ch[i] = Math.tanh(gain*ch[i]);
    peak = Math.max(peak,Math.abs(ch[i]));
  }
}
const pcm = Buffer.alloc(44+length*4);
pcm.write("RIFF",0);
pcm.writeUInt32LE(pcm.length-8,4);
pcm.write("WAVEfmt ",8);
pcm.writeUInt32LE(16,16);
pcm.writeUInt16LE(1,20);
pcm.writeUInt16LE(2,22);
pcm.writeUInt32LE(sr,24);
pcm.writeUInt32LE(sr*4,28);
pcm.writeUInt16LE(4,32);
pcm.writeUInt16LE(16,34);
pcm.write("data",36);
pcm.writeUInt32LE(length*4,40);
for (let i=0;i<length;i++) for(let c=0;c<2;c++) {
  const v = 32765*mix[c][i]*0.66/peak + noise()*0.5;
  pcm.writeInt16LE(Math.round(v),44+4*i+2*c);
}
fs.mkdirSync(path.dirname(output), {recursive:true});
fs.writeFileSync(output,pcm);
console.log("Alpine Postcards, 120 BPM, D major, 12 bars:",output);
