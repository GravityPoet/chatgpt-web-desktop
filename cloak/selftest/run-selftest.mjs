#!/usr/bin/env node
// Stealth regression gate. Launches CloakBrowser in throwaway profiles, drives
// probe.html over CDP, and asserts privacy invariants. It can run a single probe
// or a two-profile pair probe for per-seed and storage-isolation checks.

import { spawn } from "node:child_process";
import { createServer } from "node:http";
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const __dir = dirname(fileURLToPath(import.meta.url));
const HOME = process.env.HOME;
const BIN = process.env.CLOAK_BROWSER_BIN || `${HOME}/.cloakbrowser/current/Chromium.app/Contents/MacOS/Chromium`;
const PROBE_PATH = join(__dir, "probe.html");
const EXT_SOURCE = join(dirname(__dir), "extension", "cloak-companion");
const BROWSER_IDENTITY = {
  userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36",
  platform: "MacIntel",
  uaData: {
    brands: [
      { brand: "Google Chrome", version: "149" },
      { brand: "Chromium", version: "149" },
      { brand: "Not)A;Brand", version: "24" },
    ],
    mobile: false,
    platform: "macOS",
  },
};

const LOCAL_PROBE_HOST = "localhost";

const defaults = {
  seed: "24680",
  seedB: "13579",
  tz: "Asia/Tokyo",
  expectTimezone: "",
  expectIp: "",
  proxyServer: "",
  acceptLang: "",
  extraExtensions: [],
  headless: false,
  quiet: false,
  resultFile: join(__dir, "last-result.json"),
  keep: false,
  raw: false,
  pair: false,
  startupTimeoutMs: Number(process.env.CLOAK_SELFTEST_STARTUP_TIMEOUT_MS || 30000),
};

function parseArgs(argv) {
  const o = { ...defaults };
  for (let i = 2; i < argv.length; i += 1) {
    const a = argv[i];
    const next = () => {
      i += 1;
      if (i >= argv.length) throw new Error(`missing value for ${a}`);
      return argv[i];
    };
    switch (a) {
      case "--seed": o.seed = next(); break;
      case "--seed-b": o.seedB = next(); break;
      case "--tz": o.tz = next(); break;
      case "--expect-timezone": o.expectTimezone = next(); break;
      case "--expect-ip": o.expectIp = next(); break;
      case "--proxy-server": o.proxyServer = next(); break;
      case "--accept-lang": o.acceptLang = next(); break;
      case "--extra-extension": o.extraExtensions.push(next()); break;
      case "--headless": o.headless = true; break;
      case "--quiet": o.quiet = true; break;
      case "--result-file": o.resultFile = next(); break;
      case "--no-result-file": o.resultFile = ""; break;
      case "--keep": o.keep = true; break;
      case "--json": o.raw = true; break;
      case "--pair": o.pair = true; break;
      case "--startup-timeout-ms": o.startupTimeoutMs = Number(next()); break;
      default:
        throw new Error(`unknown argument: ${a}`);
    }
  }
  if (!Number.isInteger(o.startupTimeoutMs) || o.startupTimeoutMs < 5000 || o.startupTimeoutMs > 120000) {
    throw new Error("--startup-timeout-ms must be an integer between 5000 and 120000");
  }
  if (!o.expectTimezone) o.expectTimezone = o.tz;
  for (const ext of o.extraExtensions) {
    if (ext.includes(",")) throw new Error(`extension path contains comma: ${ext}`);
    if (!existsSync(join(ext, "manifest.json"))) throw new Error(`extension manifest not found: ${ext}`);
  }
  return o;
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const isPrivateV4 = (ip) =>
  /^10\./.test(ip) || /^192\.168\./.test(ip) || /^169\.254\./.test(ip) ||
  /^172\.(1[6-9]|2\d|3[01])\./.test(ip);
const isLinkLocalV6 = (ip) => /^(fe80|fc|fd)/i.test(ip);
const isErr = (v) => typeof v !== "string" || v === "" || v.startsWith("ERR:");
const falsy = (value) => /^(0|off|false|no)$/i.test(String(value ?? ""));

function startupStderrSummary(text) {
  const lines = String(text || "")
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter(Boolean);
  const classes = new Set();
  for (const line of lines) {
    if (/DevTools listening/i.test(line)) classes.add("devtools-listening");
    if (/sandbox_extension|operation not permitted|permission denied/i.test(line)) classes.add("sandbox-permission");
    if (/display_link|CVDisplayLink/i.test(line)) classes.add("display-link");
    if (/error|failed|fatal|crash/i.test(line)) classes.add("error");
  }
  return {
    classes: [...classes],
    lines: lines.slice(-8).map((line) => line.replace(process.env.HOME || "", "~").slice(0, 300)),
  };
}

function startupDiagnosticOptions(opts) {
  return {
    headless: opts.headless,
    pair: opts.pair,
    startupTimeoutMs: opts.startupTimeoutMs,
    expectTimezone: opts.expectTimezone,
    acceptLangConfigured: Boolean(opts.acceptLang),
    expectIpConfigured: Boolean(opts.expectIp),
  };
}

function companionPageSpoofEnabled() {
  if (Object.prototype.hasOwnProperty.call(process.env, "CLOAK_COMPANION_PAGE_SPOOF")) {
    return !falsy(process.env.CLOAK_COMPANION_PAGE_SPOOF);
  }
  if (Object.prototype.hasOwnProperty.call(process.env, "CLOAK_JS_FINGERPRINT")) {
    return !falsy(process.env.CLOAK_JS_FINGERPRINT);
  }
  return true;
}

function stripCompanionPageScripts(manifestPath) {
  const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
  delete manifest.content_scripts;
  delete manifest.host_permissions;
  delete manifest.background;
  delete manifest.declarative_net_request;
  manifest.permissions = ["storage"];
  writeFileSync(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`);
}

async function startProbeServer() {
  const html = readFileSync(PROBE_PATH);
  const server = createServer((req, res) => {
    res.writeHead(200, {
      "content-type": "text/html; charset=utf-8",
      "cache-control": "no-store",
    });
    res.end(html);
  });
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "localhost", resolve);
  });
  const endpoint = server.address();
  if (!endpoint || typeof endpoint === "string") throw new Error("probe server did not expose a TCP endpoint");
  return {
    url: `http://${LOCAL_PROBE_HOST}:${endpoint.port}/probe.html`,
    close: () => new Promise((resolve) => server.close(resolve)),
  };
}

async function cdp(wsUrl) {
  const ws = new WebSocket(wsUrl);
  await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });
  let id = 0;
  const pending = new Map();
  ws.onmessage = (ev) => {
    const m = JSON.parse(ev.data);
    if (m.id && pending.has(m.id)) {
      pending.get(m.id)(m);
      pending.delete(m.id);
    }
  };
  const send = (method, params = {}) =>
    new Promise((res) => {
      const i = ++id;
      pending.set(i, res);
      ws.send(JSON.stringify({ id: i, method, params }));
    });
  const close = () => new Promise((resolve) => {
    const finish = () => {
      pending.clear();
      resolve();
    };
    try {
      ws.onmessage = null;
      ws.onerror = null;
      if (ws.readyState === WebSocket.CLOSED) {
        finish();
        return;
      }
      const timer = setTimeout(finish, 500);
      ws.onclose = () => {
        clearTimeout(timer);
        finish();
      };
      ws.close();
    } catch (_) {
      finish();
    }
  });
  return { send, close };
}

async function evaluate(send, expression, awaitPromise = true, timeoutMs = 20000) {
  const request = send("Runtime.evaluate", {
    expression,
    awaitPromise,
    returnByValue: true,
  });
  const r = await Promise.race([
    request,
    new Promise((_, reject) => setTimeout(() => reject(new Error("Runtime.evaluate timeout")), timeoutMs)),
  ]);
  if (r.result?.exceptionDetails) {
    throw new Error("evaluate threw: " + JSON.stringify(r.result.exceptionDetails));
  }
  return r.result?.result?.value;
}

const storageReadExpression = `new Promise((resolve) => {
  const key = "cloak_pair_marker";
  let done = false;
  const finish = (value) => { if (!done) { done = true; resolve(value); } };
  const result = {
    cookie: document.cookie || "",
    local: localStorage.getItem(key),
    idb: null
  };
  setTimeout(() => { result.idb = "TIMEOUT"; finish(result); }, 3000);
  let req;
  try { req = indexedDB.open("cloak_pair_db", 1); } catch (e) { result.idb = "ERR:" + e; finish(result); return; }
  req.onerror = () => finish(result);
  req.onupgradeneeded = () => {};
  req.onsuccess = () => {
    const db = req.result;
    if (!db.objectStoreNames.contains("kv")) { db.close(); finish(result); return; }
    const tx = db.transaction("kv", "readonly");
    const get = tx.objectStore("kv").get(key);
    get.onsuccess = () => { result.idb = get.result || null; db.close(); finish(result); };
    get.onerror = () => { db.close(); finish(result); };
  };
})`;

const storageWriteExpression = `new Promise((resolve, reject) => {
  const key = "cloak_pair_marker";
  let done = false;
  const finish = (value) => { if (!done) { done = true; resolve(value); } };
  document.cookie = key + "=A; path=/; SameSite=Lax";
  localStorage.setItem(key, "A");
  setTimeout(() => finish("TIMEOUT"), 3000);
  const req = indexedDB.open("cloak_pair_db", 1);
  req.onerror = () => reject(req.error || new Error("idb open failed"));
  req.onupgradeneeded = () => {
    const db = req.result;
    if (!db.objectStoreNames.contains("kv")) db.createObjectStore("kv");
  };
  req.onsuccess = () => {
    const db = req.result;
    const tx = db.transaction("kv", "readwrite");
    tx.objectStore("kv").put("A", key);
    tx.oncomplete = () => { db.close(); finish(true); };
    tx.onerror = () => { db.close(); reject(tx.error || new Error("idb write failed")); };
  };
})`;

async function runProbe(serverUrl, opts, seed, writeStorage) {
  const dir = mkdtempSync(join(tmpdir(), "cloak-selftest-"));
  const extDir = join(dir, "cloak-companion");
  cpSync(EXT_SOURCE, extDir, { recursive: true });
  writeFileSync(join(extDir, "browser-identity-main.js"), `window.__cloakBrowserIdentity = ${JSON.stringify(BROWSER_IDENTITY)};\n`);
  writeFileSync(join(extDir, "browser-identity-worker.js"), `self.__cloakBrowserIdentity = ${JSON.stringify(BROWSER_IDENTITY)};\n`);
  writeBrowserIdentityHeaderRules(extDir, BROWSER_IDENTITY);
  if (companionPageSpoofEnabled()) {
    writeFileSync(extDir + "/account-seed-main.js", `window.__cloakAccountSeed = ${JSON.stringify(String(seed))};\n`);
  } else {
    writeFileSync(extDir + "/account-seed-main.js", "window.__cloakAccountSeed = \"\";\n");
    stripCompanionPageScripts(join(extDir, "manifest.json"));
  }
  const loadExtensionDirs = [extDir, ...opts.extraExtensions];
  const args = [
    `--user-data-dir=${dir}`,
    `--load-extension=${loadExtensionDirs.join(",")}`,
    `--disable-extensions-except=${loadExtensionDirs.join(",")}`,
    "--remote-debugging-port=0",
    `--fingerprint=${seed}`,
    "--fingerprint-platform=macos",
    `--user-agent=${BROWSER_IDENTITY.userAgent}`,
    "--ignore-gpu-blocklist",
    "--disable-blink-features=AutomationControlled",
    `--fingerprint-timezone=${opts.tz}`,
    "--no-first-run",
    "--no-default-browser-check",
    "--remote-allow-origins=*",
  ];
  if (opts.headless) {
    args.push("--headless=new", "--window-size=1440,900", "--force-device-scale-factor=2");
  }
  if (opts.proxyServer) {
    args.push(`--proxy-server=${opts.proxyServer}`);
  }
  if (opts.acceptLang) {
    const primaryLocale = opts.acceptLang.split(",", 1)[0].trim();
    args.push(`--lang=${primaryLocale}`, `--fingerprint-locale=${primaryLocale}`, `--accept-lang=${opts.acceptLang}`);
  }
  if (opts.expectIp) args.push(`--fingerprint-webrtc-ip=${opts.expectIp}`);
  args.push("about:blank");

  const child = spawn(BIN, args, {
    env: { ...process.env, TZ: opts.tz },
    stdio: ["ignore", "ignore", "pipe"],
    detached: process.platform !== "win32",
  });

  let client;
  let stderr = "";
  child.stderr?.on("data", (chunk) => {
    if (stderr.length < 16000) stderr += String(chunk);
  });
  const startup = {
    label: "browser-startup",
    seed: String(seed),
    userDataProfile: dir.split(/[\\/]/).pop(),
    timeoutMs: opts.startupTimeoutMs,
    startedAt: Date.now(),
    devToolsActivePortSeen: false,
    browserPid: child.pid,
  };
  try {
    let port;
    const deadline = Date.now() + opts.startupTimeoutMs;
    for (let i = 0; i < 1200 && !port && Date.now() < deadline; i += 1) {
      const activePortPath = join(dir, "DevToolsActivePort");
      if (existsSync(activePortPath)) {
        startup.devToolsActivePortSeen = true;
        const candidate = parseInt(readFileSync(activePortPath, "utf8").split("\n")[0], 10);
        if (candidate) port = candidate;
      }
      if (!port) await sleep(100);
    }
    if (!port) {
      const error = new Error("DevToolsActivePort never appeared");
      error.startup = {
        ...startup,
        stage: "devtools-port",
        elapsedMs: Date.now() - startup.startedAt,
        processAlive: child.exitCode === null && child.signalCode === null,
        stderr: startupStderrSummary(stderr),
      };
      throw error;
    }
    const endpointReady = await fetch(`http://${LOCAL_PROBE_HOST}:${port}/json/version`)
      .then((response) => response.ok)
      .catch(() => false);
    if (!endpointReady) {
      const error = new Error("DevTools endpoint never became ready");
      error.startup = {
        ...startup,
        stage: "devtools-endpoint",
        elapsedMs: Date.now() - startup.startedAt,
        processAlive: child.exitCode === null && child.signalCode === null,
        stderr: startupStderrSummary(stderr),
      };
      throw error;
    }
    startup.endpointReady = true;

    let target;
    for (let i = 0; i < 60 && !target; i += 1) {
      const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json().catch(() => []);
      target = list.find((t) => t.type === "page" && (t.url || "").includes("probe.html"))
            || list.find((t) => t.type === "page");
      if (!target) await sleep(150);
    }
    if (!target || !target.webSocketDebuggerUrl) throw new Error("no page target");

    client = await cdp(target.webSocketDebuggerUrl);
    await client.send("Runtime.enable");
    await client.send("Page.enable");
    await client.send("Page.navigate", { url: serverUrl });
    let ready = false;
    for (let i = 0; i < 60; i += 1) {
      const type = await evaluate(client.send, "typeof window.__runProbe", false, 5000);
      if (type === "function") {
        ready = true;
        break;
      }
      await sleep(100);
    }
    if (!ready) throw new Error("probe script did not load");
    if (companionPageSpoofEnabled()) {
      const expectedSeed = JSON.stringify(String(seed));
      for (let i = 0; i < 60; i += 1) {
        const installed = await evaluate(
          client.send,
          `window.__cloakFingerprintInstalled === true && String(window.__cloakAccountSeed || "") === ${expectedSeed}`,
          false,
          5000
        );
        if (installed === true) break;
        await sleep(100);
      }
    }
    await evaluate(client.send, "window.__runProbe()", false, 5000);
    let probe = null;
    for (let i = 0; i < 25; i += 1) {
      probe = await evaluate(client.send, "window.__PROBE || null", false, 5000);
      if (probe && (probe.probe_done || probe.probe_error)) break;
      await sleep(1000);
    }
    if (!probe) throw new Error("probe returned nothing");
    const storageBefore = await evaluate(client.send, storageReadExpression);
    if (writeStorage) await evaluate(client.send, storageWriteExpression);
    return { seed, probe, storageBefore, startup: { ...startup, stage: "probe-complete", elapsedMs: Date.now() - startup.startedAt } };
  } finally {
    try { await client?.close(); } catch (_) {}
    if (!opts.keep) {
      if (process.platform !== "win32" && child.pid && child.exitCode === null && child.signalCode === null) {
        try { process.kill(-child.pid, "SIGKILL"); } catch (_) {}
      }
      try { child.kill("SIGKILL"); } catch (_) {}
      await Promise.race([
        new Promise((resolve) => child.once("exit", resolve)),
        sleep(1000),
      ]);
      try { rmSync(dir, { recursive: true, force: true }); } catch (_) {}
    }
  }
}

function writeBrowserIdentityHeaderRules(extDir, identity) {
  const rulesDir = join(extDir, "rules");
  mkdirSync(rulesDir, { recursive: true });
  writeFileSync(
    join(rulesDir, "browser-identity-headers.json"),
    `${JSON.stringify(browserIdentityHeaderRules(identity), null, 2)}\n`,
  );
}

function browserIdentityHeaderRules(identity) {
  if (!identity?.userAgent) return [];
  const uaData = identity.uaData || {};
  const headers = [
    { header: "User-Agent", operation: "set", value: identity.userAgent },
  ];
  const brands = formatHeaderBrands(uaData.brands);
  const fullVersionList = formatHeaderBrands(uaData.fullVersionList);
  if (brands) headers.push({ header: "Sec-CH-UA", operation: "set", value: brands });
  headers.push({ header: "Sec-CH-UA-Mobile", operation: "set", value: uaData.mobile ? "?1" : "?0" });
  if (uaData.platform) headers.push({ header: "Sec-CH-UA-Platform", operation: "set", value: quoteHeader(uaData.platform) });
  if (fullVersionList) headers.push({ header: "Sec-CH-UA-Full-Version-List", operation: "set", value: fullVersionList });
  if (uaData.uaFullVersion) headers.push({ header: "Sec-CH-UA-Full-Version", operation: "set", value: quoteHeader(uaData.uaFullVersion) });
  if (uaData.platformVersion) headers.push({ header: "Sec-CH-UA-Platform-Version", operation: "set", value: quoteHeader(uaData.platformVersion) });
  if (uaData.architecture) headers.push({ header: "Sec-CH-UA-Arch", operation: "set", value: quoteHeader(uaData.architecture) });
  if (uaData.bitness) headers.push({ header: "Sec-CH-UA-Bitness", operation: "set", value: quoteHeader(uaData.bitness) });
  if (typeof uaData.model === "string") headers.push({ header: "Sec-CH-UA-Model", operation: "set", value: quoteHeader(uaData.model) });
  return [{
    id: 91001,
    priority: 1,
    action: { type: "modifyHeaders", requestHeaders: headers },
    condition: {
      regexFilter: "^https?://",
      resourceTypes: ["main_frame", "sub_frame", "stylesheet", "script", "image", "font", "xmlhttprequest", "media", "other"],
    },
  }];
}

function quoteHeader(value) {
  return `"${String(value).replace(/\\/g, "\\\\").replace(/"/g, "\\\"")}"`;
}

function formatHeaderBrands(brands) {
  if (!Array.isArray(brands)) return "";
  return brands
    .filter((item) => item && typeof item.brand === "string" && typeof item.version === "string")
    .map((item) => `${quoteHeader(item.brand)};v=${quoteHeader(item.version)}`)
    .join(", ");
}

async function runProbeWithRetry(label, serverUrl, opts, seed, writeStorage) {
  const maxAttempts = opts.keep ? 1 : 2;
  let lastError;
  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    try {
      const result = await runProbe(serverUrl, opts, seed, writeStorage);
      // On macOS, Chromium's helper processes can outlive the top-level child
      // briefly after the throwaway profile is closed. Give the next pair
      // probe a bounded cold-start gap rather than racing that teardown.
      if (opts.pair) await sleep(1200);
      return result;
    } catch (error) {
      lastError = error;
      if (error?.startup) error.startup.attempt = attempt;
      if (!String(error?.message || error).includes("DevTools") || attempt === maxAttempts) {
        break;
      }
      if (!opts.quiet) {
        console.error(`warn: ${label} browser debug port did not appear; retrying cold launch (${JSON.stringify(error.startup || {})})`);
      }
      await sleep(500);
    }
  }
  const wrapped = new Error(`${label}: ${lastError?.message || lastError}`);
  if (lastError?.startup) wrapped.startup = lastError.startup;
  throw wrapped;
}

function storageHasMarker(s) {
  if (!s) return false;
  return s.local === "A" || s.idb === "A" || /(?:^|;\s*)cloak_pair_marker=A(?:;|$)/.test(s.cookie || "");
}

function addProbeChecks(checks, label, probe, opts) {
  const hard = (name, pass, got) => checks.push({ name: `${label}: ${name}`, level: "hard", pass, got });

  hard("probe completed without timeout", !probe.probe_error, probe.probe_error || "ok");
  hard("navigator.webdriver is false", probe.webdriver === false, String(probe.webdriver));
  if (companionPageSpoofEnabled()) {
    hard("companion seed hook is installed", probe.cloak?.fingerprintInstalled === true, JSON.stringify(probe.cloak || {}));
  } else {
    hard("companion page spoof is disabled", probe.cloak?.fingerprintInstalled !== true, JSON.stringify(probe.cloak || {}));
  }
  const macUA = /Mac OS X/.test(probe.userAgent || "");
  const macUAVersion = /Mac OS X 10_15_7/.test(probe.userAgent || "");
  const macPlatform = probe.platform === "MacIntel";
  const macCH = !probe.uaData || (probe.uaData.platform === "macOS" && !("platformVersion" in probe.uaData));
  hard(
    "UA / platform / UA-CH are coherent Mac",
    macUA && macUAVersion && macPlatform && macCH,
    `UA mac=${macUA} ua10157=${macUAVersion} platform=${probe.platform} CH=${probe.uaData?.platform ?? "n/a"} ${probe.uaData?.platformVersion ?? "n/a"}`
  );
  hard(
    "headless-like APIs are present",
    probe.headless_apis?.contentIndex === true
      && probe.headless_apis?.contacts === true
      && probe.headless_apis?.downlinkMax === true,
    JSON.stringify(probe.headless_apis || {})
  );

  hard("main timezone follows expected exit", probe.main_tz === opts.expectTimezone, probe.main_tz);
  hard(
    "worker timezone == expected exit",
    probe.worker_tz === opts.expectTimezone && probe.worker_tz === probe.main_tz,
    probe.worker_tz
  );

  if (opts.expectIp) {
    hard("browser public IP matches preflight exit", probe.fetch_ip === opts.expectIp, probe.fetch_ip);
  } else {
    hard("browser public IP fetch succeeded", !isErr(probe.fetch_ip), probe.fetch_ip);
  }

  if (opts.acceptLang) {
    const expected = opts.acceptLang.split(",", 1)[0].toLowerCase();
    const got = ((probe.languages || [])[0] || "").toLowerCase();
    hard("navigator.languages follows Accept-Language", got === expected, JSON.stringify(probe.languages || []));
  }

  const v4 = (probe.webrtc_ips || []).filter((x) => /^[0-9.]+$/.test(x));
  const leak = v4.filter(isPrivateV4).concat((probe.webrtc_ips || []).filter(isLinkLocalV6));
  hard("WebRTC has no private/host IP leak", leak.length === 0, JSON.stringify(probe.webrtc_ips || []));

  const screenOk = probe.screen && probe.screen.width > 0 && probe.screen.height > 0 &&
    probe.screen.devicePixelRatio > 0 && probe.screen.colorDepth >= 24;
  hard("screen/DPR surface is plausible", screenOk, JSON.stringify(probe.screen));
  const macFonts = probe.fonts && (probe.fonts.menlo || probe.fonts.helveticaNeue || probe.fonts.sfPro);
  hard("Mac font surface is plausible", !!macFonts, JSON.stringify(probe.fonts || {}));
  hard("WebGL renderer is coherent Mac/Apple", /Apple/i.test(String(probe.webgl_renderer)), String(probe.webgl_renderer));
  hard("canvas hash present", !isErr(probe.canvas_hash), probe.canvas_hash);
  hard("getImageData hash present", !isErr(probe.image_data_hash), probe.image_data_hash);
  hard("audio hash present", !isErr(probe.audio_hash), probe.audio_hash);
}

function printReport(report) {
  console.log(`\nCloak stealth self-test  (TZ ${report.options.expectTimezone})`);
  console.log("─".repeat(60));
  for (const c of report.checks) {
    const tag = c.pass ? "PASS" : "FAIL";
    console.log(`  ${tag}  ${c.name}\n        → ${c.got}`);
  }
  console.log("─".repeat(60));
  if (report.single) {
    const p = report.single.probe;
    console.log(`  ip      : ${p.fetch_ip}`);
    console.log(`  webgl   : ${p.webgl_vendor} / ${p.webgl_renderer}`);
    console.log(`  canvas  : ${p.canvas_hash}`);
    console.log(`  audio   : ${p.audio_hash}`);
  }
  if (report.pair) {
    console.log(`  A canvas/audio: ${report.pair.a.probe.canvas_hash} / ${report.pair.a.probe.audio_hash}`);
    console.log(`  B canvas/audio: ${report.pair.b.probe.canvas_hash} / ${report.pair.b.probe.audio_hash}`);
  }
  console.log(`  result  : ${report.verdict}  (${report.checks.filter((c) => !c.pass).length} hard)`);
}

function printQuietReport(report) {
  const fails = report.checks.filter((c) => !c.pass);
  if (fails.length === 0) {
    console.log(`Cloak stealth self-test: PASS (${report.checks.length} checks)`);
    return;
  }
  console.log(`Cloak stealth self-test: FAIL (${fails.length} hard)`);
  for (const c of fails) {
    console.log(`FAIL ${c.name}: ${c.got}`);
  }
  if (report.options.resultFile) console.log(`report: ${report.options.resultFile}`);
}

async function main() {
  const opts = parseArgs(process.argv);
  if (!existsSync(BIN)) throw new Error(`binary not found: ${BIN}`);
  const server = await startProbeServer();

  try {
    const checks = [];
    let single = null;
    let pair = null;

    if (opts.pair) {
      const a = await runProbeWithRetry("A", server.url, opts, opts.seed, true);
      const b = await runProbeWithRetry("B", server.url, opts, opts.seedB, false);
      pair = { a, b };
      addProbeChecks(checks, "A", a.probe, opts);
      addProbeChecks(checks, "B", b.probe, opts);
      if (companionPageSpoofEnabled()) {
        checks.push({
          name: "pair: canvas hashes differ by seed",
          level: "hard",
          pass: a.probe.canvas_hash !== b.probe.canvas_hash,
          got: `${a.probe.canvas_hash} vs ${b.probe.canvas_hash}`,
        });
        checks.push({
          name: "pair: getImageData hashes differ by seed",
          level: "hard",
          pass: a.probe.image_data_hash !== b.probe.image_data_hash,
          got: `${a.probe.image_data_hash} vs ${b.probe.image_data_hash}`,
        });
        checks.push({
          name: "pair: audio hashes differ by seed",
          level: "hard",
          pass: a.probe.audio_hash !== b.probe.audio_hash,
          got: `${a.probe.audio_hash} vs ${b.probe.audio_hash}`,
        });
      }
      checks.push({
        name: "pair: localStorage/cookie/IndexedDB are isolated",
        level: "hard",
        pass: !storageHasMarker(b.storageBefore),
        got: JSON.stringify(b.storageBefore),
      });
    } else {
      single = await runProbeWithRetry("single", server.url, opts, opts.seed, false);
      addProbeChecks(checks, "single", single.probe, opts);
    }

    const hardFails = checks.filter((c) => !c.pass);
    const report = {
      ts: Date.now(),
      verdict: hardFails.length === 0 ? "PASS" : "FAIL",
      browser_binary: BIN,
      options: opts,
      single,
      pair,
      checks,
    };

    if (opts.resultFile) {
      try {
        writeFileSync(opts.resultFile, JSON.stringify(report, null, 2));
      } catch (_) {}
    }

    if (opts.raw) console.log(JSON.stringify(report, null, 2));
    else if (opts.quiet) printQuietReport(report);
    else printReport(report);

    process.exitCode = hardFails.length === 0 ? 0 : 1;
  } catch (error) {
    if (error?.startup && opts.resultFile) {
      try {
        writeFileSync(opts.resultFile, JSON.stringify({
          ts: Date.now(),
          verdict: "STARTUP_FAILURE",
          browser_binary: BIN.split(/[\\/]/).pop(),
          options: startupDiagnosticOptions(opts),
          startup: error.startup,
          error: String(error.message || error),
        }, null, 2));
      } catch (_) {}
    }
    throw error;
  } finally {
    await server.close();
  }
}

main().catch((e) => {
  console.error(`SELFTEST ERROR: ${e.message}`);
  process.exit(2);
});
