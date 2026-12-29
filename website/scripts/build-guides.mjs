#!/usr/bin/env node
// Builds the guides (public/guides/) from guides/*.md, the how-tos (public/how-to/) from how-to/*.md,
// one Markdown file each, and the sitemap. The page at /guides/ lists both.
// Wrangler runs it before every `wrangler dev` and `wrangler deploy` (see wrangler.jsonc):
//
//   node scripts/build-guides.mjs            # the pages as they will ship
//   node scripts/build-guides.mjs --drafts   # with drafts, for a local look
//
// No dependencies. The front matter is `key: value` lines and the body is a small Markdown subset:
// headings, paragraphs, lists, tables, ``` code, *italic*, **bold**, `code` and [links](url).
// See guides/README.md.

import { readFileSync, readdirSync, writeFileSync, mkdirSync, existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const publicDir = join(root, "public");
const SITE = "https://browsa.app";
// The how-tos' groups, in the order the page shows them.
const TOPICS = ["Tabs", "Favourites and pinned tabs", "Spaces", "Pages", "Calls", "Tools and extensions", "Privacy", "Set up"];
const withDrafts = process.argv.includes("--drafts");

const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
const curly = (s) => s.replace(/(\w)'(\w)/g, "$1’$2").replace(/(^|[\s(])"/g, "$1“").replace(/"/g, "”");

// Code is taken out first, so nothing inside it is read as Markdown or given curly quotes.
function inline(text) {
  const codes = [];
  const held = text.replace(/`([^`]+)`/g, (_, c) => `\u0000${codes.push(c) - 1}\u0000`);
  return esc(curly(held))
    .replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>")
    .replace(/\*([^*]+)\*/g, "<em>$1</em>")
    .replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_, label, href) => `<a href="${href}">${label}</a>`)
    .replace(/\u0000(\d+)\u0000/g, (_, i) => `<code>${esc(codes[i])}</code>`);
}
const plain = (text) => curly(text).replace(/\[([^\]]+)\]\([^)\s]+\)/g, "$1").replace(/[`*]/g, "");
const slugify = (s) => plain(s).toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");

function blocks(body) {
  const lines = body.split("\n");
  const out = [];
  for (let i = 0; i < lines.length;) {
    const line = lines[i];
    if (!line.trim()) { i++; continue; }
    if (line.startsWith("```")) {
      const code = [];
      for (i++; i < lines.length && !lines[i].startsWith("```"); i++) code.push(lines[i]);
      i++;
      out.push({ type: "code", text: code.join("\n") });
      continue;
    }
    const heading = line.match(/^(##|###) (.+)$/);
    if (heading) { out.push({ type: heading[1] === "##" ? "h2" : "h3", text: heading[2] }); i++; continue; }
    const run = (test) => { const got = []; while (i < lines.length && test(lines[i])) got.push(lines[i++]); return got; };
    if (line.startsWith("- ")) { out.push({ type: "ul", items: run((l) => l.startsWith("- ")).map((l) => l.slice(2)) }); continue; }
    if (/^\d+\. /.test(line)) { out.push({ type: "ol", items: run((l) => /^\d+\. /.test(l)).map((l) => l.replace(/^\d+\. /, "")) }); continue; }
    if (line.startsWith("|")) {
      const rows = run((l) => l.startsWith("|")).map((l) => l.replace(/^\||\|$/g, "").split("|").map((c) => c.trim()));
      out.push({ type: "table", head: rows[0], rows: rows.slice(2) });
      continue;
    }
    out.push({ type: "p", text: run((l) => l.trim() && !/^(##|- |\d+\. |\||```)/.test(l)).join(" ") });
  }
  return out;
}

const render = (b) => {
  switch (b.type) {
    case "h2": case "h3": return `<${b.type} id="${slugify(b.text)}">${inline(b.text)}</${b.type}>`;
    case "ul": case "ol": return `<${b.type}>${b.items.map((t) => `<li>${inline(t)}</li>`).join("")}</${b.type}>`;
    case "code": return `<pre tabindex="0"><code>${esc(b.text)}</code></pre>`;
    case "table": return `<div class="table" tabindex="0"><table><thead><tr>${b.head.map((c) => `<th scope="col">${inline(c)}</th>`).join("")}</tr></thead><tbody>${b.rows.map((r) => `<tr>${r.map((c, i) => i ? `<td>${inline(c)}</td>` : `<th scope="row">${inline(c)}</th>`).join("")}</tr>`).join("")}</tbody></table></div>`;
    default: return `<p>${inline(b.text)}</p>`;
  }
};

// `section` is the folder and the first part of the address: guides or how-to.
function parse(section, file) {
  const raw = readFileSync(join(root, section, file), "utf8").replace(/\r\n/g, "\n");
  const m = raw.match(/^---\n([\s\S]*?)\n---\n?([\s\S]*)$/);
  if (!m) throw new Error(`${file}: needs front matter between --- lines`);
  const meta = {};
  for (const line of m[1].split("\n")) {
    if (!line.trim() || line.trim().startsWith("#")) continue;
    const kv = line.match(/^([a-z]+):\s*(.*)$/);
    if (!kv) throw new Error(`${file}: can't read "${line}"`);
    meta[kv[1]] = kv[2].trim();
  }
  for (const key of ["title", "description", "answer", "date"]) if (!meta[key]) throw new Error(`${file}: needs ${key}:`);
  for (const key of ["date", "updated"]) if (meta[key] && !/^\d{4}-\d{2}-\d{2}$/.test(meta[key])) throw new Error(`${file}: ${key}: is YYYY-MM-DD`);
  if (meta.description.length > 165) throw new Error(`${file}: description is ${meta.description.length} characters; search results cut it at about 160`);
  for (const key of ["video", "poster"]) if (meta[key] && !existsSync(join(publicDir, meta[key]))) throw new Error(`${file}: ${meta[key]} isn't in public/`);
  if (meta.video && !(meta.alt && meta.poster)) throw new Error(`${file}: a clip needs poster: and alt:`);
  if (section === "how-to" && !TOPICS.includes(meta.topic)) throw new Error(`${file}: topic: is one of ${TOPICS.join(", ")}`);
  return { ...meta, section, updated: meta.updated ?? meta.date, draft: meta.draft === "true", slug: file.replace(/\.md$/, ""), blocks: blocks(m[2]) };
}

// The questions under "## Questions", each a ### heading and the paragraphs below it.
function questions(g) {
  const start = g.blocks.findIndex((b) => b.type === "h2" && b.text === "Questions");
  const found = [];
  for (const b of start < 0 ? [] : g.blocks.slice(start + 1)) {
    if (b.type === "h2") break;
    if (b.type === "h3") found.push({ q: plain(b.text), a: [] });
    else if (found.length && b.type === "p") found.at(-1).a.push(plain(b.text));
  }
  return found;
}

const path = (g) => `/${g.section}/${g.slug}/`;
const url = (g) => SITE + path(g);
const formatDate = (d) => new Date(`${d}T12:00:00Z`).toLocaleDateString("en-GB", { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" });

function structuredData(g) {
  const graph = [
    {
      "@type": "Article", headline: plain(g.title), description: plain(g.description), datePublished: g.date, dateModified: g.updated,
      mainEntityOfPage: url(g), inLanguage: "en-AU",
      image: `${SITE}${g.poster ?? "/media/browsa-mac.webp"}`,
      author: { "@type": "Person", name: "Joshua Orr", url: "https://orriginal.me" },
      publisher: { "@type": "Organization", name: "Browsa", url: `${SITE}/`, logo: `${SITE}/favicon.png` },
    },
    {
      "@type": "BreadcrumbList", itemListElement: [
        { "@type": "ListItem", position: 1, name: "Guides", item: `${SITE}/guides/` },
        ...(g.topic ? [{ "@type": "ListItem", position: 2, name: g.topic, item: `${SITE}/guides/#${slugify(g.topic)}` }] : []),
        { "@type": "ListItem", position: g.topic ? 3 : 2, name: plain(g.title), item: url(g) },
      ],
    },
  ];
  const asked = questions(g);
  if (asked.length) graph.push({ "@type": "FAQPage", mainEntity: asked.map(({ q, a }) => ({ "@type": "Question", name: q, acceptedAnswer: { "@type": "Answer", text: a.join(" ") } })) });
  return jsonLd({ "@context": "https://schema.org", "@graph": graph });
}
// Data, not a script to run, so the site's CSP leaves it alone. "<" is escaped so no text can close the tag.
const jsonLd = (data) => `<script type="application/ld+json">${JSON.stringify(data).replace(/</g, "\\u003c")}</script>`;

function page({ title, description, path, image, type, head, main, script }) {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>${esc(title)}</title>
<meta name="description" content="${esc(description)}">
<meta name="color-scheme" content="light dark">
<meta name="theme-color" media="(prefers-color-scheme: light)" content="#f5f4f1">
<meta name="theme-color" media="(prefers-color-scheme: dark)" content="#121211">
<link rel="canonical" href="${SITE}${path}">
<meta property="og:type" content="${type}">
<meta property="og:site_name" content="Browsa">
<meta property="og:title" content="${esc(title)}">
<meta property="og:description" content="${esc(description)}">
<meta property="og:url" content="${SITE}${path}">
<meta property="og:image" content="${SITE}${image}">
<meta name="twitter:card" content="summary_large_image">
<link rel="icon" href="/favicon.png">
<link rel="stylesheet" href="/styles.css">
${script ? `<script type="module" src="${script}"></script>\n` : ""}${head}
</head>
<!-- Built by scripts/build-guides.mjs from guides/*.md. Edit those, not this file. -->
<body>
<a class="skip" href="#main">Skip to the guide</a>
<header class="bar">
  <a class="brand" href="/"><img src="/media/orb.webp" alt="" width="26" height="26">Browsa</a>
  <nav aria-label="Main">
    <a href="/">iPhone</a>
    <a href="/mac/">Mac</a>
    <a href="/whats-new/">What’s New</a>
    <a class="nav-guides" href="/guides/" aria-current="page">Guides</a>
    <a href="/download/">Download</a>
    <a class="nav-gh" href="https://github.com/jmaorr/Browsa">GitHub</a>
  </nav>
</header>

${main}

<footer class="foot">
  <span class="brand"><img src="/media/orb.webp" alt="" width="20" height="20">Browsa</span>
  <span>Made by <a href="https://orriginal.me">Joshua Orr</a></span>
  <a href="/whats-new/">What’s New</a>
  <a href="/guides/">Guides</a>
  <a href="/privacy/">Privacy</a>
  <a href="/support/">Support</a>
  <a href="https://github.com/jmaorr/Browsa">GitHub</a>
  <a href="mailto:hello@orriginal.me">Contact</a>
</footer>
</body>
</html>
`;
}

const load = (section) => readdirSync(join(root, section)).filter((f) => f.endsWith(".md") && !f.startsWith("_") && f !== "README.md")
  .map((f) => parse(section, f)).filter((g) => withDrafts || !g.draft)
  .sort((a, b) => Number(a.order ?? 999) - Number(b.order ?? 999) || a.slug.localeCompare(b.slug));
const guides = load("guides");
const howTos = load("how-to");
const topics = TOPICS.map((name) => ({ name, items: howTos.filter((h) => h.topic === name) })).filter((t) => t.items.length);

const clip = (g) => g.video ? `
  <div class="wn-media"><img src="${esc(g.poster)}" alt="" aria-hidden="true"><video muted loop autoplay playsinline preload="metadata" data-loop poster="${esc(g.poster)}" aria-label="${esc(g.alt)}"><source src="${esc(g.video)}" type="video/mp4"></video></div>` : "";

function guidePage(g) {
  const isHowTo = g.section === "how-to";
  // The rest of a how-to's topic, or the next three guides in the list, going round, so every page is linked from others.
  const at = guides.indexOf(g);
  const more = isHowTo ? topics.find((t) => t.name === g.topic).items.filter((o) => o !== g)
    : [1, 2, 3].map((n) => guides[(at + n) % guides.length]).filter((o, i, all) => o !== g && all.indexOf(o) === i);
  const dated = `<time datetime="${g.updated}">${formatDate(g.updated)}</time>`;
  return page({
    title: `${plain(g.title)} | Browsa`, description: plain(g.description), path: path(g), image: g.poster ?? "/media/browsa-mac.webp",
    type: "article", script: g.video ? "/whats-new.js" : "", head: structuredData(g),
    main: `<main class="policy guide" id="main">
  <p class="crumb"><a href="/guides/">Guides</a>${isHowTo ? ` › <a href="/guides/#${slugify(g.topic)}">${esc(g.topic)}</a>` : ""}</p>
  <h1>${inline(g.title)}</h1>
  <p class="updated">${isHowTo ? `Checked ${dated}` : `By Joshua Orr · ${g.updated === g.date ? "" : "Updated "}${dated}`}</p>
  <p class="lead">${inline(g.answer)}</p>${clip(g)}
  ${g.blocks.map(render).join("\n  ")}
  ${isHowTo ? `<p class="guide-help">Still stuck? <a href="/support/">Get help</a>, or ask on <a href="https://www.reddit.com/r/Browsa/">r/Browsa</a>.</p>` : `<aside class="guide-get">
    <p><strong>Browsa is free and open source.</strong> For Macs on macOS 26 or later, and for iPhone and iPad.</p>
    <p><a class="button" href="/download/">Download Browsa</a></p>
  </aside>`}
  <nav class="guide-more" aria-labelledby="more">
    <h2 id="more">${isHowTo ? `More on ${esc(g.topic === "Set up" ? "setting up" : g.topic.toLowerCase().replace("spaces", "Spaces"))}` : "More guides"}</h2>
    <ul>${more.map((o) => `<li><a href="${path(o)}">${inline(o.title)}</a></li>`).join("")}</ul>
  </nav>
</main>`,
  });
}

const write = (file, text) => { mkdirSync(dirname(file), { recursive: true }); writeFileSync(file, text); };
for (const g of [...guides, ...howTos]) write(join(publicDir, g.section, g.slug, "index.html"), guidePage(g));

// Words for the search box to look through that the title leaves out.
const words = (g) => esc(plain([g.description, g.answer, ...g.blocks.filter((b) => b.type === "h2").map((b) => b.text)].join(" ")).toLowerCase());
write(join(publicDir, "guides", "index.html"), page({
  title: "Guides and how-tos | Browsa", path: "/guides/", image: "/media/browsa-mac.webp", type: "website", script: "/guides.js",
  description: "How to do things in Browsa on Mac, iPhone and iPad: tabs, favourites, Spaces, privacy and setup, plus longer guides to moving from Arc, calls and sync.",
  head: jsonLd({ "@context": "https://schema.org", "@type": "ItemList", itemListElement: [...guides, ...howTos].map((g, i) => ({ "@type": "ListItem", position: i + 1, url: url(g), name: plain(g.title) })) }),
  main: `<main class="policy guide guide-home" id="main">
  <h1>Guides</h1>
  <p class="lead">How to do things in Browsa on Mac, iPhone and iPad.</p>
  <div class="guide-search" hidden>
    <label for="find">Search the guides</label>
    <input id="find" type="search" placeholder="Pin a tab, private, downloads…" autocomplete="off">
    <p role="status" id="found"></p>
  </div>
  ${topics.map((t) => `<section class="how-topic" data-group>
    <h2 id="${slugify(t.name)}">${esc(t.name)}</h2>
    <ul>${t.items.map((h) => `<li data-words="${words(h)}"><a href="${path(h)}">${inline(h.title)}</a></li>`).join("")}</ul>
  </section>`).join("\n  ")}
  <section class="guide-long" data-group>
    <h2 id="in-depth">In depth</h2>
    <ul class="guide-list">${guides.map((g) => `
      <li data-words="${words(g)}"><h3><a href="${path(g)}">${inline(g.title)}</a></h3><p>${inline(g.description)}</p></li>`).join("")}
    </ul>
  </section>
</main>`,
}));

// The sitemap: the pages worth finding, and every guide. What's New takes its newest entry's date.
const newest = readdirSync(join(root, "whats-new")).map((f) => f.match(/^\d{4}-\d{2}-\d{2}/)?.[0]).filter(Boolean).sort().at(-1);
const pages = [
  { path: "/" }, { path: "/mac/" }, { path: "/download/" }, { path: "/whats-new/", date: newest },
  { path: "/guides/", date: [...guides, ...howTos].map((g) => g.updated).sort().at(-1) },
  ...[...guides, ...howTos].map((g) => ({ path: path(g), date: g.updated })),
  { path: "/mac/developers/" }, { path: "/support/" }, { path: "/privacy/" },
];
write(join(publicDir, "sitemap.xml"), `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${pages.map((p) => `  <url><loc>${SITE}${p.path}</loc>${p.date ? `<lastmod>${p.date}</lastmod>` : ""}</url>`).join("\n")}
</urlset>
`);
console.log(`Guides: ${guides.length} guides and ${howTos.length} how-tos published → public/guides/, public/how-to/ and public/sitemap.xml`);
