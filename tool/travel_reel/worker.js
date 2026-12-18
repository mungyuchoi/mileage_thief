// Cloud Run Job. Its identity can invoke the private bridge only. It does not
// need database, bucket, queue or Firebase Admin privileges.
'use strict';
const {renderAlbum} = require('./job');

async function bridge(id, url, fetcher = fetch) {
  if (!/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(id) ||
      !/^https:\/\/travelreelworker-[a-z0-9-]+\.[a-z0-9.-]*run\.app$/.test(url)) {
    throw Error('configuration');
  }
  const endpoint = 'http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/identity';
  const auth = await fetcher(endpoint + '?audience=' + encodeURIComponent(url),
    {headers:{'Metadata-Flavor':'Google'}, redirect:'error', signal:AbortSignal.timeout(10000)});
  if (!auth.ok) throw Error('identity');
  const token = await auth.text();
  return async (action, data={}, film) => {
    const payload = Buffer.from(JSON.stringify(data));
    const headers = {authorization:'Bearer '+token, 'content-type':'application/octet-stream',
      'x-reel-id':id, 'x-reel-action':action, 'x-reel-header':String(payload.length)};
    const body = film ? Buffer.concat([payload, film]) : payload;
    for (let i=0; ; i++) {
      try {
        const response = await fetcher(url, {method:'POST', headers, body,
          redirect:'error', signal: AbortSignal.timeout(75000)});
        if (!response.ok) throw Error('bridge-' + response.status);
        return await response.json();
      } catch (error) {
        if (action === 'claim' || i >= 2) throw error;
        await new Promise(resolve => setTimeout(resolve, 1200*(i+1)));
      }
    }
  };
}

async function work(send, render = renderAlbum) {
  const {url} = await send('claim');
  if (!url) return;
  let phase = 'render';
  try {
    const {plan, bytes, stats} = await render(url);
    phase = 'publish';
    const result = await send('publish', {plan}, bytes);
    if (!result.ready) throw Error('unavailable');
    console.log(JSON.stringify({event:'reel-ready', ...stats}));
  } catch (error) {
    // Deliberately omit raw exceptions. Fetch errors can contain share links.
    console.error(JSON.stringify({event:'reel-error', phase, kind:error.name,
      code:typeof error.code==='number'?error.code:undefined}));
    const message = /^(?:[가-힣]|Google 포토)/.test(error.message) ? error.message.slice(0,150) : '';
    await send('failed', {message});
    process.exitCode=1;
  }
}
if (require.main===module) {
  bridge(process.env.REEL_JOB_ID, process.env.REEL_BRIDGE).then(send=>work(send)).catch(error=>{
    const reason=/^(configuration|identity|bridge-\d+)$/.test(error.message)?error.message:'io';
    console.error(JSON.stringify({event:'reel-bridge-error',reason}));
    process.exitCode=1;
  });
}
module.exports={bridge,work};
