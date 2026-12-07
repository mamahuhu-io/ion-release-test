import { readFileSync } from "node:fs";
import vm from "node:vm";
import test from "node:test";
import assert from "node:assert/strict";
const source = readFileSync(
  new URL("../src/scripts/theme.js", import.meta.url),
  "utf8",
);
function boot({ saved = null, dark = false, blocked = false } = {}) {
  const root = { dataset: {}, style: {} };
  const documentEvents = {},
    windowEvents = {},
    mediaEvents = {},
    controlEvents = {};
  const control = {
    dataset: { locale: "en" },
    attributes: {},
    setAttribute(name, value) {
      this.attributes[name] = value;
    },
    addEventListener: (n, cb) => (controlEvents[n] = cb),
  };
  const media = {
    matches: dark,
    addEventListener: (n, cb) => (mediaEvents[n] = cb),
  };
  let ready = false,
    stored = saved;
  const context = {
    document: {
      documentElement: root,
      querySelector: (selector) =>
        selector.startsWith("meta")
          ? { setAttribute() {} }
          : ready
            ? control
            : null,
      addEventListener: (n, cb) => (documentEvents[n] = cb),
    },
    window: {
      matchMedia: () => media,
      addEventListener: (n, cb) => (windowEvents[n] = cb),
    },
    localStorage: {
      getItem() {
        if (blocked) throw Error("blocked");
        return stored;
      },
      setItem(_k, v) {
        if (blocked) throw Error("blocked");
        stored = v;
      },
    },
  };
  vm.runInNewContext(source, context);
  return {
    root,
    control,
    get saved() {
      return stored;
    },
    ready() {
      ready = true;
      documentEvents.DOMContentLoaded();
    },
    choose(value) {
      for (let i = 0; i < 3 && root.dataset.themePreference !== value; i++)
        controlEvents.click();
    },
    system(dark) {
      media.matches = dark;
      mediaEvents.change();
    },
    storage(value) {
      windowEvents.storage({ key: "ion-theme", newValue: value });
    },
  };
}
test("first paint resolves system before body or selector exists", () => {
  for (const dark of [false, true]) {
    const a = boot({ dark });
    assert.equal(a.root.dataset.theme, dark ? "dark" : "light");
    assert.equal(a.root.style.colorScheme, dark ? "dark" : "light");
    assert.equal(a.root.dataset.themePreference, "system");
  }
});
test("saved choices win on first paint and survive a new document", () => {
  for (const saved of ["light", "dark"]) {
    const a = boot({ saved, dark: saved === "light" });
    assert.equal(a.root.dataset.theme, saved);
    a.ready();
    assert.ok(
      a.control.attributes["aria-label"].startsWith(
        `Current: ${saved === "light" ? "Light" : "Dark"};`,
      ),
    );
    a.system(true);
    a.system(false);
    assert.equal(a.root.dataset.theme, saved);
  }
});
test("manual choice persists; system mode resumes live changes", () => {
  const a = boot();
  a.ready();
  a.choose("dark");
  assert.equal(a.saved, "dark");
  assert.equal(boot({ saved: a.saved }).root.dataset.theme, "dark");
  a.choose("system");
  a.system(true);
  assert.equal(a.root.dataset.theme, "dark");
  a.system(false);
  assert.equal(a.root.dataset.theme, "light");
  assert.equal(a.saved, "system");
});
test("invalid or blocked storage falls back safely; selection still works", () => {
  assert.equal(
    boot({ saved: "invalid", dark: true }).root.dataset.theme,
    "dark",
  );
  const a = boot({ blocked: true });
  a.ready();
  a.choose("dark");
  assert.equal(a.root.dataset.theme, "dark");
});
test("cross-tab preference changes and removal synchronize controls", () => {
  const a = boot();
  a.ready();
  a.storage("dark");
  assert.match(
    a.control.attributes["aria-label"],
    /Current: Dark; switch to System/,
  );
  assert.equal(a.root.dataset.theme, "dark");
  a.storage(null);
  assert.match(
    a.control.attributes["aria-label"],
    /Current: System; switch to Light/,
  );
  assert.equal(a.root.dataset.theme, "light");
});
