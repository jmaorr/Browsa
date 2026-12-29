// Browsa: runs before an unpacked extension's manifest content scripts, in both isolated and MAIN
// worlds. Keep this separate from extension-compat.js: content scripts must not receive its native
// bridges or background API patches. Scripts injected later into the same world inherit these globals.
(() => {
  // WebKit finds the listeners in a page through these two globals, as it does in the background (see
  // extension-compat.js). Proton Pass swaps both for a Proxy once its script has loaded, and after that no
  // tabs.sendMessage reached it: a login picked in its pop-up was sent to the page and never filled in.
  // So WebKit's own stay. `chrome` may still be replaced by an object that works like it; `browser`, which
  // WebKit looks at first, never is. In the MAIN world the page's own globals have no runtime.id: left alone.
  const carries = (v) => { try { return !!(v && v.runtime && v.runtime.id); } catch (e) { return false; } };
  for (const key of ['chrome', 'browser']) {
    const d = Object.getOwnPropertyDescriptor(globalThis, key);
    if (!d || !d.configurable || !carries(globalThis[key])) continue;
    let value = globalThis[key];
    try {
      Object.defineProperty(globalThis, key, { configurable: true, enumerable: d.enumerable,
        get: () => value, set: (v) => { if (key === 'chrome' && carries(v)) value = v; } });
    } catch (e) {}
  }
  // WebKit took requestIdleCallback back out (bug 287681). Proton Pass awaits it before detecting
  // login fields, so without this prelude detection rejects and no inline autofill control appears.
  if (typeof globalThis.requestIdleCallback === 'function') return;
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
  globalThis.cancelIdleCallback = (id) => {
    const handle = idle.get(id);
    if (handle !== undefined) { idle.delete(id); clearTimeout(handle); }
  };
})();
