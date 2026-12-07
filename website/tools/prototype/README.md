# Screenshot prototype

Local-only HTML prototype used to prepare the first batch of website screenshots.
It is not an Astro page: nothing here is imported by the site build.

- `index.html` — high-fidelity app scenes (workspace, settings, dialogs) with
  fictional hosts, files, and account names. Light and dark variants live in
  the same file; each scene has a fixed CSS size.
- `og.html` — 1200 × 630 share card, rendered to `public/og-image.png`.
- `capture.mjs` — renders each scene in headless Chrome at 2x and writes PNGs to
  `renders/`.

```sh
cd website
node tools/prototype/capture.mjs
```

The `renders/` directory is intentionally outside `public/`, is git-ignored,
and is regenerated on demand, so placeholder images never ship with the site.
Copy only approved, final captures into `public/screenshots/`.

These are **prototype renders**, not captures of the shipping macOS/iOS app.
Replace them with real captures (same filenames and sizes) when available.
Never add real hostnames, usernames, keys, or tokens.
