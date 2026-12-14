// The Python Stage suite covers the registry and HTTP serving, but no existing
// case exercises library disclosures, focus, persistence or search in a DOM.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const http = require('node:http');
const {execFileSync} = require('node:child_process');
const scripts = path.resolve(__dirname, '..');
const identity = {name:'Amber Cobra', animal:'Cobra', color:'Amber', swatch:'#e6b75a'};
const shows = [
  {id:'new', publisher:{label:'Film recommendations'}, group:'one', title:'First study', created:'2026-12-12', project:'test', kind:'files', entry:'index.html', worktree:{path:'/worktrees/example/feature-topic',branch:'feature/topic'}, identity,
    views:[{id:'detail', title:'Unique detail', path:'detail', identity}]},
  {id:'old', publisher:{label:'Earlier agent'}, group:'one', title:'Earlier study', created:'2026-12-11', project:'test', kind:'link', url:'https://example.com', identity,
    views:[{id:'old-detail', title:'Old detail', path:'detail', identity}]},
  {id:'other', group:'two', title:'Second study', created:'2026-12-12', project:'test', kind:'link', url:'https://example.com', identity,
    views:[{id:'other-detail', title:'Another detail', path:'detail', identity}]},
  {id:'plain', group:'three', title:'Plain show', created:'2026-12-12', project:'test', kind:'link', url:'https://example.com', identity, views:[]},
];

test('library disclosures preserve navigation, browsing choices and search results', {timeout:30000}, async () => {
  execFileSync('python3', [path.join(scripts, 'agent-headless-browser')]);
  let mutations = 0;
  const server = http.createServer((req,res) => {
    if (req.method !== 'GET') mutations++;
    res.setHeader('X-Stage-Version', '__STAGE_VERSION__');
    if(req.url === '/api/shows') {res.setHeader('Content-Type','application/json');res.end(JSON.stringify(shows));}
    else if(req.url.startsWith('/s/')) {res.setHeader('Content-Type','text/html');res.end('<p>Saved preview</p>');}
    else {res.setHeader('Content-Type','text/html');res.end(fs.readFileSync(path.join(scripts,'agent-stage.html')));}
  });
  await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
  const port = process.env.AGENT_HEADLESS_BROWSER_PORT || '9334';
  const version = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
  const ws = new WebSocket(version.webSocketDebuggerUrl);
  await new Promise((resolve,reject) => {ws.onopen=resolve;ws.onerror=reject;});
  let next=0; const pending=new Map();
  ws.onmessage = event => {const r=JSON.parse(event.data);if(pending.has(r.id)){const [resolve,reject]=pending.get(r.id);pending.delete(r.id);r.error?reject(Error(JSON.stringify(r.error))):resolve(r.result);}};
  const send = (method,params={},sessionId) => new Promise((resolve,reject) => {const id=++next;pending.set(id,[resolve,reject]);ws.send(JSON.stringify({id,method,params,...(sessionId?{sessionId}:{})}));});
  let targetId;
  try {
    ({targetId}=await send('Target.createTarget',{url:'about:blank',background:true}));
    const {sessionId}=await send('Target.attachToTarget',{targetId,flatten:true});
    const run=(method,params={})=>send(method,params,sessionId);
    const evaluate=async expression=>{const r=await run('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true});if(r.exceptionDetails)throw Error(JSON.stringify(r.exceptionDetails));return r.result.value;};
    const wait=expression=>evaluate(`new Promise((resolve,reject)=>{let n=0;const t=setInterval(()=>{if(${expression}){clearInterval(t);resolve(true);}else if(++n>100){clearInterval(t);reject('condition not met');}},20);})`);
    await run('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
    const url=`http://127.0.0.1:${server.address().port}/#show=new`;
    await run('Page.navigate',{url});
    await wait(`document.querySelectorAll('#library .show-group').length === 3`);
    await evaluate(`document.querySelector('#history').click()`);
    assert.equal(await evaluate(`!!document.querySelector('[data-disclosure="views:new"]')`),true,'shows with views need a disclosure control');
    assert.equal(await evaluate(`!!document.querySelector('[data-disclosure="views:plain"]')`),false,'plain shows need no empty disclosure');
    assert.match(await evaluate(`document.querySelector('[data-focus-key="new:"]').textContent`),/Agent: Film recommendations/);
    assert.match(await evaluate(`document.querySelector('[data-focus-key="new:detail"]').textContent`),/Agent: Film recommendations/);
    assert.match(await evaluate(`document.querySelector('[data-focus-key="old:"]').textContent`),/Agent: Earlier agent/);
    assert.match(await evaluate(`document.querySelector('[data-focus-key="plain:"]').textContent`),/Agent: Not recorded/);
    await evaluate(`search.value='Film recommendations';search.dispatchEvent(new Event('input',{bubbles:true}))`);
    assert.equal(await evaluate(`!!document.querySelector('[data-focus-key="new:detail"]') && !document.querySelector('[data-focus-key="other:"]')`),true,'publisher search includes its named views');
    await evaluate(`search.value='';search.dispatchEvent(new Event('input',{bubbles:true}))`);
    assert.match(await evaluate(`document.querySelector('[data-focus-key="new:detail"]').textContent`), /feature-topic/);
    await evaluate(`(document.querySelector('#info-toggle') || document.querySelector('#notes-button')).click()`);
    assert.match(await evaluate(`document.querySelector('#worktree-context').textContent`), /feature\/topic/);
    assert.match(await evaluate(`document.querySelector('#worktree-context').textContent`), /Saved from/);
    await evaluate(`(document.querySelector('#info-toggle') || document.querySelector('#notes-button')).click();document.querySelector('#history').click()`);
    await evaluate(`search.value='feature/topic';search.dispatchEvent(new Event('input',{bubbles:true}))`);
    assert.equal(await evaluate(`!!document.querySelector('[data-focus-key="new:detail"]') && !document.querySelector('[data-focus-key="other:"]')`),true,'worktree search includes named views');
    await evaluate(`search.value='';search.dispatchEvent(new Event('input',{bubbles:true}))`);
    await evaluate(`shows.find(s=>s.id==='new').live=true;shows.find(s=>s.id==='new').url='http://127.0.0.1:5199/app';shows.find(s=>s.id==='new').server_worktree={path:'/worktrees/example/current-server',branch:'current-branch'};updateIdentity();renderLibrary()`);
    assert.match(await evaluate(`document.querySelector('#worktree-context').textContent`), /Server: 127\.0\.0\.1:5199/);
    assert.match(await evaluate(`document.querySelector('#worktree-context').textContent`), /current-server/);
    assert.doesNotMatch(await evaluate(`document.querySelector('#worktree-context').textContent`), /feature-topic/,'current server ownership overrides saved context');
    await evaluate(`shows.find(s=>s.id==='new').server_worktree=null;updateIdentity()`);
    assert.match(await evaluate(`document.querySelector('#worktree-context').textContent`), /Worktree: Unknown/);
    await evaluate(`delete shows.find(s=>s.id==='new').live;updateIdentity();renderLibrary()`);
    const original=await evaluate('location.hash');
    await evaluate(`document.querySelector('[data-disclosure="views:new"]').focus();document.querySelector('[data-disclosure="views:new"]').click()`);
    assert.equal(await evaluate(`document.querySelector('#views-new').hidden`),true);
    assert.equal(await evaluate('location.hash'),original,'collapsing must not navigate');
    await evaluate('renderLibrary()');
    assert.equal(await evaluate(`document.querySelector('#views-new').hidden`),true,'render must preserve collapse');
    assert.equal(await evaluate(`document.activeElement.dataset.disclosure`),'views:new','render must preserve disclosure focus');
    await evaluate(`document.querySelector('#expand-all').click()`);
    assert.equal(await evaluate(`[...document.querySelectorAll('[data-disclosure^="views:"]')].every(b=>b.getAttribute('aria-expanded')==='true') && [...document.querySelectorAll('#library details')].every(d=>d.open)`),true);
    await evaluate(`document.querySelector('#library summary').click();renderLibrary()`);
    assert.equal(await evaluate(`document.querySelector('#library details').open`),false,'manual history collapse survives an immediate refresh');
    await evaluate(`document.querySelector('#library summary').focus()`);
    await run('Input.dispatchKeyEvent',{type:'keyDown',key:'Enter',code:'Enter',windowsVirtualKeyCode:13,text:'\r'});
    await run('Input.dispatchKeyEvent',{type:'keyUp',key:'Enter',code:'Enter',windowsVirtualKeyCode:13});
    assert.equal(await evaluate(`document.querySelector('#library details').open`),true,'history disclosure remains keyboard operable');
    await evaluate(`document.querySelector('#collapse-all').click();document.querySelector('#collapse-all').click()`);
    assert.equal(await evaluate(`[...document.querySelectorAll('[data-disclosure^="views:"]')].every(b=>b.getAttribute('aria-expanded')==='false') && [...document.querySelectorAll('#library details')].every(d=>!d.open)`),true);
    await evaluate(`search.value='Unique detail';search.dispatchEvent(new Event('input',{bubbles:true}))`);
    assert.equal(await evaluate(`!document.querySelector('#views-new').hidden`),true,'search reveals matching children');
    await evaluate(`document.querySelector('#collapse-all').click()`);
    assert.equal(await evaluate(`document.querySelector('#views-new').hidden`),true,'bulk collapse still works while searching');
    await evaluate(`search.value='';search.dispatchEvent(new Event('input',{bubbles:true}))`);
    assert.equal(await evaluate(`document.querySelector('#views-new').hidden`),true,'clearing search restores browsing choices');
    await run('Page.reload');
    await wait(`document.querySelector('[data-disclosure="views:new"]')`);
    assert.equal(await evaluate(`document.querySelector('#views-new').hidden`),true,'reload preserves collapse');
    await evaluate(`document.querySelector('#history').click();document.querySelector('[data-disclosure="views:new"]').click();document.querySelector('[data-focus-key="new:detail"]').click()`);
    assert.equal(await evaluate(`new URLSearchParams(location.hash.slice(1)).get('view')`),'detail','child navigation still works');
    assert.equal(await evaluate(`document.querySelector('#list').hidden`),true);
    assert.equal(await evaluate(`document.documentElement.scrollWidth > innerWidth`),false);
    await run('Emulation.setDeviceMetricsOverride',{width:1440,height:900,deviceScaleFactor:1,mobile:false});
    await wait(`!narrow.matches`);
    assert.match(await evaluate(`document.querySelector('header #when').innerText`),/feature-topic.*feature\/topic/,'desktop header identifies checkout and branch');
    assert.match(await evaluate(`document.querySelector('header #when').title`),/\/worktrees\/example\/feature-topic/,'full path remains available');
    await run('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
    await wait(`narrow.matches`);
    assert.equal(await evaluate(`document.querySelector('header #when').getClientRects().length`),0,'mobile keeps worktree details in its disclosure');
    assert.equal(await evaluate(`(()=>{shows=[];render();return document.querySelector('#worktree-context').hidden;})()`),true,'removing the last show clears worktree information');
    assert.equal(mutations,0,'disclosures must not modify the show registry');
  } finally {
    if(targetId) await send('Target.closeTarget',{targetId});
    ws.close();server.closeAllConnections();await new Promise(resolve=>server.close(resolve));
  }
});
