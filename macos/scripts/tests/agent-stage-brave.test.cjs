// Native transport contract. No real application is opened or focused.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const source = fs.readFileSync(path.join(__dirname, '../agent-stage-brave.js'), 'utf8');
const code = text => [...text].reduce((n, c) => n * 256 + c.charCodeAt(0), 0);

function fixture(urls = ['http://127.0.0.1:8795/#show=old']) {
    let next = 1;
    const writes = [];
    const array = items => ({get count() { return items.length; }, objectAtIndex: i => items[i],
        addObject: item => items.push(item), items});
    function object(properties, children = {}) {
        const props = Object.fromEntries(Object.entries(properties).map(([k, v]) => [code(k), v]));
        return {props, propertyWithCode: key => ({get get() { return props[key]; },
            setTo: value => { props[key] = value; writes.push([key, value]); }}),
            elementArrayWithCode: key => children[key]};
    }
    const tab = url => object({'ID  ': String(next++), 'URL ': url});
    const tabs = array(urls.map(tab));
    const window = object({'ID  ': 'window'}, {[code('CrTb')]: tabs});
    const windows = array([window]);
    let activations = 0;
    const app = {elementArrayWithCode: () => windows, get activate() { activations++; }};
    const $ = value => value;
    $.NSRunningApplication = {runningApplicationWithProcessIdentifier: () => ({bundleIdentifier: 'com.brave.Browser', isActive: true})};
    $.SBApplication = {applicationWithProcessIdentifier: () => app};
    const record = () => ({fields: {},
        setDescriptorForKeyword(value, key) { this.fields[key] = value; },
        coerceToDescriptorType() { return this; }});
    $.NSAppleEventDescriptor = {
        get recordDescriptor() { return record(); }, nullDescriptor: null,
        descriptorWithString: value => value, descriptorWithTypeCode: value => value,
        descriptorWithEnumCode: value => value, descriptorWithProcessIdentifier: value => value,
        appleEventWithEventClassEventIDTargetDescriptorReturnIDTransactionID: (suite, event, pid) => {
            assert.equal(suite, code('core')); assert.equal(event, code('crel')); assert.equal(pid, 10);
            return {params: {}, setParamDescriptorForKeyword(value, key) { this.params[key] = value; },
                sendEventWithOptionsTimeoutError() {
                    if (this.params[code('kocl')] === code('cwin')) {
                        windows.addObject(object({'ID  ': 'new-window'}, {[code('CrTb')]: array([tab('about:blank')])}));
                    } else {
                        assert.equal(this.params[code('kocl')], code('CrTb'));
                        const location = this.params[code('insh')].fields;
                        assert.equal(location[code('kpos')], code('end '));
                        assert.equal(location[code('kobj')].fields[code('seld')], 'window');
                        tabs.addObject(tab(this.params[code('prdt')].fields[code('URL ')]));
                    }
                    return {eventClass: code('aevt'), paramDescriptorForKeyword: () => ({int32Value: 0})};
                }};
        }};
    const context = vm.createContext({$, Ref: () => ({}), ObjC: {import() {}, unwrap: value => value}});
    vm.runInContext(source, context);
    return {call: request => JSON.parse(context.run([JSON.stringify(request)])), tabs, windows, writes,
        get activations() { return activations; }};
}

test('read-only inventory never activates or changes tabs', () => {
    const f = fixture();
    assert.equal(f.call({action: 'inspect', pids: [10]})[0].windows[0].tabs.length, 1);
    assert.equal(f.writes.length, 0);
    assert.equal(f.activations, 0);
});

test('visit reuses the exact tab and selects its requested show and view', () => {
    const f = fixture();
    const url = 'http://127.0.0.1:8795/#show=new&view=phone';
    assert.equal(f.call({action: 'visit', pid: 10, window: 'window', tab: '1',
        expectedUrl: 'http://127.0.0.1:8795/#show=old', url}).reused, true);
    assert.equal(f.tabs.count, 1);
    assert.equal(f.tabs.items[0].props[code('URL ')], url);
    assert.ok(f.writes.some(([key, value]) => key === code('acTI') && value === 1));
    assert.equal(f.activations, 1);
});

test('same destination focuses without reloading, and vanished/changed targets fail closed', () => {
    const url = 'http://127.0.0.1:8795/#show=old';
    const f = fixture();
    f.call({action: 'visit', pid: 10, window: 'window', tab: '1', expectedUrl: url, url});
    assert.ok(!f.writes.some(([key]) => key === code('URL ')));
    for (const target of [{window: 'gone', tab: '1'}, {window: 'window', tab: 'gone'},
        {window: 'window', tab: '1', expectedUrl: 'different'}]) {
        assert.throws(() => f.call({action: 'visit', pid: 10, url, ...target}));
    }
    assert.equal(f.tabs.count, 1);
    assert.equal(f.activations, 1);
});

test('absent Stage adds one tab to an existing window without replacing its page', () => {
    const f = fixture(['https://example.com/']);
    f.call({action: 'visit', pid: 10, window: 'window', url: 'http://127.0.0.1:8795/'});
    assert.equal(f.tabs.count, 2);
    assert.equal(f.tabs.items[0].props[code('URL ')], 'https://example.com/');
});

test('windowless Brave gets one window and reuses its initial blank tab', () => {
    const f = fixture();
    f.windows.items.length = 0;
    f.call({action: 'visit', pid: 10, url: 'http://127.0.0.1:8795/'});
    assert.equal(f.windows.count, 1);
    const tabs = f.windows.items[0].elementArrayWithCode(code('CrTb'));
    assert.equal(tabs.count, 1);
    assert.equal(tabs.items[0].props[code('URL ')], 'http://127.0.0.1:8795/');
});
