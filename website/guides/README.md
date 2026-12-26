# Guides and how-tos

One Markdown file per page. `scripts/build-guides.mjs` turns this folder into `/guides/` and `../how-to/` into
`/how-to/`, lists them all on `/guides/`, and writes the sitemap. Wrangler runs it before every dev and deploy; run it by hand to look at the pages first.

The file name is the address: `leaving-arc.md` is `/guides/leaving-arc/`. Don't rename one that's live without
adding a redirect in `src/index.js`.

| Field | What it's for |
|---|---|
| `title` | The heading, and the title in search results. Say what the reader wants to do |
| `description` | Under the title in search results. 165 characters at most |
| `answer` | The first paragraph: the short answer, true on its own |
| `date`, `updated` | `YYYY-MM-DD`. Set `updated` when the facts change |
| `order` | Place in the list |
| `video`, `poster`, `alt` | A clip from `public/`, optional |
| `topic` | How-tos only, and needed: the group it's listed under. The groups are `TOPICS` in the script |
| `draft: true` | Leaves it out |

The body takes headings (`##`, `###`), paragraphs, lists, tables, code blocks, bold, italic, code and links. Questions
under a `## Questions` heading, each a `###`, are also given to search engines as questions and answers.

A **guide** answers a bigger question. A **how-to** is one task, in steps, under `## On Mac` and
`## On iPhone and iPad`. Those headings make steady links for the apps to point at, such as
`https://browsa.app/how-to/pin-a-tab/#on-mac`. If a feature is missing on one, say so.

Every claim about the app should match `docs/features.md`. When a feature changes, change its guide too.
