// Closest: agent-stage-library.test.cjs exercises browsing, but cannot catch
// async process controls firing twice, failing silently, or reloading a preview.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const http = require('node:http');
const {execFileSync} = require('node:child_process');
const scripts = path.resolve(__dirname, '..');

test('managed previews answer presses, deduplicate, recover and keep unmanaged shows untouched', {timeout:30000}, async () => {
  execFileSync('python3', [path.join(scripts, 'agent-headless-browser')]);
  let calls = [], reply, fail = false;
  const managed = {id:'managed', group:'owned', title:'Disposable sketch', kind:'link', live:true,
    url:'http://127.0.0.1:9999/', port:9999, stopped:true, created:'today', views:[],
    lifecycle:{purpose:'Explore the layout', feature:'feature/example', retire_after:'dev', retain:false},
    runtime_status:{state:'stopped',message:'Preview is stopped'}};
  const shows = [managed, {id:'unmanaged', group:'external', title:'Shared dev', kind:'link',
    live:true, url:'http://127.0.0.1:9998/', port:9998, created:'today', views:[]}];
  const server = http.createServer((req,res) => {
    res.setHeader('X-Stage-Version','__STAGE_VERSION__');
    if (req.url === '/api/shows') {res.setHeader('Content-Type','application/json');res.end(JSON.stringify(shows));}
    else if (req.method === 'POST') {
      calls.push(req.url);
      reply = () => {
        if (res.writableEnded) return;
        res.setHeader('Content-Type','application/json');
        if (fail) {res.statusCode=409;res.end(JSON.stringify({error:'Port belongs to another server'}));}
        else {managed.stopped=false;managed.runtime_status={state:'running',message:'Preview is running'};res.end(JSON.stringify({runtime_status:managed.runtime_status}));}
      };
    } else {res.setHeader('Content-Type','text/html');res.end(fs.readFileSync(path.join(scripts,'agent-stage.html')));}
  });
  await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
  const version = await (await fetch(`http://127.0.0.1:${process.env.AGENT_HEADLESS_BROWSER_PORT || 9334}/json/version`)).json();
  const ws = new WebSocket(version.webSocketDebuggerUrl);
  await new Promise((resolve,reject) => {ws.onopen=resolve;ws.onerror=reject;});
  let n=0, targetId; const pending=new Map();
  ws.onmessage=event=>{const r=JSON.parse(event.data);const p=pending.get(r.id);if(p){pending.delete(r.id);r.error?p[1](Error(JSON.stringify(r.error))):p[0](r.result);}};
  const send=(method,params={},sessionId)=>new Promise((resolve,reject)=>{const id=++n;pending.set(id,[resolve,reject]);ws.send(JSON.stringify({id,method,params,...(sessionId?{sessionId}:{})}));});
  try {
    ({targetId}=await send('Target.createTarget',{url:'about:blank',background:true}));
    const {sessionId}=await send('Target.attachToTarget',{targetId,flatten:true});
    const run=(method,params={})=>send(method,params,sessionId);
    const evaluate=async expression=>{const r=await run('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true});if(r.exceptionDetails)throw Error(JSON.stringify(r.exceptionDetails));return r.result.value;};
    const wait=expression=>evaluate(`new Promise((resolve,reject)=>{let n=0;const t=setInterval(()=>{if(${expression}){clearInterval(t);resolve();}else if(++n>100){clearInterval(t);reject('condition not met: '+${JSON.stringify(expression)});}},20);})`);
    await run('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
    await run('Page.navigate',{url:`http://127.0.0.1:${server.address().port}/#show=managed`});
    await wait(`loaded && document.querySelector('#view [data-runtime-action]')`);
    assert.match(await evaluate(`worktreeText(shows[0])`),/Explore the layout/);
    assert.match(await evaluate(`worktreeText(shows[0])`),/available in dev/i);
    await evaluate(`{const b=document.querySelector('#view [data-runtime-action]');b.click();b.click();}`);
    await wait(`document.querySelector('#view [aria-busy=true]')`);
    assert.match(await evaluate(`document.querySelector('#view').textContent`),/Still starting/i);
    await new Promise(resolve=>setTimeout(resolve,100));
    assert.deepEqual(calls,['/api/runtime/managed/start']);
    fail=true;reply();
    await wait(`document.querySelector('#view').textContent.includes('Port belongs')`);
    await evaluate(`document.querySelector('#history').click()`);
    assert.equal(await evaluate(`document.querySelectorAll('[data-runtime-show="unmanaged"]').length`),0);
    await evaluate(`document.querySelector('#library [data-runtime-show="managed"]').click()`);
    await wait(`document.querySelector('#library [data-runtime-show="managed"]').getAttribute('aria-busy') === 'true'`);
    await new Promise(resolve=>setTimeout(resolve,100));
    fail=false;reply();
    await wait(`document.querySelector('#library [data-runtime-show="managed"]').dataset.runtimeAction === 'restart'`);
    assert.match(await evaluate(`document.querySelector('#delete-status').textContent`),/running/i);
    await evaluate(`document.querySelector('#library [data-runtime-show="managed"]').click()`);
    await new Promise(resolve=>setTimeout(resolve,100));
    assert.equal(calls.at(-1),'/api/runtime/managed/restart');reply();
    await wait(`!document.querySelector('#library [aria-busy=true]')`);
    await evaluate(`shows[0].runtime_status.state='starting';renderLibrary()`);
    assert.equal(await evaluate(`document.querySelector('#library [data-runtime-show="managed"]').dataset.runtimeAction`),'restart','a stuck startup can be restarted after the request finishes');
    assert.equal(await evaluate(`document.documentElement.scrollWidth <= innerWidth`),true);
  } finally {
    if(reply) reply();
    if(targetId) await send('Target.closeTarget',{targetId});
    ws.close();server.closeAllConnections();await new Promise(resolve=>server.close(resolve));
  }
});
