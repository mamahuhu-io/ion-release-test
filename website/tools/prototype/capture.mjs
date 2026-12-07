#!/usr/bin/env node
// Renders the prototype scenes with headless Chrome and writes 2x PNGs into
// website/public/screenshots/. Prototype only: the fictional data lives in
// index.html and never ships as site markup.
import { spawn } from "node:child_process";
import { mkdirSync } from "node:fs";
import { writeFile } from "node:fs/promises";
import { fileURLToPath, pathToFileURL } from "node:url";
import { dirname, join } from "node:path";

const here = dirname(fileURLToPath(import.meta.url));
const pageURL = pathToFileURL(join(here, "index.html")).href;
const outDir = join(here, "renders");
mkdirSync(outDir, { recursive: true });

const jobs = [
  {
    id: "workspace-light",
    out: "hero-workspace-light.png",
    w: 1440,
    h: 450,
    dpr: 2,
  },
  {
    id: "workspace-dark",
    out: "hero-workspace-dark.png",
    w: 1440,
    h: 450,
    dpr: 2,
  },
  {
    id: "macos-light",
    out: "platform-macos-light.png",
    w: 1200,
    h: 750,
    dpr: 2,
  },
  {
    id: "windows-dark",
    out: "platform-windows-dark.png",
    w: 1200,
    h: 750,
    dpr: 2,
  },
  { id: "sync-dark", out: "feature-sync-dark.png", w: 1000, h: 625, dpr: 2 },
  { id: "sync-light", out: "guide-sync.png", w: 900, h: 562.5, dpr: 2 },
  {
    id: "addhost",
    out: "guide-first-connection.png",
    w: 900,
    h: 562.5,
    dpr: 2,
  },
  { id: "vault", out: "guide-vault.png", w: 900, h: 562.5, dpr: 2 },
  { id: "files", out: "guide-remote-files.png", w: 900, h: 562.5, dpr: 2 },
  {
    id: "appearance-light",
    out: "guide-appearance.png",
    w: 800,
    h: 500,
    dpr: 2,
  },
  {
    id: "extensions-light",
    out: "guide-extensions.png",
    w: 800,
    h: 500,
    dpr: 2,
  },
];

const chrome =
  process.env.CHROME_PATH ??
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const port = 9400 + Math.floor(Math.random() * 300);

const proc = spawn(
  chrome,
  [
    "--headless=new",
    "--disable-gpu",
    "--hide-scrollbars",
    "--no-sandbox",
    "--allow-file-access-from-files",
    `--remote-debugging-port=${port}`,
    `--user-data-dir=/tmp/ion-prototype-${port}`,
    "about:blank",
  ],
  { stdio: "ignore" },
);

let target;
for (let i = 0; i < 80; i++) {
  await sleep(150);
  try {
    const response = await fetch(
      `http://127.0.0.1:${port}/json/new?${encodeURIComponent("about:blank")}`,
      { method: "PUT" },
    );
    target = await response.json();
    break;
  } catch {
    /* Chrome is still starting. */
  }
}
if (!target) {
  proc.kill();
  throw new Error("Chrome did not expose a debugging target");
}

const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((resolve, reject) => {
  ws.onopen = resolve;
  ws.onerror = reject;
});

let nextId = 1;
const pending = new Map();
const events = new Map();
ws.onmessage = (message) => {
  const payload = JSON.parse(message.data);
  if (payload.id && pending.has(payload.id)) {
    pending.get(payload.id)(payload);
    pending.delete(payload.id);
    return;
  }
  if (!payload.method) return;
  const waiters = events.get(payload.method) ?? [];
  events.set(payload.method, []);
  for (const waiter of waiters) waiter(payload.params);
};
const send = (method, params = {}) =>
  new Promise((resolve, reject) => {
    const id = nextId++;
    pending.set(id, (payload) =>
      payload.error
        ? reject(new Error(`${method}: ${JSON.stringify(payload.error)}`))
        : resolve(payload.result),
    );
    ws.send(JSON.stringify({ id, method, params }));
  });
const once = (event) =>
  new Promise((resolve) => {
    const waiters = events.get(event) ?? [];
    waiters.push(resolve);
    events.set(event, waiters);
  });

await send("Page.enable");
await send("Runtime.enable");

for (const job of jobs) {
  await send("Emulation.setDeviceMetricsOverride", {
    width: job.w,
    height: Math.ceil(job.h),
    deviceScaleFactor: job.dpr,
    mobile: false,
  });
  const loaded = once("Page.loadEventFired");
  const url = `${pageURL}?scene=${encodeURIComponent(job.id)}`;
  await send("Page.navigate", { url });
  await loaded;
  await send("Runtime.evaluate", {
    expression: "document.fonts.ready.then(() => true)",
    awaitPromise: true,
  });
  await sleep(250);
  const shot = await send("Page.captureScreenshot", {
    format: "png",
    captureBeyondViewport: true,
    clip: { x: 0, y: 0, width: job.w, height: job.h, scale: 1 },
  });
  const file = join(outDir, job.out);
  await writeFile(file, Buffer.from(shot.data, "base64"));
  console.log(
    `${job.out}  ${Math.round(job.w * job.dpr)}×${Math.round(job.h * job.dpr)}`,
  );
}

ws.close();
proc.kill();
