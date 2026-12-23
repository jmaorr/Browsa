// Shared bits for the Library's card loops: a Browsa window on a wallpaper, with the real
// sidebar's parts (favourites, sections, rows, Radar's card, Space dots).
const F = (n) => `../../../../public/media/fav/${n}.png`;
const img = (n) => `<img src="${F(n)}">`;
const R = (icon, title, cls = "", id = "") => `<div class="row ${cls}" ${id ? `id="${id}"` : ""}><div class="in">${icon}<span>${title}</span></div></div>`;
const DEV = (c1, c2) => `<span style="width:22px;height:22px;border-radius:6px;background:linear-gradient(135deg,${c1},${c2});flex:none"></span>`;
const CLAUDE = `<svg width="15" height="15" viewBox="0 0 24 24" fill="#fff"><path d="M12 2l1.6 6.2L20 6l-4.4 4.8L22 12l-6.4 1.2L20 18l-6.4-2.2L12 22l-1.6-6.2L4 18l4.4-4.8L2 12l6.4-1.2L4 6l6.4 2.2z"/></svg>`;
const RADAR_ICON = `<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="#5d5a55" stroke-width="2.2" stroke-linecap="round"><circle cx="12" cy="12" r="2"/><path d="M7.8 7.8a6 6 0 000 8.4M16.2 7.8a6 6 0 010 8.4M5 5a10 10 0 000 14M19 5a10 10 0 010 14"/></svg>`;
const POINTER = (fill) => `<svg width="30" height="30" viewBox="0 0 22 30"><path d="M2 2v22l6-6 4 9 4-2-4-9h8z" fill="${fill}" stroke="#fff" stroke-width="1.6" stroke-linejoin="round"/></svg>`;
// The app's own symbols, drawn as lines.
const L = (d, extra = "") => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" ${extra}>${d}</svg>`;
const I = {
  sidebar: L(`<rect x="3" y="5" width="18" height="14" rx="3"/><path d="M9 5v14M5.6 8.5h1M5.6 11.5h1"/>`), back: L(`<path d="M15 5l-7 7 7 7"/>`), forward: L(`<path d="M9 5l7 7-7 7"/>`),
  reload: L(`<path d="M19 12a7 7 0 11-2.5-5.4L19 9M19 4v5h-5"/>`), puzzle: L(`<path d="M4 8h4a2 2 0 114 0h5v4a2 2 0 110 4v3H4z"/>`), lock: L(`<rect x="6" y="11" width="12" height="8" rx="2" fill="currentColor"/><path d="M8.5 11V8.5a3.5 3.5 0 017 0V11"/>`),
  plus: L(`<path d="M12 5v14M5 12h14"/>`), close: L(`<path d="M5 5l14 14M19 5L5 19"/>`), chev: L(`<path d="M9 5l7 7-7 7"/>`),
  sliders: L(`<path d="M4 7h3M11 7h9M4 12h9M17 12h3M4 17h3M11 17h9"/><circle cx="9" cy="7" r="2"/><circle cx="15" cy="12" r="2"/><circle cx="9" cy="17" r="2"/>`), tools: L(`<rect x="3" y="8" width="18" height="11" rx="2.5"/><path d="M9 8V6.5A1.5 1.5 0 0110.5 5h3A1.5 1.5 0 0115 6.5V8M3 13h18M8 12v2.5M16 12v2.5"/>`),
  house: L(`<path d="M4 11l8-7 8 7v8.5h-5.5V14h-5v5.5H4z" fill="currentColor"/>`), case: L(`<rect x="3" y="8" width="18" height="11.5" rx="2.5" fill="currentColor"/><path d="M9 8V6a1.5 1.5 0 011.5-1.5h3A1.5 1.5 0 0115 6v2"/>`),
  agents: L(`<path d="M12 3v3M4 11h3M6 5.5l2 2M18 5.5l-2 2M6 17l2-2"/><path d="M11.5 11l8 3.2-3.5 1.3-1.3 3.5z" fill="currentColor"/>`),
  chat: `<svg viewBox="0 0 24 24" fill="currentColor"><path d="M14 7l1.8 4.7L20.500 13.500l-4.700 1.800L14 20l-1.800-4.700L7.500 13.500l4.700-1.800z"/><path d="M6.500 3l1 2.500L10 6.500l-2.500 1-1 2.500-1-2.500L3 6.500l2.500-1z"/></svg>`,
  notes: L(`<path d="M5 4.500h14A1.500 1.500 0 0120.500 6v9a1.500 1.500 0 01-1.500 1.500h-7L8 20v-3.500H5A1.500 1.500 0 013.500 15V6A1.500 1.500 0 015 4.500zM7.500 9h9M7.500 12h6"/>`), downloads: L(`<circle cx="12" cy="12" r="8.500"/><path d="M12 7.500v8M8.800 12.500l3.200 3.200 3.200-3.200"/>`),
  favorites: L(`<path d="M12 3.500l2.600 5.600 6 .7-4.500 4.100 1.200 6L12 16.900 6.700 19.900l1.200-6L3.400 9.800l6-.7z"/>`), boosts: L(`<path d="M20 4c-4 1-9 6-10.500 9l1.700 1.700C14.500 13 19 8 20 4zM9 14c-3 0-3 4-5.500 5.500 3 .8 7 0 7-3.800"/>`),
  notify: L(`<path d="M12 4.500a5 5 0 00-5 5v3.700L5.200 17h13.600L17 13.200V11M10 20a2.200 2.200 0 004 0"/><circle cx="17" cy="6" r="2.200" fill="currentColor"/>`), radar: L(`<circle cx="12" cy="12" r="1.600" fill="currentColor"/><path d="M8.500 8.500a5 5 0 000 7M15.500 8.500a5 5 0 010 7M5.300 5.500a9.300 9.300 0 000 13M18.700 5.500a9.300 9.300 0 010 13"/>`),
  performance: L(`<circle cx="12" cy="12" r="8.500"/><path d="M12 13l-3-4M7 14h.01M17 14h.01M15.500 9.500h.01"/><circle cx="12" cy="13.500" r="1.300" fill="currentColor"/>`), developer: L(`<path d="M13 9L4.500 18.500l1.800 1.800L15 11M11 6.500C13 4 16.500 4 18.500 5.500l-1.500 2 2.500 2.500-2 2-5.500-5.500z"/>`),
  target: L(`<circle cx="12" cy="12" r="7"/><path d="M12 2.500v5M12 16.500v5M2.500 12h5M16.500 12h5"/>`), search: L(`<circle cx="11" cy="11" r="6"/><path d="M15.500 15.500L20 20"/>`), folder: L(`<path d="M3.500 7A1.500 1.500 0 015 5.500h4.500l2 2H19A1.500 1.500 0 0120.500 9v8.500A1.500 1.500 0 0119 19H5a1.500 1.500 0 01-1.500-1.500z"/>`),
  easel: L(`<path d="M3.500 13C7 5 11 4 9.500 8.500S5.500 17 8 17s6.500-8 7-5.500-3.500 7 0 6.500 3-3 5.500-3"/>`), share: L(`<path d="M12 15V4M8.500 7L12 3.500 15.500 7M8 10.500H6V20h12v-9.500h-2"/>`), note: L(`<rect x="4" y="5" width="16" height="14" rx="2.500"/><path d="M4 8.500h16M8 12h8M8 15h5"/>`),
};
const TOOLS = ["chat", "notes", "downloads", "favorites", "boosts", "notify", "agents", "radar", "performance", "developer"];
// What's in the address bar: a lock and the page's address, then the extensions' puzzle piece.
const address = (text, lead) => `${lead || I.lock}<span class="u">${text}</span>${I.puzzle}`;
const radarCard = (n = 2) => `<div class="tool"><div class="h">${I.radar}Radar<span class="lt">${"<i></i>".repeat(n)}${I.chev}</span></div></div>`;
const NEWTAB = `<div class="gap"></div><div class="row new"><div class="in">${I.plus}<span>New Tab</span></div></div>`;
// The sidebar, top to bottom. "Today" in a body becomes the New Tab row that stands there in the app.
const sidebar = ({ addr = "", favs = ["mail.google.com", "calendar.google.com", "figma.com", "notion.so"], body = "", foot = {}, space = 1 }) => `
  <div class="top"><div class="lights"><i></i><i></i><i></i></div>${I.sidebar}<span class="nav2">${I.back}<span class="off" style="display:flex">${I.forward}</span>${I.reload}</span></div>
  <div class="addr" id="addr">${addr.includes('class="u"') ? addr : address(addr.replace(/<img[^>]*>/, ""))}</div>
  <div class="favs">${favs.map((f) => `<span>${img(f)}</span>`).join("")}</div>
  ${body.replace(/<div class="sect">Pinned<\/div>/, `<div class="gap"></div>`).replace(/<div class="sect">Today<\/div>/, NEWTAB)}
  <div class="foot">${foot.bottom ?? radarCard()}</div>
  <div class="bottom">${I.sliders}<span class="cap2 glass">${[I.house, I.case, I.agents].map((s, i) => s.replace("<svg", `<svg class="${i === space ? "on" : ""}"`)).join("")}</span>${I.tools}</div>`;
// A tool's panel, for a page with the class "split".
const panel = (id, title, inner, buttons = "") => `<div class="pan" id="pan"><div class="ph">${title}${buttons}${I.close}</div><div class="pb">${inner}</div>
  <div class="pf glass">${TOOLS.map((t) => `<span class="${t === id ? "on" : ""}">${I[t]}</span>`).join("")}</div></div>`;

// Films a scene up close, on a backdrop in the feature's colour, so no two cards look alike. Positions are in the
// 1040 × 520 around the window that a card shows. `rest` is [time, x, y, width]: the card's still, drawn by render(-1).
// `stops` are [arrives at, x, y, width of what's in view]; the first is where it starts and where it ends up again.
const camera = (tint, rest, stops) => {
  const stage = document.getElementById("stage"), cam = document.createElement("div");
  cam.style.cssText = "position:absolute;inset:0;transform-origin:0 0";
  for (const e of [...stage.children]) if (!e.classList.contains("wall")) cam.append(e);
  stage.append(cam);
  const wall = stage.querySelector(".wall");
  wall.classList.add("tinted"); wall.style.setProperty("--c", tint);
  const scene = window.render, all = [...stops, [window.TOTAL, ...stops[0].slice(1)]];
  const aim = ([x, y, w]) => { const s = 1040 / w; cam.style.transform = `translate(${800 - s * (280 + x)}px, ${500 - s * (240 + y)}px) scale(${s})`; };
  window.render = (t) => {
    cam.style.transform = "none"; // scenes measure themselves
    if (t < 0) { scene(rest[0]); aim(rest.slice(1)); return; }
    scene(t);
    let [, x, y, w] = all[0];
    for (let i = 1; i < all.length; i++) {
      const [a, ax, ay, aw] = all[i], d = Math.min(0.9, a - all[i - 1][0]), m = eio(ph(t, a - d, d));
      x = mix(x, ax, m); y = mix(y, ay, m); w = Math.exp(mix(Math.log(w), Math.log(aw), m));
    }
    aim([x, y, w]);
  };
};
