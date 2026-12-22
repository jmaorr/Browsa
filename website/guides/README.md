# Guides

One Markdown file per guide. `scripts/build-guides.mjs` turns them into `/guides/`, one page each, and writes the
sitemap. Wrangler runs it before every dev and deploy; run it by hand to look at the pages first.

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
| `draft: true` | Leaves it out |

The body takes headings (`##`, `###`), paragraphs, lists, tables, code blocks, bold, italic, code and links. Questions
under a `## Questions` heading, each a `###`, are also given to search engines as questions and answers.

Every claim about the app should match `docs/features.md`. When a feature changes, change its guide too.
