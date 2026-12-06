'use strict';

const assert=require('node:assert/strict');
const test=require('node:test');
const {publishBoard,approvedInput}=require('../publish_board.cjs');

function database() {
  const docs=new Map([['meta/postNumber',{number:4}],['users/editor',{roles:['admin'],displayName:'운영자',postsCount:0}]]);
  const ref=p=>({path:p,collection:name=>({doc:id=>ref(p+'/'+name+'/'+id)})});
  const snapshot=r=>({exists:docs.has(r.path),get:key=>key.split('.').reduce((v,k)=>v?.[k],docs.get(r.path))});
  const db={doc:ref,runTransaction:async fn=>{
    const changes=[], tx={get:async r=>snapshot(r),getAll:async(...refs)=>refs.map(snapshot),
      update:(r,obj)=>changes.push(()=>docs.set(r.path,{...docs.get(r.path),...obj})),
      create:(r,obj)=>{assert.equal(docs.has(r.path),false);changes.push(()=>docs.set(r.path,obj));}};
    const result=await fn(tx);for (const update of changes) update();return result;
  }};
  return {docs,db,ref};
}
test('board and notice writes are atomic, idempotent, escaped and attributed to verified operator profile',async()=>{
  const {docs,db,ref}=database(), connection={db,fields:{increment:n=>n,serverTimestamp:()=>new Date(0)}};
  const user={uid:'editor',ref:ref('users/editor')};
  const data={id:'7a95d539-3b7b-4f14-a466-6ce07c75122d',approvedAt:'2026-01-01T16:00:00Z',title:'사용 안내',
              body:'예정 <script>alert(1)</script>\n두 번째 줄',sourceUrl:'https://www.example.com/source',seriesId:'tokyo',lessonOrder:1};
  const first=await publishBoard(connection,user,data,'publish');
  assert.deepEqual(first,{postNumber:'5',postId:data.id,dateString:'20260102',boardId:'free'});
  const read=docs.get('posts/20260102/posts/'+data.id);
  assert.equal(read.author.displayName,'운영자');
  assert.equal(read.author.uid,'editor');
  assert.ok(read.contentHtml.includes('&lt;script&gt;'));
  assert.ok(!read.contentHtml.includes('<script>'));
  assert.equal(docs.get('post_numbers/5').postPath,'posts/20260102/posts/'+data.id);
  assert.deepEqual(await publishBoard(connection,user,data,'publish'),first);
  assert.equal(docs.size,6);
  await assert.rejects(()=>publishBoard(connection,user,{...data,title:'다른 공개문'},'publish'),/publication_conflict/);
  assert.equal(docs.get('meta/postNumber').number,5);
  read.isHidden=true;
  await assert.rejects(()=>publishBoard(connection,user,data,'publish'),/publication_withdrawn/);
  read.isHidden=false;
  docs.get('users/editor').roles=[];
  await assert.rejects(()=>publishBoard(connection,user,data,'publish'),/operator_role_unverified/);
  assert.throws(()=>approvedInput(data,'notice'),/invalid_series/);
});
