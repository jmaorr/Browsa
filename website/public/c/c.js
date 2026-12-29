// Shows a collection shared from Browsa. The list is packed in the address after the #, which browsers don't send, so
// this page works it out by itself. It may come from anyone: text goes in as text, and only web addresses become links.
// The format is SharedCollection.swift's.
(async () => {
  const about = document.getElementById("about");
  const web = (u) => { try { const x = new URL(u); return ["http:", "https:"].includes(x.protocol) ? x : null; } catch { return null; } };
  const count = (items) => items.reduce((n, i) => n + (i.u ? 1 : count(i.c ?? [])), 0);
  const list = (items, depth) => {
    const ul = document.createElement("ul");
    for (const item of items.slice(0, 300)) {
      const li = document.createElement("li");
      const url = item.u && web(item.u);
      if (url) {
        const a = document.createElement("a");
        a.href = url.href; a.textContent = String(item.t); a.rel = "noopener noreferrer nofollow"; a.target = "_blank";
        const host = document.createElement("span");
        host.textContent = url.host;
        li.append(a, host);
      } else if (Array.isArray(item.c) && depth < 5) {
        const name = document.createElement("strong");
        name.textContent = String(item.t);
        li.append(name, list(item.c, depth + 1));
      } else continue;
      ul.append(li);
    }
    return ul;
  };
  try {
    const text = location.hash.slice(1);
    if (!text || text.length > 60000) throw 0;
    const bytes = Uint8Array.from(atob(text.replaceAll("-", "+").replaceAll("_", "/")), (c) => c.charCodeAt(0));
    const json = await new Response(new Blob([bytes]).stream().pipeThrough(new DecompressionStream("deflate-raw"))).text();
    if (json.length > 2000000) throw 0;
    const made = JSON.parse(json);
    const n = count(made.i);
    document.getElementById("name").textContent = String(made.n || "Shared collection");
    about.textContent = n === 1 ? "1 page" : `${n} pages`;
    document.getElementById("list").append(list(made.i, 0));
  } catch {
    about.textContent = "This link isn't complete. Ask for it again.";
  }
})();
addEventListener("hashchange", () => location.reload());
