// The 1.5 clips' window: every part has a place in each layout, so a clip can move between them. Uses ../../kit and
// library/shared (for the icons). Sizes are the app's points; `aim` decides how large a point is.
const $ = (id) => document.getElementById(id);
const FAV = (n) => `<img src="../../../../public/media/fav/${n}.png">`;
Object.assign(I, {
  plane: `<svg viewBox="0 0 24 24" fill="currentColor"><path transform="rotate(90 12 12)" d="M21 16v-2l-8-5V3.500a1.500 1.500 0 00-3 0V9l-8 5v2l8-2.500V19l-2 1.500V22l3.500-1 3.500 1v-1.500L13 19v-5.500z"/></svg>`,
  right: L(`<rect x="3" y="5" width="18" height="14" rx="3"/><path d="M15 5v14M17.500 8.500h1M17.500 11.500h1"/>`),
  page: L(`<rect x="3.500" y="4.500" width="17" height="15" rx="2.500"/><path d="M3.500 8.500h17M7.500 12h9M7.500 15.500h6"/>`),
  open: L(`<rect x="4" y="11" width="11" height="8.500" rx="2"/><path d="M12.500 11V8a3.700 3.700 0 017.400 0v2.500"/>`),
});
const W = 1040, H = 640, PAGE = { side: [266, 6], float: [266, 6], rail: [62, 45], top: [6, 90] };
const wiki = () => `<div class="wk"><div class="hd">${FAV("wikipedia.org")}Wikipedia<span>Search Wikipedia</span></div><h1>Lofoten</h1><div class="from">From Wikipedia, the free encyclopedia</div>
  <div class="info"><b>Lofoten</b><div class="im"></div><div class="r"><span>Country</span><span>Norway</span></div><div class="r"><span>County</span><span>Nordland</span></div><div class="r"><span>Area</span><span>1,227 km²</span></div></div>
  <p><b>Lofoten</b> is a chain of islands off the north-west coast of <a>Norway</a>, in <a>Nordland</a> county. It lies inside the <a>Arctic Circle</a>.</p>
  <p>The islands are known for steep mountains that rise straight from the sea, sheltered bays, white beaches and small <a>fishing villages</a>.</p>
  <h2>Geography</h2><p>The main islands are joined by bridges and tunnels along one road. The sea keeps winters milder than the latitude suggests, and in summer the sun does not set for several weeks.</p>
  <h2>Getting there</h2><p>Ferries cross from <a>Bodø</a>, and there are small airports on two of the islands.</p>
  <h2>Climate</h2><p>Warm water from the south keeps the harbours free of ice all year. Summers are cool and bright, and the clearest weeks are often in May and June.</p>
  <h2>Fishing</h2><p>Cod come to spawn off the islands each winter, and have been dried on wooden racks along the shore for a thousand years.</p></div>`;
const TABS = [["wikipedia.org", "Lofoten – Wikipedia", 168], ["airbnb.com", "Cabins in Lofoten", 154], ["linear.app", "My issues", 104], ["notion.so", "June trip", 104], ["github.com", "Browsa", 92], ["bonappetit.com", "Slow-roast tomatoes", 164], ["spotify.com", "Focus playlist", 128], ["nytimes.com", "The New York Times", 0]];

// One window. `tabs`: [favicon or icon's HTML, name, width across the top].
class Win {
  constructor(cam, { tabs = TABS, addr = "en.wikipedia.org/wiki/Lofoten", fav = "wikipedia.org", sel = 0, space = 0, page = "" } = {}) {
    this.tabs = tabs; this.space = space;
    const sh = document.createElement("div"); sh.className = "w15sh"; sh.style.cssText = `width:${W}px;height:${H}px`;
    const el = this.el = document.createElement("div"); el.className = "w15"; el.style.cssText = `width:${W}px;height:${H}px`;
    const ic = (k, s, c = "") => `<div class="a ic ${c}" data-k="${k}">${I[s]}</div>`;
    el.innerHTML = `<div class="gr"></div><div class="a lt" style="transform:translate(12px,14px)"><i></i><i></i><i></i></div>
      ${ic("sb", "sidebar")}${ic("bk", "back")}${ic("fw", "forward", "off")}${ic("re", "reload")}${ic("sl", "sliders")}${ic("pn", "right")}
      <div class="a pill addr" data-k="ad"><div class="fly"></div>${FAV(fav)}<span class="u">${addr}</span></div>${ic("pz", "puzzle")}
      <div class="a tab" data-k="nm"><span class="i" style="left:12px;color:#1d1d1f">${I.house}</span><span class="l" style="left:28px;font-weight:600">Personal</span></div>
      <div class="a tab new" data-k="nt"><span class="i">${I.plus}</span><span class="l">New Tab</span></div>
      ${tabs.map(([f, n], i) => `<div class="a tab" data-k="t${i}"><div class="bg" style="opacity:${i === sel ? 1 : 0}"></div><div class="fly"></div><span class="i">${f.startsWith("<") ? f : FAV(f)}</span><span class="l">${n}</span></div>`).join("")}
      <div class="a pill cap3" data-k="sp"></div>${[I.house, I.case, I.plane].map((s, i) => `<div class="a ic" data-k="s${i}">${s}</div>`).join("")}
      <div class="a pg" data-k="pg">${page}</div>
      <div class="a fb" data-k="fb">${ic("", "back")}${ic("", "forward", "off")}${ic("", "reload")}<span style="flex:1;display:flex;justify-content:center;gap:8px;align-items:center;margin-right:66px">${FAV(fav).replace("<img", '<img style="width:16px;height:16px;border-radius:4px"')}${addr}</span></div>`;
    el.querySelectorAll(".fb .ic").forEach((e) => { e.style.cssText = "position:static;margin:0 0 0 12px"; });
    cam.append(sh, el);
    this.k = Object.fromEntries([...el.querySelectorAll("[data-k]")].map((e) => [e.dataset.k, e]));
    this.selected = sel;
  }
  // Where everything is in a layout: [x, y, width, height, opacity, icon's x, name's opacity].
  place(k) {
    const P = {}, side = k === "side" || k === "float", top = k === "top", rail = k === "rail", y0 = k === "side" ? 112 : 70;
    P.sb = top ? [100, 21, 0, 0, 0] : [102, 21, 0, 0, 1];
    P.sl = top ? [104, 21, 0, 0, 1] : rail ? [31, H - 24, 0, 0, 1] : [24, H - 23, 0, 0, 1];
    P.pn = top ? [W - 54, 26, 0, 0, 1] : rail ? [31, H - 58, 0, 0, 1] : [242, H - 23, 0, 0, 1];
    P.bk = k === "side" ? [181, 21, 0, 0, 1] : k === "float" ? [181, 21, 0, 0, 0] : top ? [22, 68, 0, 0, 1] : [134, 21, 0, 0, 1];
    P.fw = [P.bk[0] + 31, P.bk[1], 0, 0, P.bk[4]]; P.re = [P.bk[0] + 61, P.bk[1], 0, 0, P.bk[4]];
    P.ad = k === "side" ? [10, 45, 246, 32, 1] : k === "float" ? [10, 28, 246, 32, 0] : top ? [106, 52, W - 116, 32, 1] : [214, 5, W - 256, 32, 1];
    P.pz = k === "side" ? [240, 61, 0, 0, 1] : k === "float" ? [240, 44, 0, 0, 0] : top ? [W - 24, 26, 0, 0, 1] : [W - 24, 21, 0, 0, 1];
    P.nm = [120, 9, 92, 34, top ? 1 : 0, 12, 1];
    P.nt = side ? [10, y0 - 17, 246, 34, 1, 16, 1] : rail ? [10, 50, 42, 34, 1, 21, 0] : [0, 9, 34, 34, 1, 17, 0];
    let x = 222;
    this.tabs.forEach(([, , w], i) => {
      P["t" + i] = side ? [10, y0 + 19 + 36 * i, 246, 34, 1, 16, 1] : rail ? [10, 88 + 46 * i, 42, 42, 88 + 46 * i > H - 210 ? 0 : 1, 21, 0] : [x, 9, w, 34, w && x + w < W - 110 ? 1 : 0, 16, 1];
      if (top) x += w + 4;
    });
    if (top) P.nt[0] = Math.min(x, W - 116);
    P.sp = rail ? [17, H - 162, 28, 82, 1] : side ? [90, H - 38, 86, 30, 1] : [90, H - 20, 86, 30, 0];
    [0, 1, 2].forEach((i) => { P["s" + i] = rail ? [31, H - 145 + 24 * i, 0, 0, 1] : [109 + 24 * i, side ? H - 23 : H - 5, 0, 0, side ? 1 : 0]; });
    const [px, py] = PAGE[k]; P.pg = [px, py, W - px - 6, H - py - 6, 1];
    P.fb = [266 + (W - 272 - 560) / 2, k === "float" ? 16 : -10, 560, 38, 0];
    return P;
  }
  // Shows a place, or part of the way (`f`: 0 to 1, or a function of a part's name) from one to another.
  show(a, b, f = 0) {
    const at = typeof f === "function" ? f : () => f;
    this.now = {};
    for (const k in a) {
      const m = b ? at(k) : 0, to = (b || a)[k], v = a[k].map((n, i) => mix(n, to[i], m)), far = Math.hypot(a[k][0] - to[0], a[k][1] - to[1]);
      // An icon that ends up somewhere else fades there; the tabs and the address travel.
      if (far > 40 && !/^(t\d|ad|pg)$/.test(k)) { const e = m < 0.5 ? a[k] : to, on = Math.abs(2 * m - 1); this.set(k, [e[0], e[1], e[2], e[3], e[4] * on * on, e[5], e[6]]); continue; }
      this.set(k, v);
      if (/^t\d$/.test(k)) { if (to[4] === 0) this.k[k].style.opacity = 1 - Math.min(1, m * 2.2); if (a[k][4] === 0) this.k[k].style.opacity = Math.max(0, m * 2.2 - 1.2); }
      const fly = this.k[k].querySelector(":scope > .fly"); if (fly) fly.style.opacity = far > 90 ? Math.min(1, Math.sin(Math.PI * m) * 5) : 0;
    }
    [0, 1, 2].forEach((i) => { const e = this.k["s" + i]; e.style.color = i === this.space ? "#1d1d1f" : ""; });
  }
  set(k, v) {
    const e = this.k[k], [x, y, w, h, o, ix, lo] = v; this.now[k] = v;
    e.style.transform = `translate(${x}px,${y}px)`; e.style.opacity = o; if (w || e.classList.contains("tab")) { e.style.width = w + "px"; e.style.height = h + "px"; }
    if (ix !== undefined) { const i = e.querySelector(".i"), l = e.querySelector(".l"); i.style.left = ix + "px"; l.style.left = ix + 18 + "px"; l.style.right = "6px"; l.style.opacity = lo; }
  }
  select(i) { this.tabs.forEach((_, n) => { this.k["t" + n].querySelector(".bg").style.opacity = n === i ? 1 : 0; }); }
}

// The camera: what's in view, by its middle and how many points wide it is. `stops`: [arrives at, x, y, width].
const aim = (x, y, w) => { const s = 1600 / w; $("cam").style.transform = `translate(${800 - s * x}px, ${500 - s * y}px) scale(${s})`; };
const follow = (t, stops, d = 1.1) => {
  let [, x, y, w] = stops[0];
  for (const [a, ax, ay, aw] of stops.slice(1)) { const m = eio(ph(t, a - d, d)); x = mix(x, ax, m); y = mix(y, ay, m); w = Math.exp(mix(Math.log(w), Math.log(aw), m)); }
  aim(x, y, w); return [x, y, w];
};
const LETTER = (c) => `<span class="ltr">${c}</span>`;
const FULL = [520, 320, 1290];
// The pointer, in the window's points. `stops`: [arrives at, x, y, clicks]. It takes `d` seconds to get there.
const point = (t, stops, from, to, d = 0.75) => {
  let [, x, y] = stops[0], o = 0;
  for (let i = 1; i < stops.length; i++) { const [a, ax, ay, , dd = d] = stops[i], m = eio(ph(t, a - dd, dd)); x = mix(x, ax, m); y = mix(y, ay, m); }
  $("ptr").style.transform = `translate(${x - 2}px,${y - 2}px)`;
  for (const [a, cx, cy, c] of stops) if (c && t > a + 0.05 && t < a + 0.5) { const k = ph(t, a + 0.05, 0.45); o = 1 - k; $("ring").style.left = cx + "px"; $("ring").style.top = cy + "px"; $("ring").style.transform = `scale(${0.35 + 0.65 * k})`; }
  $("ring").style.opacity = o; $("ptr").style.opacity = Math.min(ph(t, from, 0.3), 1 - ph(t, to, 0.35));
};
const typed = (t, a, text, rate = 22) => text.slice(0, Math.max(0, Math.floor((t - a) * rate)));
