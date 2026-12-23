# Developer Tools — Test Plan

Test plan for the Browsa Developer Tools suite (Issue #175). Covers all five panel sections across the edge cases called out in the original spec: SPAs, Shadow DOM, iframes, and CORS.

## Test Environment

- **SpikeBrowsa** (debug builds): `tools/spikectl build && tools/spikectl launch`
- **Mock pages**:
  - `http://localhost:47940/` — Northwind Shop (e-commerce, mixed content)
  - `http://localhost:47943/` — Storybook (component library, Shadow DOM)
- **Section override**: `defaults write com.orriginal.browsa.spike developerPanelSection -string "SectionName"` before launch

## 1. SEO Insights

| Test | Steps | Expected |
|------|-------|----------|
| Metadata extraction | Open any page, switch to SEO | Title, description, canonical, robots, OG, Twitter tags all populated |
| Title length warning | Open page with 40-char title | Shows orange warning "(50–60 ideal)" |
| Missing description | Open page with no meta description | Shows "Missing" in red |
| Heading hierarchy | Open page with H1→H3 skip | Heading analysis flags skipped level |
| Duplicate H1 | Open page with two H1s | `hasDuplicateH1` warning shown |
| Missing H1 | Open page with no H1 | `hasMissingH1` warning shown |
| Click-to-highlight | Click any heading in the list | Page scrolls to heading, red outline flashes for 2.5s |
| Image alt coverage | Open page with images missing alt | Red warning icons, count in header |
| Broken link checker | Click "Check Links" in Links section | HEAD requests fire, broken links listed with status codes |
| hreflang | Open multi-region page | Alternates listed, x-default detected |
| JSON-LD validation | Open page with invalid JSON-LD | Error message shown, `valid: false` |
| SPA navigation | Navigate within a React SPA | Panel auto-refreshes on `isLoading` change |

## 2. Design Attributes

| Test | Steps | Expected |
|------|-------|----------|
| Color palette | Switch to Design → Colors | Swatches with HEX, usage counts, source properties |
| Color copy formats | Right-click swatch → copy menu | HEX, RGB, HSL, OKLCH all copy correctly |
| Contrast checker | Enter FG/BG hex values | WCAG AA/AAA badges update live |
| Contrast from page colors | Click "Pick from page colors" | Swatch sets foreground color |
| Typography | Design → Typography | Family, sizes, weights, **line-heights**, **letter-spacing** all listed |
| CSS variables | Design → CSS Variables | All `--*` custom properties listed with values |
| Webfont status | Design → Webfonts | @font-face rules with loaded/not-loaded status |
| Spacing analysis | Design → Spacing | Margin, padding, gap values with counts |
| Shadow DOM | Open Storybook (Shadow DOM) | Colors/typography from shadow roots included |

## 3. Color Picker (Eyedropper)

| Test | Steps | Expected |
|------|-------|----------|
| Start picking | Design → Color Picker → "Start Color Picker" | Transparent overlay appears over page |
| Loupe follows cursor | Move mouse over page | Magnified loupe (8×) follows, crosshair lines visible |
| Pixel coordinates | Move mouse | X,Y coordinates update in loupe |
| Click to pick | Click on any pixel | Color saved to history, hex copied to clipboard |
| Format switching | Change format picker (HEX/RGB/HSL/OKLCH) | Current sample updates, copy uses selected format |
| Session history | Pick 3+ colors | All shown in history grid, click to re-copy |
| Esc to cancel | Press Esc during picking | Overlay dismisses, no color saved |
| Cross-origin iframes | Pick over cross-origin iframe | Note shown: "Cross-origin iframes may not be captured" |
| Retina displays | Pick on Retina Mac | Pixel sampling correct at 2× scale |

## 4. CSS Inspector & Live Tweaker

| Test | Steps | Expected |
|------|-------|----------|
| Hover inspection | Toggle "Hover Inspector", hover elements | Blue overlay follows cursor, label shows selector + dimensions |
| Box model | Hover any element | Margin/border/padding/content nested visualization |
| Color swatches | Hover element with colors | Text, background, border swatches with click-to-copy |
| Typeface card | Hover text element | Family, size, weight, line-height, letter-spacing shown |
| Click-to-pin | Click any element while hovering | Orange pin overlay appears, "Pinned" badge in panel |
| Pinned persists | Move mouse away after pinning | Inspector keeps showing pinned element |
| Unpin | Click pinned element again or click × | Pin removed, returns to hover mode |
| Matched rules | Hover/pin element | CSS rules from stylesheets listed with properties |
| Rule collapse | Click rule header | Properties collapse/expand |
| Live override | Click + next to any property | Override applied to page immediately |
| Override toggle | Toggle override switch | Property enables/disables live |
| Export overrides | Click "Export as CSS" | CSS patch copied to clipboard |
| DOM navigator | Scroll to DOM Navigator | Tree view, click node to highlight on page |
| Attributes tab | Switch to Attributes tab | HTML attributes listed (excluding style) |
| Shadow DOM elements | Inspect element inside shadow root | Selector path includes shadow host |

## 5. Media Gallery & Exporter

| Test | Steps | Expected |
|------|-------|----------|
| Media extraction | Switch to Media section | Grid of all images, SVGs, videos, canvas, backgrounds |
| Filter chips | Click Images/SVG/Video/Other | Grid filters correctly |
| Format badges | Look at grid items | PNG/JPG/SVG/WEBP badges visible |
| File size | Look at grid items | Estimated size shown (from performance entries or data URI length) |
| Scale ratio | Look at grid items with natural > rendered | Orange "2×" etc. badge shown |
| Lightbox preview | Click any media item | Full-size preview in sheet |
| Copy URL | Right-click → Copy URL | URL on clipboard |
| Copy Data URI | Right-click → Copy Data URI | Data URI on clipboard (fetches remote URLs) |
| Download | Right-click → Download | Save panel, file downloads |
| Batch download | Select multiple, click Download (N) | All selected files download |
| SVG → PNG | Right-click SVG → Export as PNG | PNG saved at natural dimensions |
| Canvas → PNG | Right-click canvas → Export as PNG | PNG saved (fails gracefully on tainted canvas) |
| Canvas → WebP | Right-click canvas → Export as WebP | WebP saved |
| CORS images | Gallery on page with cross-origin images | Listed but preview may fail, download still works |
| Highlight on page | Right-click → Highlight on Page | Element outlined on page |

## 6. Responsive Viewer

| Test | Steps | Expected |
|------|-------|----------|
| Device preset | Click iPhone 18 Pro preset | New window opens at 420×912, page loads responsively |
| Multiple presets | Click iPad, then Desktop | Multiple preview windows open side by side |
| Custom size | Enter 500×800, click Open Preview | Window opens at custom size |
| Orientation toggle | Click Portrait/Landscape button | New previews use selected orientation |
| Orientation on open window | Click toggle with previews open | Open windows resize to match |
| Close all | Click "Close All" | All preview windows close |
| Media queries | Open mobile preset on responsive page | Mobile layout applies (breakpoints fire) |
| DPR display | Look at preset cards | DPR shown (e.g. "3.0×") |
| Window title | Look at preview window title | Shows preset name + dimensions |
| Navigation in preview | Click link in preview window | Stays in preview window |

## Edge Cases

| Scenario | Expected Behavior |
|----------|-------------------|
| **SPA (React/Vue/Angular)** | Panel auto-refreshes on `isLoading` change; no stale data |
| **Shadow DOM** | Extraction walks shadow roots; inspector selector includes host |
| **Cross-origin iframes** | Content not accessible; documented in UI notes |
| **Same-origin iframes** | Content accessible via `contentDocument` |
| **CORS images** | Listed in gallery; canvas export fails gracefully; download works |
| **Tainted canvas** | Export shows "tainted canvas" toast, no crash |
| **Large pages (5000+ nodes)** | Sampling kicks in; extraction stays under ~2s |
| **Data URI images** | Size estimated from base64 length; shown in gallery |
| **Page navigation** | Panel clears and refreshes on URL change |
| **Private browsing** | Works identically; no data persisted |

## Known Limitations

- **DPR emulation**: Device preset DPR is shown but not emulated (requires engine-level support)
- **Touch emulation**: Not available (requires engine-level support)
- **User-agent override**: Not applied to preview windows (requires engine-level support)
- **Synchronized scroll**: Not implemented across preview windows
- **Cross-origin iframe inspection**: Blocked by WebKit security model
- **OKLCH display-P3**: Converted to sRGB for display; wide-gamut colors may shift
