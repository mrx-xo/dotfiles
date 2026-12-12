// Closest coverage: agent-stage-library.test.cjs tests picker disclosures.
// This independent fixture tests framed previews, scroll ownership and notes.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const http = require('node:http');
const {execFileSync} = require('node:child_process');
const scripts = path.resolve(__dirname, '..');
const identity = {name:'Amber Cobra', animal:'Cobra', color:'Amber', swatch:'#e6b75a'};

const shows = [{id:'study', title:'Study', kind:'files', entry:'index.html', identity,
  views:[{id:'one',title:'One',section:'One',identity},{id:'two',title:'Two',section:'Two',identity}]},
  {id:'plain',title:'Direct app',kind:'files',entry:'plain.html',identity,views:[]},
  {id:'explicit',title:'Marked preview',kind:'files',entry:'explicit.html',identity,views:[]}];
const wrapper = `<!doctype html><style>body{margin:0}section{padding:24px}iframe{height:900px;width:393px}header{height:140px}</style>
<header><h1>Agent introduction</h1><p>These are sample designs.</p></header>
<div data-stage-controls><select id="device" aria-label="Device"><option>Phone</option><option>Desktop</option></select>
<select id="scene" aria-label="Start at"><option>First visit</option><option>Picks</option></select></div>
<main data-stage-sections="Direction">${['One','Two'].map(name=>`<section data-stage-section="${name}"><h2>${name}</h2><p>Notes for ${name}</p><iframe title="${name} prototype" src="app.html?name=${name}"></iframe></section>`).join('')}</main>
<footer>Try saving a pick.</footer><script>scene.onchange=()=>document.querySelectorAll('iframe').forEach(f=>f.contentWindow.postMessage(scene.value,location.origin))</script>`;
const explicit = `<!doctype html><header data-stage-notes><h1>Explicit notes</h1></header><iframe data-stage-preview src="app.html"></iframe>`;
const plain = `<!doctype html><header>Real app header</header><main style="height:2400px">Real app content</main>`;
const app = `<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><style>body{margin:0}main{height:2400px}</style><main><h1>Actual app</h1><button onclick="this.textContent='Saved'">Save</button><p id="scene">First visit</p></main><script>onmessage=e=>document.querySelector('#scene').textContent=e.data</script>`;
test('preview owns mobile scrolling while notes and settings preserve the live app', {timeout:30000}, async()=>{
  execFileSync('python3',[path.join(scripts,'agent-headless-browser')]);
  const server=http.createServer((req,res)=>{
    res.setHeader('X-Stage-Version','__STAGE_VERSION__');
    if(req.url==='/api/shows'){res.setHeader('Content-Type','application/json');res.end(JSON.stringify(shows));}
    else {res.setHeader('Content-Type','text/html');res.end(req.url.includes('app.html')?app:req.url.includes('plain.html')?plain:req.url.includes('explicit.html')?explicit:req.url.startsWith('/s/')?wrapper:fs.readFileSync(path.join(scripts,'agent-stage.html')));}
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
    await run('Page.navigate',{url:`http://127.0.0.1:${server.address().port}/#show=study&view=one`});
    await wait(`document.querySelector('#view iframe')?.contentDocument?.querySelector('iframe[data-stage-active-preview]')?.contentDocument?.querySelector('button')`);
    assert.equal(await evaluate(`!!document.querySelector('#notes-button')`),true,'notes need their own surface');
    await evaluate(`window.wrapperDoc=document.querySelector('#view iframe').contentDocument;window.appFrame=wrapperDoc.querySelector('iframe');window.appDoc=appFrame.contentDocument;appDoc.querySelector('button').click()`);
    assert.ok(await evaluate(`document.querySelector('body>header').getBoundingClientRect().height<=64`),'mobile bar should occupy one row');
    assert.ok(await evaluate(`Math.abs(appFrame.getBoundingClientRect().height-document.querySelector('#view').clientHeight)<2`),'preview fills available height');
    assert.equal(await evaluate(`getComputedStyle(wrapperDoc.querySelector('header')).display`),'none');
    assert.equal(await evaluate(`wrapperDoc.scrollingElement.scrollHeight<=wrapperDoc.documentElement.clientHeight`),true,'wrapper has no second scroll surface');
    await evaluate(`appFrame.contentWindow.scrollTo(0,600)`);
    assert.equal(await evaluate(`appFrame.contentWindow.scrollY`),600,'actual app scrolls');
    assert.equal(await evaluate(`wrapperDoc.defaultView.scrollY`),0,'wrapper stays at the top');
    await evaluate(`document.querySelector('#notes-button').click()`);
    assert.match(await evaluate(`document.querySelector('#notes-content').textContent`),/Agent introduction.*Notes for One/s);
    assert.doesNotMatch(await evaluate(`document.querySelector('#notes-content').textContent`),/Notes for Two|Actual app/);
    assert.equal(await evaluate(`document.querySelector('#view').inert`),true);
    await run('Input.dispatchKeyEvent',{type:'keyDown',key:'Escape',code:'Escape'});
    assert.equal(await evaluate(`document.activeElement.id`),'notes-button','Escape returns focus');
    assert.equal(await evaluate(`appDoc.querySelector('button').textContent`),'Saved','notes must not reload app');
    await evaluate(`document.querySelector('#settings-button').click()`);
    assert.equal(await evaluate(`document.querySelector('#settings select[aria-label="Device"]')?.getClientRects().length||0`),0,'phone supplies viewport size');
    assert.equal(await evaluate(`getComputedStyle(document.querySelector('#settings select[aria-label="Start at"]')).fontSize`),'16px');
    await evaluate(`{const menu=document.querySelector('#settings select[aria-label="Start at"]');menu.focus();menu.value='1';menu.dispatchEvent(new Event('change'))}`);
    await wait(`appDoc.querySelector('#scene').textContent==='Picks'`);
    assert.equal(await evaluate(`document.activeElement.getAttribute('aria-label')`),'Start at','changing settings preserves keyboard focus');
    await evaluate(`{const menu=document.querySelector('#settings select[aria-label="Direction"]');menu.value='2';menu.dispatchEvent(new Event('change'))}`);
    assert.equal(await evaluate(`new URLSearchParams(location.hash.slice(1)).get('view')`),'two');
    await evaluate(`document.querySelector('#close-settings').click();document.querySelector('#notes-button').click()`);
    assert.match(await evaluate(`document.querySelector('#notes-content').textContent`),/Notes for Two/);
    assert.equal(await evaluate(`document.querySelector('#settings').hidden`),true);
    await evaluate(`document.querySelector('#close-notes').click();document.querySelector('#settings-button').click()`);
    await run('Emulation.setDeviceMetricsOverride',{width:1280,height:900,deviceScaleFactor:1,mobile:false});
    await run('Page.captureScreenshot',{format:'png'}); // Flush a rendered frame after the viewport changes.
    await wait(`document.querySelector('header #ctl') && !document.querySelector('header #ctl').hidden && document.querySelector('#settings').hidden`);
    assert.equal(await evaluate(`document.activeElement.id`),'history','resize restores focus to a visible button');
    assert.equal(await evaluate(`appFrame.contentDocument===appDoc`),true,'resizing must preserve iframe');
    assert.equal(await evaluate(`appFrame.style.position`),'','no destructive inline layout changes');
    assert.equal(await evaluate(`document.querySelector('header #ctl select[aria-label="Device"]').getClientRects().length>0`),true);
    await evaluate(`{const menu=document.querySelector('#ctl select[aria-label="Direction"]');menu.value='0';menu.dispatchEvent(new Event('change'))}`);
    assert.equal(await evaluate(`[...wrapperDoc.querySelectorAll('iframe')].every(f=>f.getClientRects().length>0)`),true,'desktop comparison remains available');
    assert.equal(await evaluate(`document.documentElement.scrollWidth>innerWidth`),false);
    await run('Emulation.setDeviceMetricsOverride',{width:320,height:640,deviceScaleFactor:1,mobile:true});
    await run('Page.captureScreenshot',{format:'png'});
    await wait(`new URLSearchParams(location.hash.slice(1)).get('view')==='one'`);
    assert.equal(await evaluate(`document.documentElement.scrollWidth>innerWidth`),false,'small phones keep all toolbar controls');
    await evaluate(`appFrame.setAttribute('data-stage-preview','');{const menu=document.querySelector('#ctl select[aria-label="Direction"]');menu.value='2';menu.dispatchEvent(new Event('change'))}`);
    assert.equal(await evaluate(`wrapperDoc.querySelector('[data-stage-active-preview]').closest('[data-stage-section]').getAttribute('data-stage-section')`),'Two','mixed explicit and legacy markers select the visible frame');
    await evaluate(`wrapperDoc.querySelector('[data-stage-section="Two"]').append(wrapperDoc.createElement('button'))`);
    await wait(`!document.body.classList.contains('preview-fits')`);
    assert.notEqual(await evaluate(`getComputedStyle(wrapperDoc.querySelector('header')).display`),'none','unsupported dynamic wrapper restores prose');
    assert.notEqual(await evaluate(`getComputedStyle(wrapperDoc.documentElement).overflow`),'hidden','unsupported wrapper releases scroll lock');
    await evaluate(`document.querySelector('#settings-button').click()`);
    assert.equal(await evaluate(`document.querySelector('#settings select[aria-label="Device"]').getClientRects().length>0`),true,'unsupported wrappers keep device controls');
    await evaluate(`document.querySelector('#close-settings').click();go('plain')`);
    await wait(`document.querySelector('#view iframe')?.contentDocument?.querySelector('header')?.textContent==='Real app header'`);
    assert.notEqual(await evaluate(`getComputedStyle(document.querySelector('#view iframe').contentDocument.querySelector('header')).display`),'none','unmarked app chrome is not treated as agent prose');
    assert.match(await evaluate(`document.querySelector('#notes-content').textContent`),/No separate agent notes/);
    await evaluate(`go('explicit')`);
    await wait(`document.querySelector('#notes-content').textContent==='Explicit notes'`);
    assert.equal(await evaluate(`getComputedStyle(document.querySelector('#view iframe').contentDocument.querySelector('header')).display`),'none');
    assert.ok(await evaluate(`Math.abs(document.querySelector('#view iframe').contentDocument.querySelector('iframe').getBoundingClientRect().height-document.querySelector('#view').clientHeight)<2`),'explicit preview fills viewport');
  } finally {
    if(targetId) await send('Target.closeTarget',{targetId});
    ws.close();server.closeAllConnections();await new Promise(resolve=>server.close(resolve));
  }
});
