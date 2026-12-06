'use strict';

// Private local bridge. Input and output contain operator-authored public fields only.
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const crypto = require('node:crypto');

const root = path.join(os.homedir(), 'Library/Application Support/MileCatchOpenChat');
const configPath = path.join(root, 'publisher-config.json');
const project = 'mileagethief';
const escape = str => str.replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const adminRole = roles => Array.isArray(roles) ? roles.some(r => ['admin','owner'].includes(r)) :
  typeof roles === 'string' ? ['admin','owner'].includes(roles) : roles?.admin === true || roles?.owner === true;
function stop(code) { const e = new Error(code); e.publicCode = code; throw e; }
function client(cfg) {
  if (process.env.FIRESTORE_EMULATOR_HOST || process.env.FIREBASE_AUTH_EMULATOR_HOST) stop('unexpected_emulator');
  const key = JSON.parse(fs.readFileSync(cfg.keyFile, 'utf8'));
  if (key.project_id !== project) stop('wrong_project');
  const admin = require(cfg.adminModule);
  const app = admin.initializeApp({projectId:project, credential:admin.credential.cert(key)});
  return {app, db:app.firestore(), fields:admin.firestore.FieldValue};
}
async function operator(app, db, cfg) {
  const user = await app.auth().getUserByEmail(cfg.email);
  if (user.disabled || !user.emailVerified || user.email?.toLowerCase() !== cfg.email ||
      !user.providerData.some(p => p.providerId === 'google.com' && p.email?.toLowerCase() === cfg.email) ||
      (cfg.uid && user.uid !== cfg.uid)) stop('operator_identity_unverified');
  const ref = db.collection('users').doc(user.uid);
  const profile = await ref.get();
  if (!adminRole(profile.get('roles')) || !profile.get('displayName')) stop('operator_role_unverified');
  return {uid:user.uid, ref};
}
function approvedInput(input, mode) {
  const {id, approvedAt, title, body, sourceUrl = '', seriesId, lessonOrder} = input;
  if (!/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(id) ||
      typeof approvedAt !== 'string' || !/^\d{4}-\d{2}-\d{2}T/.test(approvedAt) || !Number.isFinite(Date.parse(approvedAt)) ||
      typeof title !== 'string' || !title.trim() || [...title].length > 120 ||
      typeof body !== 'string' || !body.trim() || [...body].length > 5000) stop('invalid_public_copy');
  if (sourceUrl) {
    const u = new URL(sourceUrl);
    if (u.protocol !== 'https:' || u.username || u.password || u.hash) stop('invalid_public_source');
  }
  if ((seriesId !== undefined || lessonOrder !== undefined) &&
      (mode !== 'publish' || seriesId !== 'tokyo' || !Number.isSafeInteger(lessonOrder) || lessonOrder < 1 || lessonOrder > 9999)) stop('invalid_series');
  const boardId = mode === 'notice' ? 'notice' : 'free';
  const dateString = new Date(Date.parse(approvedAt) + 9 * 3600000).toISOString().slice(0,10).replace(/-/g,'');
  const digest = crypto.createHash('sha256').update(JSON.stringify([id, approvedAt, title, body, sourceUrl, seriesId, lessonOrder, boardId])).digest('hex');
  const paragraphs = body.split(/\r?\n/).map(line => '<p>' + (escape(line) || '<br>') + '</p>').join('');
  const contentHtml = paragraphs + (sourceUrl ? '<p>출처 <a href="' + escape(sourceUrl) + '">' + escape(sourceUrl) + '</a></p>' : '');
  return {id, title, contentHtml, dateString, digest, boardId, sourceUrl};
}
async function publishBoard({db,fields}, user, input, mode) {
  const p = approvedInput(input, mode), postPath = 'posts/' + p.dateString + '/posts/' + p.id;
  const postRef = db.doc(postPath), counter = db.doc('meta/postNumber');
  const ledger = db.doc('admin/openchat_publications/items/' + p.id);
  const now = fields.serverTimestamp();
  return db.runTransaction(async tx => {
    const [guard, post, sequence, profile] = await tx.getAll(ledger,postRef,counter,user.ref);
    if (!adminRole(profile.get('roles')) || !profile.get('displayName')) stop('operator_role_unverified');
    if (guard.exists) {
      if (guard.get('digest') !== p.digest || guard.get('uid') !== user.uid) stop('publication_conflict');
      if (!post.exists || post.get('isDeleted') || post.get('isHidden') || post.get('hiddenByReport') || post.get('isSecret') || post.get('readRestriction.enabled')) stop('publication_withdrawn');
      return {postNumber:guard.get('postNumber'), postId:p.id, dateString:p.dateString, boardId:p.boardId};
    }
    const current = sequence.get('number');
    if (post.exists || !Number.isSafeInteger(current) || current < 0) stop('publication_counter_conflict');
    const next = current+1, postNumber = String(next);
    const index = db.doc('post_numbers/' + postNumber);
    if ((await tx.get(index)).exists) stop('publication_counter_conflict');
    const indexData = {postNumber,postId:p.id,dateString:p.dateString,boardId:p.boardId,title:p.title,postPath};
    const data = {postId:p.id, postNumber, boardId:p.boardId, title:p.title, dateString:p.dateString,
      content:p.contentHtml, contentHtml:p.contentHtml, author:{uid:user.uid,displayName:profile.get('displayName'),
        photoURL:profile.get('photoURL') || '',displayGrade:profile.get('displayGrade') || '',currentSkyEffect:profile.get('currentSkyEffect') || ''},
      viewsCount:0,likesCount:0,commentCount:0,reportsCount:0,isDeleted:false,isHidden:false,hiddenByReport:false,
      readRestriction:{enabled:false,minRank:0,label:'전체 공개'},createdAt:now,updatedAt:now};
    if (p.sourceUrl) data.sourceUrl=p.sourceUrl;
    tx.update(counter,{number:next});
    tx.create(postRef,data);
    tx.create(index,{...indexData,authorUid:user.uid,isDeleted:false,isHidden:false,createdAt:now,updatedAt:now});
    tx.create(user.ref.collection('my_posts').doc(p.id),{...indexData,createdAt:now});
    tx.update(user.ref,{postsCount:fields.increment(1)});
    tx.create(ledger,{digest:p.digest,uid:user.uid,postNumber,createdAt:now});
    return {postNumber,postId:p.id,dateString:p.dateString,boardId:p.boardId};
  });
}
async function main(mode) {
  if (!['configure','verify','publish','notice'].includes(mode)) stop('bad_command');
  const raw = fs.readFileSync(0,'utf8');
  if (Buffer.byteLength(raw)>40000) stop('input_too_large');
  const input = raw ? JSON.parse(raw) : {};
  const cfg = mode === 'configure' ? input : JSON.parse(fs.readFileSync(configPath, 'utf8'));
  if (!cfg.email || !cfg.keyFile || !cfg.adminModule || (mode !== 'configure' && !cfg.uid)) stop('publisher_not_configured');
  const connection = client(cfg);
  try {
    const user = await operator(connection.app,connection.db,cfg);
    if (mode === 'configure') {
      const tmp = configPath + '.' + crypto.randomUUID() + '.tmp';
      fs.writeFileSync(tmp,JSON.stringify({...cfg,uid:user.uid}),{flag:'wx',mode:0o600});
      fs.renameSync(tmp,configPath);
    }
    const result = ['publish','notice'].includes(mode) ? await publishBoard(connection,user,input,mode) : {operatorVerified:true};
    console.log(JSON.stringify(result));
  } finally { await connection.app.delete(); }
}
if (require.main === module) main(process.argv[2]).catch(e => {console.error(e.publicCode || 'publisher_backend_unavailable');process.exitCode=1;});
module.exports={approvedInput,publishBoard,adminRole};
