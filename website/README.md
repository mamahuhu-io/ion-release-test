# Ion website

Independent Astro + TypeScript static site inside the Ion repository. The site uses product copy and platform-specific acquisition links. Local builds retain the indexing guard; deployment and release feeds are managed separately.

## Local development

Use Node.js 22.23.4+ (Astro 7 requires it; `.nvmrc` pins 22.23.4) and pnpm 10.33.0. From this directory:

```sh
pnpm install --frozen-lockfile
pnpm dev
```

Open the Local URL printed by Astro (normally `http://127.0.0.1:4321`). English is at `/`; Chinese is at `/zh`. Legacy `/en` routes redirect to the corresponding English route. The server binds to loopback only. `Ctrl+C` stops it.

```sh
pnpm check
pnpm build
pnpm test
pnpm preview
```

Run check and build **sequentially**, as both synchronize Astro content and generated types. `pnpm test` checks the built output. `pnpm format` formats website files only. Zig and Xcode are not required.

Astro 7 uses its Rust compiler and Vite 8. The site keeps the unified Markdown pipeline (`@astrojs/markdown-remark`) for the two remark plugins, and pins `@astrojs/astro2tsx` 0.1.5 through `pnpm.overrides` so `astro check` resolves a compatible emnapi runtime.

## Routes and content

| Route (prefix `/zh` for Chinese)          | Content                                                             |
| ----------------------------------------- | ------------------------------------------------------------------- |
| `/`                                       | Product introduction with a labeled interface illustration          |
| `/download`                               | Platform requirements, verified distribution links and setup guides |
| `/docs`                                   | Guide index                                                         |
| `/docs/getting-started`                   | Platforms and first connection                                      |
| `/docs/ssh-vault`                         | Credentials, local authentication, backups                          |
| `/docs/remote-files`                      | SFTP, previews, synchronization, limits                             |
| `/docs/sync`                              | Built-in WebDAV, iCloud and removal behavior                        |
| `/docs/release-notes`                     | Release/development index                                           |
| `/docs/release-notes/development-2026-10` | Historical product changes                                          |
| `/privacy`                                | Application privacy and local website notice                        |
| `/support`                                | FAQ and email support                                               |
| `/open-source`                            | Upstream attribution and exact license texts                        |

Content lives in `src/content/` with schema-validated locale, route, and section fields. Translated routes must match. Page links and language switching are standard HTML links; the mobile navigation toggle uses a small script. FAQ uses native `details` elements.

## Evidence and maintenance

| Website content                      | Repository source                                                                                                             |
| ------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------- |
| Product positioning and availability | `../README.md`                                                                                                                |
| Download status and artifact tooling | `../docs/macos-release-script.md`, `../docs/release-supply-chain.md`, `../macos/Sources/Features/Update/UpdateDelegate.swift` |
| Vault guide                          | `../docs/ssh-vault-user-guide.md`                                                                                             |
| SFTP guide                           | `../docs/sftp-browser.md` and linked verification notes                                                                       |
| Privacy and sync                     | `../docs/privacy-policy.md`, `../docs/ios-privacy-policy-en.md`                                                               |
| Open-source notices                  | `../docs/open-source-notices.md`, original license files                                                                      |
| Brand icon                           | `../macos/Assets.xcassets/AppIconImage.imageset/`                                                                             |

The English and Chinese privacy pages are maintained in `src/content/legal/privacy-en.md` and `privacy-zh.md`. Review both alongside `../docs/privacy-policy.md` and the mobile policy whenever data handling changes. Other guides are intentionally user-oriented summaries, not automatic publication of internal engineering documents. The root `docs/` directory is not copied to public assets. Android is a preview
remote SSH client with signed APK build tooling; its download slot stays empty
until a publisher URL and APK identity are verified. An iOS setup guide does not
by itself establish an App Store or TestFlight listing.

Original license texts are copied into `public/licenses`; `pnpm test` checks byte-for-byte agreement with their sources. No external fonts, analytics, cookies, forms, or external image services are used. The terminal illustration contains fictitious hostnames and files and is explicitly labeled as an illustration.

## Before deployment

- Configure each platform independently in `src/data/site.ts`. Empty `downloads` arrays render only setup links. For public downloads, use the verified HTTPS artifact or App Store URL and bilingual labels. Desktop artifacts should include the version and SHA-256. Keep local file paths and internal test URLs out of this configuration.
- Supply actual verified version, build, architectures, minimum OS, immutable artifact URLs, size, SHA-256, and release notes before enabling downloads.
- The app's version-slug and commit/compare release-note routes are not fabricated. Generate pages for the real published versions (including aliases required by `UpdateViewModel.swift`) when connecting release infrastructure.
- No Sparkle feeds are generated or enabled here. Their publishing lifecycle remains separate from the website.
- Review the Chinese policy against the authoritative English policy and fill in the actual hosting/CDN/access-log privacy behavior.
- Remove the local-preview `noindex, nofollow` guard when publishing. Review canonical URLs and social metadata at that point.
- Add independent path-filtered CI only when requested; build output is `website/dist`, separate from the repository's existing `dist/` scripts.

The site can be deployed independently later without making application builds depend on Node.js.

## Color themes

Every page provides a single icon button cycling System → Light → Dark → System (default: System). Monitor, sun, and moon icons represent the current preference; localized tooltip and accessible labels also announce the next choice. The `ion-theme` localStorage key stores only this browser's appearance preference. System mode responds to OS changes, and storage events synchronize open tabs. If storage is blocked, the current page still switches normally.

`src/scripts/theme.js` is inlined synchronously in the document head, applying the saved/system theme and canvas color before the body is parsed. CSS also follows the system when JavaScript is unavailable. Shared tokens cover cards, notices, tables, navigation and footer; Shiki provides paired light/dark code palettes. The terminal illustration intentionally keeps its dark palette.

Run `pnpm test` after building to check theme initialization, persistence, system changes, blocked storage, and cross-tab synchronization, in addition to the existing site checks.

## Extension content

The extension guides describe macOS extension points and custom implementations. Ion includes WebDAV on macOS, Windows, iOS and Android. `/docs/extensions` covers usage; `/docs/custom-extensions` covers development (Chinese versions under `/zh`). Sources: `extensions/text-highlighter/README.md`, `extensions/sync-protocol/README.md`, highlighter protocol v1 and current macOS loader/settings code. The maintained implementations and host code determine current support. No plugin binaries are published by the website.

## Screenshot assets

See the [screenshot checklist](SCREENSHOTS.md) for filenames, dimensions, and capture instructions. The homepage currently uses a labeled HTML/CSS interface illustration. `tools/prototype` renders placeholder PNGs with fictional data into `tools/prototype/renders/` for layout preview only; they are not part of the deployed site. Put captures from the running app in `public/screenshots/` before publishing product screenshots. `public/og-image.png` is a designed share card (not a UI capture) and is wired into the page metadata.

### Language URLs and compatibility

English is the default at `/`, `/docs`, `/privacy`, and other unprefixed page paths. Chinese equivalents live under `/zh`. Switching languages retains the current page. Canonical and hreflang links use the new paths; `x-default` points to English.

Existing `/en` page paths have static redirect pages with a JavaScript redirect that preserves query parameters and fragment identifiers, plus a meta-refresh and clickable fallback. They are not server-side HTTP 301 redirects in this local static build. Old unprefixed Chinese URLs now serve English as requested; redirecting them to Chinese would conflict with the new default routes. Shared images and license files remain at their original unprefixed URLs.

`pnpm test` validates internal page language, bidirectional switches, canonical/hreflang paths, legacy redirect coverage and query/fragment retention.
