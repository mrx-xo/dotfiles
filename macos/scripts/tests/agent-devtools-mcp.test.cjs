// No existing proxy tests. Workspace tests cannot verify MCP routing or
// that an ownership failure prevents forwarding a browser tool call.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {EventEmitter} = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const os = require('node:os');
const {pathToFileURL} = require('node:url');
const script = path.resolve(__dirname, '../agent-devtools-mcp');

const call = (id, name, args = {}) => ({jsonrpc:'2.0', id, method:'tools/call',
  params:{name, arguments:args}});
async function proxy(t, error = null, args = [], messages = [
  call(7, 'new_page', {url:'http://127.0.0.1:8795/'})]) {
  const tempRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'agent-devtools-test-'));
  t.after(() => fs.rmSync(tempRoot, {recursive:true, force:true}));
  const forwarded = [], launches = [], ensures = [], output = [];
  const input = new EventEmitter();
  input.setEncoding = () => {};
  const proc = new EventEmitter();
  Object.assign(proc, {env: {}, argv: ['node', script, ...args], stdin: input,
    stdout: {write: text => output.push(text)}, stderr: {write() {}},
    exit: code => { throw new Error(`exit ${code}`); }});
  let finish;
  const ended = new Promise(resolve => { finish = resolve; });
  const child = new EventEmitter();
  child.stdin = new EventEmitter();
  child.stdout = new EventEmitter();
  child.stdout.setEncoding = () => {};
  child.stdin.write = text => forwarded.push(JSON.parse(text));
  child.stdin.end = finish;
  child.kill = () => {};
  const cp = {spawn: (...args) => {
    launches.push(args);
    if (args[2].stdio[1] === 'inherit') child.stdout.on('data', chunk => proc.stdout.write(chunk));
    return child;
  },
    execFile: (...args) => { ensures.push(args.slice(0, 2)); args.at(-1)(error, '', 'unavailable'); }};
  vm.runInNewContext(fs.readFileSync(script, 'utf8'), {
    require: name => name === 'node:child_process' ? cp
      : name === 'node:os' ? {...os, tmpdir:() => tempRoot} : require(name),
    __filename: script, process: proc, AbortSignal,
    fetch: async () => ({json: async () => []}),
  });
  for (const message of messages) input.emit('data', JSON.stringify(message) + '\n');
  input.emit('end');
  await ended;
  return {forwarded, launches, ensures, output, tempRoot,
    respond(message) {
      // Exercise chunked stdio framing as well as response correlation.
      const line = JSON.stringify(message) + '\n';
      child.stdout.emit('data', line.slice(0, 13));
      child.stdout.emit('data', line.slice(13));
      return JSON.parse(output.join('').trim().split('\n').at(-1));
    }};
}

test('tools use the separate headless endpoint and launcher', async t => {
  const r = await proxy(t);
  assert.ok(r.launches[0][1].includes('http://127.0.0.1:9334'));
  assert.ok(!r.launches[0][1].includes('http://127.0.0.1:9333'));
  assert.match(r.ensures[0][1][0], /agent-headless-browser$/);
  assert.equal(r.forwarded[0].params.arguments.background, true);
});

test('failed headless ownership or startup returns a tool error without forwarding', async t => {
  const r = await proxy(t, new Error('wrong profile'), [], [
    call(7, 'new_page'), call(8, 'save_screenshot', {pageId:1})]);
  assert.equal(r.forwarded.length, 0);
  const responses = r.output.map(line => JSON.parse(line));
  assert.deepEqual(responses.map(r => r.id), [7, 8]);
  assert.ok(responses.every(r => r.result.isError));
  assert.deepEqual(fs.readdirSync(r.tempRoot), []);
});

test('connection overrides cannot reconnect tools to visible Brave', async t => {
  await assert.rejects(proxy(t, null, ['--browserUrl=http://127.0.0.1:9333']), /exit/);
});

// Closest: routing test above. Tool discovery is a separate public contract:
// the alias must keep capture options while never accepting binary or a path.
test('discovery adds a file-producing screenshot tool without changing upstream schemas', async t => {
  const r = await proxy(t, null, [], [{jsonrpc:'2.0', id:1, method:'tools/list'}]);
  const upstream = {name:'take_screenshot', description:'Capture',
    inputSchema:{type:'object', required:['pageId'], properties:{pageId:{type:'number'},
      format:{enum:['png','jpeg','webp']}, fullPage:{type:'boolean'}, filePath:{type:'string'}}},
    outputSchema:{type:'object', properties:{upstreamOnly:{type:'string'}}}};
  const response = r.respond({jsonrpc:'2.0', id:1, result:{tools:[upstream], nextCursor:'next'}});
  assert.deepEqual(response.result.tools[0], upstream);
  const saved = response.result.tools.find(tool => tool.name === 'save_screenshot');
  assert.ok(saved, 'save_screenshot must be discoverable');
  assert.deepEqual(saved.inputSchema.required, ['pageId']);
  assert.deepEqual(Object.keys(saved.inputSchema.properties), ['pageId','format','fullPage']);
  assert.equal(saved.outputSchema, undefined);
  assert.equal(response.result.nextCursor, 'next');
});

// Closest: routing test. Saved files and out-of-order responses cannot be
// proved by checking only the forwarded browser endpoint.
test('saved captures preserve options and bytes with unique paths and resource metadata', async t => {
  const r = await proxy(t, null, [], [
    call(7, 'save_screenshot', {pageId:3, fullPage:true, omitBackground:true}),
    call('7', 'save_screenshot', {pageId:4, format:'jpeg', quality:82, uid:'4_1'}),
    call(9, 'take_screenshot', {pageId:5})]);
  const [first, second, inline] = r.forwarded;
  assert.equal(first.params.name, 'take_screenshot');
  const a = first.params.arguments, b = second.params.arguments;
  assert.ok(a.filePath, 'alias must supply a file destination');
  assert.ok(a.filePath.startsWith(r.tempRoot + path.sep));
  assert.notEqual(path.dirname(a.filePath), path.dirname(b.filePath));
  assert.deepEqual({...a, filePath:undefined},
    {pageId:3, fullPage:true, omitBackground:true, format:'png', filePath:undefined});
  assert.deepEqual({...b, filePath:undefined},
    {pageId:4, format:'jpeg', quality:82, uid:'4_1', filePath:undefined});
  assert.equal(path.extname(b.filePath), '.jpeg');
  assert.deepEqual(inline, call(9, 'take_screenshot', {pageId:5}));
  const bytes = Buffer.from([137,80,78,71,13,10,26,10,0,255,8,3]);
  fs.writeFileSync(a.filePath, bytes);
  fs.writeFileSync(b.filePath, Buffer.from([255,216,255,217]));
  // Server-initiated requests may share a numeric ID with a pending client call.
  const request = {jsonrpc:'2.0', id:7, method:'roots/list'};
  assert.deepEqual(r.respond(request), request);
  const jpeg = r.respond({jsonrpc:'2.0', id:'7', result:{content:[]}});
  const png = r.respond({jsonrpc:'2.0', id:7, result:{content:[{type:'text',text:'Capture warning: test warning.'}]}});
  assert.equal(jpeg.result.structuredContent.mimeType, 'image/jpeg');
  assert.deepEqual(png.result.structuredContent, {path:a.filePath, mimeType:'image/png', sizeBytes:12});
  const link = png.result.content.find(c => c.type === 'resource_link');
  assert.equal(link.uri, pathToFileURL(a.filePath).href);
  assert.equal(link.size, 12);
  assert.equal(link.mimeType, 'image/png');
  assert.ok(png.result.content.some(c => c.text?.includes('test warning')));
  assert.ok(!JSON.stringify(png).includes(bytes.toString('base64')));
  assert.deepEqual(fs.readFileSync(a.filePath), bytes);
  const original = {jsonrpc:'2.0', id:9, result:{content:[{type:'image',data:'inline-original',mimeType:'image/png'}]}};
  assert.deepEqual(r.respond(original), original);
});

// Closest: ownership failure. These failures happen after upstream receives
// the request; they must never trigger a raw-image retry or false success.
test('capture failures remain errors without payload fallback or success links', async t => {
  const r = await proxy(t, null, [], [call(1,'save_screenshot',{pageId:1}),
    call(2,'save_screenshot',{pageId:2}), call(3,'save_screenshot',{pageId:3})]);
  const denied = {jsonrpc:'2.0',id:1,result:{isError:true,content:[{type:'text',text:'Access denied'}]}};
  assert.deepEqual(r.respond(denied), denied);
  const missing = r.respond({jsonrpc:'2.0',id:2,result:{content:[]}});
  assert.equal(missing.result.isError, true);
  const unexpected = r.respond({jsonrpc:'2.0',id:3,result:{content:[{type:'image',data:'never-expose-this',mimeType:'image/png'}]}});
  assert.equal(unexpected.result.isError, true);
  assert.ok(!JSON.stringify(unexpected).includes('never-expose-this'));
  assert.equal(r.forwarded.length, 3);
  assert.ok([missing, unexpected].every(r => !r.result.content.some(c => c.type === 'resource_link')));
});

// Closest: override refusal. The alias has no arbitrary-path capability;
// callers that bypass schema validation must not expand its write scope.
test('save alias rejects explicit destinations and invalid formats', async t => {
  const r = await proxy(t, null, [], [call(1,'save_screenshot',{pageId:1,filePath:'/outside/image.png'}),
    call(2,'save_screenshot',{pageId:1,format:'../../escape'})]);
  assert.equal(r.forwarded.length, 0);
  assert.ok(r.output.map(JSON.parse).every(r => r.result.isError));
  assert.deepEqual(fs.readdirSync(r.tempRoot), []);
});
