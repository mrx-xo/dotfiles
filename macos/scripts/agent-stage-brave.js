/* Native Brave transport for agent-stage-visit. No browser-page JavaScript.
 * ScriptingBridge targets a PID: bundle-name AppleEvents can reach the wrong
 * instance when personal, agent and headless Brave run simultaneously.
 * Four-character codes come from Brave's Resources/scripting.sdef.
 */
function run(argv) {
    ObjC.import('AppKit');
    ObjC.import('ScriptingBridge');
    const request = JSON.parse(argv[0]);
    const code = text => [...text].reduce((n, c) => n * 256 + c.charCodeAt(0), 0);
    const property = (object, name) => object.propertyWithCode(code(name));
    const read = (object, name) => ObjC.unwrap(property(object, name).get);
    const elements = (object, name) => object.elementArrayWithCode(code(name));
    const values = array => Array.from({length: Number(array.count)}, (_, i) => array.objectAtIndex(i));
    // JXA cannot initialize ScriptingBridge's dynamic SBPseudoClass objects.
    // Use the standard make-element AppleEvent for creation, still addressed
    // to the exact running PID. Reads and ordinary setters use ScriptingBridge.
    const makeElement = (kind, windowId, url) => {
        const D = $.NSAppleEventDescriptor;
        const event = D.appleEventWithEventClassEventIDTargetDescriptorReturnIDTransactionID(
            code('core'), code('crel'), D.descriptorWithProcessIdentifier(request.pid), -1, 0);
        event.setParamDescriptorForKeyword(D.descriptorWithTypeCode(code(kind)), code('kocl'));
        if (windowId) {
            const container = D.recordDescriptor;
            container.setDescriptorForKeyword(D.descriptorWithTypeCode(code('cwin')), code('want'));
            container.setDescriptorForKeyword(D.descriptorWithEnumCode(code('ID  ')), code('form'));
            container.setDescriptorForKeyword(D.descriptorWithString(windowId), code('seld'));
            container.setDescriptorForKeyword(D.nullDescriptor, code('from'));
            const location = D.recordDescriptor;
            location.setDescriptorForKeyword(container.coerceToDescriptorType(code('obj ')), code('kobj'));
            location.setDescriptorForKeyword(D.descriptorWithEnumCode(code('end ')), code('kpos'));
            event.setParamDescriptorForKeyword(location.coerceToDescriptorType(code('insl')), code('insh'));
        }
        if (url) {
            const properties = D.recordDescriptor;
            properties.setDescriptorForKeyword(D.descriptorWithString(url), code('URL '));
            event.setParamDescriptorForKeyword(properties, code('prdt'));
        }
        const error = Ref();
        const reply = event.sendEventWithOptionsTimeoutError(3, 5, error); // Wait for reply.
        if (!reply || Number(reply.eventClass) !== code('aevt')
                || Number(reply.paramDescriptorForKeyword(code('errn')).int32Value)) {
            throw new Error('Brave could not create the Stage tab or window; no fallback was opened.');
        }
    };
    const application = pid => {
        const running = $.NSRunningApplication.runningApplicationWithProcessIdentifier(pid);
        if (!running || ObjC.unwrap(running.bundleIdentifier) !== 'com.brave.Browser') {
            throw new Error('The selected Brave process is no longer running.');
        }
        const app = $.SBApplication.applicationWithProcessIdentifier(pid);
        app.timeout = 300; // AppleEvent ticks: five seconds.
        return {running, app};
    };
    if (request.action === 'inspect') {
        return JSON.stringify(request.pids.map(pid => {
            const {running, app} = application(pid);
            return {pid, active: Boolean(running.isActive),
                windows: values(elements(app, 'cwin')).map(window => ({
                    id: String(read(window, 'ID  ')),
                    tabs: values(elements(window, 'CrTb')).map(tab => ({
                        id: String(read(tab, 'ID  ')), url: read(tab, 'URL ')
                    }))
                }))};
        }));
    }
    if (request.action !== 'visit') throw new Error('Unknown Stage browser action.');
    const {app} = application(request.pid);
    const windows = elements(app, 'cwin');
    let window = values(windows).find(item => String(read(item, 'ID  ')) === request.window);
    if (request.window && !window) throw new Error('The chosen Brave window closed; try the link again.');
    if (!window) {
        makeElement('cwin');
        window = windows.objectAtIndex(0);
    }
    const tabs = elements(window, 'CrTb');
    let tab = values(tabs).find(item => String(read(item, 'ID  ')) === request.tab);
    if (request.tab && !tab) throw new Error('The chosen Stage tab closed; try the link again.');
    if (tab) {
        const current = read(tab, 'URL ');
        if (current !== request.expectedUrl) throw new Error('The chosen tab changed; try the link again.');
        if (current !== request.url) property(tab, 'URL ').setTo($(request.url));
    } else if (!request.window && tabs.count) {
        tab = tabs.objectAtIndex(0); // The blank tab of the window just created.
        property(tab, 'URL ').setTo($(request.url));
    } else {
        const previous = values(tabs).map(item => String(read(item, 'ID  ')));
        makeElement('CrTb', String(read(window, 'ID  ')), request.url);
        tab = values(tabs).find(item => !previous.includes(String(read(item, 'ID  '))));
        if (!tab) throw new Error('Brave did not return the new Stage tab.');
    }
    const id = String(read(tab, 'ID  '));
    const index = values(tabs).findIndex(item => String(read(item, 'ID  ')) === id);
    if (index < 0) throw new Error('Stage tab is no longer available.');
    property(window, 'acTI').setTo($(index + 1));
    property(window, 'pmnd').setTo($(false));
    property(window, 'pidx').setTo($(1));
    app.activate;
    return JSON.stringify({ok: true, reused: Boolean(request.tab)});
}
