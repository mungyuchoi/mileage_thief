// Run from the workspace. Never submit the repository or the local reel folder
// as a Cloud Build source. Both contain unrelated and private files.
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const {createHash} = require('node:crypto');
const {execFileSync} = require('node:child_process');
const root = path.resolve(__dirname, '../..');
const dry = process.argv[2] === '--preview';
if (process.argv.length !== (dry ? 3 : 2)) throw Error('Usage: node tool/travel_reel/stage.js [--preview]');
const dir = path.join(root, '.dart_tool/reel-deploy', dry ? 'preview' : 'context');
const assets = path.resolve(process.env.REEL_ASSETS || path.join(root, '.dart_tool/travel-release/reel'));
const files = new Map();
const sha = data => createHash('sha256').update(data).digest('hex');
function add(source, relative = source, digest) {
  const name = path.resolve(root, source);
  if (!fs.lstatSync(name).isFile() || fs.realpathSync(name) !== name) throw Error('Invalid source ' + relative);
  const data = fs.readFileSync(name);
  if (digest && sha(data) !== digest) throw Error('Unexpected asset ' + relative);
  if (relative.endsWith('.js')) execFileSync(process.execPath, ['--check', name]);
  if (relative.endsWith('package-lock.json')) {
    const packages = JSON.parse(data).packages;
    for (const dep of Object.values(packages)) {
      if (dep.resolved && (!dep.resolved.startsWith('https://registry.npmjs.org/') || !dep.integrity)) {
        throw Error('Expected npm registry packages with integrity hashes');
      }
    }
  }
  files.set(relative, data);
}
add('tool/travel_reel/Dockerfile', 'Dockerfile');
for (const folder of ['functions', 'tool/travel_reel']) {
  for (const file of ['package.json','package-lock.json']) add(folder + '/' + file);
}
for (const file of ['albumImport', 'albumPlan', 'clips', 'googleAlbum', 'model',
  'reelExpiry', 'reelPublish', 'reelSampling']) add('functions/travel/' + file + '.js');
for (const file of ['encode.sh', 'job.js', 'map.js', 'music.js', 'render.js', 'template.js', 'check-image.js']) {
  add('tool/travel_reel/' + file);
}
for (const file of ['tool/travel_reel/worker.js','functions/travel/reelJobs.js']) {
  if (!dry || fs.existsSync(path.resolve(root,file))) add(file);
}
for (const name of ['places.json', 'world.json']) add('asset/travel/' + name);
for (const font of ['Anton','Caveat','Plus','Yellowtail']) add('tool/travel_reel/licenses/' + font + '.txt');
// Pin only public assets. An unrelated local JPEG must never replace the atlas.
for (const [name, digest] of Object.entries({
  'Anton.ttf': 'a4ba3a92350ebb031da0cb47630ac49eb265082ca1bc0450442f4a83ab947cab',
  'Caveat.ttf': '0bdb6b660482d31531b3945849fba5916b3ef8695da7024a9e6b9ee3c4157988',
  'Plus.ttf': '89b3fb38aa0d275d7a731d0d817a4f1622b316b4d7fbdedcf02ee9099ff68bc8',
  'Yellowtail.ttf': '3e06841b13000975f3cc38aa84e326e601a4378a4c52d50b5e9fee3598c5d236',
  'geo/alps.jpg': '58a410efc617349e708a8dff4c1beb56f1df69bdb930de644441aa29ada2efea',
})) add(path.join(assets, name), 'assets/' + name, digest);
files.set('.gcloudignore', Buffer.from('.gcloudignore\n.DS_Store\n'));
fs.mkdirSync(dir, {recursive: true, mode: 0o700});
if (fs.realpathSync(dir) !== dir) throw Error('Invalid staging directory');
for (const item of fs.readdirSync(dir, {recursive:true})) {
  const stat = fs.lstatSync(path.join(dir, item));
  if (stat.isDirectory()) continue;
  if (!stat.isFile() || !files.has(item) || stat.nlink !== 1) throw Error('Unexpected build context file ' + item);
}
let size = 0;
for (const [relative,data] of files) {
  const dest = path.join(dir,relative);
  fs.mkdirSync(path.dirname(dest), {recursive: true});
  fs.writeFileSync(dest,data,{mode:0o644});
  size += data.length;
}
console.log(path.relative(root,dir), files.size + ' files', size + ' bytes');
