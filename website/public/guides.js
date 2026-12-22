// Guides: the search box. It filters the list that's already on the page, so nothing typed goes anywhere.
// Without this script the box stays hidden and the whole list shows.
const box = document.querySelector(".guide-search");
const input = document.querySelector("#find");
const found = document.querySelector("#found");
const items = [...document.querySelectorAll("[data-words]")].map((el) => ({
  el, title: el.querySelector("a").textContent.toLowerCase(), words: el.dataset.words,
}));
const groups = [...document.querySelectorAll("[data-group]")];
box.hidden = false;

// What people call things in other browsers.
const ALSO = { incognito: "private", bookmark: "favourite", bookmarks: "favourite", favorite: "favourite", favorites: "favourite", color: "colour", group: "folder", groups: "folders", undo: "reopen", screengrab: "screenshot", hotkey: "shortcut", hotkeys: "shortcuts", adblock: "ad blocking", pip: "picture in picture" };

function filter() {
  const terms = input.value.toLowerCase().trim().split(/\s+/).filter(Boolean);
  let count = 0;
  for (const { el, title, words } of items) {
    // From the start of a word, so "arc" finds Arc and archive but not search.
    const text = ` ${`${title} ${words}`.replace(/[^\p{L}\p{N}]+/gu, " ")}`;
    const match = terms.every((t) => text.includes(` ${t}`) || (ALSO[t] && text.includes(` ${ALSO[t]}`)));
    el.hidden = !match;
    if (match) count++;
  }
  for (const g of groups) g.hidden = !g.querySelector("[data-words]:not([hidden])");
  found.textContent = !terms.length ? "" : count ? `${count} ${count === 1 ? "guide" : "guides"}` : "Nothing matches that. Try another word, or ask on r/Browsa.";
}
input.addEventListener("input", filter);
filter();
