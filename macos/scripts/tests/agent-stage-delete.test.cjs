// Closest browser case covers library disclosures without mutations. This
// fixture separately catches deletion scope, hidden failures and repeat presses.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const http = require('node:http');
const {execFileSync} = require('node:child_process');
const scripts = path.resolve(__dirname, '..');
const identity = {name:'Amber Cobra', animal:'Cobra', color:'Amber', swatch:'#e6b75a'};
const shows = [
  {id:'new', group:'one', title:'First study', created:'2026-12-12', project:'test', kind:'link', url:'https://example.com', identity,
    views:[{id:'detail', title:'Unique detail', path:'detail', identity}]},
  {id:'old', group:'one', title:'Earlier study', created:'2026-12-11', project:'test', kind:'link', url:'https://example.com', identity,
    views:[{id:'old-detail', title:'Old detail', path:'detail', identity}]},
  {id:'other', group:'two', title:'Second study', created:'2026-12-12', project:'test', kind:'link', url:'https://example.com', identity,
    views:[{id:'other-detail', title:'Another detail', path:'detail', identity}]},
  {id:'plain', group:'three', title:'Plain show', created:'2026-12-12', project:'test', kind:'link', url:'https://example.com', identity, views:[]},
];

test('main trash removes a whole show; history trash removes only that revision', {timeout:30000}, async()=>{
  execFileSync('python3',[path.join(scripts,'agent-headless-browser')]);
  let listed=structuredClone(shows), requests=[], failure=false, release;
  listed.splice(2,0,{...structuredClone(shows[1]),id:'oldest'});
  const server=http.createServer((req,res)=>{
    res.setHeader('X-Stage-Version','__STAGE_VERSION__');
    if(req.method==='DELETE'){
      requests.push(req.url);
      if(failure){res.writeHead(500,{'Content-Type':'application/json'});res.end(JSON.stringify({error:'Could not remove saved files.'}));return;}
      const respond=()=>{const group=req.url.startsWith('/api/groups/'),key=decodeURIComponent(req.url.split('/').pop());
        const removed=listed.filter(s=>(group?s.group:s.id)===key).map(s=>s.id);
        listed=listed.filter(s=>!removed.includes(s.id));res.setHeader('Content-Type','application/json');res.end(JSON.stringify({removed}));};
      if(req.url.startsWith('/api/groups/'))release=respond;else respond();
    }else if(req.url==='/api/shows'){res.setHeader('Content-Type','application/json');res.end(JSON.stringify(listed));}
    else{res.setHeader('Content-Type','text/html');res.end(fs.readFileSync(path.join(scripts,'agent-stage.html')));}
  });
  await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
  const port = process.env.AGENT_HEADLESS_BROWSER_PORT || '9334';
  const version = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
  const ws = new WebSocket(version.webSocketDebuggerUrl);
  await new Promise((resolve,reject) => {ws.onopen=resolve;ws.onerror=reject;});
  let next=0; const pending=new Map();
  ws.onmessage = event => {const r=JSON.parse(event.data);if(pending.has(r.id)){const [resolve,reject]=pending.get(r.id);pending.delete(r.id);r.error?reject(Error(JSON.stringify(r.error))):resolve(r.result);}};
  const send = (method,params={},sessionId) => new Promise((resolve,reject) => {const id=++next;const timer=setTimeout(()=>{pending.delete(id);reject(Error('CDP timeout: '+method));},8000);pending.set(id,[r=>{clearTimeout(timer);resolve(r)},e=>{clearTimeout(timer);reject(e)}]);ws.send(JSON.stringify({id,method,params,...(sessionId?{sessionId}:{})}));});
  let targetId;
  try {
    ({targetId}=await send('Target.createTarget',{url:'about:blank',background:true}));
    const {sessionId}=await send('Target.attachToTarget',{targetId,flatten:true});
    const run=(method,params={})=>send(method,params,sessionId);
    const evaluate=async expression=>{const r=await run('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true});if(r.exceptionDetails)throw Error(JSON.stringify(r.exceptionDetails));return r.result.value;};
    const wait=async expression=>{for(let n=0;n<100;n++){if(await evaluate(expression))return;await new Promise(r=>setTimeout(r,20));}throw Error('Condition not met: '+expression);};


    await run('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
    await run('Page.navigate',{url:`http://127.0.0.1:${server.address().port}/#show=other`});
    await wait(`document.querySelector('[data-focus-key="remove:new"]')`);
    await evaluate(`document.querySelector('#history').click();document.querySelector('#expand-all').click();document.querySelector('[data-focus-key="remove:old"]').click()`);
    assert.equal(requests.length,0,'first press only confirms');
    await evaluate(`document.querySelector('[data-focus-key="remove:old"]').click()`);
    await wait(`!document.querySelector('[data-focus-key="remove:old"]')`);
    assert.equal(requests[0],'/api/shows/old');
    assert.equal(await evaluate(`!!document.querySelector('[data-focus-key="remove:new"]') && !!document.querySelector('[data-focus-key="remove:oldest"]')`),true);
    await evaluate(`document.querySelector('[data-focus-key="remove:new"]').click()`);
    assert.match(await evaluate(`document.querySelector('[data-focus-key="remove:new"]').getAttribute('aria-label')`),/all.*versions/i);
    failure=true;
    await evaluate(`document.querySelector('[data-focus-key="remove:new"]').click()`);
    await wait(`document.querySelector('#delete-status')?.textContent.includes('Could not')`);
    assert.equal(await evaluate(`!!document.querySelector('[data-focus-key="remove:new"]')`),true,'failed deletion retains the show');
    failure=false;
    await evaluate(`document.querySelector('[data-focus-key="remove:new"]').focus()`);
    await evaluate(`document.querySelector('[data-focus-key="remove:new"]').click();document.querySelector('[data-focus-key="remove:new"]').click();document.querySelector('[data-focus-key="remove:new"]').click()`);
    await wait(`document.querySelector('[data-focus-key="remove:new"]').getAttribute('aria-busy')==='true'`);
    assert.equal(requests.length,3,'repeat presses during removal must not send another request');
    assert.equal(requests[2],'/api/groups/one');
    release();
    await wait(`!document.querySelector('[data-focus-key="remove:new"]')`);
    assert.equal(await evaluate(`document.activeElement.id`),'search','removing the focused row returns focus to the picker');
    assert.equal(await evaluate(`!!document.querySelector('[data-focus-key="remove:oldest"]')`),false,'older versions must not reappear');
    assert.equal(await evaluate(`!!document.querySelector('[data-focus-key="remove:other"]')`),true,'other shows remain');
    assert.equal(await evaluate(`new URLSearchParams(location.hash.slice(1)).get('show')`),'other','unrelated selection stays put');
  } finally {
    if(targetId) await send('Target.closeTarget',{targetId});
    ws.close();server.closeAllConnections();await new Promise(resolve=>server.close(resolve));
  }
});
