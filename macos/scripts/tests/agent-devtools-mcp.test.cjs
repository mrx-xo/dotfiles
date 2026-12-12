// No existing proxy tests. Workspace tests cannot verify MCP routing or
// that an ownership failure prevents forwarding a browser tool call.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {EventEmitter} = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const script = path.resolve(__dirname, '../agent-devtools-mcp');

async function proxy(error = null, args = []) {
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
  child.stdin.write = text => forwarded.push(JSON.parse(text));
  child.stdin.end = finish;
  child.kill = () => {};
  const cp = {spawn: (...args) => { launches.push(args); return child; },
    execFile: (...args) => { ensures.push(args.slice(0, 2)); args.at(-1)(error, '', 'unavailable'); }};
  vm.runInNewContext(fs.readFileSync(script, 'utf8'), {
    require: name => name === 'node:child_process' ? cp : require(name),
    __filename: script, process: proc, AbortSignal,
    fetch: async () => ({json: async () => []}),
  });
  input.emit('data', JSON.stringify({jsonrpc:'2.0', id:7, method:'tools/call',
    params:{name:'new_page', arguments:{url:'http://127.0.0.1:8795/'}}}) + '\n');
  input.emit('end');
  await ended;
  return {forwarded, launches, ensures, output};
}

test('tools use the separate headless endpoint and launcher', async () => {
  const r = await proxy();
  assert.ok(r.launches[0][1].includes('http://127.0.0.1:9334'));
  assert.ok(!r.launches[0][1].includes('http://127.0.0.1:9333'));
  assert.match(r.ensures[0][1][0], /agent-headless-browser$/);
  assert.equal(r.forwarded[0].params.arguments.background, true);
});

test('failed headless ownership or startup returns a tool error without forwarding', async () => {
  const r = await proxy(new Error('wrong profile'));
  assert.equal(r.forwarded.length, 0);
  const response = JSON.parse(r.output.join(''));
  assert.equal(response.id, 7);
  assert.equal(response.result.isError, true);
});

test('connection overrides cannot reconnect tools to visible Brave', async () => {
  await assert.rejects(proxy(null, ['--browserUrl=http://127.0.0.1:9333']), /exit/);
});
