// Closest: agent-stage-runtime.test.cjs covers async process buttons. URL
// submission additionally needs validation, popover focus, retry and selection.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const http = require('node:http');
const {execFileSync} = require('node:child_process');
const scripts = path.resolve(__dirname, '..');

for (const width of [390, 1440]) test(`add show at ${width}px: dismissal, retry, duplicate presses and navigation`, {timeout:30000}, async () => {
  execFileSync('python3', [path.join(scripts, 'agent-headless-browser')]);
  let calls = [], reply;
  const shows = [];
  const server = http.createServer((req,res) => {
    res.setHeader('X-Stage-Version','__STAGE_VERSION__');
    if (req.url === '/api/shows' && req.method === 'POST') {
      let body='';req.on('data',chunk=>body+=chunk);req.on('end',()=>{
        calls.push(JSON.parse(body));
        reply = fail => {
          if(res.writableEnded)return;
          res.setHeader('Content-Type','application/json');
          if(fail){res.statusCode=400;res.end(JSON.stringify({error:'That server is not running. Start it, then try again.'}));}
          else {
            shows.push({id:'added',group:'added',title:'App',kind:'files',entry:'index.html',created:'today',views:[],identity:{name:'Amber Cobra',swatch:'#e6b75a'}});
            res.statusCode=201;res.end(JSON.stringify({id:'added',existing:false}));
          }
        };
      });
    } else if(req.url === '/api/shows'){res.setHeader('Content-Type','application/json');res.end(JSON.stringify(shows));}
    else if(req.url.startsWith('/s/')){res.setHeader('Content-Type','text/html');res.end('<h1>Running app</h1>');}
    else {res.setHeader('Content-Type','text/html');res.end(fs.readFileSync(path.join(scripts,'agent-stage.html')));}
  });
  await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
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

    await run('Emulation.setDeviceMetricsOverride',{width,height:844,deviceScaleFactor:1,mobile:width<640});
    await run('Page.navigate',{url:`http://127.0.0.1:${server.address().port}/`});
    await wait('loaded');
    await evaluate(`history_.click();addShow.click()`);
    assert.equal(await evaluate(`document.activeElement.id`),'show-url');
    assert.equal(await evaluate(`getComputedStyle(showUrl).fontSize`),'16px');
    assert.equal(await evaluate(`addForm.getBoundingClientRect().left>=0 && addForm.getBoundingClientRect().right<=innerWidth`),true);
    await run('Input.dispatchKeyEvent',{type:'keyDown',key:'Escape',code:'Escape'});
    assert.equal(await evaluate(`!addForm.matches(':popover-open') && !list.hidden && document.activeElement.id==='add-show'`),true);
    await evaluate(`addShow.click();document.querySelector('#add-show-cancel').click()`);
    assert.equal(await evaluate(`!addForm.matches(':popover-open') && document.activeElement.id==='add-show'`),true);
    await evaluate(`addShow.click();showUrl.value='not a URL';addSubmit.click()`);
    assert.equal(calls.length,0,'invalid URL does not submit');
    await evaluate(`showUrl.value='http://localhost:5180/app';addSubmit.click();addSubmit.click()`);
    await wait(`addStatus.textContent==='Still adding…'`);
    assert.equal(await evaluate(`addSubmit.getAttribute('aria-busy')`),'true');
    for(let i=0;i<50 && !reply;i++) await new Promise(r=>setTimeout(r,20));
    assert.deepEqual(calls,[{url:'http://localhost:5180/app'}]);
    reply(true);
    await wait(`!addingShow && addStatus.textContent.includes('not running')`);
    assert.equal(await evaluate(`showUrl.value`),'http://localhost:5180/app');
    assert.equal(await evaluate(`addForm.matches(':popover-open')`),true);
    const evidence=process.env.STAGE_ADD_SCREENSHOTS;
    if(evidence){fs.mkdirSync(evidence,{recursive:true});await evaluate(`addStatus.textContent=''`);const shot=await run('Page.captureScreenshot',{format:'png'});fs.writeFileSync(path.join(evidence,`add-show-${width}.png`),Buffer.from(shot.data,'base64'));}
    reply=null;
    await evaluate(`addSubmit.click()`);
    for(let i=0;i<50 && !reply;i++) await new Promise(r=>setTimeout(r,20));
    reply(false);
    await wait(`current==='added' && !addingShow && document.querySelector('#view iframe')`);
    assert.equal(calls.length,2);
    assert.equal(await evaluate(`!addForm.matches(':popover-open') && list.hidden`),true);
    assert.equal(await evaluate(`new URLSearchParams(location.hash.slice(1)).get('show')`),'added');
    assert.equal(await evaluate(`showUrl.value`),'');
    await evaluate(`history_.click();addShow.click()`);
    const outside=await evaluate(`({x:12,y:innerHeight-12})`);
    await run('Input.dispatchMouseEvent',{type:'mousePressed',button:'left',clickCount:1,...outside});
    await run('Input.dispatchMouseEvent',{type:'mouseReleased',button:'left',clickCount:1,...outside});
    assert.equal(await evaluate(`addForm.matches(':popover-open')`),false,'outside click dismisses');
    assert.equal(await evaluate(`document.documentElement.scrollWidth<=innerWidth`),true);
  } finally {
    if(reply) reply(true);
    if(targetId) await send('Target.closeTarget',{targetId});
    ws.close();server.closeAllConnections();await new Promise(resolve=>server.close(resolve));
  }
});
