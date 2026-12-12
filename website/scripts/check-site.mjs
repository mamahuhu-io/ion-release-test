import assert from "node:assert/strict";
import { runInNewContext } from "node:vm";
import { readdir, readFile, stat } from "node:fs/promises";
import { join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { platforms } from "../src/data/site.ts";

const root = fileURLToPath(new URL("../dist/", import.meta.url));
const walk = async (dir) =>
  (
    await Promise.all(
      (await readdir(dir, { withFileTypes: true })).map((e) =>
        e.isDirectory() ? walk(join(dir, e.name)) : [join(dir, e.name)],
      ),
    )
  ).flat();
const files = await walk(root);
const htmlFiles = files.filter((f) => f.endsWith(".html"));
const exists = async (p) => {
  try {
    return (await stat(p)).isFile();
  } catch {
    return false;
  }
};
const resolvePage = async (pathname) => {
  const path = join(root, decodeURIComponent(pathname));
  for (const candidate of [path, join(path, "index.html")])
    if (await exists(candidate)) return candidate;
};
const attrs = (tag) =>
  Object.fromEntries(
    [...tag.matchAll(/([\w-]+)="([^"]*)"/g)].map((m) => [m[1], m[2]]),
  );
const tags = (html, name) =>
  [...html.matchAll(new RegExp(`<${name}\\b[^>]*>`, "g"))].map((m) =>
    attrs(m[0]),
  );
let checked = 0;
let localePages = 0;
let redirects = 0;
for (const file of htmlFiles) {
  const html = await readFile(file, "utf8");
  if (relative(root, file).startsWith("en/")) {
    const destination =
      "/" +
      relative(root, file)
        .replace(/^en\//, "")
        .replace(/index\.html$/, "")
        .replace(/\/$/, "");
    assert.ok(
      await resolvePage(destination),
      `Missing redirect destination ${destination}`,
    );
    assert.ok(
      html.includes('http-equiv="refresh"') &&
        html.includes(`url=${destination}`),
      "Legacy English route redirects",
    );
    const canonical = tags(html, "link").find((a) => a.rel === "canonical");
    assert.equal(
      new URL(canonical.href).pathname,
      destination,
      "Redirect canonical target",
    );
    assert.equal(
      tags(html, "a")[0]?.href,
      destination,
      "Redirect fallback link",
    );
    const script = [...html.matchAll(/<script[^>]*>([\s\S]*?)<\/script>/g)]
      .map((m) => m[1])
      .join("\n");
    for (const [search, hash] of [
      ["", ""],
      ["?source=old&value=%E4%B8%AD", "#features"],
      ["?q=a%26b", "#%E5%90%8C%E6%AD%A5"],
    ]) {
      let result;
      runInNewContext(script, {
        window: {
          location: {
            search,
            hash,
            replace: (value) => {
              result = value;
            },
          },
        },
      });
      assert.equal(
        result,
        destination + search + hash,
        "Legacy redirect retains query and hash",
      );
    }
    redirects++;
    continue;
  }
  const themeScript = html.indexOf('const key = "ion-theme"');
  assert.ok(
    themeScript > 0 && themeScript < html.indexOf("</head>"),
    "Theme initialization must be inline in the head",
  );
  assert.ok(
    themeScript < html.indexOf('rel="stylesheet"'),
    "Theme initialization must precede render-blocking styles",
  );
  assert.ok(
    html.includes("data-theme-toggle"),
    "Every page must have the theme control",
  );
  const route = "/" + relative(root, file).replace(/index\.html$/, "");
  assert.equal(
    (html.match(/<h1(?:\s|>)/g) ?? []).length,
    1,
    `${route}: exactly one page title`,
  );
  assert.match(
    html,
    /name="description" content="[^"]+"/,
    `${route}: description`,
  );
  assert.match(
    html,
    /name="robots" content="noindex, nofollow"/,
    `${route}: local-only indexing guard`,
  );
  assert.match(
    html,
    /<html lang="(?:en|zh-Hans)"/,
    `${route}: document language`,
  );
  for (const [, attribute, value] of html.matchAll(/\b(href|src)="([^"]+)"/g)) {
    if (/^(https?:|mailto:|data:)/.test(value)) continue;
    assert.notEqual(value, "#", `${route}: placeholder link`);
    const url = new URL(value, `https://local.test${route}`);
    const target = await resolvePage(url.pathname);
    assert.ok(target, `${route}: missing ${attribute} target ${value}`);
    if (url.hash && target.endsWith(".html")) {
      const targetHtml = await readFile(target, "utf8");
      const id = decodeURIComponent(url.hash.slice(1));
      assert.ok(
        targetHtml.includes(`id="${id}"`),
        `${route}: missing anchor ${value}`,
      );
    }
    checked++;
  }
  if (file.endsWith("404.html")) continue;
  assert.ok(
    html.includes(
      `<html lang="${route.startsWith("/zh/") ? "zh-Hans" : "en"}"`,
    ),
    `${route}: locale matches URL`,
  );
  const path = route.replace(/\/$/, "") || "/";
  const counterpart =
    path === "/zh"
      ? "/"
      : path.startsWith("/zh/")
        ? path.slice(3)
        : "/zh" + (path === "/" ? "" : path);
  assert.ok(
    await resolvePage(counterpart),
    `${route}: missing translation ${counterpart}`,
  );
  const links = tags(html, "a");
  const switches = links.filter((a) =>
    a.class?.split(/\s+/).includes("language"),
  );
  assert.equal(switches.length, 1, `${route}: one language switch`);
  assert.equal(
    switches[0].href,
    counterpart,
    `${route}: switch preserves page`,
  );
  assert.equal(
    switches[0].lang,
    path.startsWith("/zh") ? "en" : "zh-Hans",
    `${route}: switch language label`,
  );
  const seo = tags(html, "link");
  const canonical = seo.find((a) => a.rel === "canonical");
  assert.equal(new URL(canonical.href).pathname, path, `${route}: canonical`);
  const englishPath =
    path === "/zh" ? "/" : path.startsWith("/zh/") ? path.slice(3) : path;
  const chinesePath = englishPath === "/" ? "/zh" : "/zh" + englishPath;
  for (const [language, expected] of [
    ["en", englishPath],
    ["zh-Hans", chinesePath],
    ["x-default", englishPath],
  ]) {
    const alternate = seo.find((a) => a.hreflang === language);
    assert.ok(alternate, `${route}: missing alternate ${language}`);
    assert.equal(
      new URL(alternate.href).pathname,
      expected,
      `${route}: alternate ${language}`,
    );
  }
  for (const link of links) {
    if (
      !link.href ||
      /^(mailto:|data:)/.test(link.href) ||
      link === switches[0]
    )
      continue;
    const targetURL = new URL(link.href, canonical.href);
    if (targetURL.origin !== new URL(canonical.href).origin) continue;
    const target = await resolvePage(targetURL.pathname);
    assert.ok(target, `${route}: internal link missing ${link.href}`);
    if (!target.endsWith(".html")) continue;
    assert.ok(
      !/^\/en(?:\/|$)/.test(targetURL.pathname),
      `${route}: obsolete English link ${link.href}`,
    );
    const targetHTML = await readFile(target, "utf8");
    assert.ok(
      targetHTML.includes(
        `<html lang="${path.startsWith("/zh") ? "zh-Hans" : "en"}"`,
      ),
      `${route}: internal link changes language ${link.href}`,
    );
  }
  const legacy = await resolvePage(
    "/en" + (englishPath === "/" ? "" : englishPath),
  );
  assert.ok(legacy, `${route}: missing legacy English redirect`);
  localePages++;
}
const policy = await readFile(join(root, "zh/privacy/index.html"), "utf8");
assert.ok(
  policy.includes("SFTP 文件服务") && policy.includes("自动更新"),
  "Chinese policy translation must be rendered",
);
const englishPolicy = await readFile(join(root, "privacy/index.html"), "utf8");
assert.ok(
  englishPolicy.includes("Android") &&
    englishPolicy.includes("Keystore") &&
    policy.includes("Android") &&
    policy.includes("Keystore"),
  "Both privacy languages must cover Android credential storage",
);
for (const prefix of ["", "zh/"]) {
  const home = await readFile(join(root, prefix, "index.html"), "utf8");
  const download = await readFile(
    join(root, prefix, "download/index.html"),
    "utf8",
  );
  const buttons = tags(download, "a")
    .filter((link) => "data-platform-download" in link)
    .map((link) => link.href);
  assert.deepEqual(
    buttons,
    platforms.flatMap((platform) =>
      platform.downloads.map((entry) => entry.url),
    ),
    `${prefix}download: render only configured platform downloads`,
  );
  for (const platform of platforms) {
    assert.ok(home.includes(`href="/${prefix}download#${platform.id}"`));
    assert.ok(download.includes(`id="${platform.id}"`));
    assert.ok(
      download.includes(
        `href="/${prefix}docs/getting-started#${platform.guide}"`,
      ),
    );
  }
  assert.doesNotMatch(
    home + download,
    /尚未公开发行|本地联测|Development preview|not publicly released/i,
    "Product and download pages must use public-facing copy",
  );
}
for (const [source, output] of [
  ["../LICENSE", "licenses/ghostty-MIT.txt"],
  ["../vendor/nerd-fonts/LICENSE", "licenses/nerd-fonts.txt"],
  ["../pkg/afl++/LICENSE", "licenses/afl-MIT.txt"],
  ["../licenses/sparkle/LICENSE", "licenses/sparkle.txt"],
  ["../licenses/libxml2/Copyright", "licenses/libxml2.txt"],
  ["../macos/Sources/App/iOS/MobileSSH-Licenses.txt", "licenses/ios-ssh.txt"],
  ["../src/font/res/OFL.txt", "licenses/font-OFL.txt"],
  ["../src/font/res/MIT.txt", "licenses/font-MIT.txt"],
  ["../src/font/res/BSD-2-Clause.txt", "licenses/font-BSD.txt"],
  ["../windows/third-party/libssh2-COPYING.txt", "licenses/libssh2.txt"],
  ["../windows/third-party/OpenSSL-LICENSE.txt", "licenses/openssl.txt"],
  [
    "../windows/Ion.Platform/Resources/THEMES-LICENSE.txt",
    "licenses/themes.txt",
  ],
  [
    "../extensions/text-highlighter/licenses/SwiftHighlight.LICENSE",
    "licenses/swifthighlight.txt",
  ],
]) {
  assert.equal(
    await readFile(new URL(source, new URL("../", import.meta.url)), "utf8"),
    await readFile(join(root, output), "utf8"),
    `License mismatch: ${output}`,
  );
}
console.log(
  `Verified ${htmlFiles.length} HTML pages, ${checked} local links/assets, ${localePages} localized pages, ${redirects} legacy redirects, language switches and SEO, canonical policy, release availability, and original licenses.`,
);
