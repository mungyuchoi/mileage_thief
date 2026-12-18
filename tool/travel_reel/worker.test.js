'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {randomUUID} = require('node:crypto');
const {work, bridge} = require('./worker');
const {unpack} = require('../../functions/travel/reelBridge');
const endpoint = 'https://travelreelworker-example.a.run.app';
test('queue envelope carries no raw link or account details on a private publish', async () => {
  const id = randomUUID();
  const bytes=Buffer.from([7,3,0,2,5]);
  const plan={title:'서울 ⛰',stops:[]};
  const ops=[];
  const send=await bridge(id,endpoint,async (url,options) => {
    if (url.startsWith('http://metadata.google.internal/')) {
      assert.equal(new URL(url).searchParams.get('audience'),endpoint);
      return new Response('example');
    }
    assert.equal(url,endpoint);
    assert.equal(options.redirect,'error');
    assert.equal(options.headers.authorization,'Bearer example');
    const command=unpack({method:options.method,rawBody:options.body,get:name=>options.headers[name]});
    assert.equal(command.id,id);
    ops.push(command.action);
    if (command.action==='claim') return Response.json({url:'sample'});
    assert.deepEqual(command.header,{plan});
    assert.deepEqual(command.bytes,bytes);
    return Response.json({ready:true});
  });
  await work(send,async url => {
    assert.equal(url,'sample');
    return {bytes,plan,stats:{bytes:bytes.length}};
  });
  assert.deepEqual(ops,['claim','publish']);
});
test('a repeated execution cannot re-render a previously claimed item', async () => {
  await work(async () => ({}), assert.fail);
  await assert.rejects(bridge(randomUUID(), 'https://example.net', assert.fail), /configuration/);
  await assert.rejects(bridge('invalid',endpoint,assert.fail), /configuration/);
});
