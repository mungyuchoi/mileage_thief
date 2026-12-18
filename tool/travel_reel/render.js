// 24 s, 120 BPM. The cut and all personal files live outside the source tree.
'use strict';
const fs=require('node:fs'), path=require('node:path');
const {createCanvas,GlobalFonts,loadImage,Path2D}=require('@napi-rs/canvas');
const {once}=require('node:events');
const base=path.resolve(process.env.REEL_INPUT || '.dart_tool/travel-release/reel');
const read=name=>JSON.parse(fs.readFileSync(path.join(base,name)));
const cut=read('cut.json'), stops=read('stops.json');
const assets=path.resolve(process.env.REEL_ASSETS || base);
const legacy=!cut.template;
const swiss=legacy || cut.swiss;
const flying=legacy || cut.longHaul===true;
const road=legacy || (cut.vehicle==='car'||cut.vehicle==='camper') &&
 (cut.legs||[]).some(leg=>leg==='car'||leg==='camper');
const scriptTitle=road?'Road Trip':'Memories';
const transit=cut.transit || [
 {title:'INCHEON',code:'ICN',picture:'2-1',day:1},
 {title:'AMSTERDAM',code:'AMS',picture:'3-5',day:2},
];
const lastScene=cut.route.length-1;
const world=require('../../asset/travel/world.json');
const W=1080,H=1920, mid=W/2, fps=30,PI=Math.PI, R=PI/180;
const ink='#142e36', milk='#fffbec', orange='#f64620', yellow='#ffdf53';
const {sin,cos,min,max,abs,atan2,pow}=Math;
const cap=x=>max(0,min(1,x)),mix=(a,b,t)=>a+(b-a)*t;
const ease=x=>cap(x)*cap(x)*(3-2*cap(x)), smooth=(t,a,b)=>ease((t-a)/(b-a));
const pop=t=>1+2.38*pow(cap(t)-1,3)+1.38*pow(cap(t)-1,2);
const screen=createCanvas(W,H);
const c=screen.getContext('2d');
const at=(x,y,rot,scale,fn)=>{c.save();c.translate(x,y);c.rotate(rot*R);c.scale(scale,scale);fn();c.restore()};
const alpha=(a,fn)=>{if(a<=0)return;c.save();c.globalAlpha*=cap(a);fn();c.restore()};
const circle=(x,y,r,fill,stroke,sw)=>{c.beginPath();c.arc(x,y,r,0,PI*2);if(fill){c.fillStyle=fill;c.fill()}if(stroke){c.strokeStyle=stroke;c.lineWidth=sw;c.stroke()}};
const rr=(x,y,w,h,r,fill,stroke,sw)=>{c.beginPath();c.roundRect(x,y,w,h,r);if(fill){c.fillStyle=fill;c.fill()}if(stroke){c.strokeStyle=stroke;c.lineWidth=sw;c.stroke()}};
function svg(d,fill,stroke,sw=1) {
 const p=new Path2D(d);
 if(fill){c.fillStyle=fill;c.fill(p)}
 if(stroke){c.strokeStyle=stroke;c.lineWidth=sw;c.stroke(p)}
}
function line(arr,color,width,dash=[]) {
 if(!arr.length)return;
 c.beginPath();c.moveTo(...arr[0]);
 for(let i=1;i<arr.length;i++)c.lineTo(...arr[i]);
 c.lineWidth=width;c.strokeStyle=color;c.setLineDash(dash);c.stroke();c.setLineDash([]);
}
function shadow(color,b=15,y=8){c.shadowColor=color;c.shadowBlur=b;c.shadowOffsetY=y;}
function text(s,x,y,size,font='Plus',color=ink,opts={}) {
 c.save();c.fillStyle=color;
 c.font=(opts.bold?'bold ':'')+size+'px '+font;
 c.textAlign=opts.align||'center';c.textBaseline='alphabetic';
 if(opts.spacing)c.letterSpacing=opts.spacing+'px';
 const width=c.measureText(s).width;
 c.translate(x,y);
 if(opts.max&&width>opts.max)c.scale(opts.max/width,1);
 if(opts.outline){c.strokeStyle=opts.outline;c.lineWidth=opts.sw||7;c.strokeText(s,0,0)}
 c.fillText(s,0,0);c.restore();
}
function cross(x,y,size,angle=0){
 at(x,y,angle,size/100,()=>{
  rr(-50,-50,100,100,14,'#ee352c');
  if(!swiss){star(0,0,38,milk);return;}
  rr(-30,-9,60,18,1,milk);rr(-9,-30,18,60,1,milk);
 });
}
function star(x,y,s,col=yellow,a=0){
 at(x,y,a,s/50,()=>svg('M0 -50 Q2 -3 38 0 Q2 3 0 50 Q-2 3 -38 0 Q-2 -3 0 -50',col));
}
function grad(y,end,a,b){const g=c.createLinearGradient(0,y,0,end);g.addColorStop(0,a);g.addColorStop(1,b);return g}
const photos={};let terrain;
function cover(img,x,y,w,h,zoom=1,focus=0.5){
 const fit=max(w/img.width,h/img.height)*zoom;
 const sx=w/fit,sy=h/fit;
 c.drawImage(img,(img.width-sx)*.5,(img.height-sy)*focus,sx,sy,x,y,w,h);
}
function postcard(key,x,y,w,h,rot,scale,z=1,focus=0.5,extra=false){
 if(scale<.02)return;
 at(x,y,rot,scale,()=>{
   const m=extra?21:15;
   c.save();shadow('#162a3880',35,17);
   rr(-w/2-m,-h/2-m,w+2*m,h+2*m,6,milk);c.restore();
   cover(photos[key],-w/2,-h/2,w,h,z,focus);
   c.fillStyle='rgba(255,159,65,0.042)';c.fillRect(-w/2,-h/2,w,h);
 });
}
function stamp(x,y,t,days){
 at(x,y,-11+4*sin(t*2),1,()=>{
  c.save();shadow('#14100d4d',8,4);circle(0,0,89,orange,milk,6);c.restore();
  circle(0,0,76,null,'#ffedc8',2);text(String(days),0,20,80,'Title',milk,{max:120});
  text(days===1?'DAY':'DAYS',1,53,23,'Arial',milk,{bold:true,spacing:3});star(-56,-15,16);star(56,-15,16)
 });
}
function camper(x,y,t,dir,scale){
 at(x,y,0,scale,()=>{
   c.scale(dir,1);c.save();shadow('#112e3b66',8,9);
   svg('M-66 18 L-66 -26 Q-66 -37 -54 -37 L24 -37 Q35 -37 41 -26 L54 -7 L66 -3 Q72 0 72 8 L72 22 Q72 27 63 27 H-61 Q-66 27 -66 18Z',milk,ink,5);
   c.restore();
   rr(-59,-8,123,26,4,orange);
   rr(-56,-27,36,20,4,'#568a95',ink,3);rr(-13,-28,26,46,3,milk,ink,3);
   rr(-8,-23,16,16,1,'#578c92');rr(-8,0,6,3,1,ink);
   svg('M20 -28 H31 L46 -8 H20 Z','#4797a9',ink,3);
   rr(-66,13,137,11,3,milk,ink,3);rr(60,0,11,9,3,yellow,ink,2);
   rr(-43,-46,48,9,4,'#e8ab58',ink,3);
   for(const a of [-42,43]){circle(a,22,15,ink);circle(a,22,7,'#efdfc1');circle(a,22,3,ink)}
   for(let j=0;j<3;j++){
    const tau=(t*2+.33*j)%1;
    alpha((1-tau)*.85,()=>line([[-84-50*tau,3+j*10],[-70-46*tau,3+j*10]],milk,5))
   }
 });
}
function car(x,y,t,dir,scale){
 at(x,y,0,scale,()=>{
   c.scale(dir,1);
   c.save();shadow('#112e3b66',8,9);
   svg('M-75 10 Q-75 -3 -67 -6 L-53 -9 -32 -28 Q-25 -34 -10 -34 H10 Q21 -34 30 -25 L47 -9 67 -5 Q76 -3 76 12 V19 Q76 25 69 25 H-68 Q-75 25 -75 17Z',milk,ink,5);
   c.restore();
   svg('M-71 1 Q-69 -4 -57 -4 H47 L66 -1 Q73 0 73 10 V17 H-71Z',orange);
   svg('M-43 -10 L-29 -23 Q-24 -28 -9 -28 H-6 V-10 Z M1 -28 H10 Q18 -28 24 -22 L37 -10 H1Z','#548e9e',ink,3);
   line([[-20,-24],[-30,-14]],'#cce9e9',3);
   line([[14,-23],[7,-15]],'#cce9e9',3);
   rr(-11,1,13,5,2,ink);rr(-77,13,154,9,3,milk,ink,3);
   rr(-74,0,9,9,3,'#e14326',ink,2);rr(61,0,13,10,4,yellow,ink,2);
   for(const a of [-46,46]){
    circle(a,22,16,ink);circle(a,22,9,milk);circle(a,22,4,'#6596a6');
   }
   for(let j=0;j<2;j++){
    const tau=(t*2+.5*j)%1;
    alpha(1-tau,()=>line([[-91-43*tau,6+j*12],[-79-30*tau,6+j*12]],milk,5));
   }
 });
}
function pin(x,y,t,scale){
 if(scale<.02)return;
 const lift=3+3*sin(t*4*PI);
 at(x,y-lift,0,scale,()=>{
   const shape='M0 0 C-7 -10 -38 -38 -38 -62 A38 38 0 1 1 38 -62 C38 -38 7 -10 0 0Z';
   c.save();shadow('#112e3b6b',10,7);
   svg(shape,orange,ink,10);c.restore();
   svg(shape,orange,milk,5);
   circle(0,-62,22,ink);
   star(0,-62,18,yellow,7*sin(t*2*PI));
 });
}
function marker(index,x,y,t,scale){
 const leg=min(index,lastScene-1);
 const kind=legacy?'camper':cut.legs?.[leg];
 const dir=legacy&&index===lastScene?1:series[leg+1].xy[0]<series[leg].xy[0]?-1:1;
 if(kind==='car'||kind==='camper'){
  const draw=kind==='car'?car:camper;
  draw(x,y-55+sin(t*22)*2,t,dir,scale+.025*sin(t*4*PI));
 }else pin(x,y-8,t,scale);
}
function plane(x,y,angle,scale){
 at(x,y,angle,scale,()=>{
   c.save();shadow('#133c4888',10,8);
   svg('M64 -2 Q57 -9 42 -9 L13 -9 -22 -59 -32 -57 -15 -9 -43 -5 -60 -23 -67 -22 -60 0 -67 22 -60 23 -43 5 -15 9 -32 57 -22 59 13 9 42 9 Q57 9 64 2Z',milk,ink,3);
   c.restore();svg('M-43 -5 -60 -23 -67 -22 -60 0 -67 22 -60 23 -43 5Z',orange);
   svg('M45 -5 L52 -2 L52 2 L45 5 L48 0Z',ink)
 })
}
const {layout, vectorMap}=require('./map');
const terrainFile=path.join(assets,'geo/alps.jpg');
const relief=legacy || (swiss && fs.existsSync(terrainFile));
const map=layout(cut,stops,relief);
const toPixel=map.project;
const vector=relief ? null : vectorMap(map,Path2D);
const series=cut.route.map(([i,title,kor,zoom,pics])=>{
 const s=stops.find(k=>k.i===i);return {...s,title,kor,zoom,pics,xy:toPixel(s.lng,s.lat),
 day:String(1+Math.round((Date.parse(s.date)-Date.parse(cut.first))/86400000)).padStart(2,'0')};
});
const lerpXY=([a,b],[x,y],r)=>[mix(a,x,r),mix(b,y,r)];
// Soft bends are illustrative joins of photo locations, not road navigation.
function segment(i,r){
 const a=series[i].xy,b=series[i+1].xy;
 const d=Math.hypot(a[0]-b[0],a[1]-b[1]);
 const dir=(i%2===0?1:-1)*(sin(r*PI)*.12+sin(r*PI*3)*.036)*min(1,d/110);
 return [mix(a[0],b[0],r)+dir*(a[1]-b[1]),mix(a[1],b[1],r)+dir*(b[0]-a[0])];
}
function routeAt(n){
 const j=max(0,min(series.length-2,Math.floor(n)));
 return segment(j,cap(n-j));
}
const labels=relief ? [
 ['Basel',7.588,47.56],['Zürich',8.54,47.37],['Luzern',8.307,47.05],['Lausanne',6.63,46.52],
 ['Genève',6.143,46.20],['Bern',7.435,46.948],['Thun',7.627,46.76],['Montreux',6.91,46.43],
 ['Interlaken',7.86,46.685],['Sion',7.36,46.23],['Zermatt',7.75,46.02],['Brig',7.99,46.315],
 ['Fribourg',7.16,46.80],['Neuchâtel',6.93,46.99],['Chamonix',6.87,45.92],['Aosta',7.32,45.74],
 ['Locarno',8.79,46.17],['Milan',9.19,45.46],['Lugano',8.95,46.00],['Annecy',6.129,45.9],
 ['Kandersteg',7.675,46.495],['Grindelwald',8.04,46.624],['Mürren',7.89,46.558],['Engelberg',8.4,46.82],
 ['Spiez',7.68,46.68],['Martigny',7.07,46.102],['Lac Léman',6.51,46.4],['Jungfrau',7.96,46.54],
 ['Matterhorn',7.66,45.98],['Eiger',8.00,46.577],['Pilatus',8.25,46.98],['Brienz',8.034,46.754],
 ['Meiringen',8.19,46.73],['Andermatt',8.59,46.632],['Sarnen',8.246,46.89],['Gstaad',7.29,46.475],
 ['Riviera',6.89,46.47],['Sierre',7.535,46.293],['Visp',7.88,46.293],['Crans-Montana',7.48,46.313],
 ['Adelboden',7.56,46.49],['Täsch',7.777,46.07],['Saas-Fee',7.93,46.108],['Leuk',7.63,46.31]
].map(([name,a,b])=>[name,...toPixel(a,b)]) : map.labels;
const overview=legacy?toPixel(7.65,46.53):map.overview;
function atlas(center,k,px,py,n,full=0){
 const left=center[0]-px/k,top=center[1]-py/k;
 c.fillStyle='#e7eacc';c.fillRect(0,0,W,H);
 if(vector) vector(c,left,top,k);
 else c.drawImage(terrain,left,top,W/k,H/k,0,0,W,H);
 const pt=([x,y])=>[(x-left)*k,(y-top)*k];
 const step=k>1.85?128:256;
 for(let j=0;j<2;j++){
  const l=j?top:left;
  for(let v=(Math.floor(l/step)+1)*step;v<l+(j?H:W)/k;v+=step){
   const a=(v-l)*k;
   line(j?[[0,a],[W,a]]:[[a,0],[a,H]],'#3559531c',1.3,[4,5]);
  }
 }
 const passed=pt(routeAt(n)),busy=[];
 for(const [name,a,b] of labels){
   const [x,y]=pt([a,b]);
   const opacity=smooth(Math.hypot(x-passed[0],y-passed[1]),120,240)
    *smooth(y,350,540)*smooth(y,1580,1430)*smooth(x,-10,40)*smooth(x,1040,955);
   if(opacity<.03||busy.some(([u,v])=>abs(x-u)<174&&abs(y-v)<65))continue;
   busy.push([x,y]);
   alpha(opacity*.82,()=>{
    circle(x,y,6,ink,milk,3);
    text(name,x,y-15,24,'Arial',ink,{bold:true,outline:'#fffce7e3',sw:5});
   });
 }
 const trace=[];
 for(let i=0;i<=n*60;i++)trace.push(pt(routeAt(i/60)));
 trace.push(passed);
 if(n>0){
  line(trace,'#153d3840',21);line(trace,milk,17);line(trace,orange,10);
 }
 for(let j=0;j<=Math.floor(n);j++){
   const [x,y]=pt(series[j].xy);
   circle(x,y,13,orange,milk,5);
 }
 return {passed,pt};
}

function opening(t) {
 const reveal=smooth(t,.73,1.2);
 const shift=smooth(t,1.74,2.04);
 atlas(overview,(legacy?.77:map.overviewZoom)*(1+.078*sin(1.5*t)),mid,940,lastScene);
 if(reveal<1){
   c.save();
   c.fillStyle=ink;
   c.globalAlpha=1-smooth(reveal,.64,1);
   cover(photos[cut.opener[0]],0,0,W,H,1.01+t*.065,.6);
   c.fillStyle=grad(0,890,'#002a53a0','#304a5000');c.fillRect(0,0,W,890);
   c.fillStyle=grad(1360,H,'#002a5300','#0a1e3799');c.fillRect(0,1360,W,H-1360);
   c.restore();
 }
 if(reveal>.01){
  alpha(smooth(reveal,.08,.42),()=>postcard(cut.opener[0],540-90*reveal,935+114*reveal,540,765,-12*reveal,1.01-.16*shift));
  postcard(cut.opener[1],555,1040,797,550,6+2*t,pop((t-.95)/.26));
  postcard(cut.opener[2],349,1130,435,485,-11,pop((t-1.44)/.2));
 }
 at(540,475-1030*shift,0,(.93+.07*pop((t+.02)/.28))*(1-.1*reveal),()=>{
  c.save();shadow('#122b4375',19,6);
  text(cut.title||'SWISS',0,86,329,'Title',reveal<.83?milk:ink,{spacing:2,max:915});
  c.restore();
  const sc=.82+.18*pop((t-.03)/.34);
  at(6,154,-8,sc,()=>{
   text(scriptTitle,0,53,175,'Script',reveal<.83?yellow:orange,{outline:reveal<.83?'#12384b':'#fff9ea',sw:10,max:900});
   star(-385,-27,34,milk,6);star(381,31,24,milk,20);
  });
  cross(313,-198,87,9);star(-340,-224,36,yellow,-6);
 });
 alpha(smooth(reveal,.64,1)*(1-shift),()=>{
  at(540,1493+52*reveal,0,1,()=>{
   rr(-273,-43,546,77,40,ink);
   text(cut.dates,0,9,32,'Arial',milk,{bold:true,spacing:2,max:498});
  });
  if(reveal>.7)stamp(817,1269,t,cut.days);
 });
}
const ends=cut.flight.map(i=>stops.find(s=>s.i===i));
const dLon=(ends[1].lng-ends[0].lng+540)%360-180;
const globeLon=legacy?66:ends[0].lng+dLon/2;
const globeLat=legacy?46:(ends[0].lat+ends[1].lat)/2;
const project=(lon,lat)=>{
 const a=(lon-globeLon)*R,b=lat*R,cl=cos(b),p=globeLat*R;
 return [cl*sin(a),sin(p)*cl*cos(a)-cos(p)*sin(b),sin(p)*sin(b)+cos(p)*cl*cos(a)];
};
// Fit the two real endpoints. Render nearby countries directly at the higher
// projection scale, so a short hop doesn't stack the plane and both labels.
const [origin,arrival]=ends.map(s=>project(s.lng,s.lat));
const dx=arrival[0]-origin[0],dy=arrival[1]-origin[1];
const fit=min(575/max(.0001,abs(dx)),405/max(.0001,abs(dy)));
const magnification=legacy?1:max(1,fit/780);
const radius=legacy?1130:805*magnification;
let earth;
function makeGlobe(){
 const globe=createCanvas(2300,2300),g=globe.getContext('2d');
 g.translate(1150,1150);g.scale(radius,radius);
 g.beginPath();g.arc(0,0,1,0,PI*2);g.clip();
 const gr=g.createRadialGradient(-.15,-.48,.1,0,0,1);
 gr.addColorStop(0,'#9ddce2');gr.addColorStop(.7,'#70c1d0');gr.addColorStop(1,'#3c8eaa');
 g.fillStyle=gr;g.fillRect(-1,-1,2,2);
 g.lineWidth=.0015/magnification;g.strokeStyle='#fffbeaa1';
 // Project continent rings onto the visible hemisphere, following its rim.
 for(const ring of world){
   let prev,first;
   if(!ring.some(p=>project(...p)[2]>0))continue;
   g.beginPath();
   for(const v of ring){
    let [x,y,z]=project(...v);
    if(z<0){const k=1.005/Math.hypot(x,y);x*=k;y*=k;}
    if(!first){first=[x,y];g.moveTo(x,y)}
    else if(z<0&&prev[2]<0){
      const b=atan2(y,x),a=atan2(prev[1],prev[0]);
      g.arc(0,0,1.005,a,b,sin(b-a)<0)
    }else g.lineTo(x,y);
    prev=[x,y,z];
   }
   g.closePath();g.fillStyle='#dedeb7';g.fill();g.stroke();
 }
 for(let j=0;j<2;j++){
  for(let v=-180;v<=180;v+=15){
    if(j===1&&abs(v)>75) continue;
    let pen=false;g.beginPath();
    for(let u=j?-180:-90;u<=(j?180:90);u++){
      const [x,y,z]=project(...(j?[u,v]:[v,u]));
      if(z<0){pen=false;continue;}
      if(pen)g.lineTo(x,y);else g.moveTo(x,y);
      pen=true;
    }
    g.lineWidth=.0012/magnification;g.strokeStyle='#00475028';g.stroke();
  }
 }
 const shade=g.createRadialGradient(-.28,-.38,.21,0,0,1);
 shade.addColorStop(0,'#fff7dd36');shade.addColorStop(.73,'#fff7dd00');shade.addColorStop(1,'#143c569d');
 g.fillStyle=shade;g.fillRect(-1,-1,2,2);
 return globe;
}
function nightSky(t){
 c.fillStyle=grad(0,H,'#052736','#0b4353');c.fillRect(0,0,W,H);
 for(let i=0;i<74;i++)circle((i*3397+29*t)%W,(i*i*4837+74)%H,1+i%3,'#fff6d988');
}
function localIntro(t){
 const first=series[0];
 const focus=smooth(t,2.27,4),out=smooth(t,3.55,4);
 const aperture=435+42*focus+880*out;
 const zoom=mix(map.overviewZoom*.82,first.zoom,focus);
 // Constrain the pin to the aperture even when the first place is at a
 // corner of the map, or the route spans several countries.
 const distance=Math.hypot(first.xy[0]-overview[0],first.xy[1]-overview[1]);
 const center=lerpXY(overview,first.xy,1-min(.74,255/max(1,zoom*distance))*(1-focus));
 const px=540+106*sin(.5)*focus,py=mix(825,755+24*sin(t*2.1),focus);
 nightSky(t);
 c.save();shadow('#9de9ff70',76,0);circle(540,825,aperture,milk,milk,12);c.restore();
 c.save();c.beginPath();c.arc(540,825,aperture,0,2*PI);c.clip();
 const {pt}=atlas(center,zoom,px,py,0);
 const [u,v]=pt(first.xy);
 alpha(1-out,()=>{
   const n=smooth(t,2,3.14)*lastScene;
   const trace=Array.from({length:Math.ceil(n*42)},(_,i)=>pt(routeAt(i/42)));
   trace.push(pt(routeAt(n)));
   line(trace,milk,11);line(trace,orange,7,[12,13]);
   for(let i=1;i<=n;i++)circle(...pt(series[i].xy),13,orange,milk,5);
 });
 const pulse=(t*2)%1;
 alpha(1-pulse,()=>circle(u,v,19+114*pulse,null,orange,6));
 pin(u,v-6,t,pop((t-2.05)/.28)*(1.25+.13*focus));
 c.restore();
 alpha(1-out,()=>{
   text('DAY '+first.day+'   /   FIRST STOP',540,239,33,'Arial',milk,{spacing:4,bold:true,outline:ink,sw:8});
   text(first.title,540,351,104,'Title',milk,{spacing:2,outline:ink,sw:8,max:870});
   postcard(transit[0].picture,412,1294,440,465,-8,pop((t-2.12)/.24)*(1-out),1.04,.62);
   postcard(transit[1].picture,667,1325,402,430,7,pop((t-2.92)/.24)*(1-out),1.04,.62);
 });
}
function flight(t){
 const f=smooth(t,1.99,3.77),out=smooth(t,3.65,4.06);
 const a=origin,b=arrival;
 const k=legacy?700+115*(1-sin(f*PI))+out*350:fit*(1-.055*sin(f*PI)+.1*out);
 const pan=legacy?f:.5+.18*(f-.5);
 const offsetX=540-(legacy?.62:1)*mix(a[0],b[0],pan)*k;
 const offsetY=(legacy?877:733)-(legacy?.42:1)*mix(a[1],b[1],pan)*k;
 // Keep the bend perpendicular even on north-south routes; put the two
 // station labels opposite the bend, out of the path of the aircraft.
 const length=Math.hypot(dx,dy)||1,sign=dx<0?-1:1;
 const nx=legacy?0:sign*dy/length,ny=legacy?-1:-sign*dx/length;
 const xy=r=>[offsetX+mix(a[0],b[0],r)*k+nx*166*sin(PI*r),
   offsetY+mix(a[1],b[1],r)*k+ny*166*sin(PI*r)];
 const [x,y]=xy(f);
 nightSky(t);
 c.save();
 if(magnification>1){
  circle(540,807,430,'#82d4eb','#cbf9ff',5);
  c.clip();
 }
 c.save();shadow('#9de9ff70',76,0);circle(offsetX,offsetY,k,'#82d4eb','#cbf9ff',5);c.restore();
 const rad=k*1150/radius;
 c.drawImage(earth,offsetX-rad,offsetY-rad,rad*2,rad*2);
 c.restore();
 let route=Array.from({length:101},(_,i)=>xy(i/100));
 line(route,'#12293687',4,[10,12]);route=Array.from({length:101},(_,i)=>xy(i/100*f));
 line(route,milk,18);line(route,orange,11);
 for(const u of [0,1]){
  const [tx,ty]=xy(u);
  circle(tx,ty,17,orange,milk,6);
  at(tx-156*nx,ty-(legacy?72:120)*ny,0,1,()=>{
   rr(-72,-34,144,63,31,ink);text(transit[u].code,1,10,32,'Arial',milk,{bold:true,spacing:2});
  });
 }
 const next=xy(f+.005);
 plane(x,y,atan2(next[1]-y,next[0]-x)/R,1.12+.18*sin(f*PI));
 const first=t<2.98, stop=transit[first?0:1];
 at(540,legacy?317:282,0,1-.12*out,()=>{
  text('DAY '+String(stop.day).padStart(2,'0')+'   /   IN TRANSIT',0,-52,33,'Arial',milk,{spacing:4,bold:true,outline:'#163644',sw:8});
  text(stop.title,0,64,104,'Title',milk,{spacing:2,outline:ink,sw:8,max:870});
 });
 postcard(stop.picture,523,legacy?1295:1420,435,472,first?5:-5,pop((t-(first?1.9:2.94))/.21)*(1-out),1.04,.67);
}
function locationTitle(stop,x,y,opacity,zoom){
 alpha(opacity,()=>at(x,y,0,zoom,()=>{
  const w=337;
  rr(-w/2,-91,w,62,30,ink);
  cross(-126,-60,39,0);
  text('DAY '+stop.day+'   ·   '+stop.date.slice(5).replace('-','.'),23,-48,31,'Arial',milk,{bold:true,spacing:1});
  text(stop.title,0,101,138,'Title',ink,{max:883,spacing:1,outline:'#fffce9ed',sw:9});
  text(stop.kor,0,164,44,'Korean',ink,{bold:true,spacing:1,outline:'#fffce9ee',sw:7,max:855});
 }));
}
function mapScene(t){
 const duration=16/series.length;
 const index=min(lastScene,max(0,Math.floor((t-4)/duration)));
 const s=series[index],v=((t-4)/duration-index)*2,next=series[min(lastScene,index+1)];
 const r=index===lastScene?0:smooth(v,1.19,2);
 const n=index+r;
 const bgIn=flying?smooth(t,3.77,4.23):1;
 const zoom=mix(.58,mix(s.zoom,next.zoom,r)*(1+.072*sin(PI*v/2))*(1-.47*sin(r*PI)),bgIn);
 const center=routeAt(n);
 const px=540+106*sin(n*PI*.66+.5);
 const py=755+24*sin(t*2.1);
 const {passed,pt}=atlas(center,zoom,px,py,n);
 const [cx,cy]=passed;
 for(let idx=0;idx<index;idx++){
  const p=pt(series[idx].xy);
  const visibility=smooth(Math.hypot(p[0]-cx,p[1]-cy),210,295)*smooth(p[1],552,650)*smooth(p[1],1450,1340);
  alpha(.87*visibility,()=>postcard(series[idx].pics[0],p[0],p[1]-40,200,162,idx%2?-7:8,.52));
 }
 const fade=1-smooth(v,1.34,1.84);
 const onset=smooth(v,-.03,.16);
 const a=onset*fade;
 c.fillStyle=grad(0,655,'#fcf7dfb8','#fcf7df00');c.fillRect(0,0,W,660);
 locationTitle(s,533,306-38*(1-fade)+20*(1-onset),a,.95+.05*onset);
 const hit=(v%1);
 circle(cx,cy,23+hit*74,null,'rgba(255,73,25,'+(1-hit)*.57+')',7*(1-hit)+1);
 circle(cx,cy,21,orange,milk,7);
 marker(index,cx,cy,t,1.22);
 if(a>.01){
  alpha(a,()=>line([[cx,cy+26],[525,1098]],milk,5,[10,11]));
 }
 // Physical photo stack: each print pops up, then pulls away towards its pin.
 const out=smooth(v,1.38,1.96);
 for(const [j,p] of s.pics.entries()){
  const age=v-(s.pics.length===3?[.0,.50,1.0]:[0,.78])[j];
  if(age<0)continue;
  const image=photos[p],land=image.width>image.height;
  const wide=land?728:522,high=land?506:635;
  const rot=(index+j)%2?-5:4;
  const x=514+(j%2?56:-45)*(index%2?-1:1),y=1152+sin(index+j*3)*27;
  const slide=1-smooth(age,0,.22);
  const below=smooth(age,s.pics.length===3?.47:.73,s.pics.length===3?.69:.99);
  const [u,b]=pt(s.xy);
  const z=pop(age/.24)*(1-.065*below)*(1-.91*out);
  alpha((1-smooth(v,1.77,1.98)),()=>{
   postcard(p,mix(x,u,out)+rot*24*slide,mix(y,b,out)+82*slide,
    wide,high,rot*(1+slide+.6*below)+1.15*sin(age*1.8),z,
    1+cap(age)*.045,land?.5:.49,true);
  });
 }
 alpha(a,()=>{
   const v=sin(PI*4*t);
   star(133,976+20*v,40+5*v,milk,8);star(178,930+17*v,22,yellow);
   star(915,1370+10*v,45,yellow,10);
 });
 const step=408/series.length;
 for(let i=0;i<series.length;i++)rr(336+i*step,1590,step-8,8,4,i<=index?orange:'#fffbea');
}
function finale(t){
 const z=smooth(t,21.50,22.28),k=mix(1.23,legacy?.755:map.overviewZoom,z)*(1-.03*sin(PI*(t-22)/2));
 const center=lerpXY(series[lastScene].xy,overview,z);
 const {pt}=atlas(center,k,540,933,lastScene);
 if(t<22.2){
   const j=min(3,Math.floor((t-20)*2)),age=t-20-j*.5;
   const shrink=smooth(t,21.68,22.13);
   const key=cut.flash[j];
   if(!shrink)cover(photos[key],0,0,W,H,1.04+age*.08);
   else postcard(key,540,960,1080,1920,-8*shrink,1-shrink,1.08);
   alpha(1-shrink,()=>{
    c.save();shadow('#12262ebb',15,5);text('Postcards',515,1350,133,'Script',milk);c.restore();
    text(swiss?'FROM THE ALPS':road?'FROM THE ROAD':'IN MOTION',540,1427,40,'Arial',milk,{bold:true,spacing:7,outline:ink,sw:5});
   });
 }
 alpha(smooth(t,21.96,22.22),()=>{
   c.fillStyle=grad(0,670,'#fffbeaab','#fffbea00');c.fillRect(0,0,W,680);
   at(540,376,0,.9+.1*pop((t-21.97)/.35),()=>{
    cross(0,-178,76,0);text(cut.destination||'SWITZERLAND',0,16,147,'Title',ink,{max:882,spacing:1,outline:milk,sw:8});
    at(0,64,-5,1,()=>text(scriptTitle,0,43,133,'Script',orange,{outline:milk,sw:9}));
   });
   const collage=[[0,115,687,-9],[1,159,1044,9],[2,381,1371,-6],[4,780,1129,7],[7,829,661,8]];
   const used=new Set();
   for(const [key,x,y,rot] of collage){
     const j=Math.round(key*lastScene/7);
     if(used.has(j))continue;
     used.add(j);
     const age=t-22.02-.065*j;
     const [a,b]=pt(series[j].xy);
     alpha(smooth(age,0,.22),()=>{
      line([[a,b],[x,y]],ink,3,[5,8]);
      postcard(series[j].pics.at(-1),x,y,207,191,rot,pop(age/.27));
     })
   }
   const [u,v]=pt(series.at(-1).xy);
   if(legacy)camper(u,v-52,t,1,1.1);
   else marker(lastScene,u,v,t,1.1);
   star(u-97,v-88,34,orange,t*33);
   stamp(797,1404,t,cut.days);
   at(540,1590,0,1,()=>{
    rr(-290,-50,580,74,37,ink);
    text(cut.dates,0,0,36,'Arial',milk,{bold:true,spacing:3,max:535});
    text('MileCatch',0,112,68,'Script',ink,{outline:milk,sw:6});
   });
 });
}
function frame(f) {
 const t=f/fps;
 c.save();c.lineJoin='round';c.lineCap='round';c.imageSmoothingEnabled=true;c.imageSmoothingQuality='low';
 if(t<2)opening(t);
 else if(t<4){if(flying)flight(t);else localIntro(t);}
 else if(t<20)mapScene(t);
 else finale(t);
 for(const u of [2,4,8,12,16,20,20.5,21,21.5,22]){
   let v=t-u;
   if(v>=0&&v<.14){
    c.fillStyle='rgba(255,244,212,'+((u===2||u===4||u===20?.43:.22)*pow(1-v/.14,2))+')';
    c.fillRect(0,0,W,H);
   }
 }
 c.restore();
}
async function init(){
 for(const [file,name] of [['Anton.ttf','Title'],['Plus.ttf','Plus'],['Yellowtail.ttf','Script'],['Caveat.ttf','Hand']]){
  if(!GlobalFonts.registerFromPath(path.join(assets,file),name))throw Error('Font missing: '+name);
 }
 const korean=process.env.REEL_KOREAN_FONT||'/System/Library/Fonts/AppleSDGothicNeo.ttc';
 if(!fs.existsSync(korean)||!GlobalFonts.registerFromPath(korean,'Korean'))throw Error('Korean font missing');
 const needed=new Set([...cut.opener,...cut.flash,...series.flatMap(s=>s.pics),...transit.map(s=>s.picture)]);
 for(const name of needed)photos[name]=await loadImage(path.join(base,'p'+name+'.jpg'));
 console.error('Loaded',needed.size,'stills');
 if(relief)terrain=await loadImage(terrainFile);
 if(flying)earth=makeGlobe();
}
async function main(){
 await init();
 if(process.argv[2]==='frames'){
  for(const token of process.argv.slice(3)){
   frame(Math.round(Number(token)*fps));
   fs.writeFileSync(path.join(base,'frame'+token+'.jpg'),screen.toBuffer('image/jpeg',94));
  }
  return;
 }
 if(process.argv[2]==='proof'){
  const times=process.argv.slice(3).map(Number);
  const proof=createCanvas(1350,480*Math.ceil(times.length/5)),g=proof.getContext('2d');
  for(const [i,t] of times.entries()){
   frame(Math.floor(t*fps));
   g.drawImage(screen,270*(i%5),Math.floor(i/5)*480,270,480);
  }
  fs.writeFileSync(path.join(base,'proof.jpg'),proof.toBuffer('image/jpeg',94));return;
 }
 if(process.argv[2]!=='pipe')throw Error('Specify proof [frame times], frames [frame times], or pipe');
 for(let f=0;f<720;f++){
  frame(f);
  if(!process.stdout.write(screen.data()))await once(process.stdout,'drain');
  if(f%60===0)console.error(f+' / 720',Math.round(process.memoryUsage().rss/1e6)+'MB');
 }
}
main().catch(e=>{console.error(e);process.exitCode=1});
