// Closest: library tests cover browsing without mutations. This separate case
// protects whole-library deletion, confirmation, request deduplication and retry.
const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path'),http=require('node:http');
const {execFileSync}=require('node:child_process');
const scripts=path.resolve(__dirname,'..');
test('clear stage confirms the whole library, answers repeated presses and retries failures',{timeout:30000},async()=>{
  execFileSync('python3',[path.join(scripts,'agent-headless-browser')]);
  let shows=[{id:'one',group:'group',kind:'files',title:'First',created:'today',views:[]},
    {id:'two',group:'group',kind:'files',title:'Earlier',created:'yesterday',views:[]}];
  let calls=0,reply;
  const server=http.createServer((req,res)=>{
    res.setHeader('X-Stage-Version','__STAGE_VERSION__');
    if(req.method==='DELETE'){
      calls++;assert.equal(req.url,'/api/shows?all=1');
      reply=fail=>{if(res.writableEnded)return;res.setHeader('Content-Type','application/json');
        if(fail){res.statusCode=500;res.end(JSON.stringify({error:'Could not stop one preview. Try again.'}));}
        else{const removed=shows.map(s=>s.id);shows=[];res.end(JSON.stringify({removed}));}};
    }else if(req.url==='/api/shows'){res.setHeader('Content-Type','application/json');res.end(JSON.stringify(shows));}
    else if(req.url.startsWith('/s/')){res.end('Preview');}
    else{res.setHeader('Content-Type','text/html');res.end(fs.readFileSync(path.join(scripts,'agent-stage.html')));}
  });
  await new Promise(r=>server.listen(0,'127.0.0.1',r));
  const version=await(await fetch('http://127.0.0.1:9334/json/version')).json();
  const ws=new WebSocket(version.webSocketDebuggerUrl);
  await new Promise((resolve,reject)=>{ws.onopen=resolve;ws.onerror=reject;});
  let seq=0,targetId;const pending=new Map();
  ws.onmessage=e=>{const r=JSON.parse(e.data),p=pending.get(r.id);if(p){pending.delete(r.id);r.error?p[1](Error(JSON.stringify(r.error))):p[0](r.result);}};
  const send=(method,params={},sessionId)=>new Promise((resolve,reject)=>{const id=++seq;pending.set(id,[resolve,reject]);ws.send(JSON.stringify({id,method,params,...(sessionId?{sessionId}:{})}));});
  try{
    ({targetId}=await send('Target.createTarget',{url:'about:blank',background:true}));
    const {sessionId}=await send('Target.attachToTarget',{targetId,flatten:true});
    const run=(method,params={})=>send(method,params,sessionId);
    const evaluate=async expression=>{const r=await run('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true});if(r.exceptionDetails)throw Error(JSON.stringify(r.exceptionDetails));return r.result.value;};
    const wait=expression=>evaluate(`new Promise((resolve,reject)=>{let n=0;const t=setInterval(()=>{if(${expression}){clearInterval(t);resolve();}else if(++n>100){clearInterval(t);reject('condition not met');}},20);})`);
    await run('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
    await run('Page.navigate',{url:`http://127.0.0.1:${server.address().port}/#show=one`});
    await wait('loaded');
    await evaluate(`document.querySelector('#history').click();search.value='First';search.dispatchEvent(new Event('input'));`);
    assert.equal(await evaluate(`!!document.querySelector('#clear-stage')`),true,'clear control must be visible in the picker');
    await evaluate(`document.querySelector('#clear-stage').click()`);
    assert.equal(calls,0,'first press only confirms');
    assert.match(await evaluate(`document.querySelector('#delete-status').textContent`),/all.*2.*versions/i);
    await evaluate(`document.querySelector('#clear-stage').click();document.querySelector('#clear-stage').click()`);
    await wait(`document.querySelector('#clear-stage').getAttribute('aria-busy')==='true'`);
    await new Promise(r=>setTimeout(r,100));
    assert.equal(calls,1);assert.match(await evaluate(`document.querySelector('#delete-status').textContent`),/Still removing/);
    reply(true);
    await wait(`document.querySelector('#delete-status').textContent.includes('Could not stop')`);
    assert.equal(await evaluate(`shows.length`),2);
    await evaluate(`document.querySelector('#clear-stage').click();document.querySelector('#clear-stage').click()`);
    await new Promise(r=>setTimeout(r,100));assert.equal(calls,2);reply(false);
    await wait(`document.querySelector('#view h1')?.textContent==='Nothing on the stage'`);
    assert.match(await evaluate(`document.querySelector('#view').textContent`),/Stage cleared/);
    assert.equal(await evaluate(`document.documentElement.scrollWidth<=innerWidth`),true);
  }finally{
    if(reply)reply(true);
    if(targetId)await send('Target.closeTarget',{targetId});
    ws.close();server.closeAllConnections();await new Promise(r=>server.close(r));
  }
});
