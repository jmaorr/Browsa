// Browsa: runs before an unpacked extension's manifest content scripts, in both isolated and MAIN
// worlds. Keep this separate from extension-compat.js: content scripts must not receive its native
// bridges or background API patches. Scripts injected later into the same world inherit these globals.
(() => {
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
