// Browsa: runs in an extension's background before the extension's own code. It fills in what
// WebKit's extension runtime lacks for extensions built for Chrome, and works around two WebKit
// problems in service workers. Plain objects only: wrapping WebKit's API objects in a Proxy breaks
// message delivery.
(() => {
  if (globalThis.__browsaCompat) return;
  globalThis.__browsaCompat = true;
  const isWorker = typeof window === 'undefined';
  const roots = [globalThis.chrome, globalThis.browser].filter((r, i, all) => r && all.indexOf(r) === i);
  // WebKit may drop a namespace's JS wrapper (and anything added to it) and hand out a fresh one, so
  // keep a reference to every object patched here.
  const kept = [];
  const keep = (o) => { kept.push(o); return o; };
  globalThis.__browsaCompatKept = kept;

  // From Search (Office Commun, MIT, ExtensionShims.swift): small gaps and one trap.
  // Symbol.dispose / asyncDispose, which bundled TypeScript (Bitwarden) uses as class keys.
  for (const name of ['dispose', 'asyncDispose']) {
    if (Symbol[name] === undefined) { try { Object.defineProperty(Symbol, name, { value: Symbol.for('Symbol.' + name) }); } catch (e) {} }
  }
  // requestIdleCallback, which WebKit took back out (bug 287681) and Proton Pass relies on.
  if (typeof globalThis.requestIdleCallback !== 'function') {
    const idle = new Map();
    let idleId = 0;
    globalThis.requestIdleCallback = (callback) => {
      const id = ++idleId;
      idle.set(id, setTimeout(() => {
        if (!idle.delete(id)) return;
        const start = Date.now();
        callback({ didTimeout: false, timeRemaining: () => Math.max(0, 50 - (Date.now() - start)) });
      }, 1));
      return id;
    };
    globalThis.cancelIdleCallback = (id) => { const t = idle.get(id); if (t !== undefined) { idle.delete(id); clearTimeout(t); } };
  }
  // WebKit finds a page's extension APIs through the chrome and browser globals when it delivers an
  // event. An extension that puts its own object there, one that hides the APIs (Proton Pass wraps
  // chrome in a Proxy), cuts itself off: nothing arrives any more. Made accessors, they keep WebKit's
  // object unless a replacement still carries runtime.id. browser stays configurable (a page may
  // declare its own), and in the worker keeps WebKit's own (webextension-polyfill would replace it).
  for (const key of ['chrome', 'browser']) {
    const d = Object.getOwnPropertyDescriptor(globalThis, key);
    if (!d || !d.configurable || !d.hasOwnProperty('value')) continue;
    let value = globalThis[key];
    const carries = (v) => { try { return !!(v && v.runtime && v.runtime.id); } catch (e) { return false; } };
    const ownBrowser = key === 'browser' && isWorker;
    try {
      Object.defineProperty(globalThis, key, { configurable: key === 'browser', enumerable: d.enumerable,
        get: () => value, set: (v) => { if (!ownBrowser && carries(v)) value = v; } });
    } catch (e) {}
  }

  const event = () => {
    const listeners = new Set();
    return {
      addListener(fn) { listeners.add(fn); },
      removeListener(fn) { listeners.delete(fn); },
      hasListener(fn) { return listeners.has(fn); },
      hasListeners() { return listeners.size > 0; },
    };
  };
  // webRequest.onAuthRequired listeners, recorded so the proxy bridge can replay them (WebKit never
  // fires the event itself, so an auth-requiring proxy's 407 could otherwise not be answered).
  const authListeners = new Set();
  const collectProxyCredentials = (value) => {
    const single = (value.rules && value.rules.singleProxy) || {};
    const details = {
      isProxy: true, scheme: 'http', host: String(single.host || ''), port: Number(single.port || 0),
      realm: 'proxy', challenger: { host: String(single.host || '') }, frameId: 0, tabId: -1,
      timeStamp: Date.now(), url: '', method: '', statusCode: 407,
    };
    for (const fn of [...authListeners]) {
      try {
        const answer = fn(details, () => {});
        const creds = answer && answer.authCredentials;
        if (creds && creds.username) {
          try { chrome.runtime.sendNativeMessage('browsa.proxy', { action: 'auth', username: String(creds.username), password: String(creds.password || '') }).catch(() => {}); } catch (e) {}
          return;
        }
      } catch (e) {}
    }
  };
  const unsupported = (name) => () => Promise.reject(new Error(`${name} isn't supported in Browsa`));
  const resolves = (value) => () => Promise.resolve(value);
  // The MV2 action aliases (pageAction, browserAction) as views of the real chrome.action: the
  // events are shared, the setters delegate with the tab id dropped (WebKit's action is per tab).
  function actionAlias() {
    const a = (globalThis.chrome && chrome.action) || {};
    const call = (name) => (details, cb) => {
      try {
        const fn = a[name];
        if (typeof fn === 'function') {
          const r = cb ? fn.call(a, details, cb) : fn.call(a, details);
          if (r && r.then) return r;
        }
      } catch (e) {}
      if (typeof cb === 'function') { setTimeout(cb); return undefined; }
      return Promise.resolve(undefined);
    };
    return {
      onClicked: a.onClicked,
      setTitle: call('setTitle'), setIcon: call('setIcon'), setPopup: call('setPopup'), setBadgeText: call('setBadgeText'),
      enable: () => {}, disable: () => {}, show: () => {}, hide: () => {},
      getTitle: (cb) => { if (typeof cb === 'function') cb(''); return Promise.resolve(''); },
      isEnabled: (cb) => { const p = Promise.resolve(true); if (cb) p.then(cb); return p; },
    };
  }

  // Namespaces WebKit doesn't have. Events never fire; calls either answer the way a browser with
  // nothing to report would, or reject.
  const namespaces = {
    // Real macOS notifications, through Browsa (ExtensionBridges.swift). Clicks bring Browsa forward;
    // onClicked/onClosed don't fire yet.
    notifications: () => ({
      create: (...args) => {
        const cb = typeof args[args.length - 1] === 'function' ? args.pop() : null;
        const id = typeof args[0] === 'string' ? args[0] : `browsa-${Date.now()}-${Math.random().toString(36).slice(2, 7)}`;
        const o = (typeof args[0] === 'string' ? args[1] : args[0]) || {};
        const p = bridge('browsa.notifications', { action: 'create', id, title: o.title || '', message: o.message || o.contextMessage || '' }).then(() => id);
        if (cb) p.then(cb, () => cb(id));
        return p;
      },
      update: resolves(false),
      clear: (id, cb) => { const p = bridge('browsa.notifications', { action: 'clear', id }).then(() => true, () => false); if (cb) p.then(cb); return p; },
      getAll: (cb) => { const p = Promise.resolve({}); if (cb) p.then(cb); return p; },
      getPermissionLevel: (cb) => { const p = Promise.resolve('granted'); if (cb) p.then(cb); return p; },
      onClicked: event(), onClosed: event(), onButtonClicked: event(), onShowSettings: event(), onPermissionLevelChanged: event(),
    }),
    idle: () => ({
      queryState: resolves('active'), setDetectionInterval() {}, getAutoLockDelay: resolves(0),
      onStateChanged: event(),
    }),
    management: () => ({
      getSelf: () => Promise.resolve({ id: chrome.runtime.id, name: chrome.runtime.getManifest().name, enabled: true, installType: 'normal', type: 'extension', version: chrome.runtime.getManifest().version }),
      getAll: resolves([]), get: unsupported('management.get'),
      onInstalled: event(), onUninstalled: event(), onEnabled: event(), onDisabled: event(),
    }),
    privacy: () => {
      const setting = () => ({ get: resolves({ value: false, levelOfControl: 'not_controllable' }), set: resolves(undefined), clear: resolves(undefined), onChange: event() });
      return { services: { passwordSavingEnabled: setting(), autofillAddressEnabled: setting(), autofillCreditCardEnabled: setting(), autofillEnabled: setting() }, network: {}, websites: {} };
    },
    // Saved to the Downloads folder by Browsa and listed in its Downloads panel. blob: URLs are read
    // here first, since only this extension can read them.
    downloads: () => ({
      download: (o = {}, cb) => {
        const p = (async () => {
          let url = o.url || '';
          if (url.startsWith('blob:')) {
            const buf = await (await fetch(url)).arrayBuffer();
            if (buf.byteLength > 50 * 1024 * 1024) throw new Error('downloads.download: blobs over 50 MB aren\'t supported in Browsa yet');
            let bin = '';
            const bytes = new Uint8Array(buf);
            for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
            url = 'data:application/octet-stream;base64,' + btoa(bin);
          }
          return bridge('browsa.downloads', { action: 'download', url, filename: o.filename || '' });
        })();
        if (cb) p.then(cb, () => cb(undefined));
        return p;
      },
      search: resolves([]), open: unsupported('downloads.open'),
      onCreated: event(), onChanged: event(), onErased: event(), onDeterminingFilename: event(),
    }),
    // A hidden extension page Browsa keeps for the extension (ExtensionOffscreen.swift).
    offscreen: () => ({
      createDocument: (p) => offscreenCall('create', p && p.url).then(() => undefined),
      closeDocument: () => offscreenCall('close').then(() => undefined),
      hasDocument: () => offscreenCall('has').then((url) => !!url),
      Reason: offscreenReasons,
    }),
    // The side panel is Browsa's right panel. open() shows it; openPanelOnActionClick makes the toolbar
    // button open it, as in Chrome.
    sidePanel: () => ({
      // Browsa's panel isn't per tab: the latest page set is the one shown (Claude sets its page here,
      // with none in its manifest).
      setOptions: (o = {}) => bridge('browsa.sidepanel', { action: 'options', path: typeof o.path === 'string' ? o.path : null, enabled: o.enabled !== false }).then(() => undefined),
      getOptions: resolves({}),
      setPanelBehavior: (b = {}) => bridge('browsa.sidepanel', { action: 'behavior', openPanelOnActionClick: !!b.openPanelOnActionClick }).then(() => undefined),
      getPanelBehavior: () => bridge('browsa.sidepanel', { action: 'getBehavior' }),
      open: () => bridge('browsa.sidepanel', { action: 'open' }).then(() => undefined),
    }),
    // Tab groups: Browsa has none to report. Constants are read at startup (Claude reads
    // TAB_GROUP_ID_NONE and Color); queries find nothing and changes are refused.
    tabGroups: () => ({
      TAB_GROUP_ID_NONE: -1,
      Color: Object.fromEntries(['GREY', 'BLUE', 'RED', 'YELLOW', 'GREEN', 'PINK', 'PURPLE', 'CYAN', 'ORANGE'].map(c => [c, c.toLowerCase()])),
      query: resolves([]), get: unsupported('tabGroups.get'), update: unsupported('tabGroups.update'), move: unsupported('tabGroups.move'),
      onCreated: event(), onUpdated: event(), onMoved: event(), onRemoved: event(),
    }),
    // The DevTools protocol, which Browsa doesn't offer extensions. Listeners can be added (Claude adds
    // them at startup); attaching is refused, so features built on it say they can't run.
    debugger: () => ({
      attach: unsupported('debugger.attach'), detach: unsupported('debugger.detach'),
      sendCommand: unsupported('debugger.sendCommand'), getTargets: resolves([]),
      onEvent: event(), onDetach: event(),
    }),
    // Sign-in through Browsa (ExtensionAuth.swift): the provider in a tab, or quietly in a hidden view;
    // the answer is the https://<id>.chromiumapp.org/ address the provider redirects to.
    identity: () => ({ launchWebAuthFlow: (details = {}, cb) => {
      const p = bridge('browsa.identity', { url: String(details.url || ''), interactive: !!details.interactive,
        timeout: details.timeoutMsForNonInteractive || 5000 });
      if (cb) p.then(cb, (e) => { try { chrome.runtime.lastError = e; } catch (x) {} cb(undefined); });
      return p;
    }, getRedirectURL: (p = '') => `https://${chrome.runtime.id}.chromiumapp.org/${p}`, onSignInChanged: event() }),
    contentSettings: () => ({}),
    // Reading text aloud with the Mac's voices, through Browsa (ExtensionBridges.swift). DeepL's speaker
    // button uses it from its background, where there's no speechSynthesis.
    tts: () => ({
      speak: (text, options, cb) => {
        const o = (typeof options === 'object' && options) || {};
        const done = typeof options === 'function' ? options : cb;
        const tell = (e) => { try { if (typeof o.onEvent === 'function') o.onEvent(e); } catch (x) {} };
        const body = { action: 'speak', text: String(text || ''), lang: String(o.lang || ''), voice: String(o.voiceName || ''), enqueue: !!o.enqueue };
        for (const k of ['rate', 'pitch', 'volume']) if (typeof o[k] === 'number') body[k] = o[k];
        tell({ type: 'start', charIndex: 0 });
        // Browsa answers when it has finished, or was stopped.
        bridge('browsa.tts', body).then((how) => tell({ type: how === 'end' ? 'end' : 'interrupted', charIndex: how === 'end' ? body.text.length : 0 }),
          (e) => tell({ type: 'error', errorMessage: String((e && e.message) || e) }));
        if (done) setTimeout(done);
        return Promise.resolve();
      },
      stop: () => { bridge('browsa.tts', { action: 'stop' }).catch(() => {}); },
      pause: () => { bridge('browsa.tts', { action: 'pause' }).catch(() => {}); },
      resume: () => { bridge('browsa.tts', { action: 'resume' }).catch(() => {}); },
      isSpeaking: (cb) => { const p = bridge('browsa.tts', { action: 'speaking' }).then((x) => !!x, () => false); if (cb) p.then(cb); return p; },
      getVoices: (cb) => {
        const p = bridge('browsa.tts', { action: 'voices' }).then((all) => (all || []).map((v) => ({ voiceName: v.name, lang: v.lang, remote: false, eventTypes: ['start', 'end', 'interrupted', 'error'] })), () => []);
        if (cb) p.then(cb);
        return p;
      },
      onVoicesChanged: event(),
    }),
    // chrome.proxy, bridged for real: Browsa applies the configuration to its website data stores'
    // proxyConfigurations (ExtensionProxy.swift), so a VPN extension genuinely routes traffic.
    // WebKit never fires webRequest.onAuthRequired, so after a fixed_servers set we replay the
    // extension's own auth listeners with a synthetic proxy challenge and hand the credentials to
    // the bridge, which attaches them to the proxy configuration.
    proxy: () => {
      const call = (body) => chrome.runtime.sendNativeMessage('browsa.proxy', body);
      const settings = {
        get: (details, cb) => {
          // Browsa answers Chrome's levelOfControl: controllable_by_this_extension,
          // controlled_by_this_extension or controlled_by_other_extensions.
          const p = call({ action: 'get' }).then(
            (r) => ({ value: (r && r.value) || { mode: 'direct' }, levelOfControl: (r && r.levelOfControl) || 'controllable_by_this_extension' }),
            () => ({ value: { mode: 'direct' }, levelOfControl: 'not_controllable' }));
          if (typeof cb === 'function') { p.then(cb); return undefined; }
          return p;
        },
        set: (details, cb) => {
          const value = (details && details.value) || {};
          const p = call({ action: 'set', value })
            .then((r) => { if (!r || !r.ok) throw new Error((r && r.error) || 'proxy.set failed in Browsa'); }, () => { throw new Error('proxy.set failed in Browsa'); });
          if (value.mode === 'fixed_servers') collectProxyCredentials(value);
          if (typeof cb === 'function') {
            p.then(() => cb(), (e) => {
              try { chrome.runtime.lastError = { message: e.message }; } catch (x) {}
              try { cb(); } finally { try { chrome.runtime.lastError = undefined; } catch (x) {} }
            });
            return undefined;
          }
          return p;
        },
        clear: (details, cb) => {
          const p = call({ action: 'clear' }).then(() => ({}), () => ({}));
          if (typeof cb === 'function') { p.then(cb); return undefined; }
          return p;
        },
        onChange: event(),
      };
      return { settings, onChange: event(), onProxyError: event() };
    },
    // Keyboard shortcuts: Browsa has no UI for them. getAll answers none registered.
    commands: () => ({
      getAll: (cb) => { const p = Promise.resolve([]); if (cb) p.then(cb); return p; },
      onCommand: event(),
    }),
    // System info (some extensions ask for displays when placing a window). Nothing to report.
    system: () => ({
      display: { getInfo: (cb) => { const p = Promise.resolve([]); if (cb) p.then(cb); return p; }, onDisplayChanged: event() },
      cpu: { getInfo: (cb) => { const p = Promise.resolve({}); if (cb) p.then(cb); return p; } },
      memory: { getInfo: (cb) => { const p = Promise.resolve({}); if (cb) p.then(cb); return p; } },
      storage: { getInfo: (cb) => { const p = Promise.resolve([]); if (cb) p.then(cb); return p; }, onChange: event() },
    }),
    // Tab capture is sound only, and all of Browsa's rather than one tab's (ExtensionTabAudio.swift).
    // Recording the picture isn't possible: refuse rather than hang.
    tabCapture: () => ({
      capture: (options, cb) => {
        const p = tabAudio(options);
        if (typeof cb !== 'function') return p;
        p.then((stream) => cb(stream), (e) => {
          try { chrome.runtime.lastError = { message: String((e && e.message) || e) }; } catch (x) {}
          try { cb(null); } finally { try { chrome.runtime.lastError = undefined; } catch (x) {} }
        });
      },
      getCapturedTabs: resolves([]),
      getMediaStreamId: unsupported('tabCapture.getMediaStreamId'), onStatusChanged: event(),
    }),
    desktopCapture: () => ({
      chooseDesktopMedia: (sources, targetTab, cb) => {
        if (typeof cb === 'function') { setTimeout(() => cb('')); return undefined; }
        return Promise.reject(new Error('desktopCapture.chooseDesktopMedia isn\'t supported in Browsa'));
      },
      cancelChooseDesktopMedia: () => {},
    }),
    // The MV2-era action aliases, as aliases of the real action: pageAction.onClicked and
    // browserAction.onClicked share the action's event, so a toolbar click on an extension with
    // no popup (Save to Cosmos) still fires the handler it registered there.
    pageAction: () => actionAlias(),
    browserAction: () => actionAlias(),
  };
  // Events missing from namespaces WebKit does have.
  const events = {
    runtime: ['onStartup', 'onInstalled', 'onSuspend', 'onSuspendCanceled', 'onUpdateAvailable', 'onConnectExternal', 'onMessageExternal', 'onRestartRequired'],
    tabs: ['onCreated', 'onRemoved', 'onUpdated', 'onActivated', 'onReplaced', 'onHighlighted', 'onMoved', 'onAttached', 'onDetached', 'onZoomChange'],
    windows: ['onCreated', 'onRemoved', 'onFocusChanged', 'onBoundsChanged'],
    webNavigation: ['onCreatedNavigationTarget', 'onBeforeNavigate', 'onCommitted', 'onCompleted', 'onDOMContentLoaded', 'onErrorOccurred', 'onHistoryStateUpdated', 'onReferenceFragmentUpdated', 'onTabReplaced'],
    webRequest: ['onAuthRequired', 'onBeforeRedirect', 'onBeforeRequest', 'onBeforeSendHeaders', 'onSendHeaders', 'onHeadersReceived', 'onResponseStarted', 'onCompleted', 'onErrorOccurred'],
    action: ['onClicked', 'onUserSettingsChanged'],
    contextMenus: ['onClicked'],
    alarms: ['onAlarm'],
    permissions: ['onAdded', 'onRemoved'],
    commands: ['onCommand'],
  };
  // The sound that's playing, as a MediaStream (a page only: a worker has no Web Audio, as in Chrome).
  const tabStreams = new WeakSet();
  const tabAudio = (options) => new Promise((resolve, reject) => {
    if (!options || !options.audio || options.video) throw new Error('Browsa can capture a tab\'s sound, not its picture');
    if (typeof AudioContext !== 'function') throw new Error('tabCapture.capture needs a page');
    const context = new AudioContext();
    const out = context.createMediaStreamDestination();
    const port = chrome.runtime.connectNative('browsa.tabaudio');
    let rate = 48000, next = 0, over = false;
    const stop = () => {
      if (over) return;
      over = true;
      try { port.disconnect(); } catch (e) {}
      context.close().catch(() => {});
    };
    const refuse = (why) => { stop(); reject(new Error(why || 'Browsa couldn\'t listen to this tab')); };
    port.onDisconnect.addListener(() => refuse(port.error && port.error.message));
    port.onMessage.addListener((m) => {
      if (over || !m) return;
      if (m.type === 'error') refuse(m.reason);
      else if (m.type === 'started') {
        rate = m.rate;
        context.resume().catch(() => {});
        const track = out.stream.getAudioTracks()[0];
        const end = track.stop.bind(track);
        track.stop = () => { end(); stop(); };
        tabStreams.add(out.stream);
        resolve(out.stream);
      } else if (m.type === 'audio') {
        const bytes = Uint8Array.from(atob(m.data), (c) => c.charCodeAt(0));
        const samples = new Int16Array(bytes.buffer, 0, bytes.length >> 1);
        const buffer = context.createBuffer(1, samples.length, rate);
        const channel = buffer.getChannelData(0);
        for (let i = 0; i < samples.length; i++) channel[i] = samples[i] / 32768;
        const piece = context.createBufferSource();
        piece.buffer = buffer;
        piece.connect(out);
        // One after the other, a little behind so there are no gaps, and never far behind.
        if (next < context.currentTime || next > context.currentTime + 1) next = context.currentTime + 0.15;
        piece.start(next);
        next += buffer.duration;
      }
    });
    addEventListener('pagehide', stop, { once: true });
  });
  // Chrome silences a tab while it's captured, so extensions play the stream back. Browsa's keeps playing:
  // the stream connected straight to the speakers would be heard twice, and captured again.
  if (typeof AudioContext === 'function' && AudioContext.prototype.createMediaStreamSource) {
    const original = AudioContext.prototype.createMediaStreamSource;
    AudioContext.prototype.createMediaStreamSource = function (stream) {
      const node = original.call(this, stream);
      if (tabStreams.has(stream)) {
        const connect = node.connect.bind(node);
        node.connect = (to, ...rest) => (to === this.destination ? to : connect(to, ...rest));
      }
      return node;
    };
  }
  const offscreenCall = (action, url) => chrome.runtime.sendNativeMessage('browsa.offscreen', { action, url });
  const bridge = (name, body) => chrome.runtime.sendNativeMessage(name, body);
  const offscreenReasons = Object.fromEntries(['TESTING', 'AUDIO_PLAYBACK', 'IFRAME_SCRIPTING', 'DOM_SCRAPING', 'BLOBS', 'DOM_PARSER',
    'USER_MEDIA', 'DISPLAY_MEDIA', 'WEB_RTC', 'CLIPBOARD', 'LOCAL_STORAGE', 'WORKERS', 'BATTERY_STATUS', 'MATCH_MEDIA', 'GEOLOCATION'].map(r => [r, r]));
  // Constants and small helpers Chrome has on namespaces WebKit does provide. Extensions read some of
  // them at startup (chrome.offscreen.Reason.CLIPBOARD, chrome.scripting.ExecutionWorld.MAIN).
  const extras = {
    // Only the offscreen document is reported; other contexts aren't tracked.
    // The offscreen document and side panel pages; other contexts aren't tracked.
    runtime: {
      // Compared with onInstalled's reason (DeepL reads it at startup).
      OnInstalledReason: { INSTALL: 'install', UPDATE: 'update', CHROME_UPDATE: 'chrome_update', SHARED_MODULE_UPDATE: 'shared_module_update' },
      // Read by Claude's side panel to check where it is.
      ContextType: { TAB: 'TAB', POPUP: 'POPUP', BACKGROUND: 'BACKGROUND', OFFSCREEN_DOCUMENT: 'OFFSCREEN_DOCUMENT', SIDE_PANEL: 'SIDE_PANEL', DEVELOPER_TOOLS: 'DEVELOPER_TOOLS' },
      getContexts: (filter = {}) => {
      const types = filter.contextTypes;
      const wants = (t) => !types || types.includes(t);
      const context = (type, url, id) => ({ contextType: type, documentUrl: url, documentOrigin: new URL(url).origin,
        contextId: id, tabId: -1, windowId: -1, frameId: -1, incognito: false });
      const offscreen = wants('OFFSCREEN_DOCUMENT')
        ? offscreenCall('has').then((url) => url ? [context('OFFSCREEN_DOCUMENT', url, 'browsa-offscreen')] : [], () => []) : Promise.resolve([]);
      const panels = wants('SIDE_PANEL')
        ? bridge('browsa.sidepanel', { action: 'contexts' }).then((urls) => (urls || []).map((u, i) => context('SIDE_PANEL', u, 'browsa-panel-' + i)), () => [])
        : Promise.resolve([]);
      return Promise.all([offscreen, panels]).then(([a, b]) => {
        let all = a.concat(b);
        if (filter.documentUrls) all = all.filter((c) => filter.documentUrls.includes(c.documentUrl));
        return all;
      });
    } },
    scripting: { ExecutionWorld: { ISOLATED: 'ISOLATED', MAIN: 'MAIN' } },
    tabs: { TAB_ID_NONE: -1, TAB_INDEX_NONE: -1 },
    windows: { WINDOW_ID_NONE: -1, WINDOW_ID_CURRENT: -2 },
    offscreen: { Reason: offscreenReasons },
    // Chrome's names for the strings rules are written with. WebKit takes the strings but has none of the
    // names, and Mailtrack builds its rules from them at startup (RuleActionType.REDIRECT, ResourceType.IMAGE).
    declarativeNetRequest: {
      RuleActionType: { BLOCK: 'block', REDIRECT: 'redirect', ALLOW: 'allow', UPGRADE_SCHEME: 'upgradeScheme',
        MODIFY_HEADERS: 'modifyHeaders', ALLOW_ALL_REQUESTS: 'allowAllRequests' },
      ResourceType: { MAIN_FRAME: 'main_frame', SUB_FRAME: 'sub_frame', STYLESHEET: 'stylesheet', SCRIPT: 'script',
        IMAGE: 'image', FONT: 'font', OBJECT: 'object', XMLHTTPREQUEST: 'xmlhttprequest', PING: 'ping',
        CSP_REPORT: 'csp_report', MEDIA: 'media', WEBSOCKET: 'websocket', WEBTRANSPORT: 'webtransport',
        WEBBUNDLE: 'webbundle', OTHER: 'other' },
      RequestMethod: { CONNECT: 'connect', DELETE: 'delete', GET: 'get', HEAD: 'head', OPTIONS: 'options',
        PATCH: 'patch', POST: 'post', PUT: 'put', OTHER: 'other' },
      HeaderOperation: { APPEND: 'append', SET: 'set', REMOVE: 'remove' },
      DomainType: { FIRST_PARTY: 'firstParty', THIRD_PARTY: 'thirdParty' },
    },
  };
  const missing = [];
  for (const root of roots) {
    for (const [name, make] of Object.entries(namespaces)) {
      if (root[name] === undefined) {
        try { root[name] = keep(make()); missing.push(name); } catch (e) {}
      } else if (name === 'sidePanel') {
        // WebKit has its own chrome.sidePanel, which Browsa can't show: route its calls to Browsa's panel.
        const ours = keep(make());
        try { Object.defineProperty(root, name, { value: ours, configurable: true, writable: true }); }
        catch (e) { try { Object.assign(root[name], ours); } catch (e2) {} }
        missing.push('sidePanel (replaced)');
      }
    }
    for (const [ns, names] of Object.entries(events)) {
      const target = root[ns];
      if (!target) continue;
      keep(target);
      for (const name of names) {
        if (target[name] === undefined) {
          try { target[name] = event(); missing.push(`${ns}.${name}`); } catch (e) {}
        }
      }
    }
    for (const [ns, values] of Object.entries(extras)) {
      const target = root[ns];
      if (!target) continue;
      keep(target);
      for (const [name, value] of Object.entries(values)) {
        if (target[name] === undefined) {
          try { target[name] = value; missing.push(`${ns}.${name}`); } catch (e) {}
        }
      }
    }
    // Each storage area's own onChanged (chrome.storage.session.onChanged…), which Chrome has and
    // WebKit doesn't: fed from chrome.storage.onChanged for that area. Claude's background adds a
    // listener to storage.session.onChanged at startup and stopped there.
    if (root.storage && root.storage.onChanged && typeof root.storage.onChanged.addListener === 'function') {
      for (const area of ['local', 'sync', 'session']) {
        const target = root.storage[area];
        if (!target || target.onChanged !== undefined) continue;
        const listeners = new Set();
        try {
          keep(target).onChanged = {
            addListener(fn) { if (typeof fn === 'function') listeners.add(fn); },
            removeListener(fn) { listeners.delete(fn); },
            hasListener(fn) { return listeners.has(fn); },
            hasListeners() { return listeners.size > 0; },
          };
          root.storage.onChanged.addListener((changes, areaName) => {
            if (areaName !== area) return;
            for (const fn of [...listeners]) { try { fn(changes); } catch (e) { setTimeout(() => { throw e; }); } }
          });
          missing.push(`storage.${area}.onChanged`);
        } catch (e) {}
      }
    }
    // Record webRequest.onAuthRequired listeners for the proxy bridge (see collectProxyCredentials).
    if (root.webRequest && root.webRequest.onAuthRequired && typeof root.webRequest.onAuthRequired.addListener === 'function'
        && !root.webRequest.onAuthRequired.__browsaAuth) {
      const auth = root.webRequest.onAuthRequired;
      const add = auth.addListener.bind(auth), remove = auth.removeListener.bind(auth);
      try {
        auth.addListener = function (fn, filter, extra) {
          if (typeof fn === 'function') authListeners.add(fn);
          return add(fn, filter, extra);
        };
        auth.removeListener = function (fn) { authListeners.delete(fn); return remove(fn); };
        auth.__browsaAuth = true;
        keep(auth);
      } catch (e) {}
    }
    // webNavigation event details carry transitionType/transitionQualifiers in Chrome; WebKit
    // omits both, and listeners that read them (some extensions' onCommitted, say) throw. Fill in the
    // Chrome defaults as the event arrives.
    if (root.webNavigation && typeof root.webNavigation.onCommitted !== 'undefined') {
      keep(root.webNavigation);
      const wrapped = new WeakMap();
      for (const name of ['onBeforeNavigate', 'onCommitted', 'onDOMContentLoaded', 'onCompleted', 'onErrorOccurred', 'onHistoryStateUpdated', 'onReferenceFragmentUpdated', 'onTabReplaced']) {
        const ev = root.webNavigation[name];
        if (!ev || typeof ev.addListener !== 'function' || ev.__browsaTransitions) continue;
        const add = ev.addListener.bind(ev), remove = ev.removeListener.bind(ev);
        const wrap = (fn) => function (details, ...rest) {
          try {
            if (details && typeof details === 'object') {
              if (details.transitionType === undefined) details.transitionType = '';
              if (details.transitionQualifiers === undefined) details.transitionQualifiers = [];
            }
          } catch (e) {}
          return fn.call(this, details, ...rest);
        };
        try {
          ev.addListener = function (fn, filter) {
            if (typeof fn !== 'function') return add(fn, filter);
            const w = wrap(fn); wrapped.set(fn, w); return add(w, filter);
          };
          ev.removeListener = function (fn) { return remove(wrapped.get(fn) || fn); };
          ev.__browsaTransitions = true;
          keep(ev);
        } catch (e) {}
      }
    }
    if (root.storage && root.storage.managed === undefined) {
      try {
        // Chrome's callback form too: Grammarly passes a callback and waits for it (timing out otherwise).
        const answer = (value) => (...args) => { const cb = args.find(a => typeof a === 'function'); if (cb) setTimeout(() => cb(value)); return Promise.resolve(value); };
        keep(root.storage).managed = { get: answer({}), getBytesInUse: answer(0), onChanged: event() };
        missing.push('storage.managed');
      } catch (e) {}
    }
  }
  // chrome.permissions is answered by Browsa (ExtensionPermissions.swift), which asks you before an extension
  // gets anything it wasn't added with. WebKit's own throws for permissions it doesn't know ("'downloads' is not
  // a valid permission"), which stopped FireShot saving and Proton Pass keeping its clipboard answer.
  for (const root of roots) {
    const perms = root.permissions;
    if (!perms) continue;
    for (const fn of ['contains', 'request', 'remove', 'getAll']) {
      const wrapped = (...args) => {
        const cb = args.find((a) => typeof a === 'function');
        const p = args.find((a) => a && typeof a === 'object') || {};
        const body = { action: fn, permissions: Array.isArray(p.permissions) ? p.permissions : [], origins: Array.isArray(p.origins) ? p.origins : [] };
        // Chrome only lets a click ask. A worker can't tell; Browsa knows whether the button was just pressed.
        if (fn === 'request') body.gesture = !!(globalThis.navigator && navigator.userActivation && navigator.userActivation.isActive);
        let result;
        try { result = Promise.resolve(chrome.runtime.sendNativeMessage('browsa.permissions', body)); } catch (e) { result = Promise.reject(e); }
        if (cb) { result.then((v) => cb(v), () => cb(fn === 'getAll' ? { permissions: [], origins: [] } : false)); return undefined; }
        return result;
      };
      try { Object.defineProperty(perms, fn, { value: wrapped, configurable: true, writable: true }); }
      catch (e) { try { perms[fn] = wrapped; } catch (e2) {} }
    }
    try { keep(perms); } catch (e) {}
  }
  // The `tabs` permission shows titles and addresses, not pages. WebKit has no such middle ground: it hides them on
  // sites the extension can't open. Browsa shows them in a list of tabs (WebKitExtensions, `listing`), so whatever
  // hands over a tab without them is filled in from that list.
  const manifest0 = (() => { try { return chrome.runtime.getManifest(); } catch (e) { return {}; } })();
  if ([].concat(manifest0.permissions || [], manifest0.optional_permissions || []).includes('tabs')) {
    // `*` is anything; `?` is any one character in a title, and itself in an address.
    const glob = (text, one = '\\?') => new RegExp('^' + text.replace(/[.+^${}()|[\]\\]/g, '\\$&').replace(/\?/g, one).replace(/\*/g, '[\\s\\S]*') + '$');
    // A match pattern as a test for an address; null if it isn't one.
    const matcher = (pattern) => {
      if (pattern === '<all_urls>') return (url) => /^(https?|file|ftp):/i.test(url);
      const m = /^(\*|[a-z][a-z0-9+.-]*):\/\/([^/]*)(\/.*)$/i.exec(String(pattern));
      if (!m) return null;
      const path = glob(m[3]), host = m[2].toLowerCase();
      return (address) => {
        let url;
        try { url = new URL(address); } catch (e) { return false; }
        const scheme = url.protocol.slice(0, -1);
        if (m[1] === '*' ? !/^https?$/.test(scheme) : scheme !== m[1].toLowerCase()) return false;
        const at = host.includes(':') ? url.host : url.hostname;
        const hostOK = host === '*' || (host.startsWith('*.') ? at === host.slice(2) || at.endsWith(host.slice(1)) : at === host);
        return hostOK && path.test(url.pathname + url.search);
      };
    };
    for (const root of roots) {
      const tabs = root.tabs;
      if (!tabs || typeof tabs.query !== 'function') continue;
      const query = tabs.query.bind(tabs);
      const bare = (t) => !!t && typeof t === 'object' && typeof t.id === 'number' && !t.url;
      let list = null;   // one list for everything that needs it in the same turn
      const fill = async (value) => {
        const need = (Array.isArray(value) ? value : [value]).filter(bare);
        if (!need.length) return value;
        try {
          if (!list) {
            list = Promise.resolve(query({})).then((all) => new Map(all.map((t) => [t.id, t])));
            setTimeout(() => { list = null; });
          }
          const all = await list;
          for (const t of need) {
            const known = all.get(t.id);
            if (known && known.url) { t.url = known.url; t.title = known.title; }
          }
        } catch (e) {}
        return value;
      };
      const replace = (name, wrapped) => {
        try { Object.defineProperty(tabs, name, { value: wrapped, configurable: true, writable: true }); }
        catch (e) { try { tabs[name] = wrapped; } catch (e2) {} }
      };
      for (const name of ['get', 'getCurrent', 'create', 'update', 'duplicate', 'move']) {
        if (typeof tabs[name] !== 'function') continue;
        const original = tabs[name].bind(tabs);
        replace(name, (...args) => {
          const cb = typeof args[args.length - 1] === 'function' ? args.pop() : null;
          if (!cb) return Promise.resolve(original(...args)).then(fill);
          // Nothing to fill in (an error too) is passed straight on, while runtime.lastError is still set.
          original(...args, (value) => {
            if ((Array.isArray(value) ? value : [value]).some(bare)) fill(value).then(cb); else cb(value);
          });
          return undefined;
        });
      }
      // WebKit leaves hidden addresses out of a search by address or title, so those are searched here.
      replace('query', (info, cb) => {
        const { url, title, ...rest } = info || {};
        const urls = url === undefined || url === null ? null : [].concat(url).map(matcher);
        const named = typeof title === 'string' ? glob(title, '[\\s\\S]') : null;
        if ((!urls && !named) || (urls && urls.includes(null))) return cb ? query(info || {}, cb) : query(info || {});
        const wanted = (all) => (Array.isArray(all) ? all.filter((t) => (!urls || urls.some((m) => m(t.url || ''))) && (!named || named.test(t.title || ''))) : all);
        if (cb) { query(rest, (all) => cb(wanted(all))); return undefined; }
        return Promise.resolve(query(rest)).then(wanted);
      });
      for (const [name, at] of [['onCreated', 0], ['onUpdated', 2]]) {
        const ev = tabs[name];
        if (!ev || typeof ev.addListener !== 'function' || ev.__browsaTitles) continue;
        const add = ev.addListener.bind(ev), remove = ev.removeListener.bind(ev);
        const wrapped = new Map();
        const wrap = (fn) => {
          let waiting = 0, last = Promise.resolve();
          return function (...args) {
            const tab = args[at];
            // Kept in order: an event that needs nothing still waits for one before it that does.
            if (!waiting && !bare(tab)) return fn.apply(this, args);
            const hidden = bare(tab);
            waiting += 1;
            last = last.then(() => fill(tab)).then(() => {
              waiting -= 1;
              const change = at === 2 ? args[1] : null;
              if (hidden && change && tab.url) {
                if ('url' in change && !change.url) change.url = tab.url;
                if ('title' in change && !change.title) change.title = tab.title;
              }
              try { fn.apply(this, args); } catch (e) { setTimeout(() => { throw e; }); }
            });
            return undefined;
          };
        };
        try {
          ev.addListener = function (fn, ...rest) {
            if (typeof fn !== 'function') return add(fn, ...rest);
            if (!wrapped.has(fn)) wrapped.set(fn, wrap(fn));
            return add(wrapped.get(fn), ...rest);
          };
          ev.removeListener = function (fn) { const w = wrapped.get(fn); wrapped.delete(fn); return remove(w || fn); };
          ev.hasListener = function (fn) { return wrapped.has(fn); };
          ev.__browsaTitles = true;
          keep(ev);
        } catch (e) {}
      }
      keep(tabs);
    }
  }
  // Request rules whose regexFilter has alternatives ("a|b"). WebKit compiles rule patterns into its content
  // blocker, which has no alternation, and refuses the whole rule ("not a supported regular expression").
  // Mailtrack's two rules both use it: "(?:meips|proxy)" and "($|&)", and without them your own views of a
  // sent message count as the recipient opening it. Such a rule is added as one rule per alternative: the
  // first keeps the rule's id and the rest get ids worked out from it, so removing the rule removes them all.
  const extraRuleBase = 1000000000, extraRulesEach = 8;
  const extraRuleIds = (id) => Array.from({ length: extraRulesEach - 1 }, (_, k) => extraRuleBase + id * extraRulesEach + k + 1);
  // The pattern once for each combination of alternatives, or null if it can't be written without them
  // (alternatives under a quantifier or a lookahead, or more than eight combinations).
  const withoutAlternatives = (pattern, keepGroups) => {
    let at = 0;
    const parse = (nested) => {
      const alts = [[]];
      let text = '';
      const flush = () => { if (text) { alts[alts.length - 1].push(text); text = ''; } };
      while (at < pattern.length) {
        const c = pattern[at];
        if (c === '\\') { text += pattern.slice(at, at + 2); at += 2; }
        else if (c === '[') {
          let end = at + 1;
          while (end < pattern.length && pattern[end] !== ']') end += pattern[end] === '\\' ? 2 : 1;
          text += pattern.slice(at, end + 1); at = end + 1;
        } else if (c === '(') {
          flush();
          const open = (/^\((\?(:|=|!|<=|<!|<[^>]*>))?/.exec(pattern.slice(at)) || ['('])[0];
          at += open.length;
          const inner = parse(true);
          if (pattern[at] !== ')') throw new Error('unclosed group');
          at += 1;
          const quantifier = (/^([*+?]|\{\d*,?\d*\})\??/.exec(pattern.slice(at)) || [''])[0];
          at += quantifier.length;
          alts[alts.length - 1].push({ open, alts: inner, quantifier });
        } else if (c === '|') { flush(); alts.push([]); at += 1; }
        else if (c === ')' && nested) break;
        else { text += c; at += 1; }
      }
      flush();
      return alts;
    };
    const expand = (alts) => alts.flatMap((items) => items.reduce((sofar, item) => {
      let choices;
      if (typeof item === 'string') choices = [item];
      else {
        const inner = expand(item.alts);
        if (item.alts.length === 1) choices = inner.map((x) => item.open + x + ')' + item.quantifier);
        else if (item.quantifier || (item.open !== '(' && item.open !== '(?:')) throw new Error('alternatives that can\'t be split');
        else choices = item.open === '(' && keepGroups ? inner.map((x) => '(' + x + ')') : inner;
      }
      const next = sofar.flatMap((a) => choices.map((b) => a + b));
      if (next.length > extraRulesEach) throw new Error('too many alternatives');
      return next;
    }, ['']));
    try {
      const all = expand(parse(false));
      return all.length <= extraRulesEach ? all : null;
    } catch (e) { return null; }
  };
  const splitRules = (options = {}) => {
    const added = Array.isArray(options.addRules) ? options.addRules : [];
    const removed = Array.isArray(options.removeRuleIds) ? options.removeRuleIds : [];
    const rules = [];
    for (const rule of added) {
      const filter = rule && rule.condition && rule.condition.regexFilter;
      const patterns = typeof filter === 'string' && filter.includes('|') && Number.isInteger(rule.id) && rule.id < 100000000
        ? withoutAlternatives(filter, !!(rule.action && rule.action.redirect && rule.action.redirect.regexSubstitution)) : null;
      if (!patterns || patterns.length < 2) { rules.push(rule); continue; }
      const ids = [rule.id, ...extraRuleIds(rule.id)];
      patterns.forEach((p, i) => rules.push({ ...rule, id: ids[i], condition: { ...rule.condition, regexFilter: p } }));
    }
    // A rule's extra copies go whenever it's removed or replaced, whether or not it had any.
    const ids = [...new Set([...removed, ...added.map((r) => r && r.id)].filter(Number.isInteger))];
    return { ...options, addRules: rules, removeRuleIds: [...removed, ...ids.flatMap(extraRuleIds)] };
  };
  for (const root of roots) {
    const dnr = root.declarativeNetRequest;
    if (!dnr) continue;
    const replace = (fn, wrapped) => {
      try { Object.defineProperty(dnr, fn, { value: wrapped, configurable: true, writable: true }); }
      catch (e) { try { dnr[fn] = wrapped; } catch (e2) {} }
    };
    for (const fn of ['updateDynamicRules', 'updateSessionRules']) {
      if (typeof dnr[fn] !== 'function') continue;
      const original = dnr[fn].bind(dnr);
      replace(fn, (options, cb) => (cb ? original(splitRules(options), cb) : original(splitRules(options))));
    }
    // The extension sees the rules it added, not the extra copies.
    for (const fn of ['getDynamicRules', 'getSessionRules']) {
      if (typeof dnr[fn] !== 'function') continue;
      const original = dnr[fn].bind(dnr);
      const own = (rules) => (Array.isArray(rules) ? rules.filter((r) => !(r && r.id >= extraRuleBase)) : rules);
      replace(fn, (...args) => {
        const cb = typeof args[args.length - 1] === 'function' ? args.pop() : null;
        if (cb) return original(...args, (rules) => cb(own(rules)));
        return Promise.resolve(original(...args)).then(own);
      });
    }
    try { keep(dnr); } catch (e) {}
  }
  globalThis.__browsaCompatMissing = missing;

  // These are Chrome builds of the extensions, and some decide what they're running in from the user
  // agent (Bitwarden's device type is null without " Chrome/", and its background throws). Inside the
  // extension only, the user agent says Chrome; websites still see Browsa's own. Kept at Chrome's
  // stable version, as ChromeWebStore.productVersion is: 1Password opens its popup to unlock only from
  // Chrome 149 (found by Search, Office Commun).
  const ua = globalThis.navigator && navigator.userAgent;
  if (ua && !ua.includes(' Chrome/')) {
    const chromeUA = ua.replace(/ Version\/[\d.]+/, '').replace(/ Safari\/[\d.]+/, '') + ' Chrome/156.0.0.0 Safari/537.36';
    try { Object.defineProperty(Object.getPrototypeOf(navigator), 'userAgent', { get: () => chromeUA, configurable: true }); } catch (e) {}
    try { Object.defineProperty(Object.getPrototypeOf(navigator), 'vendor', { get: () => 'Google Inc.', configurable: true }); } catch (e) {}
  }

  // navigator.connection, which WebKit doesn't have. Photoshop's background adds a listener to it and
  // stopped there. Says what a good connection would; it never changes.
  if (globalThis.navigator && navigator.connection === undefined && typeof EventTarget === 'function') {
    const connection = keep(Object.assign(new EventTarget(), { effectiveType: '4g', downlink: 10, rtt: 50, saveData: false, onchange: null }));
    try { Object.defineProperty(Object.getPrototypeOf(navigator), 'connection', { get: () => connection, configurable: true }); } catch (e) {}
  }

  // Copying from an extension page without a click (Chrome allows it with the clipboardWrite
  // permission, e.g. Paper Snapshot's offscreen page). WebKit refuses document.execCommand('copy')
  // there, so when it does, the page's own copy handler runs on a stand-in clipboard and Browsa
  // writes what it set (ExtensionOffscreen.swift, "browsa.clipboard").
  if (!isWorker && globalThis.document && typeof document.execCommand === 'function') {
    const execCommand = document.execCommand;
    document.execCommand = function (command, ...rest) {
      const done = execCommand.call(this, command, ...rest);
      if (done || String(command).toLowerCase() !== 'copy' || typeof DataTransfer !== 'function') return done;
      try {
        const data = new DataTransfer();
        const copy = new ClipboardEvent('copy', { clipboardData: data, bubbles: true, cancelable: true });
        (document.activeElement || document).dispatchEvent(copy);
        const items = {};
        for (const type of data.types) items[type] = data.getData(type);
        if (!Object.keys(items).length) return false;
        const sent = chrome.runtime.sendNativeMessage('browsa.clipboard', { items });
        if (sent && sent.catch) sent.catch(() => {});
        return true;
      } catch (e) { return false; }
    };
  }

  // What the extension's background sends its own pages, and storage changes, relayed over a
  // BroadcastChannel (one origin: the extension's). WebKit doesn't bring every message to every page
  // of the extension, and a side panel or popup waiting on one (Claude's after sign-in, Bitwarden's
  // sync) never heard it. Each copy is paired by its content: a page that heard WebKit's copy skips
  // the relayed one and the other way round; unpaired copies are forgotten after 5 s. The idea is
  // Search's (Office Commun, MIT, ExtensionShims.swift).
  const runtime0 = globalThis.chrome && globalThis.chrome.runtime;
  if (typeof BroadcastChannel === 'function' && runtime0 && runtime0.onMessage && typeof runtime0.sendMessage === 'function') {
    const channel = new BroadcastChannel('browsa-relay');
    const me = Math.random().toString(36).slice(2);
    const ownPlace = (() => { try { return runtime0.getURL(''); } catch (e) { return ''; } })();
    const keyOf = (m) => { try { const k = JSON.stringify(m, (_, v) => v && typeof v === 'object' && !Array.isArray(v)
      ? Object.fromEntries(Object.keys(v).sort().map((x) => [x, v[x]])) : v); return k && k.length < 200000 ? k : null; } catch (e) { return null; } };
    const native = new Map(), relayed = new Map();
    const bump = (map, key, by) => {
      const now = Date.now();
      for (const [k, v] of map) if (now - v.at > 5000) map.delete(k);
      const n = ((map.get(key) || {}).n || 0) + by;
      if (n > 0) map.set(key, { n, at: now }); else map.delete(key);
    };
    const has = (map, key) => { const v = map.get(key); return !!v && Date.now() - v.at <= 5000 && v.n > 0; };
    const listeners = new Map();   // the extension's onMessage listener -> ours
    const ownSender = (s) => !!s && s.id === runtime0.id && typeof s.url === 'string' && !!ownPlace && s.url.startsWith(ownPlace);
    const onMessage = runtime0.onMessage;
    const add = onMessage.addListener.bind(onMessage), remove = onMessage.removeListener.bind(onMessage);
    const wrapped = (fn) => function (message, sender, respond) {
      const key = !isWorker && ownSender(sender) ? keyOf(message) : null;
      if (key && has(relayed, key)) { bump(relayed, key, -1); return; }
      if (key) bump(native, key, 1);
      return fn.call(this, message, sender, respond);
    };
    try {
      onMessage.addListener = function (fn) { if (typeof fn !== 'function') return add(fn); const w = wrapped(fn); listeners.set(fn, w); return add(w); };
      onMessage.removeListener = function (fn) { const w = listeners.get(fn); listeners.delete(fn); return remove(w || fn); };
      onMessage.hasListener = function (fn) { return listeners.has(fn); };
      keep(onMessage);
    } catch (e) {}
    const send = runtime0.sendMessage.bind(runtime0);
    try {
      runtime0.sendMessage = function (...args) {
        // Only messages for the extension itself (no other extension's id first).
        const own = !(typeof args[0] === 'string' && args.length > 1 && args[0] !== runtime0.id);
        const message = own ? (typeof args[0] === 'string' && args.length > 1 ? args[1] : args[0]) : undefined;
        // A message the channel can't copy (functions, DOM objects) simply isn't relayed: never an
        // error for the extension's own sendMessage (Bitwarden's popup spun on one).
        if (own) { try { const key = keyOf(message); if (key) channel.postMessage({ from: me, url: location.href, key, message }); } catch (e) {} }
        return send(...args);
      };
      keep(runtime0);
    } catch (e) {}
    channel.onmessage = (event) => {
      const d = event.data || {};
      if (d.from === me) return;
      if (d.storage) {
        // Several pages may offer the same change: it's delivered once, whoever brings it first.
        if (deliverStorage) deliverStorage(d.changes, d.area, d.area + '|' + d.key);
        return;
      }
      // The background is left to WebKit: it answers what pages ask it, and a relayed copy (which can't
      // be answered) arriving first would take the place of the real one.
      if (isWorker) return;
      if (!d.key || has(native, d.key)) { if (d.key) bump(native, d.key, -1); return; }
      bump(relayed, d.key, 1);
      const sender = { id: runtime0.id, url: d.url, origin: ownPlace.replace(/\/$/, '') };
      for (const fn of [...listeners.keys()]) {
        try { fn.call(null, d.message, sender, () => {}); } catch (e) { setTimeout(() => { throw e; }); }
      }
    };
    // Storage: each change seen by any context of the extension is offered to the others.
    const storageListeners = new Set(), storageSeen = new Map();
    let deliverStorage = null;
    // True when this change was already handed to the listeners in the last 5 s; marks it otherwise.
    const seenStorage = (key) => {
      const now = Date.now();
      for (const [k, at] of storageSeen) if (now - at > 5000) storageSeen.delete(k);
      if (storageSeen.has(key)) return true;
      storageSeen.set(key, now);
      return false;
    };
    const storage0 = globalThis.chrome.storage;
    if (storage0 && storage0.onChanged && typeof storage0.onChanged.addListener === 'function') {
      const sc = storage0.onChanged;
      const sAdd = sc.addListener.bind(sc);
      // One native listener hands each change to the extension's listeners once, and offers it to the
      // extension's other pages; a relayed copy that arrives first is delivered instead.
      deliverStorage = (changes, area, key) => {
        if (seenStorage(key)) return;
        for (const fn of [...storageListeners]) { try { fn(changes, area); } catch (e) { setTimeout(() => { throw e; }); } }
      };
      try {
        sc.addListener = function (fn) { if (typeof fn === 'function') storageListeners.add(fn); };
        sc.removeListener = function (fn) { storageListeners.delete(fn); };
        sc.hasListener = function (fn) { return storageListeners.has(fn); };
        sc.hasListeners = function () { return storageListeners.size > 0; };
        keep(sc);
      } catch (e) {}
      sAdd((changes, area) => {
        const key = area + '|' + keyOf(changes);
        deliverStorage(changes, area, key);
        try { channel.postMessage({ from: me, storage: true, area, key: keyOf(changes), changes }); } catch (e) {}
      });
    }
  }

  // fetch(…, { credentials: 'include' }) to a website goes through Browsa with that site's cookies
  // (ExtensionFetch.swift): WebKit sends none from an extension's origin, so Claude's panel was told
  // you weren't signed in to claude.ai. Streams (text/event-stream) and bodies Browsa can't carry are
  // left to WebKit. The idea is Search's (Office Commun, MIT).
  if (typeof globalThis.fetch === 'function' && typeof Response === 'function') {
    const nativeFetch = globalThis.fetch.bind(globalThis);
    const b64 = (buf) => { let s = ''; const u = new Uint8Array(buf); for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode.apply(null, u.subarray(i, i + 0x8000)); return btoa(s); };
    const unb64 = (s) => { const bin = atob(s || ''); const u = new Uint8Array(bin.length); for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i); return u; };
    globalThis.fetch = async function (input, init) {
      try {
        const request = input instanceof Request ? input : null;
        const url = new URL(request ? request.url : String(input), location.href);
        const credentials = (init && init.credentials) || (request && request.credentials);
        const headers = new Headers((init && init.headers) || (request && request.headers) || undefined);
        const accept = headers.get('accept') || '';
        const body = init && init.body;
        const carried = body == null || typeof body === 'string' || body instanceof ArrayBuffer || ArrayBuffer.isView(body) || body instanceof URLSearchParams;
        if (credentials !== 'include' || !/^https?:$/.test(url.protocol) || accept.includes('text/event-stream') || !carried || (request && !init)) {
          return nativeFetch(input, init);
        }
        if (body instanceof URLSearchParams && !headers.has('content-type')) headers.set('content-type', 'application/x-www-form-urlencoded;charset=UTF-8');
        const encoded = body == null ? undefined : typeof body === 'string' || body instanceof URLSearchParams
          ? b64(new TextEncoder().encode(String(body))) : b64(body instanceof ArrayBuffer ? body : body.buffer.slice(body.byteOffset, body.byteOffset + body.byteLength));
        const signal = init && init.signal;
        if (signal && signal.aborted) throw new DOMException('The operation was aborted.', 'AbortError');
        const answer = await bridge('browsa.fetch', { url: url.href, method: (init && init.method) || 'GET', headers: Object.fromEntries(headers.entries()),
          body: encoded, redirect: (init && init.redirect) || 'follow', noStore: (init && init.cache) === 'no-store' });
        if (signal && signal.aborted) throw new DOMException('The operation was aborted.', 'AbortError');
        const response = new Response([101, 204, 205, 304].includes(answer.status) ? null : unb64(answer.body), { status: answer.status, headers: answer.headers });
        try { Object.defineProperty(response, 'url', { value: answer.url }); } catch (e) {}
        return response;
      } catch (e) {
        if (e && e.name === 'AbortError') throw e;
        throw new TypeError('Failed to fetch');
      }
    };
  }

  // Claude's side panel shows claude.ai/cic in a frame, signed in by claude.ai's SameSite=Lax cookies,
  // which WebKit doesn't send to a frame inside an extension's page: the frame stays empty. claude.ai
  // has its own answer for a panel it can't fill (cic_sidepanel_cowork_unavailable), and the panel
  // then shows its built-in chat on the extension's own sign-in. That message is given here as the
  // frame appears. From Search (Office Commun, MIT, SidePanel.swift PanelFrameFallback); drop once
  // WebKit sends those cookies.
  if (!isWorker && typeof MutationObserver === 'function' && globalThis.document) {
    const isClaudeFrame = (el) => {
      try { const u = new URL(el.src || '', location.href); return u.protocol === 'https:' && ['claude.ai', 'preview.claude.ai'].includes(u.hostname) && (u.pathname === '/cic' || u.pathname.startsWith('/cic/')); } catch (e) { return false; }
    };
    const told = new WeakSet();
    const check = (el) => {
      if (!el || el.tagName !== 'IFRAME' || told.has(el) || !isClaudeFrame(el)) return;
      told.add(el);
      setTimeout(() => window.dispatchEvent(new MessageEvent('message', { origin: 'https://claude.ai', data: { type: 'cic_sidepanel_cowork_unavailable' } })), 0);
    };
    const watch = () => new MutationObserver((records) => {
      for (const r of records) {
        if (r.type === 'attributes') check(r.target);
        for (const n of r.addedNodes || []) { check(n); if (n.querySelectorAll) n.querySelectorAll('iframe').forEach(check); }
      }
    }).observe(document.documentElement || document, { childList: true, subtree: true, attributes: true, attributeFilter: ['src'] });
    if (document.documentElement) watch(); else document.addEventListener('DOMContentLoaded', watch, { once: true });
  }

  if (!isWorker) return;

  // Native messaging ports, inside the worker. WebKit unloads a worker that hasn't posted on an open
  // port for two minutes, even with an app attached (1Password's helper, which then drops the
  // session). Browsa says {__browsaNative: 'alive'} every 25 s on each port to an app and the worker
  // answers 'beat'; neither word reaches the extension or the app (ExtensionNativeHosts.swift). The
  // idea is Search's (Office Commun, MIT, ExtensionShims.swift); the port handed to the extension is
  // a plain object, as WebKit's ports can't be proxied.
  for (const root of roots) {
    const runtime = root && root.runtime;
    const connectNative = runtime && runtime.connectNative;
    if (typeof connectNative !== 'function' || connectNative.__browsaBeat) continue;
    const ours = (m) => !!m && typeof m === 'object' && !Array.isArray(m) && '__browsaNative' in m;
    const beating = function (application) {
      const name = String(application);
      const port = connectNative.call(runtime, name);
      // Browsa's own in-process names know nothing of the beat.
      if (/^browsa\./.test(name)) return port;
      const fire = (set, ...args) => { for (const fn of [...set]) { try { fn(...args); } catch (e) { setTimeout(() => { throw e; }); } } };
      const listeners = () => {
        const set = new Set();
        return { set, event: {
          addListener(fn) { if (typeof fn === 'function') set.add(fn); },
          removeListener(fn) { set.delete(fn); },
          hasListener(fn) { return set.has(fn); },
          hasListeners() { return set.size > 0; },
        } };
      };
      const onMessage = listeners(), onDisconnect = listeners();
      let gone = false;
      const facade = keep({
        name,
        sender: undefined,
        onMessage: onMessage.event,
        onDisconnect: onDisconnect.event,
        postMessage(message) {
          if (gone) throw new Error('Attempting to use a disconnected port object');
          port.postMessage(message);
        },
        disconnect() { if (gone) return; gone = true; try { port.disconnect(); } catch (e) {} },
      });
      port.onMessage.addListener((m) => {
        if (ours(m)) {
          if (m.__browsaNative === 'alive') { try { port.postMessage({ __browsaNative: 'beat' }); } catch (e) {} }
          return;
        }
        fire(onMessage.set, m, facade);
      });
      port.onDisconnect.addListener(() => { if (gone) return; gone = true; fire(onDisconnect.set, facade); });
      return facade;
    };
    beating.__browsaBeat = true;
    keep(runtime);
    try { Object.defineProperty(runtime, 'connectNative', { value: beating, configurable: true, writable: true }); }
    catch (e) { try { runtime.connectNative = beating; } catch (e2) {} }
  }

  // navigator.locks, inside the worker. WebKit's own goes over IPC to a lock registry that can reject
  // a service worker's requests ("Received an invalid message") and leave them pending for ever.
  // Locks only need to coordinate this extension's own code, so a local implementation is enough.
  const lockQueues = new Map();   // name -> [{ mode, grant, signal, held }]
  const held = new Map();         // name -> [{ mode, clientId }]
  const tryGrant = (name) => {
    const queue = lockQueues.get(name) || [];
    let current = held.get(name) || [];
    while (queue.length) {
      const next = queue[0];
      const compatible = current.length === 0 || (next.mode === 'shared' && current.every(h => h.mode === 'shared'));
      if (!compatible) break;
      queue.shift();
      const entry = { mode: next.mode };
      current = [...current, entry];
      held.set(name, current);
      next.grant(entry);
      if (next.mode === 'exclusive') break;
    }
    if (!queue.length) lockQueues.delete(name);
  };
  const release = (name, entry) => {
    const list = (held.get(name) || []).filter(h => h !== entry);
    if (list.length) held.set(name, list); else held.delete(name);
    tryGrant(name);
  };
  const lockManager = {
    async request(name, options, callback) {
      if (typeof options === 'function') { callback = options; options = {}; }
      name = String(name);
      const mode = options.mode === 'shared' ? 'shared' : 'exclusive';
      const signal = options.signal;
      if (signal && signal.aborted) throw signal.reason ?? new DOMException('The request was aborted.', 'AbortError');
      if (options.steal) {
        held.delete(name);
      }
      const current = held.get(name) || [];
      const free = current.length === 0 || (mode === 'shared' && current.every(h => h.mode === 'shared'));
      const queued = (lockQueues.get(name) || []).length > 0;
      if (options.ifAvailable && (!free || queued) && !options.steal) return callback(null);
      const entry = await new Promise((resolve, reject) => {
        const request = { mode, grant: resolve };
        if (!lockQueues.has(name)) lockQueues.set(name, []);
        lockQueues.get(name).push(request);
        if (signal) {
          signal.addEventListener('abort', () => {
            const queue = lockQueues.get(name) || [];
            const i = queue.indexOf(request);
            if (i >= 0) { queue.splice(i, 1); reject(signal.reason ?? new DOMException('The request was aborted.', 'AbortError')); }
          }, { once: true });
        }
        tryGrant(name);
      });
      try {
        return await callback({ name, mode });
      } finally {
        release(name, entry);
      }
    },
    async query() {
      const out = { held: [], pending: [] };
      for (const [name, list] of held) for (const h of list) out.held.push({ name, mode: h.mode, clientId: 'browsa' });
      for (const [name, queue] of lockQueues) for (const q of queue) out.pending.push({ name, mode: q.mode, clientId: 'browsa' });
      return out;
    },
  };
  try { Object.defineProperty(globalThis.navigator, 'locks', { value: lockManager, configurable: true }); } catch (e) {}

  // WebSocket, inside the worker. WebKit runs an extension's service worker on its process's main
  // thread, and opening a WebSocket there waits on that same thread: the worker freezes for good.
  // This stand-in asks Browsa to open the socket and passes frames over a native-messaging port.
  const NativeWebSocket = globalThis.WebSocket;
  const toBase64 = (buffer) => {
    const bytes = new Uint8Array(buffer);
    let s = '';
    for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(s);
  };
  const fromBase64 = (text) => Uint8Array.from(atob(text), c => c.charCodeAt(0)).buffer;

  class BrowsaWebSocket extends EventTarget {
    static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3;
    CONNECTING = 0; OPEN = 1; CLOSING = 2; CLOSED = 3;

    constructor(url, protocols) {
      super();
      const parsed = new URL(url, location.href);
      if (parsed.protocol !== 'ws:' && parsed.protocol !== 'wss:') throw new DOMException(`The URL's scheme must be either 'ws' or 'wss'.`, 'SyntaxError');
      this.url = parsed.href;
      this.readyState = 0;
      this.protocol = '';
      this.extensions = '';
      this.bufferedAmount = 0;
      this.binaryType = 'blob';
      this.onopen = this.onmessage = this.onerror = this.onclose = null;
      const list = protocols === undefined ? [] : Array.isArray(protocols) ? protocols : [protocols];
      try {
        this._port = chrome.runtime.connectNative('browsa.websocket');
      } catch (e) {
        queueMicrotask(() => this._fail(1006, ''));
        return;
      }
      this._port.onMessage.addListener((m) => this._received(m));
      this._port.onDisconnect.addListener(() => { if (this.readyState !== 3) this._fail(1006, ''); });
      this._port.postMessage({ type: 'open', url: this.url, protocols: list.map(String) });
    }

    _emit(type, init) {
      const e = type === 'message' ? new MessageEvent('message', init) : type === 'close' ? new CloseEvent('close', init) : new Event(type);
      const handler = this['on' + type];
      if (typeof handler === 'function') { try { handler.call(this, e); } catch (err) { setTimeout(() => { throw err; }); } }
      this.dispatchEvent(e);
    }

    _received(m) {
      if (!m || typeof m !== 'object') return;
      if (m.type === 'open' && this.readyState === 0) {
        this.readyState = 1;
        this.protocol = m.protocol || '';
        this._emit('open');
      } else if (m.type === 'message' && this.readyState === 1) {
        let data;
        if (typeof m.text === 'string') data = m.text;
        else {
          const buffer = fromBase64(m.binary || '');
          data = this.binaryType === 'arraybuffer' ? buffer : new Blob([buffer]);
        }
        this._emit('message', { data, origin: new URL(this.url).origin });
      } else if (m.type === 'sent') {
        this.bufferedAmount = Math.max(0, this.bufferedAmount - (m.bytes || 0));
      } else if (m.type === 'error') {
        this._fail(m.code || 1006, m.reason || '');
      } else if (m.type === 'close') {
        this._closed(m.code || 1005, m.reason || '', !!m.wasClean);
      }
    }

    _fail(code, reason) {
      if (this.readyState === 3) return;
      this._emit('error');
      this._closed(code, reason, false);
    }

    _closed(code, reason, wasClean) {
      if (this.readyState === 3) return;
      this.readyState = 3;
      this.bufferedAmount = 0;
      try { this._port && this._port.disconnect(); } catch (e) {}
      this._emit('close', { code, reason, wasClean });
    }

    send(data) {
      if (this.readyState === 0) throw new DOMException('Still in CONNECTING state.', 'InvalidStateError');
      if (this.readyState !== 1) return;
      const post = (message, bytes) => { this.bufferedAmount += bytes; this._port.postMessage(message); };
      if (typeof data === 'string') post({ type: 'send', text: data }, new TextEncoder().encode(data).length);
      else if (data instanceof ArrayBuffer) post({ type: 'send', binary: toBase64(data) }, data.byteLength);
      else if (ArrayBuffer.isView(data)) post({ type: 'send', binary: toBase64(data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength)) }, data.byteLength);
      else if (data instanceof Blob) {
        this.bufferedAmount += data.size;
        data.arrayBuffer().then(b => { this.bufferedAmount -= data.size; if (this.readyState === 1) post({ type: 'send', binary: toBase64(b) }, b.byteLength); });
      } else post({ type: 'send', text: String(data) }, String(data).length);
    }

    close(code, reason) {
      if (code !== undefined && code !== 1000 && (code < 3000 || code > 4999)) throw new DOMException('Invalid close code.', 'InvalidAccessError');
      if (this.readyState >= 2) return;
      this.readyState = 2;
      try { this._port.postMessage({ type: 'close', code: code ?? 1000, reason: reason ?? '' }); } catch (e) { this._closed(1006, '', false); }
    }
  }
  globalThis.__browsaNativeWebSocket = NativeWebSocket;
  globalThis.WebSocket = BrowsaWebSocket;
})();
