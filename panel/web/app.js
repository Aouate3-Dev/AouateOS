"use strict";
// AouateOS panel front end. No frameworks, no inline scripts; all text goes
// in through textContent so nothing from the server is ever parsed as HTML.

const $app = document.getElementById("app");
let csrf = "", me = "", hostName = "", timer = null, page = "";
let elevOn = false, elevUntil = 0; /* seconds since epoch; 0 = not elevated */

/* ---------- helpers ---------- */
function h(tag, attrs, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v === false || v == null) continue;
    if (k === "class") el.className = v;
    else if (k.startsWith("on")) el.addEventListener(k.slice(2), v);
    else if (k === "html") throw new Error("no raw html");
    else el.setAttribute(k, v === true ? "" : v);
  }
  for (const kid of kids.flat()) {
    if (kid == null || kid === false) continue;
    el.append(kid.nodeType ? kid : document.createTextNode(String(kid)));
  }
  return el;
}
const svgNS = "http://www.w3.org/2000/svg";
function svg(tag, attrs, ...kids) {
  const el = document.createElementNS(svgNS, tag);
  for (const [k, v] of Object.entries(attrs || {})) el.setAttribute(k, v);
  kids.forEach(k => el.append(k));
  return el;
}
// Job output with web links made clickable (for example a Tailscale sign-in link).
function appendLinked(el, text) {
  const re = /https:\/\/[^\s<>"']+/g;
  let last = 0, m;
  while ((m = re.exec(text))) {
    el.append(document.createTextNode(text.slice(last, m.index)));
    const a = document.createElement("a");
    a.href = m[0]; a.textContent = m[0]; a.target = "_blank"; a.rel = "noopener noreferrer";
    el.append(a);
    last = m.index + m[0].length;
  }
  el.append(document.createTextNode(text.slice(last)));
}

function icon(path) {
  const s = svg("svg", { viewBox: "0 0 24 24" });
  (path || "").split("|").forEach(d => s.append(svg("path", { d })));
  return s;
}
const ICONS = {
  notifications: "M6 8a6 6 0 0112 0c0 7 3 9 3 9H3s3-2 3-9|M10.3 21a1.9 1.9 0 003.4 0",
  settings: "M12 8a4 4 0 100 8 4 4 0 000-8z|M12 2v3|M12 19v3|M2 12h3|M19 12h3|M5 5l2 2|M17 17l2 2|M19 5l-2 2|M7 17l-2 2",
  history: "M3 3v18h18|M7 15l4-5 3 3 5-7",
  dashboard: "M3 3h7v9H3z|M14 3h7v5h-7z|M14 12h7v9h-7z|M3 16h7v5H3z",
  storage: "M3 12h18|M5 4h14l2 8v7a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1v-7z|M7 16h.01|M11 16h.01",
  shares: "M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z",
  vms: "M4 4h16v12H4z|M8 20h8|M12 16v4",
  containers: "M21 8l-9-5-9 5v8l9 5 9-5z|M3 8l9 5 9-5|M12 13v8",
  tools: "M14.7 6.3a4 4 0 0 0-5.4 5.4L3 18l3 3 6.3-6.3a4 4 0 0 0 5.4-5.4l-2.5 2.5-2.2-.5-.5-2.2z",
  network: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18z|M3 12h18|M12 3c2.5 2.7 3.8 5.7 3.8 9s-1.3 6.3-3.8 9c-2.5-2.7-3.8-5.7-3.8-9s1.3-6.3 3.8-9z",
  names: "M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1|M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1",
  fm: "M3 6a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z|M12 17v-6|M9 13l3-3 3 3",
  files: "M3 6a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z|M3 10h18",
  links: "M12 3v12|M7 8l5-5 5 5|M5 15v4a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-4",
  remote: "M12 3l8 3v6c0 4.5-3.4 8-8 9-4.6-1-8-4.5-8-9V6z|M12 8v4|M12 15h.01",
  ups: "M13 2L4 14h7l-1 8 9-12h-7z",
  wol: "M12 3v9|M6.4 6.4a8 8 0 1 0 11.2 0",
  schedule: "M12 7v5l3 2|M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18z",
  terminal: "M4 5h16v14H4z|M7 9l3 3-3 3|M12 15h5",
  screen: "M3 4h18v12H3z|M8 20h8|M12 16v4",
  security: "M12 3l8 3v6c0 4.5-3.4 8-8 9-4.6-1-8-4.5-8-9V6z|M9 12l2 2 4-4",
  snapshots: "M12 8v5l3 2|M3.5 12a8.5 8.5 0 1 0 2.5-6|M3 4v4h4",
  streaming: "M5 12a7 7 0 0 1 14 0|M8.5 12a3.5 3.5 0 0 1 7 0|M12 12h.01|M4 20h16",
  apps: "M4 4h7v7H4z|M13 4h7v7h-7z|M4 13h7v7H4z|M16.5 13v7|M13 16.5h7",
  services: "M22 12h-4l-3 9L9 3l-3 9H2",
  firewall: "M12 3l8 3v6c0 5-3.5 8-8 9-4.5-1-8-4-8-9V6z|M9 12l2 2 4-4",
  sources: "M21 8l-9-5-9 5v8l9 5 9-5z|M3 8l9 5 9-5|M12 13v8",
  kernel: "M7 7h10v10H7z|M10 10h4v4h-4z|M9 3v4|M15 3v4|M9 17v4|M15 17v4|M3 9h4|M3 15h4|M17 9h4|M17 15h4",
  updates: "M21 12a9 9 0 0 1-15.5 6.2|M3 12A9 9 0 0 1 18.5 5.8|M18 2v4h-4|M6 22v-4h4",
  backups: "M3 4h18v4H3z|M5 8v12h14V8|M10 12h4",
  cbackups: "M3 5h18v11H3z|M8 20h8|M12 16v4",
  logs: "M14 3H6a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V9z|M14 3v6h6|M8 13h8|M8 17h8",
  power: "M12 3v9|M6.4 6.4a8 8 0 1 0 11.2 0",
  menu: "M4 6h16|M4 12h16|M4 18h16",
};

function bytes(n) {
  if (n == null) return "–";
  const u = ["B", "KB", "MB", "GB", "TB", "PB"]; let i = 0;
  while (n >= 1024 && i < u.length - 1) { n /= 1024; i++; }
  return (n >= 100 || i === 0 ? Math.round(n) : n.toFixed(1)) + " " + u[i];
}
function dur(s) {
  const d = Math.floor(s / 86400), hr = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60);
  return d ? `${d}d ${hr}h` : hr ? `${hr}h ${m}m` : `${m}m`;
}
const rate = n => bytes(n) + "/s";

async function api(path, body) {
  const opt = { headers: {} };
  if (body !== undefined) {
    opt.method = "POST"; opt.headers["Content-Type"] = "application/json";
    opt.headers["X-CSRF-Token"] = csrf; opt.body = JSON.stringify(body);
  }
  const r = await fetch(path, opt);
  let data = {};
  try { data = await r.json(); } catch (e) { /* empty body */ }
  if (r.status === 401 && path !== "/api/login" && path !== "/api/elevate") { showLogin(); throw new Error("Signed out"); }
  if (r.status === 403 && data.elevate && !api.retrying) {
    /* signed in but not elevated: ask for the password, then repeat the request once */
    if (await askElevate()) { api.retrying = true; try { return await api(path, body); } finally { api.retrying = false; } }
    throw new Error("Cancelled: password not confirmed");
  }
  if (!r.ok) throw new Error(data.error || `Request failed (${r.status})`);
  return data;
}

/* Elevation: changing things needs the password again for a short while. */
const elevated = () => !elevOn || elevUntil * 1000 > Date.now();
let elevAsk = null;
function askElevate() {
  if (elevAsk) return elevAsk;
  elevAsk = new Promise(resolve => {
    const pw = h("input", { type: "password", autocomplete: "current-password", placeholder: "Your password" });
    const code = h("input", { inputmode: "numeric", autocomplete: "one-time-code", placeholder: "6-digit code", style: "display:none;margin-top:8px" });
    const err = h("p", { class: "muted", style: "color:var(--bad,#c33);min-height:1.2em" });
    let done = false;
    const finish = v => { if (!done) { done = true; elevAsk = null; resolve(v); } };
    const go = async () => {
      err.textContent = "";
      try {
        const r = await api("/api/elevate", { password: pw.value, code: code.value });
        if (r.need2fa) { code.style.display = ""; code.focus(); err.textContent = "Enter your authenticator code."; return false; }
        elevUntil = r.until; updateElevBadge(); finish(true); return true;
      } catch (e) { err.textContent = e.message; pw.select(); return false; }
    };
    pw.addEventListener("keydown", e => { if (e.key === "Enter") { e.preventDefault(); go().then(ok => { if (ok) m.close(); }); } });
    code.addEventListener("keydown", e => { if (e.key === "Enter") { e.preventDefault(); go().then(ok => { if (ok) m.close(); }); } });
    const m = modal("Confirm it's you", h("div", null,
      h("p", { class: "muted" }, "Enter your password to make changes. This stays unlocked for ten minutes of activity, and you can lock it again any time."), pw, code, err),
      [{ label: "Cancel", fn: () => { finish(false); } },
       { label: "Unlock", primary: true, close: false, fn: async c => { if (await go()) c(); return false; } }]);
    m.veil.addEventListener("remove", () => finish(false));
    new MutationObserver((_, o) => { if (!document.body.contains(m.veil)) { o.disconnect(); finish(false); } }).observe(document.body, { childList: true });
  });
  return elevAsk;
}
/* for WebSockets and pop-ups, which can't be retried: make sure we're unlocked first */
async function ensureElevated() {
  if (elevated()) return true;
  return askElevate();
}
function updateElevBadge() {
  const b = document.getElementById("elevbadge"); if (!b) return;
  if (!elevOn) { b.style.display = "none"; return; }
  b.style.display = "";
  const left = elevUntil * 1000 - Date.now();
  if (left > 0) {
    b.className = "sm badge warn"; b.title = "Click to lock again";
    b.textContent = "Unlocked " + Math.max(1, Math.ceil(left / 60000)) + "m";
  } else { b.className = "sm badge"; b.title = "Click to unlock for changes"; b.textContent = "Locked"; }
}
async function elevClick() {
  if (elevated()) { await act(() => api("/api/elevate/drop", {})); elevUntil = 0; updateElevBadge(); toast("Locked"); }
  else await askElevate();
}
setInterval(updateElevBadge, 15000);

function toast(msg, bad) {
  let box = document.querySelector(".toasts");
  if (!box) { box = h("div", { class: "toasts" }); document.body.append(box); }
  const t = h("div", { class: "toast" + (bad ? " err" : "") }, msg);
  box.append(t); setTimeout(() => t.remove(), bad ? 7000 : 3500);
}
async function act(fn, ok) {
  try { const r = await fn(); if (ok) toast(ok); return r; }
  catch (e) { toast(e.message, true); }
}

function modal(title, body, buttons, wide) {
  const close = () => veil.remove();
  const foot = h("div", { class: "foot" }, (buttons || [{ label: "Close" }]).map(b =>
    h("button", { class: b.primary ? "primary" : b.danger ? "danger" : "", onclick: async () => {
      if (b.fn) { const keep = await b.fn(close); if (keep === false) return; }
      if (b.fn === undefined || b.close !== false) close();
    } }, b.label)));
  const veil = h("div", { class: "veil", onmousedown: e => { if (e.target === veil) close(); } },
    h("div", { class: "modal" + (wide ? " wide" : ""), role: "dialog", "aria-label": title }, h("h2", null, title), body, foot));
  document.body.append(veil);
  const first = veil.querySelector("input,select"); if (first) first.focus();
  return { close, veil };
}
function confirmBox(title, text, label, fn, danger) {
  modal(title, h("p", { class: "muted" }, text), [{ label: "Cancel" }, { label, danger, primary: !danger, fn }]);
}

/* run a background job and stream its output */
function jobModal(jobId, title, onDone) {
  const pre = h("pre", { class: "log" }, "Starting…\n");
  const status = h("span", { class: "badge warn" }, "Running");
  const m = modal(title, h("div", null, h("div", { class: "row sp", style: "margin-bottom:10px" }, status), pre), [{ label: "Close" }], true);
  let from = 0, stop = false;
  m.veil.addEventListener("remove", () => { stop = true; });
  (async function poll() {
    while (!stop && document.body.contains(m.veil)) {
      try {
        const j = await api(`/api/jobs/${jobId}?from=${from}`);
        if (j.output) { if (from === 0) pre.textContent = ""; appendLinked(pre, j.output); pre.scrollTop = pre.scrollHeight; }
        from = j.next;
        if (j.done) {
          status.className = "badge " + (j.rc === 0 ? "ok" : "bad"); status.textContent = j.rc === 0 ? "Finished" : "Failed";
          if (onDone) onDone(j.rc === 0);
          return;
        }
      } catch (e) { pre.append(document.createTextNode("\n" + e.message)); return; }
      await new Promise(r => setTimeout(r, 1000));
    }
  })();
}
async function startJob(path, body, title, onDone) {
  const r = await act(() => api(path, body));
  if (r && r.job) jobModal(r.job, title, onDone);
}

function badge(text, kind) { return h("span", { class: "badge " + (kind || "") }, text); }
function table(heads, rows, empty) {
  if (!rows.length) return h("div", { class: "empty" }, empty || "Nothing here yet.");
  return h("div", { class: "scroll" }, h("table", null,
    h("thead", null, h("tr", null, heads.map(x => h("th", null, x)))),
    h("tbody", null, rows)));
}
// Replace an element's children, skipping null/false so a conditional
// part doesn't render as the text "null".
function put(el, ...kids) { el.replaceChildren(...kids.flat().filter(k => k != null && k !== false)); }
function field(label, input) { return h("div", null, h("label", null, label), input); }

function spark(values, color) {
  const W = 200, H = 42, s = svg("svg", { class: "spark", viewBox: `0 0 ${W} ${H}`, preserveAspectRatio: "none" });
  if (!values || values.length < 2) return s;
  const max = Math.max(...values, 1) * 1.1, step = W / (values.length - 1);
  const pts = values.map((v, i) => `${(i * step).toFixed(1)},${(H - v / max * (H - 4) - 2).toFixed(1)}`);
  s.append(svg("polygon", { points: `0,${H} ${pts.join(" ")} ${W},${H}`, fill: color, opacity: ".16" }));
  s.append(svg("polyline", { points: pts.join(" "), fill: "none", stroke: color, "stroke-width": "2", "stroke-linejoin": "round", "vector-effect": "non-scaling-stroke" }));
  return s;
}
function meter(pct) { return h("div", { class: "bar" + (pct > 90 ? " bad" : pct > 75 ? " warn" : "") }, h("i", { style: `width:${Math.min(100, pct)}%` })); }

/* ---------- login ---------- */
/* The look can be re-branded with a branding code (see aouateos-brand): name, colors, logo. */
let brand = { name: "AouateOS", default: true };
async function loadBrand() {
  try {
    const b = await (await fetch("/api/brand", { cache: "no-cache" })).json();
    if (!b || !b.name) return;
    brand = b;
    const root = document.documentElement.style;
    if (!b.default) { root.setProperty("--accent", b.accent); root.setProperty("--accent2", b.accent2); }
    const ic = document.querySelector('link[rel="icon"]');
    if (ic && !b.default) ic.href = "/brand/logo.svg";
    const tc = document.querySelector('meta[name="theme-color"]');
    if (tc && !b.default) tc.content = "#07090c";
    document.title = b.name;
  } catch (e) { /* keep the standard look */ }
}
const LOGO = () => {
  if (!brand.default) { const i = h("img", { src: "/brand/logo.svg", alt: "" }); return h("div", { class: "logo img" }, i); }
  const s = svg("svg", { viewBox: "0 0 32 32" }); s.append(svg("path", { d: "M16 6l8 20h-4l-1.6-4.2h-4.8L12 26H8z M14.4 18.4h3.2L16 13.6z" })); return h("div", { class: "logo" }, s);
};

function showLogin(msg) {
  clearInterval(timer); csrf = "";
  const err = h("p", { class: "err" }, msg || "");
  const u = h("input", { autocomplete: "username", autocapitalize: "none", spellcheck: "false", placeholder: "admin user name" });
  const p = h("input", { type: "password", autocomplete: "current-password", placeholder: "password" });
  const code = h("input", { autocomplete: "one-time-code", inputmode: "text", spellcheck: "false", placeholder: "6-digit code or recovery code" });
  const codeRow = h("div", { style: "display:none" }, field("Authenticator code", code));
  let need = false;
  const go = async e => {
    e.preventDefault(); err.textContent = "";
    try {
      const r = await api("/api/login", { user: u.value, password: p.value, code: code.value });
      if (r.need2fa) { need = true; codeRow.style.display = ""; code.focus(); err.textContent = "Enter the code from your authenticator app."; return; }
      csrf = r.csrf; me = r.user; boot();
    } catch (ex) { err.textContent = ex.message; if (need) { code.value = ""; code.focus(); } else { p.value = ""; p.focus(); } }
  };
  $app.replaceChildren(h("div", { class: "login" }, h("form", { class: "box card", onsubmit: go },
    h("div", { class: "brand" }, LOGO(), brand.name),
    field("User", u), field("Password", p), codeRow, h("button", { class: "primary", type: "submit" }, "Sign in"), err,
    h("p", { class: "muted", style: "text-align:center;margin:16px 0 0;font-size:.82rem" }, "Use an administrator account of this server."))));
  u.focus();
}

/* ---------- shell ---------- */
const NAV = [
  ["dashboard", "Dashboard"], ["history", "History"], ["--", "Storage"], ["storage", "Disks"], ["shares", "Shares"], ["files", "Files"], ["fm", "File manager"], ["links", "Share links"],
  ["--", "Compute"], ["vms", "Virtual machines"], ["containers", "Containers"], ["apps", "Apps"], ["tools", "Toolkits"], ["streaming", "Game streaming"],
  ["--", "System"], ["services", "Services"], ["network", "Network"], ["names", "Web names"], ["remote", "Remote access"], ["ups", "UPS"], ["wol", "Wake-on-LAN"], ["schedule", "Scheduled tasks"], ["terminal", "Terminal"], ["screen", "Screen"], ["settings", "Settings"], ["notifications", "Alerts"], ["security", "Security"], ["snapshots", "Snapshots"], ["firewall", "Firewall"], ["updates", "Updates"], ["kernel", "Kernel"], ["sources", "Software sources"], ["backups", "Backups"], ["cbackups", "Computer backups"], ["logs", "Logs"],
];

function shell() {
  const side = h("aside", { class: "side" }, h("div", { class: "brand" }, LOGO(), brand.name),
    h("nav", { class: "nav" }, NAV.map(([id, label]) => id === "--" ? h("div", { class: "grp" }, label)
      : h("a", { href: "#" + id, "data-id": id, onclick: () => side.classList.remove("open") }, icon(ICONS[id]), label))));
  const main = h("main", { class: "main" },
    h("div", { class: "top" },
      h("div", { class: "row" }, h("button", { class: "menu-btn sm", "aria-label": "Menu", onclick: () => side.classList.toggle("open") }, icon(ICONS.menu)),
        h("strong", null, hostName)),
      h("div", { class: "who" }, h("span", null, me),
        h("button", { class: "sm", id: "elevbadge", style: "display:none", onclick: elevClick }, "Locked"),
        h("button", { class: "sm", onclick: powerMenu }, "Power"),
        h("button", { class: "sm", onclick: async () => { await act(() => api("/api/logout", {})); showLogin(); } }, "Sign out"))),
    h("div", { class: "content", id: "content" }));
  $app.replaceChildren(h("div", { class: "shell" }, side, main));
}

function powerMenu() {
  modal("Power", h("p", { class: "muted" }, "Restarting or shutting down stops every service, VM and container on this server."), [
    { label: "Cancel" },
    { label: "Restart", fn: () => confirmBox("Restart now?", "The panel will be unreachable for a minute or two.", "Restart", () => act(() => api("/api/power", { action: "reboot" }), "Restarting…"), true) },
    { label: "Shut down", danger: true, fn: () => confirmBox("Shut down?", "You will need physical access or wake-on-LAN to start it again.", "Shut down", () => act(() => api("/api/power", { action: "shutdown" }), "Shutting down…"), true) },
  ]);
}

let pageCleanup = null;
function route() {
  clearInterval(timer);
  if (pageCleanup) { try { pageCleanup(); } catch {} pageCleanup = null; }
  page = (location.hash || "#dashboard").slice(1);
  if (!PAGES[page]) page = "dashboard";
  document.querySelectorAll(".nav a").forEach(a => a.classList.toggle("on", a.dataset.id === page));
  const el = document.getElementById("content");
  const navItem = NAV.find(x => x[0] === page);
  document.title = (navItem ? navItem[1] + " · " : "") + (hostName || brand.name);
  put(el, h("p", { class: "muted" }, "Loading…"));
  const r = PAGES[page](el);
  if (typeof r === "function") pageCleanup = r;
}

async function boot() {
  await loadBrand();
  const s = await api("/api/session");
  if (!s.user) return showLogin();
  csrf = s.csrf; me = s.user; hostName = s.host; elevOn = !!s.elevation; elevUntil = s.elevatedUntil || 0;
  shell(); updateElevBadge(); route();
}
window.addEventListener("hashchange", () => { if (csrf) route(); });

/* a page that reloads itself */
function live(el, every, load) {
  let busy = false;
  const tick = async () => {
    if (busy || !document.body.contains(el)) return; busy = true;
    try { await load(); } catch (e) { if (e.message !== "Signed out") toast(e.message, true); }
    busy = false;
  };
  tick(); timer = setInterval(tick, every);
  return tick;
}

/* ---------- pages ---------- */
const PAGES = {};

let healthCache = { t: 0, d: null };
PAGES.dashboard = el => {
  healthCache = { t: 0, d: null };
  live(el, 3000, async () => {
    const o = await api("/api/overview"), sv = await api("/api/services");
    if (Date.now() - healthCache.t > 30000) { healthCache = { t: Date.now(), d: await api("/api/health").catch(() => healthCache.d) }; }
    const hd = healthCache.d || { items: [], checklist: [] };
    const cpu = o.history.cpu || [], mem = o.history.mem || [], cpuNow = cpu.at(-1) ?? 0, memNow = mem.at(-1) ?? 0;
    const failed = sv.filter(x => x.active === "failed"), up = sv.filter(x => x.active === "active").length;
    const notes = [];
    if (o.rebootNeeded) notes.push(h("div", { class: "banner" }, h("span", null, "A restart is needed to finish installing updates."), h("a", { href: "#updates" }, "Updates →")));
    if (!o.firstbootDone) notes.push(h("div", { class: "banner info" }, h("span", null, "First-boot setup is still running (installing Plex, Pi-hole and your extras). This can take several minutes."), h("a", { href: "#logs" }, "Watch the log →")));
    else if (!o.setupDone) notes.push(h("div", { class: "banner info" }, h("span", null, "Setup wizard not finished. Run it on the server: "), h("code", { class: "mono" }, "sudo aouateos-setup")));
    // Other web interfaces on this server, shown when their service is running.
    const WEBUIS = [["plexmediaserver.service", "Plex", "http", 32400, "/web", "Media server"], ["pihole.service", "Pi-hole", "https", 8443, "/admin", "DNS and ad blocking"],
      ["jellyfin.service", "Jellyfin", "http", 8096, "/", "Media server"], ["homeassistant.service", "Home Assistant", "http", 8123, "/", "Home automation"],
      ["sonarr.service", "Sonarr", "http", 8989, "/", "TV automation"], ["radarr.service", "Radarr", "http", 7878, "/", "Movie automation"],
      ["prowlarr.service", "Prowlarr", "http", 9696, "/", "Indexers"], ["qbittorrent.service", "qBittorrent", "http", 8090, "/", "Downloads"],
      ["qbittorrent-vpn.service", "qBittorrent (VPN)", "http", 8091, "/", "Downloads through the VPN"], ["ollama.service", "Ollama", "http", 11434, "/", "AI model server (API)"],
      ["uptime-kuma.service", "Uptime Kuma", "http", 3001, "/", "Status monitor"], ["syncthing.service", "Syncthing", "http", 8384, "/", "File sync"],
      ["navidrome.service", "Navidrome", "http", 4533, "/", "Music server"], ["audiobookshelf.service", "Audiobookshelf", "http", 13378, "/", "Audiobooks and podcasts"]];
    const uis = WEBUIS.filter(([u]) => sv.some(x => x.unit === u && x.active === "active"));
    const uiCard = uis.length ? [h("div", { class: "gap" }), h("div", { class: "card" }, h("div", { class: "hd" }, h("h2", null, "Web interfaces")),
      h("div", { class: "grid g4" }, uis.map(([, name, sch, port, path, blurb]) => h("a", { class: "btn", style: "display:block;text-decoration:none;padding:12px 14px", href: `${sch}://${location.hostname}:${port}${path}`, target: "_blank", rel: "noopener" },
        h("div", null, h("strong", null, name)), h("div", { class: "muted", style: "font-size:.82rem;font-weight:400" }, blurb)))))] : [];
    const LV = { bad: "bad", warn: "warn" };
    const healthCard = hd.items.length ? [h("div", { class: "card", style: "margin-bottom:16px" }, h("div", { class: "hd" }, h("h2", null, "Needs attention")),
      h("ul", { style: "list-style:none;padding:0;margin:0" }, hd.items.map(i => h("li", { class: "row sp", style: "padding:6px 0" },
        h("span", null, badge(i.level === "bad" ? "Problem" : "Check", LV[i.level]), " ", i.text), i.link ? h("a", { href: "#" + i.link }, "Open →") : null))))] : [];
    const todo = (hd.checklist || []).filter(c => !c.done);
    let hidden = false; try { hidden = localStorage.getItem("aouateos-checklist-hidden") === "1"; } catch { /* private mode */ }
    const showList = todo.length && !hidden && (hd.checklist || []).length;
    const listCard = showList ? [h("div", { class: "card", style: "margin-bottom:16px" }, h("div", { class: "hd" }, h("h2", null, "Finish setting up"),
      h("span", { class: "muted" }, `${(hd.checklist || []).filter(c => c.done).length} of ${hd.checklist.length} done`),
      h("button", { class: "sm", onclick: () => { try { localStorage.setItem("aouateos-checklist-hidden", "1"); } catch { /* ignore */ } toast("Hidden. Bring it back from the link under the title."); } }, "Hide")),
      h("div", { class: "grid g2" }, (hd.checklist || []).map(c => h("div", { class: "row", style: "gap:10px;align-items:flex-start;opacity:" + (c.done ? ".55" : "1") },
        h("span", { style: "font-size:1.1rem;line-height:1.3" }, c.done ? "✓" : "○"),
        h("div", null, c.link && !c.done ? h("a", { href: "#" + c.link }, h("strong", null, c.title)) : h("strong", null, c.title), c.optional ? h("span", { class: "muted" }, " (optional)") : null,
          h("div", { class: "muted", style: "font-size:.86rem" }, c.blurb))))))] : [];
    const tile = (label, val, unit, hist, color) => h("div", { class: "card stat" }, h("div", { class: "lbl" }, label),
      h("div", { class: "val" }, val, h("small", null, unit)), spark(hist, color));
    put(el, 
      h("h1", null, "Dashboard"), h("p", { class: "sub" }, `${o.os} · kernel ${o.kernel} · up ${dur(o.uptime)}`), ...notes,
      todo.length && hidden ? h("p", { class: "muted", style: "margin-top:-4px" }, h("a", { href: "#dashboard", onclick: () => { try { localStorage.removeItem("aouateos-checklist-hidden"); } catch { /* ignore */ } } }, `Show the setup list (${todo.length} left)`)) : null,
      ...healthCard, ...listCard,
      h("div", { class: "grid g4" },
        tile("CPU", cpuNow.toFixed(0), "%", cpu, "#3b82f6"),
        tile("Memory", memNow.toFixed(0), `% of ${bytes(o.memTotal)}`, mem, "#a78bfa"),
        tile("Network in", rate((o.history.rx || []).at(-1) ?? 0), "", o.history.rx || [], "#22c55e"),
        tile("Network out", rate((o.history.tx || []).at(-1) ?? 0), "", o.history.tx || [], "#f59e0b")),
      ...uiCard,
      h("div", { class: "gap" }),
      h("div", { class: "grid g2" },
        h("div", { class: "card" }, h("div", { class: "hd" }, h("h2", null, "Storage"), h("a", { href: "#storage" }, "Disks →")),
          (o.disks || []).length ? o.disks.map(d => h("div", { style: "margin-bottom:14px" },
            h("div", { class: "row sp" }, h("span", null, d.mount), h("span", { class: "muted" }, `${bytes(d.used)} of ${bytes(d.total)}`)), meter(d.pct))) : h("p", { class: "muted" }, "No disks found.")),
        h("div", { class: "card" }, h("div", { class: "hd" }, h("h2", null, "Services"), h("a", { href: "#services" }, "Manage →")),
          h("div", { class: "row wrap" }, badge(`${up} running`, "ok"), failed.length ? badge(`${failed.length} failed`, "bad") : null),
          failed.length ? h("ul", null, failed.map(f => h("li", null, f.label))) : h("p", { class: "muted" }, "Everything that should be running is.")),
        h("div", { class: "card" }, h("h2", null, "System"), h("dl", { class: "kv" },
          h("dt", null, "Host"), h("dd", null, o.host), h("dt", null, "AouateOS"), h("dd", null, o.version || "–"),
          h("dt", null, "CPU"), h("dd", null, `${o.cpuModel || "–"} (${o.cores} threads)`),
          h("dt", null, "Load"), h("dd", null, (o.load || []).join("  ")),
          h("dt", null, "Swap"), h("dd", null, o.swapTotal ? `${bytes(o.swapTotal - o.swapFree)} of ${bytes(o.swapTotal)}` : "none"))),
        h("div", { class: "card" }, h("h2", null, "Temperatures"),
          (o.temps || []).length ? h("dl", { class: "kv" }, o.temps.flatMap(t => [h("dt", null, t.label), h("dd", null, t.c.toFixed(0) + " °C")])) : h("p", { class: "muted" }, "No sensors exposed (normal in a VM)."))));
  });
};

PAGES.storage = el => {
  const load = live(el, 15000, async () => {
    const d = await api("/api/storage");
    const rows = [];
    const persist = new Set(d.persist || []);
    const inUse = n => !!n.mountpoint || (n.children || []).some(inUse);
    const SKIP_FS = ["swap", "LVM2_member", "linux_raid_member", "zfs_member", "crypto_LUKS", "bcache"];
    const mntName = mp => (/^\/mnt\/[^/]+$/.test(mp || "") ? mp.slice(5) : "");
    const sizeOf = n => bytes(Number(n.size)) + (n.model ? ", " + n.model : "");
    const encryptForm = n => {
      const name = h("input", { placeholder: "backup-disk", autocomplete: "off" }), conf = h("input", { class: "mono", placeholder: n.path, autocomplete: "off" }), wipe = h("input", { type: "checkbox" });
      const hasData = (n.children || []).length > 0 || !!n.fstype;
      modal(`Encrypt ${n.path}`, h("div", null,
        h("div", { class: "banner" }, `This ERASES everything on ${n.path} (${sizeOf(n)}).`),
        field("Name for the new storage (it will be at /srv/name)", name),
        hasData ? h("label", { class: "chk" }, wipe, "This disk already has data or partitions, and I want it erased") : null,
        field(`Type ${n.path} to confirm`, conf),
        h("p", { class: "muted", style: "font-size:.85rem" }, "You get a recovery passphrase once. It unlocks the disk automatically at boot. It protects against someone taking the drive, not the whole server.")),
        [{ label: "Cancel" }, { label: "Erase and encrypt", danger: true, close: false, fn: async close => {
          const r = await act(() => api("/api/storage/encrypt", { device: n.path, name: name.value.trim(), confirm: conf.value.trim(), wipe: wipe.checked }));
          if (r && r.job) { close(); jobModal(r.job, `Encrypting ${n.path}`, () => {}); } return false; } }], true);
    };
    const formatForm = n => {
      const fs = h("select", null, [["ext4", "ext4 (the safe default)"], ["xfs", "xfs (big media drives)"], ["btrfs", "btrfs (snapshots, checksums)"]].map(([v, t]) => h("option", { value: v }, t)));
      const label = h("input", { placeholder: "media1", maxlength: 12, autocomplete: "off" }), conf = h("input", { class: "mono", placeholder: n.path, autocomplete: "off" }), wipe = h("input", { type: "checkbox" });
      const hasData = (n.children || []).length > 0 || !!n.fstype;
      modal(`Format ${n.path}`, h("div", null,
        h("div", { class: "banner" }, `This ERASES everything on ${n.path} (${sizeOf(n)}${n.serial ? ", serial " + n.serial : ""}).`),
        n.type === "disk" ? h("p", { class: "muted", style: "font-size:.85rem" }, "The whole drive becomes one partition.") : null,
        field("Filesystem", fs), field("Name (up to 12 characters)", label),
        hasData ? h("label", { class: "chk" }, wipe, "This drive already has data or partitions, and I want it erased") : null,
        field(`Type ${n.path} to confirm`, conf)),
        [{ label: "Cancel" }, { label: "Erase and format", danger: true, close: false, fn: async close => {
          const r = await act(() => api("/api/storage/format", { device: n.path, fs: fs.value, label: label.value.trim(), confirm: conf.value.trim(), wipe: wipe.checked }));
          if (r && r.job) { close(); jobModal(r.job, `Formatting ${n.path}`, load); } return false; } }], true);
    };
    const mountForm = n => {
      const name = h("input", { class: "mono", placeholder: (n.label || "media").toLowerCase().replace(/[^a-z0-9._-]+/g, "-"), autocomplete: "off" });
      const boot = h("input", { type: "checkbox", checked: true });
      modal(`Mount ${n.path}`, h("div", null,
        field("Folder name (it will be at /mnt/name; blank = from the drive's name)", name),
        h("label", { class: "chk" }, boot, "Mount it automatically at every boot"),
        h("p", { class: "muted", style: "font-size:.85rem" }, "Drives are found by their unique ID, so a changed /dev/sdX letter doesn't matter. If the drive is missing at boot, the server still starts.")),
        [{ label: "Cancel" }, { label: "Mount", primary: true, close: false, fn: async close => {
          const r = await act(() => api("/api/storage/mount", { device: n.path, name: name.value.trim(), persist: boot.checked }));
          if (r) { toast(r.message || "Mounted"); close(); load(); } return false; } }]);
    };
    const unmountBox = n => {
      const boot = persist.has(n.mountpoint);
      confirmBox(`Unmount ${n.mountpoint}?`, "Anything using the drive (shares, Plex, a terminal) must stop first." + (boot ? " It also stops mounting at boot." : ""), "Unmount",
        async () => { const r = await act(() => api("/api/storage/unmount", { path: n.mountpoint, forget: boot })); if (r) { toast(r.message || "Unmounted"); load(); } });
    };
    const smartView = n => {
      const pre = h("pre", { class: "log" }, "Reading…");
      modal(`Health report: ${n.path}`, h("div", null,
        h("dl", { class: "kv" }, h("dt", null, "Model"), h("dd", null, [n.vendor, n.model].filter(Boolean).join(" ").trim() || "–"),
          h("dt", null, "Serial"), h("dd", { class: "mono" }, n.serial || "–"), h("dt", null, "WWN"), h("dd", { class: "mono" }, n.wwn || "–"),
          h("dt", null, "Connection"), h("dd", null, (n.tran || "").toUpperCase() || "–"), h("dt", null, "Controller address"), h("dd", { class: "mono" }, n.hctl || "–")),
        pre), [{ label: "Close" }], true);
      api("/api/storage/smart?dev=" + encodeURIComponent(n.path)).then(r => { pre.textContent = r.report || "No report."; }).catch(e => { pre.textContent = String(e.message || e); });
    };
    const sleepForm = n => {
      const sl = (d.sleep || {})[n.path] || {};
      if (sl.system) { toast("This drive holds the system and must stay awake"); return; }
      const sel = h("select", null, [[0, "Never (always spinning)"], [10, "10 minutes"], [20, "20 minutes"], [30, "30 minutes"], [60, "1 hour"], [120, "2 hours"], [240, "4 hours"]]
        .map(([v, t]) => h("option", { value: v, selected: v === (sl.minutes || 0) }, t)));
      const sas = sl.kind === "scsi";
      modal(`Sleep: ${n.path}`, h("div", null,
        h("dl", { class: "kv" }, h("dt", null, "Drive"), h("dd", null, [n.model, n.serial].filter(Boolean).join(" ")), h("dt", null, "Now"), h("dd", null, sl.state === "asleep" ? "Asleep" : sl.state === "spinning" ? "Spinning" : "Unknown")),
        field("Sleep after no use for", sel),
        h("p", { class: "muted", style: "font-size:.85rem" }, sas
          ? "SAS drive: the server watches it and stops it when idle. The next read wakes it, which takes 10 to 20 seconds, so a playing video may pause once. Try “Sleep now” and then open a file from it before relying on this."
          : "SATA drive: the drive sleeps by itself and wakes when used (a few seconds)."),
        h("div", { class: "row wrap", style: "gap:8px" },
          h("button", { class: "sm", onclick: async () => { const r = await act(() => api("/api/storage/sleep", { action: "now", device: n.path })); if (r) { toast(r.message || "Going to sleep"); setTimeout(load, 3000); } } }, "Sleep now (test)"),
          h("button", { class: "sm", onclick: async () => { const r = await act(() => api("/api/storage/sleep", { action: "wake", device: n.path })); if (r) { toast(r.message || "Awake"); setTimeout(load, 1500); } } }, "Wake now"))),
        [{ label: "Cancel" }, { label: "Save", primary: true, close: false, fn: async close => {
          const m = Number(sel.value);
          const r = await act(() => api("/api/storage/sleep", m ? { action: "set", device: n.path, minutes: m } : { action: "clear", device: n.path }));
          if (r) { toast(r.message || "Saved"); close(); load(); } return false; } }]);
    };
    const browse = n => { try { sessionStorage.setItem("fmStart", JSON.stringify({ root: "mnt", path: mntName(n.mountpoint) })); } catch (e) { /* fine */ } location.hash = "#fm"; };
    const walk = (n, depth) => {
      const health = d.smart && d.smart[n.path];
      const busy = inUse(n), acts = [];
      const mn = mntName(n.mountpoint);
      if (mn) { acts.push(h("button", { class: "sm", onclick: () => browse(n) }, "Browse"), " ", h("button", { class: "sm", onclick: () => unmountBox(n) }, "Unmount")); }
      else if (n.fstype && !n.mountpoint && !SKIP_FS.includes(n.fstype) && n.type !== "crypt") acts.push(h("button", { class: "sm primary", onclick: () => mountForm(n) }, "Mount…"));
      if (n.type === "disk") acts.push(" ", h("button", { class: "sm", onclick: () => smartView(n) }, "Health"));
      if (n.type === "disk" && (d.sleep || {})[n.path]) acts.push(" ", h("button", { class: "sm", onclick: () => sleepForm(n) }, "Sleep…"));
      if ((n.type === "disk" || n.type === "part") && !busy && !SKIP_FS.includes(n.fstype || "")) acts.push(" ", h("button", { class: "sm", onclick: () => formatForm(n) }, "Format…"));
      if (n.type === "disk" && !busy) acts.push(" ", h("button", { class: "sm", onclick: () => encryptForm(n) }, "Encrypt…"));
      if (n.type === "crypt") acts.push(badge("Encrypted", "ok"));
      rows.push(h("tr", null,
        h("td", { style: `padding-left:${16 + depth * 22}px` }, n.name, n.tran === "sas" && n.type === "disk" ? [" ", badge("SAS")] : null),
        h("td", null, bytes(Number(n.size))), h("td", null, n.type),
        h("td", null, n.fstype || "", n.label ? h("div", { class: "muted" }, n.label) : null),
        h("td", null, n.mountpoint || "", persist.has(n.mountpoint) ? [" ", badge("At boot", "ok")] : null),
        h("td", null, [n.model, n.tran].filter(Boolean).join(" · "), n.serial && n.type === "disk" ? h("div", { class: "muted mono" }, n.serial) : null),
        h("td", null, (d.sleep || {})[n.path] && (d.sleep[n.path].state === "asleep" ? !(health && health.asleep) : false) ? [badge("Asleep"), " "] : null,
          (d.sleep || {})[n.path] && d.sleep[n.path].minutes ? h("div", { class: "muted" }, `sleeps after ${d.sleep[n.path].minutes} min`) : null,
          health ? [badge(health.level === "ok" ? "Healthy" : health.level === "warn" ? "Warning" : health.level === "bad" ? "FAILING" : health.level === "asleep" ? "Asleep" : "No data", health.level === "ok" ? "ok" : health.level === "warn" ? "warn" : health.level === "bad" ? "bad" : ""),
          health.asleep && health.level !== "asleep" ? [" ", badge("Asleep")] : null,
          health.tempC ? h("div", { class: "muted" }, `${health.tempC} °C${health.hours ? " · " + Math.round(health.hours / 24) + " days on" : ""}`) : null,
          (health.notes || []).map(t => h("div", { class: "muted", style: "max-width:260px;white-space:normal" }, t))] : null),
        h("td", { class: "act" }, acts)));
      (n.children || []).forEach(c => walk(c, depth + 1));
    };
    ((d.lsblk && d.lsblk.blockdevices) || []).filter(n => n.type !== "loop" && n.type !== "rom").forEach(n => walk(n, 0));
    const md = /^md\d+/m.test(d.mdstat || "");
    const rescan = async () => { const r = await act(() => api("/api/storage/rescan", {})); if (r) { toast(r.message || "Done"); setTimeout(load, 2500); } };
    put(el, h("h1", null, "Disks"), h("p", { class: "sub" }, "Drives, partitions and their health. Mount a drive to use it, or format a new one."),
      d.lsblkError ? h("div", { class: "banner" }, d.lsblkError) : null,
      h("div", { class: "toolbar" }, h("button", { onclick: rescan }, "Rescan for new drives"),
        h("span", { class: "muted grow", style: "align-self:center" }, "Plugged a drive into the SAS/SATA card? Rescan finds it without a reboot.")),
      h("div", { class: "card tight" }, table(["Device", "Size", "Type", "Filesystem", "Mounted at", "Model", "Health", ""], rows, "No disks found.")),
      (d.controllers || []).length ? h("div", { class: "card", style: "margin-top:16px" }, h("h2", null, "Storage controllers"), h("ul", { class: "plain" }, d.controllers.map(c => h("li", null, c)))) : null,
      md ? h("div", { class: "card", style: "margin-top:16px" }, h("h2", null, "RAID"), h("pre", { class: "log" }, d.mdstat)) : null);
  });
};

PAGES.shares = el => {
  const load = live(el, 20000, async () => {
    const d = await api("/api/shares");
    const rows = d.shares.map(s => h("tr", null,
      h("td", null, h("strong", null, s.name), s.comment ? h("div", { class: "muted" }, s.comment) : null),
      h("td", { class: "mono" }, s.path), h("td", null, s.users || "everyone with a Samba login"),
      h("td", null, badge(s.readonly ? "Read-only" : "Read/write", s.readonly ? "warn" : "ok")),
      h("td", { class: "act" }, h("button", { class: "sm danger", onclick: () => confirmBox(`Stop sharing “${s.name}”?`, "The folder and its files are not touched; it just stops being shared.", "Stop sharing", async () => { await act(() => api("/api/shares/delete", { name: s.name }), "Share removed"); load(); }, true) }, "Remove"))));
    const urows = d.users.map(u => h("tr", null, h("td", null, u.name),
      h("td", { class: "act" }, h("button", { class: "sm", onclick: () => userForm(u.name) }, "Change password"), " ",
        h("button", { class: "sm danger", onclick: () => confirmBox(`Remove Samba login for ${u.name}?`, "The system account stays; they just can't connect to shares.", "Remove", async () => { await act(() => api("/api/samba/user/delete", { user: u.name }), "Removed"); load(); }, true) }, "Remove"))));
    put(el, h("h1", null, "Shares"), h("p", { class: "sub" }, "Folders shared over the network with Windows, Mac and Linux (SMB)."),
      h("div", { class: "toolbar" }, h("button", { class: "primary", onclick: shareForm }, "Add share")),
      h("div", { class: "card tight" }, table(["Share", "Folder", "Who can connect", "Access", ""], rows, "No shares yet. Use the button above to share a folder with your network.")),
      h("div", { class: "gap" }), h("div", { class: "toolbar" }, h("h2", { class: "grow", style: "margin:0" }, "Samba logins"),
        h("button", { onclick: () => userForm("") }, "Add login")),
      h("div", { class: "card tight" }, table(["User", ""], urows, "No Samba logins yet. Add one so people can connect.")));
    function shareForm() {
      const name = h("input", { placeholder: "Photos" }), path = h("input", { placeholder: "/srv/photos", class: "mono" }),
        com = h("input", { placeholder: "Family photos (optional)" }), users = h("input", { placeholder: "alice bob @family  (blank = any Samba login)" }),
        ro = h("input", { type: "checkbox" });
      modal("Add share", h("div", null, field("Name", name), field("Folder on the server (must already exist)", path), field("Description", com), field("Allowed users", users),
        h("label", { class: "chk" }, ro, "Read-only")), [{ label: "Cancel" }, { label: "Add share", primary: true, close: false,
        fn: async close => { const r = await act(() => api("/api/shares", { name: name.value, path: path.value, comment: com.value, users: users.value, readonly: ro.checked }), "Share added"); if (r) { close(); load(); } return false; } }]);
    }
    function userForm(existing) {
      const u = h("input", { value: existing, readonly: !!existing, placeholder: "system user name" }), p = h("input", { type: "password", autocomplete: "new-password" });
      modal(existing ? `Password for ${existing}` : "Add Samba login", h("div", null, field("User (must be an existing system user)", u), field("Samba password (8+ characters)", p)),
        [{ label: "Cancel" }, { label: "Save", primary: true, close: false, fn: async close => { const r = await act(() => api("/api/samba/user", { user: u.value, password: p.value }), "Saved"); if (r) { close(); load(); } return false; } }]);
    }
  });
};

const stateKind = s => /running|active/.test(s) ? "ok" : /paused|suspend/.test(s) ? "warn" : /fail|crash/.test(s) ? "bad" : "";

PAGES.vms = el => {
  const load = live(el, 5000, async () => {
    const d = await api("/api/vms");
    const call = (name, action, ok) => async () => { await act(() => api("/api/vms", { name, action }), ok); load(); };
    const openConsole = async name => { if (!elevated() && !(await ensureElevated())) return; window.open(`/novnc/vnc.html?autoconnect=true&resize=scale&reconnect=true&path=api/vms/console/${encodeURIComponent(name)}`, "_blank", "noopener"); };
    const rows = d.vms.map(v => {
      const on = /running/.test(v.state);
      return h("tr", null, h("td", null, h("strong", null, v.name)), h("td", null, badge(v.state, stateKind(v.state))),
        h("td", null, v.cpus || "–"), h("td", null, v.memory || "–"),
        h("td", null, h("label", { class: "chk", style: "margin:0" }, h("input", { type: "checkbox", checked: !!v.autostart, onchange: call(v.name, v.autostart ? "noautostart" : "autostart") }), "Start at boot")),
        h("td", { class: "act" }, h("button", { class: "sm", onclick: () => manageVM(v, on) }, "Manage"), " ", on ? [
          h("button", { class: "sm primary", onclick: () => openConsole(v.name) }, "Console"), " ",
          h("button", { class: "sm", onclick: call(v.name, "shutdown", "Shutdown sent") }, "Shut down"), " ",
          h("button", { class: "sm", onclick: call(v.name, "reboot", "Reboot sent") }, "Restart"), " ",
          h("button", { class: "sm danger", onclick: () => confirmBox(`Force off ${v.name}?`, "Like pulling the power plug. Use it only if the VM is stuck.", "Force off", call(v.name, "destroy", "Powered off"), true) }, "Force off")]
          : [h("button", { class: "sm primary", onclick: call(v.name, "start", "Starting…") }, "Start"), " ",
            h("button", { class: "sm", title: "Remove the install disc once the system is installed", onclick: call(v.name, "eject", "Install disc removed") }, "Eject disc"), " ",
            h("button", { class: "sm danger", onclick: () => deleteForm(v.name) }, "Delete")]));
    });
    put(el, h("h1", null, "Virtual machines"), h("p", { class: "sub" }, "KVM guests managed by libvirt. Open any running VM's screen right here in the browser."),
      d.error ? h("div", { class: "banner" }, "libvirt isn't answering: " + d.error) : null,
      h("div", { class: "toolbar" }, h("button", { class: "primary", onclick: createForm }, "Create VM"), h("button", { onclick: isoLibrary }, "Install discs (ISOs)")),
      h("div", { class: "card tight" }, table(["Name", "State", "vCPUs", "Memory", "", ""], rows, "No virtual machines yet. Press Create VM, pick an install disc and go.")));

    async function createForm() {
      const iso = await act(() => api("/api/vms/isos"));
      if (!iso) return;
      const name = h("input", { placeholder: "web-server", autocomplete: "off" }),
        os = h("select", null, h("option", { value: "linux" }, "Linux or other (fast virtual disk and network)"), h("option", { value: "windows" }, "Windows 10/11 (UEFI, Secure Boot and TPM)")),
        cpus = h("input", { type: "number", min: 1, max: 128, value: 2 }), mem = h("input", { type: "number", min: 0.5, step: 0.5, value: 4 }), disk = h("input", { type: "number", min: 1, value: 40 }),
        disc = h("select", null, h("option", { value: "" }, iso.isos.length ? "(none, I'll attach one later)" : "(no ISOs yet: add one under Install discs)"), iso.isos.map(i => h("option", { value: i.name }, `${i.name} (${bytes(i.size)})`))),
        net = h("select", null, h("option", { value: "bridge" }, "On my network (gets its own address from the router)"), h("option", { value: "nat" }, "Private (shares this server's connection)")),
        start = h("input", { type: "checkbox", checked: true });
      modal("Create virtual machine", h("div", null, field("Name", name), field("Operating system", os),
        h("div", { class: "grid g3" }, field("Virtual CPUs", cpus), field("Memory (GB)", mem), field("Disk (GB)", disk)),
        field("Install disc", disc), field("Network", net), h("label", { class: "chk" }, start, "Start it now"),
        h("p", { class: "muted", style: "font-size:.85rem" }, "Windows 11 needs about 4 GB of memory and 64 GB of disk. The disk only uses space as the VM fills it.")),
        [{ label: "Cancel" }, { label: "Create", primary: true, close: false, fn: async close => {
          const r = await act(() => api("/api/vms/create", { name: name.value.trim(), os: os.value, cpus: Number(cpus.value), memoryMB: Math.round(Number(mem.value) * 1024), diskGB: Number(disk.value), iso: disc.value, network: net.value, start: start.checked }));
          if (r) { close(); if (r.warning) toast(r.warning, true); else toast(start.checked ? "VM created and starting" : "VM created"); load(); if (start.checked && !r.warning) setTimeout(() => openConsole(name.value.trim()), 2500); }
          return false; } }], true);
    }

    /* Manage: graphs, CPU/memory/disk, snapshots, clone, USB and PCI devices */
    function manageVM(v, running) {
      const name = v.name, body = h("div", { style: "min-height:260px" });
      const tabs = h("div", { class: "toolbar", style: "margin-bottom:10px;flex-wrap:wrap" });
      let timer = null, current = "graphs";
      const m = modal(`Manage ${name}`, h("div", null, tabs, body), [{ label: "Close", fn: () => { clearInterval(timer); } }], true);
      m.veil.addEventListener("mousedown", e => { if (e.target === m.veil) clearInterval(timer); });
      const TABS = [["graphs", "Live graphs"], ["resources", "CPU, memory, disk"], ["snapshots", "Snapshots"], ["clone", "Clone"], ["usb", "USB devices"], ["pci", "PCI devices"]];
      const show = id => { clearInterval(timer); current = id; tabs.replaceChildren(...TABS.map(([k, label]) => h("button", { class: "sm" + (k === id ? " primary" : ""), onclick: () => show(k) }, label))); VIEWS[id](); };
      const note = t => h("p", { class: "muted", style: "font-size:.85rem" }, t);
      const VIEWS = {
        async graphs() {
          const draw = async () => {
            if (!m.veil.isConnected) { clearInterval(timer); return; }
            let d; try { d = await api("/api/vms/stats"); } catch { return; }
            const sr = (d.vms || {})[name];
            if (current !== "graphs") return;
            if (!sr || !(sr.cpu || []).length) { put(body, note(running ? "Collecting data… the first points appear after about 20 seconds." : "Start the VM to see its graphs. They cover the last hour, sampled every 10 seconds.")); return; }
            const last = a => a.length ? a[a.length - 1] : 0;
            put(body, h("div", { class: "grid g2" },
              h("div", { class: "card" }, h("div", { class: "muted" }, "CPU"), h("strong", null, last(sr.cpu).toFixed(0) + " %"), spark(sr.cpu, "var(--accent, #4aa3ff)")),
              h("div", { class: "card" }, h("div", { class: "muted" }, "Memory in use"), h("strong", null, Math.round(last(sr.mem)) + " MB of " + Math.round(sr.memMax) + " MB"), spark(sr.mem, "var(--ok, #3ecf8e)"))),
              note("Last hour. CPU is a share of this VM's own virtual CPUs. Memory shows what the guest reports as used when its balloon driver is running."));
          };
          await draw(); timer = setInterval(draw, 5000);
        },
        async resources() {
          const cpus = h("input", { type: "number", min: 1, max: 128, value: v.cpus || 2 }), mem = h("input", { type: "number", min: 0.25, step: 0.25, value: (parseInt(v.memory, 10) / 1048576) || 4 }),
            grow = h("input", { type: "number", min: 1, placeholder: "new total, GB" });
          put(body, h("div", { class: "grid g2" }, field("Virtual CPUs", cpus), field("Memory (GB)", mem)),
            h("div", { class: "toolbar" }, h("button", { class: "primary", onclick: async () => {
              const r = await act(() => api("/api/vms/edit", { name, cpus: Number(cpus.value), memoryMB: Math.round(Number(mem.value) * 1024) }), "Saved");
              if (r && r.restart) toast(running ? "Saved. Shut the VM down and start it again to use the new size." : "Saved. It applies the next time the VM starts.");
              load(); } }, "Save CPU and memory")),
            note("Changes apply the next time the VM starts."),
            h("hr"), field("Grow the virtual disk", grow),
            h("div", { class: "toolbar" }, h("button", { onclick: async () => {
              const r = await act(() => api("/api/vms/disk", { name, sizeGB: Number(grow.value) }), "Disk grown"); if (r) toast("Disk grown. Now extend the partition inside the guest.");
            } }, "Grow disk")),
            note("A disk can only grow, never shrink, and the VM must be shut down. Afterwards use the guest's own disk tools (for example Disk Management on Windows, or growpart and resize2fs on Linux) to use the new space. Create a snapshot first if the data matters."));
        },
        async snapshots() {
          const d = await act(() => api("/api/vms/snapshots?name=" + encodeURIComponent(name))); if (!d) return;
          const sn = h("input", { placeholder: "before-upgrade", autocomplete: "off" });
          const op = (snapshot, action, ok) => async () => { const r = await act(() => api("/api/vms/snapshots", { name, action, snapshot }), ok); if (r) VIEWS.snapshots(); };
          const rows = d.snapshots.map(x => h("tr", null, h("td", { class: "mono" }, x, x === d.current ? [" ", badge("current", "ok")] : null),
            h("td", { class: "act" },
              h("button", { class: "sm", onclick: () => confirmBox(`Go back to ${x}?`, "The VM returns to exactly how it was then. Anything done since is lost.", "Go back", op(x, "revert", "Reverted"), true) }, "Revert"), " ",
              h("button", { class: "sm danger", onclick: () => confirmBox(`Delete snapshot ${x}?`, "You can't go back to it afterwards.", "Delete", op(x, "delete", "Deleted"), true) }, "Delete"))));
          put(body, h("div", { class: "card tight" }, table(["Snapshot", ""], rows, "No snapshots yet.")), h("div", { class: "gap" }),
            h("div", { class: "row wrap" }, h("div", { class: "grow" }, field("New snapshot name", sn)), h("button", { class: "primary", onclick: async () => {
              if (!sn.value.trim()) return; await op(sn.value.trim(), "create", "Snapshot taken")(); } }, "Take snapshot")),
            note("A snapshot of a running VM also keeps its memory, so it resumes exactly where it was. Snapshots live inside the VM's disk file."));
        },
        async clone() {
          const nn = h("input", { placeholder: name + "-copy", autocomplete: "off" });
          put(body, field("Name for the copy", nn), h("div", { class: "toolbar" }, h("button", { class: "primary", onclick: async () => {
            if (!nn.value.trim()) return;
            const r = await act(() => api("/api/vms/clone", { name, newName: nn.value.trim() }));
            if (r && r.job) { m.close(); clearInterval(timer); jobModal(r.job, `Cloning ${name}`, ok => { if (ok) { toast("Clone finished"); load(); } }); } } }, "Clone")),
            note("Makes a full, independent copy with its own disk and a new network address. The VM must be shut down first." + (running ? " This one is running." : "")));
        },
        async usb() {
          const d = await act(() => api("/api/vms/usb?name=" + encodeURIComponent(name))); if (!d) return;
          const op = (id, action) => async () => { const r = await act(() => api("/api/vms/usb", { name, action, id }), action === "attach" ? "Attached" : "Detached"); if (r) VIEWS.usb(); };
          const att = new Set(d.attached);
          const rows = d.devices.map(x => h("tr", null, h("td", { class: "mono" }, x.id), h("td", null, x.name || "(unnamed)"),
            h("td", { class: "act" }, att.has(x.id) ? h("button", { class: "sm", onclick: op(x.id, "detach") }, "Remove from VM") : h("button", { class: "sm primary", onclick: op(x.id, "attach") }, "Give to VM"))));
          put(body, h("div", { class: "card tight" }, table(["ID", "Device", ""], rows, "No USB devices found on this server.")),
            note("Hand a USB stick, dongle, webcam or controller to the VM. While it's attached the server itself can't use it. Devices are matched by vendor and product ID, so two identical devices both go to the VM."));
        },
        async pci() {
          const d = await act(() => api("/api/vms/pci?name=" + encodeURIComponent(name))); if (!d) return;
          const op = (addr, action) => async () => { const r = await act(() => api("/api/vms/pci", { name, action, addr }), action === "attach" ? "Attached" : "Removed"); if (r) VIEWS.pci(); };
          const att = new Set(d.attached);
          const rows = d.devices.map(x => h("tr", null, h("td", { class: "mono" }, x.addr), h("td", null, x.name || x.class || "(unknown)", x.class ? h("div", { class: "muted", style: "font-size:.8rem" }, x.class) : null), h("td", null, "group " + x.group),
            h("td", { class: "act" }, x.boot ? badge("in use by the host", "warn") : att.has(x.addr) ? h("button", { class: "sm", onclick: op(x.addr, "detach") }, "Remove from VM")
              : h("button", { class: "sm primary", onclick: () => confirmBox(`Give ${x.name || x.addr} to ${name}?`, "The server stops using this device while the VM is running. Only do this for hardware you don't need on the host.", "Give to VM", op(x.addr, "attach")) }, "Give to VM"))));
          put(body, d.iommu ? null : h("div", { class: "banner" }, "The IOMMU is off, so PCI passthrough can't work yet. Turn on VT-d (Intel) or AMD-Vi in the BIOS, and add intel_iommu=on or amd_iommu=on to the kernel line."),
            h("div", { class: "card tight" }, table(["Address", "Device", "IOMMU", ""], rows, "No devices that can be passed through.")),
            note("Use it to give a whole graphics card, network card or disk controller to a VM. Devices in the same IOMMU group have to go together. The VM must be shut down first."));
        },
      };
      show("graphs");
    }
    function deleteForm(name) {
      const disk = h("input", { type: "checkbox", checked: true });
      modal(`Delete ${name}?`, h("div", null, h("p", { class: "muted" }, "The VM is removed from this server. This can't be undone."), h("label", { class: "chk" }, disk, "Also delete its virtual disk")),
        [{ label: "Cancel" }, { label: "Delete", danger: true, close: false, fn: async close => {
          const r = await act(() => api("/api/vms/delete", { name, deleteDisk: disk.checked }), "Deleted"); if (r) { close(); load(); } return false; } }]);
    }
    async function isoLibrary() {
      const draw = async () => {
        const i = await api("/api/vms/isos");
        const url = h("input", { class: "mono", placeholder: "https://cdimage.debian.org/.../debian-netinst.iso" });
        const list = i.isos.length ? table(["File", "Size", ""], i.isos.map(f => h("tr", null, h("td", { class: "mono" }, f.name), h("td", null, bytes(f.size)),
          h("td", { class: "act" }, h("button", { class: "sm danger", onclick: () => confirmBox(`Delete ${f.name}?`, "VMs already installed from it are not affected.", "Delete", async () => { await act(() => api("/api/vms/isos", { action: "delete", name: f.name }), "Deleted"); m.close(); isoLibrary(); }, true) }, "Delete")))), "") : h("div", { class: "empty" }, "No install discs yet.");
        const body = h("div", null, list, h("div", { class: "gap" }), field("Download from a link (https, ends in .iso)", url),
          h("p", { class: "muted", style: "font-size:.85rem" }, `Or copy files into ${i.dir} on the server (for example with scp or from your desktop).`));
        return { body, url };
      };
      const { body, url } = await draw();
      const m = modal("Install discs", body, [{ label: "Close" }, { label: "Download", primary: true, close: false, fn: async close => {
        if (!url.value.trim()) return false;
        const r = await act(() => api("/api/vms/isos", { action: "download", url: url.value.trim() }));
        if (r && r.job) { close(); jobModal(r.job, "Downloading install disc", ok => { if (ok) toast("Download finished"); }); }
        return false; } }], true);
    }
  });
};

PAGES.containers = el => {
  const load = live(el, 6000, async () => {
    const d = await api("/api/containers");
    const list = Array.isArray(d.containers) ? d.containers : [];
    const call = (name, action, ok) => async () => { await act(() => api("/api/containers", { name, action }), ok); load(); };
    const rows = list.map(c => {
      const name = (c.Names && c.Names[0]) || (c.Id || "").slice(0, 12), on = c.State === "running";
      const ports = (c.Ports || []).map(p => p.host_port ? `${p.host_port}→${p.container_port}` : p.container_port).join(", ");
      return h("tr", null, h("td", null, h("strong", null, name)), h("td", { class: "mono" }, c.Image || ""),
        h("td", null, badge(c.State || "?", on ? "ok" : c.State === "exited" ? "warn" : "")), h("td", { class: "muted" }, c.Status || ""), h("td", { class: "mono" }, ports),
        h("td", { class: "act" }, h("button", { class: "sm", onclick: () => logsModal(name) }, "Logs"), " ",
          on ? [h("button", { class: "sm", title: "A command line inside this container (needs the web terminal turned on)", onclick: () => termModal(`Shell: ${name}`, "/api/terminal/ws?container=" + encodeURIComponent(name), "This is a root shell inside the container. Everything you do is written to the audit log.") }, "Shell"), " "] : null,
          on ? [h("button", { class: "sm", onclick: call(name, "restart", "Restarted") }, "Restart"), " ", h("button", { class: "sm danger", onclick: () => confirmBox(`Stop ${name}?`, "The container stops until you start it again.", "Stop", call(name, "stop", "Stopped"), true) }, "Stop")]
            : h("button", { class: "sm primary", onclick: call(name, "start", "Started") }, "Start")));
    });
    put(el, h("h1", null, "Containers"), h("p", { class: "sub" }, "Podman containers: Pi-hole and the apps you install."),
      d.error ? h("div", { class: "banner" }, d.error) : null,
      h("div", { class: "card tight" }, table(["Name", "Image", "State", "Status", "Ports", ""], rows, "No containers yet. Install an app from the Apps page, or run your own with podman.")));
  });
  async function logsModal(name) {
    const pre = h("pre", { class: "log" }, "Loading…");
    modal(`Logs: ${name}`, pre, [{ label: "Close" }], true);
    try { const r = await api("/api/containers?logs=" + encodeURIComponent(name)); pre.textContent = r.logs || "(no output)"; pre.scrollTop = pre.scrollHeight; }
    catch (e) { pre.textContent = e.message; }
  }
};

PAGES.apps = el => {
  const load = live(el, 30000, async () => {
    const d = await api("/api/apps");
    const apps = [
      ["homeassistant", "Home Assistant", "Home automation hub for lights, sensors and routines."],
      ["jellyfin", "Jellyfin", "A second media server that runs next to Plex."],
      ["arr", "Media automation", "Sonarr, Radarr, Prowlarr and qBittorrent."],
      ["ollama", "Ollama", "Run AI language models on this server. API on port 11434 for your LAN."],
      ["uptime-kuma", "Uptime Kuma", "Watch your websites, servers and services and get alerted when one goes down."],
      ["syncthing", "Syncthing", "Keep folders in sync between this server, your PC and your phone, without a cloud."],
      ["navidrome", "Navidrome", "Stream your music collection (from the media library) to any Subsonic app."],
      ["audiobookshelf", "Audiobookshelf", "Audiobooks and podcasts with progress sync for phones."],
      ["vpn-torrent", "Torrents through a VPN", "qBittorrent that can only reach the internet through your OpenVPN provider (PureVPN works). If the VPN drops, it has no connection."],
    ];
    const installed = a => new RegExp(`^\\s*${a}\\b.*\\b(installed|running|active)\\b`, "mi").test(d.text || "") && !new RegExp(`^\\s*${a}\\b.*not installed`, "mi").test(d.text || "");
    put(el, h("h1", null, "Apps"), h("p", { class: "sub" }, "One-click apps that run as containers and are reachable from your LAN only."),
      d.error ? h("div", { class: "banner" }, d.error) : null,
      h("div", { class: "grid g2" }, apps.map(([id, name, blurb]) => { const on = installed(id);
        return h("div", { class: "card" }, h("div", { class: "row sp" }, h("h2", { style: "margin:0" }, name), badge(on ? "Installed" : "Not installed", on ? "ok" : "")),
          h("p", { class: "muted" }, blurb), on
            ? h("button", { class: "danger", onclick: () => confirmBox(`Remove ${name}?`, "The app stops and its firewall rules close. Its data in /srv/apps is kept.", "Remove", () => startJob("/api/apps", { app: id, action: "remove" }, `Removing ${name}`, load), true) }, "Remove")
            : h("button", { class: "primary", onclick: () => id === "vpn-torrent" ? vpnForm() : startJob("/api/apps", { app: id, action: "install" }, `Installing ${name}`, load) }, id === "vpn-torrent" ? "Set up…" : "Install"),
          on && id === "vpn-torrent" ? h("button", { style: "margin-left:8px", onclick: vpnForm }, "Change VPN profile") : null); })),
      h("div", { class: "gap" }), h("div", { class: "card" }, h("h2", null, "Status"), h("pre", { class: "log" }, d.text || "")));
    function vpnForm() {
      const file = h("input", { type: "file", accept: ".ovpn,.conf,text/plain" }), user = h("input", { placeholder: "VPN username", autocomplete: "off" }),
        pass = h("input", { type: "password", placeholder: "VPN password", autocomplete: "new-password" });
      modal("VPN profile for torrents", h("div", null,
        h("p", { class: "muted", style: "font-size:.9rem" }, "From your VPN account, download an OpenVPN profile (.ovpn) for the server you want, and use your VPN login (for PureVPN this is the separate VPN username and password, not your website login)."),
        field("OpenVPN profile (.ovpn)", file), field("VPN username", user), field("VPN password", pass),
        h("p", { class: "muted", style: "font-size:.85rem" }, "The profile and login are stored on this server, readable only by the system administrator. Installing starts the VPN and qBittorrent (web UI on port 8091).")),
        [{ label: "Cancel" }, { label: "Save and install", primary: true, close: false, fn: async close => {
          const f = file.files[0]; if (!f) { toast("Choose the .ovpn file", true); return false; }
          if (f.size > 262144) { toast("That file is too large", true); return false; }
          const ovpn = await f.text();
          const r = await act(() => api("/api/apps/vpn", { ovpn, user: user.value.trim(), password: pass.value }));
          if (r) { close(); startJob("/api/apps", { app: "vpn-torrent", action: "install" }, "Installing torrents through VPN", load); }
          return false; } }], true);
    }
  });
};

const TOOL_NAMES = {
  pentest: "Penetration testing", netmon: "Network monitoring", hardening: "Security hardening", devtools: "Programming tools",
  embedded: "Embedded and firmware", adminutils: "Admin tools", vscode: "Visual Studio Code", "android-studio": "Android Studio",
  emulation: "Game console emulators (RetroArch, Dolphin, PCSX2)", gaming: "Gaming and streaming (Steam, Proton, Sunshine)", dictation: "Voice typing (Super+H)", trillian: "Trillian (messenger)", discord: "Discord (chat)", claude: "Claude Desktop (Chat, Cowork, Claude Code)", brenduhnet: "BrenduhNet firmware (ESP-IDF, LVGL, CAN)", windows: "Windows apps (Wine, Bottles)", makers: "Electronics and CAD", wireless: "Wi-Fi and Bluetooth auditing", webtest: "Web application testing", recon: "Recon and OSINT", exploit: "Exploitation (Metasploit and more)", forensics: "Forensics and reverse engineering", fabrication: "3D printing and CNC (desktop)", repair: "Electronics repair bench", "kicad-3d": "KiCad 3D models (about 1 GB)", artcraft: "ArtCraft creative apps (early builds)", fingerprint: "Fingerprint reader (ThinkPad Validity, experimental)", printserver: "Machine control server", automotive: "Car diagnostics (OBD2, CAN, BMW, Toyota)", tablet: "Rugged tablet kit (LTE, RFID, auto-rotate)",
};

PAGES.tools = el => {
  const load = live(el, 30000, async () => {
    const d = await api("/api/tools");
    put(el, h("h1", null, "Toolkits"), h("p", { class: "sub" }, "Curated software bundles. Install what you need, when you need it."),
      d.error ? h("div", { class: "banner" }, d.error) : null,
      h("div", { class: "grid g2" }, d.tools.map(t => h("div", { class: "card" },
        h("div", { class: "row sp" }, h("h2", { style: "margin:0" }, TOOL_NAMES[t.id] || t.id), badge(t.installed ? "Installed" : "Not installed", t.installed ? "ok" : "")),
        h("p", { class: "muted" }, t.desc), t.desktop ? h("p", { class: "muted", style: "font-size:.82rem" }, "Needs a desktop environment.") : null,
        h("button", { class: t.installed ? "" : "primary", onclick: () => confirmBox(`${t.installed ? "Re-run" : "Install"} ${TOOL_NAMES[t.id] || t.id}?`,
          ["pentest", "wireless", "webtest", "recon", "exploit", "forensics"].includes(t.id) ? "Only use these tools on systems you own or are authorized to test. This downloads a lot of software." : "This downloads and installs software and can take several minutes.",
          "Install", () => startJob("/api/tools", { tool: t.id }, `Installing ${TOOL_NAMES[t.id] || t.id}`, load)) }, t.installed ? "Run again" : "Install")))));
  });
};

PAGES.streaming = el => {
  live(el, 8000, async () => {
    const s = await api("/api/streaming");
    const yes = (v, ok, no) => badge(v ? ok : no, v ? "ok" : "warn");
    put(el, h("h1", null, "Game streaming"), h("p", { class: "sub" }, "Steam Remote Play and Sunshine (Moonlight): what is ready and what is missing."),
      h("div", { class: "grid g2" },
        h("div", { class: "card" }, h("h2", null, "Graphics"),
          (s.gpus || []).length ? h("ul", null, s.gpus.map(g => h("li", { class: "mono" }, g))) : h("p", { class: "muted" }, "No GPU found."),
          s.nvidia ? h("p", null, "NVIDIA driver: ", h("span", { class: "mono" }, s.nvidia)) : null,
          h("h2", { style: "margin-top:16px" }, "Hardware video encoding"),
          (s.vaapiEncoders || []).length ? h("ul", null, s.vaapiEncoders.map(e => h("li", { class: "mono" }, e))) : h("p", { class: "muted" }, s.nvidia ? "NVENC via the NVIDIA driver." : "No VA-API encoders found (normal in a VM).")),
        h("div", { class: "card" }, h("h2", null, "Status"), h("dl", { class: "kv" },
          h("dt", null, "Steam"), h("dd", null, yes(s.steamRunning, "Running", "Not running")),
          h("dt", null, "Sunshine"), h("dd", null, yes(s.sunshineRunning, "Running", "Not installed or stopped")),
          h("dt", null, "Virtual monitor"), h("dd", null, yes(s.virtualMonitor, "On (works without a screen)", "Off")),
          h("dt", null, "GameMode"), h("dd", null, yes(s.gamemode, "Installed", "Missing")),
          h("dt", null, "Gamescope"), h("dd", null, yes(s.gamescope, "Installed", "Missing")),
          h("dt", null, "Map count"), h("dd", null, `${s.maxMapCount || "?"} ${Number(s.maxMapCount) >= 1048576 ? "(good)" : "(low: some games crash)"}`),
          h("dt", null, "Steam ports"), h("dd", null, yes(s.firewallSteam, "Open to LAN", "Closed")),
          h("dt", null, "Sunshine ports"), h("dd", null, yes(s.firewallSunshine, "Open to LAN", "Closed")))),
      ),
      h("p", { class: "muted" }, "Change what is installed with: sudo aouateos-setup  (Desktop step), or open ports on the Firewall page."));
  });
};

PAGES.names = el => {
  const load = live(el, 8000, async () => {
    const d = await api("/api/proxy");
    const rows = (d.routes || []).map(r => h("tr", null,
      h("td", null, h("a", { href: r.url, target: "_blank", rel: "noopener" }, r.url.replace(/^https:\/\//, "").replace(/\/$/, ""))),
      h("td", { class: "mono" }, r.target),
      h("td", { class: "act" }, h("button", { class: "sm danger", onclick: () => confirmBox(`Remove ${r.name}?`, "The address stops working. The program behind it is not touched.", "Remove", async () => { await act(() => api("/api/proxy", { action: "remove", name: r.name }), "Removed"); load(); }, true) }, "Remove"))));
    const toggle = on => confirmBox(on ? "Turn on web names?" : "Turn off web names?",
      on ? "Installs Caddy and puts the panel behind it. The panel restarts and this page reloads in a few seconds. It keeps working at the same address."
         : "The panel goes back to answering directly and your names stop working.",
      on ? "Turn on" : "Turn off", async () => { await act(() => api("/api/proxy", { action: on ? "enable" : "disable" })); toast("Working. Reload this page in about 20 seconds"); }, !on);
    put(el, h("h1", null, "Web names"), h("p", { class: "sub" }, "Open your services with names like https://plex.", d.domain || "box.lan", " instead of IP addresses and port numbers, with real HTTPS."),
      d.error ? h("div", { class: "banner" }, d.error) : null,
      h("div", { class: "card" }, h("div", { class: "toolbar" },
        h("div", { class: "grow" }, h("strong", null, "Web names are "), badge(d.enabled ? "on" : "off", d.enabled ? "ok" : "")),
        h("button", { class: d.enabled ? "" : "primary", onclick: () => toggle(!d.enabled) }, d.enabled ? "Turn off" : "Turn on")),
        h("p", { class: "muted", style: "font-size:.9rem" }, "Uses Caddy with its own private certificate authority, and Pi-hole answers for every name under ", h("span", { class: "mono" }, d.domain || ""), ". Devices that use this server for DNS find the names automatically.")),
      d.enabled ? [
        h("div", { class: "card" }, h("div", { class: "toolbar" },
          h("div", { class: "grow" }, h("strong", null, "Certificates: "), badge(d.mode === "public" ? "Let's Encrypt (public)" : "private, this network only", d.mode === "public" ? "ok" : ""),
            d.mode === "public" ? h("span", { class: "muted" }, "  " + d.domain) : null),
          d.mode === "public" ? h("button", { onclick: () => confirmBox("Go back to private names?", "Names return to the private certificate authority and stop being reachable from the internet.", "Go back", async () => { await act(() => api("/api/proxy", { action: "lan" }), "Switched back"); load(); }) }, "Use private names")
            : h("button", { onclick: publicForm }, "Use a real domain")),
          h("p", { class: "muted", style: "font-size:.9rem" }, d.mode === "public"
            ? "Each name needs a DNS record at your domain pointing to your home's public IP, and your router must forward ports 80 and 443 to this server. The admin panel itself stays reachable only from your own network."
            : "Own a domain? Switch to free Let's Encrypt certificates that every device and browser trusts with no setup.")),
        h("div", { class: "gap" }),
        h("div", { class: "toolbar" }, h("button", { class: "primary", onclick: addForm }, "Add a name"),
          d.ca ? h("a", { class: "btn", href: "/api/proxy/ca", download: "aouateos-root-ca.crt" }, "Download the certificate") : null),
        h("div", { class: "card tight" }, table(["Address", "Goes to", ""], rows, "No names yet. Add one, for example plex → 127.0.0.1:32400.")),
        h("p", { class: "muted", style: "font-size:.9rem" }, "To get rid of browser warnings, install the certificate once on each device (Trusted Root / Authorities). Only trust it on devices you own.")] : null);
    function publicForm() {
      const dom = h("input", { class: "mono", placeholder: "home.example.com", autocomplete: "off" }), em = h("input", { type: "email", placeholder: "you@example.com", autocomplete: "off" });
      modal("Use a real domain", h("div", null, field("Domain you own (names become plex.<domain>)", dom), field("Your email (Let's Encrypt sends expiry warnings here)", em),
        h("p", { class: "muted", style: "font-size:.85rem" }, "Before names work from outside: create DNS records (a wildcard *.<domain> or one per name) pointing to your public IP, and forward ports 80 and 443 on your router to this server. Anything you add as a name becomes reachable from the internet, so make sure the program behind it has its own login.")),
        [{ label: "Cancel" }, { label: "Switch", primary: true, close: false, fn: async close => {
          const r = await act(() => api("/api/proxy", { action: "public", domain: dom.value.trim().toLowerCase(), email: em.value.trim() }), "Switched to public names"); if (r) { close(); load(); } return false; } }]);
    }
    function addForm() {
      const name = h("input", { placeholder: "plex", autocomplete: "off" }), target = h("input", { class: "mono", placeholder: "127.0.0.1:32400" });
      modal("Add a name", h("div", null, field("Name", name), field("Where it points (address:port, or https://address:port)", target),
        h("p", { class: "muted", style: "font-size:.85rem" }, "Plex is 127.0.0.1:32400, Pi-hole is https://127.0.0.1:8443, Cockpit-style tools usually https://127.0.0.1:9090.")),
        [{ label: "Cancel" }, { label: "Add", primary: true, close: false, fn: async close => {
          const r = await act(() => api("/api/proxy", { action: "add", name: name.value.trim().toLowerCase(), target: target.value.trim() }), "Added"); if (r) { close(); load(); } return false; } }]);
    }
  });
};

PAGES.cbackups = el => {
  const load = live(el, 15000, async () => {
    const d = await api("/api/cbackups");
    const rows = (d.backups || []).map(b => h("tr", null,
      h("td", null, h("strong", null, b.name), h("div", { class: "muted" }, b.timeMachine ? "Mac (Time Machine)" : "Windows / Linux")),
      h("td", null, b.user), h("td", null, bytes(b.usedBytes) + (b.quotaGB ? " of " + b.quotaGB + " GB" : "")),
      h("td", { class: "act" },
        h("button", { class: "sm", onclick: () => how(b) }, "How to connect"), " ",
        h("button", { class: "sm danger", onclick: () => confirmBox("Stop backups for " + b.name + "?", "The backup folder stops being shared. The backups already in it are kept on this server.", "Stop sharing", async () => {
          await act(() => api("/api/cbackups/remove", { name: b.name }), "Stopped"); load(); }, true) }, "Stop"))));
    put(el, h("h1", null, "Computer backups"), h("p", { class: "sub" }, "A private backup space on this server for each Mac, Windows or Linux computer in your home or office."),
      h("div", { class: "toolbar" }, h("button", { class: "primary", onclick: () => addForm(d) }, "Add a computer")),
      h("div", { class: "card tight" }, table(["Computer", "Login", "Used", ""], rows, "No computers yet. Add one to get started.")));
    function how(b) {
      const host = d.host || "this-server";
      modal("Connect " + b.name, h("div", null, b.timeMachine
        ? h("ol", null, h("li", null, "On the Mac open System Settings → General → Time Machine → Add Backup Disk."), h("li", null, `Choose “${b.share}” on ${host}.`), h("li", null, `Sign in as ${b.user} with that user's Samba password (set on the Shares page).`))
        : h("ol", null, h("li", null, `Windows: File Explorer → right-click This PC → Map network drive → \\\\${host}\\${b.share}. Then Settings → Backup (or File History) → pick that drive.`),
            h("li", null, `Linux: connect to smb://${host}/${b.share} and point your backup tool (Déjà Dup, Back In Time) at it.`),
            h("li", null, `Sign in as ${b.user} with that user's Samba password.`))),
        [{ label: "Close" }]);
    }
  });
  function addForm(d) {
    const name = h("input", { placeholder: "chris-macbook", autocomplete: "off" }),
      kind = h("select", null, h("option", { value: "mac" }, "Mac (Time Machine)"), h("option", { value: "other" }, "Windows or Linux")),
      user = h("select", null, (d.users || []).map(u => h("option", { value: u }, u))),
      quota = h("input", { type: "number", min: 0, value: 0 });
    modal("Add a computer", h("div", null, field("Computer name", name), field("Type", kind), field("Whose login backs it up", user),
      field("Size limit in GB (0 = no limit)", quota),
      h("p", { class: "muted", style: "font-size:.85rem" }, "The login must be a Samba user (Shares page → add one). Only that login can open this backup space.")),
      [{ label: "Cancel" }, { label: "Add", primary: true, close: false, fn: async close => {
        const r = await act(() => api("/api/cbackups/add", { name: name.value.trim(), kind: kind.value, user: user.value, quotaGB: Number(quota.value) || 0 }), "Added");
        if (r) { close(); load(); } return false; } }]);
  }
};

PAGES.fm = el => {
  let root = "", path = "";
  try { const st = JSON.parse(sessionStorage.getItem("fmStart") || "null"); if (st) { root = st.root; path = st.path; sessionStorage.removeItem("fmStart"); } } catch (e) { /* open at the top */ }
  const q = () => `root=${encodeURIComponent(root)}&path=${encodeURIComponent(path)}`;
  const join = n => (path ? path + "/" : "") + n;
  const op = (body, ok) => act(() => api("/api/fm/op", Object.assign({ root, path }, body)), ok);
  const load = async () => {
    const d = await api("/api/fm" + (root ? "?" + q() : ""));
    if (!root) {
      put(el, h("h1", null, "File manager"), h("p", { class: "sub" }, "Browse, upload, download, rename and delete files on this server."),
        h("div", { class: "card tight" }, table(["Location", ""], (d.roots || []).map(r => h("tr", null, h("td", null, h("strong", null, r.name)),
          h("td", { class: "act" }, h("button", { class: "sm primary", onclick: () => { root = r.id; path = ""; load(); } }, "Open")))), "No locations available.")));
      return;
    }
    const parts = path ? path.split("/") : [];
    const crumbs = [h("a", { href: "#", onclick: e => { e.preventDefault(); root = ""; path = ""; load(); } }, "Locations"), " / ",
      h("a", { href: "#", onclick: e => { e.preventDefault(); path = ""; load(); } }, root.replace(/^share:/, ""))];
    parts.forEach((p, i) => crumbs.push(" / ", h("a", { href: "#", onclick: e => { e.preventDefault(); path = parts.slice(0, i + 1).join("/"); load(); } }, p)));
    const rows = d.entries.map(f => h("tr", null,
      h("td", null, f.dir ? h("a", { href: "#", onclick: e => { e.preventDefault(); path = join(f.name); load(); } }, "📁 " + f.name) : "📄 " + f.name + (f.link ? " (link)" : "")),
      h("td", null, f.dir ? "" : bytes(f.size)), h("td", null, new Date(f.time * 1000).toLocaleDateString()),
      h("td", { class: "act" },
        f.dir ? null : h("a", { class: "btn sm", href: `/api/fm/download?root=${encodeURIComponent(root)}&path=${encodeURIComponent(join(f.name))}` }, "Download"), " ",
        h("button", { class: "sm", onclick: () => {
          const n = h("input", { type: "text", value: f.name });
          modal("Rename", field("New name", n), [{ label: "Cancel" }, { label: "Rename", primary: true, close: false, fn: async close => {
            if (await op({ action: "rename", name: f.name, to: n.value.trim() }, "Renamed")) { close(); load(); } return false; } }]);
        } }, "Rename"), " ",
        h("button", { class: "sm danger", onclick: () => confirmBox("Delete " + f.name + "?", f.dir ? "This deletes the folder and everything inside it. It can't be undone." : "This can't be undone.", "Delete", async () => {
          if (await op({ action: "delete", name: f.name, recursive: f.dir }, "Deleted")) load();
        }, true) }, "Delete"))));
    const pick = h("input", { type: "file", multiple: true, style: "display:none", onchange: async () => {
      const files = [...pick.files]; if (!files.length) return;
      const fd = new FormData(); files.forEach(f => fd.append("file", f, f.name));
      toast("Uploading " + files.length + " file(s)…");
      try {
        const r = await fetch("/api/fm/upload?" + q(), { method: "POST", headers: { "X-CSRF-Token": csrf }, body: fd });
        const j = await r.json().catch(() => ({}));
        if (!r.ok) throw new Error(j.error || "Upload failed");
        toast("Uploaded"); 
      } catch (e) { toast(e.message, true); }
      load();
    } });
    put(el, h("h1", null, "File manager"), h("p", { class: "sub" }, crumbs),
      h("div", { class: "toolbar" }, h("button", { class: "primary", onclick: () => pick.click() }, "Upload files"), pick,
        h("button", { onclick: () => {
          const n = h("input", { type: "text", placeholder: "Folder name" });
          modal("New folder", field("Name", n), [{ label: "Cancel" }, { label: "Create", primary: true, close: false, fn: async close => {
            if (await op({ action: "mkdir", name: n.value.trim() }, "Folder created")) { close(); load(); } return false; } }]);
        } }, "New folder")),
      h("div", { class: "card tight" }, table(["Name", "Size", "Changed", ""], rows, "This folder is empty.")));
  };
  load();
};

PAGES.files = el => {
  let share = "", path = "";
  const load = async () => {
    const d = await api("/api/files" + (share ? `?share=${encodeURIComponent(share)}&path=${encodeURIComponent(path)}` : ""));
    if (!share) {
      put(el, h("h1", null, "Files"), h("p", { class: "sub" }, "Browse your shared folders and make download links for people outside your network."),
        h("div", { class: "card tight" }, table(["Share", ""], (d.shares || []).map(n => h("tr", null, h("td", null, h("strong", null, n)),
          h("td", { class: "act" }, h("button", { class: "sm primary", onclick: () => { share = n; path = ""; load(); } }, "Open")))), "No shares yet. Add one on the Shares page.")));
      return;
    }
    const parts = path ? path.split("/") : [];
    const crumbs = [h("a", { href: "#", onclick: e => { e.preventDefault(); share = ""; path = ""; load(); } }, "Shares"), " / ",
      h("a", { href: "#", onclick: e => { e.preventDefault(); path = ""; load(); } }, share)];
    parts.forEach((p, i) => crumbs.push(" / ", h("a", { href: "#", onclick: e => { e.preventDefault(); path = parts.slice(0, i + 1).join("/"); load(); } }, p)));
    const rows = d.entries.map(f => h("tr", null,
      h("td", null, f.dir ? h("a", { href: "#", onclick: e => { e.preventDefault(); path = (path ? path + "/" : "") + f.name; load(); } }, "📁 " + f.name) : "📄 " + f.name),
      h("td", null, f.dir ? "" : bytes(f.size)), h("td", null, new Date(f.time * 1000).toLocaleDateString()),
      h("td", { class: "act" }, h("button", { class: "sm", onclick: () => linkForm(share, (path ? path + "/" : "") + f.name, f.name, f.dir) }, "Share link"))));
    put(el, h("h1", null, "Files"), h("p", { class: "sub" }, crumbs),
      h("div", { class: "toolbar" }, path ? h("button", { onclick: () => linkForm(share, path, parts[parts.length - 1], true) }, "Share this folder") : null),
      h("div", { class: "card tight" }, table(["Name", "Size", "Changed", ""], rows, "This folder is empty.")));
  };
  load();
};

function linkForm(shareName, p, name, dir, done) {
  const hours = h("select", null, [["1", "1 hour"], ["24", "1 day"], ["168", "7 days"], ["720", "30 days"], ["8760", "1 year"]].map(([v, t]) => h("option", { value: v, selected: v === "168" }, t))),
    pw = h("input", { type: "text", placeholder: "Optional, 8+ characters", autocomplete: "off" }),
    max = h("input", { type: "number", min: 0, value: 0 });
  modal("Share " + name, h("div", null, h("p", { class: "muted" }, dir ? "Anyone with the link can download this folder as a .zip." : "Anyone with the link can download this file."),
    field("Link stops working after", hours), field("Password", pw), field("Download limit (0 = unlimited)", max),
    h("p", { class: "muted", style: "font-size:.85rem" }, "Give the password to people separately from the link.")),
    [{ label: "Cancel" }, { label: "Create link", primary: true, close: false, fn: async close => {
      const r = await act(() => api("/api/links", { share: shareName, path: p, hours: Number(hours.value), password: pw.value, maxDownloads: Number(max.value) }));
      if (r) { close(); linkCreated(r.link); if (done) done(); }
      return false; } }]);
}
function linkCreated(l) {
  const box = h("input", { class: "mono", readonly: true, value: l.url });
  modal("Link ready", h("div", null, h("p", { class: "muted" }, "Copy it now or find it later under Share links."), box),
    [{ label: "Close" }, { label: "Copy", primary: true, close: false, fn: async () => { try { await navigator.clipboard.writeText(l.url); toast("Copied"); } catch { box.select(); toast("Press Ctrl+C to copy", true); } return false; } }]);
  box.select();
}

PAGES.links = el => {
  const load = live(el, 10000, async () => {
    const d = await api("/api/links");
    const t = d.tunnel || {}, on = t.active === "active" && d.publicURL;
    const rows = d.links.map(l => h("tr", null,
      h("td", null, h("strong", null, l.name), h("div", { class: "muted" }, l.share + "/" + l.path)),
      h("td", null, l.active ? badge("active", "ok") : badge("ended", "")), h("td", null, new Date(l.expires * 1000).toLocaleString()),
      h("td", null, l.count + (l.maxDownloads ? " of " + l.maxDownloads : "")), h("td", null, l.password ? "yes" : "no"),
      h("td", { class: "act" }, l.url ? h("button", { class: "sm", onclick: async () => { try { await navigator.clipboard.writeText(l.url); toast("Copied"); } catch { toast(l.url); } } }, "Copy link") : null, " ",
        h("button", { class: "sm danger", onclick: () => confirmBox(`Withdraw the link to ${l.name}?`, "The address stops working immediately. The file is not touched.", "Withdraw", async () => { await act(() => api("/api/links/delete", { id: l.id }), "Link withdrawn"); load(); }, true) }, "Withdraw"))));
    put(el, h("h1", null, "Share links"), h("p", { class: "sub" }, "Let people outside your network download a file or folder over HTTPS. Pick the file on the Files page."),
      h("div", { class: "card" }, h("div", { class: "toolbar" },
        h("div", { class: "grow" }, h("strong", null, "Public access is "), badge(on ? "connected" : "not connected", on ? "ok" : "warn"), d.publicURL ? h("span", { class: "muted mono" }, "  " + d.publicURL) : null),
        h("button", { class: on ? "" : "primary", onclick: on ? disconnect : connectForm }, on ? "Disconnect" : "Set up")),
        h("p", { class: "muted", style: "font-size:.9rem" }, "Uses a Cloudflare Tunnel: this server makes an outbound connection, so you open no ports and your home address stays hidden. Only these links are reachable from outside. The admin panel is not.")),
      h("div", { class: "card tight" }, table(["Item", "State", "Expires", "Downloads", "Password", ""], rows, "No links yet.")));
    function disconnect() {
      confirmBox("Disconnect public access?", "All links stop working from outside until you set it up again.", "Disconnect", async () => { await act(() => api("/api/links/public", { action: "disconnect" }), "Disconnected"); load(); }, true);
    }
    function connectForm() {
      const url = h("input", { class: "mono", placeholder: "https://files.example.com" }), token = h("input", { class: "mono", placeholder: "Paste the tunnel token", autocomplete: "off" });
      modal("Set up public access", h("div", null,
        h("ol", { class: "muted", style: "padding-left:1.2em;font-size:.9rem" },
          h("li", null, "In Cloudflare, open Zero Trust → Networks → Tunnels and create a tunnel (type: Cloudflared)."),
          h("li", null, "Copy the token it shows for installing the connector."),
          h("li", null, "Add a public hostname, for example files.example.com, with service type HTTP and URL localhost:8088."),
          h("li", null, "Paste the address and token below.")),
        field("Public address", url), field("Tunnel token", token)),
        [{ label: "Cancel" }, { label: "Connect", primary: true, close: false, fn: async close => {
          const r = await act(() => api("/api/links/public", { action: "connect", url: url.value.trim(), token: token.value.trim() }), "Connected"); if (r) { close(); load(); } return false; } }], true);
    }
  });
};

const remoteWG = el => {
  const load = live(el, 10000, async () => {
    const d = await api("/api/wg"), on = d.active === "active";
    const ago = x => x === "never" ? "never connected" : Number(x) < 90 ? "connected now" : Number(x) < 3600 ? Math.round(x / 60) + " min ago" : Number(x) < 86400 ? Math.round(x / 3600) + " h ago" : Math.round(x / 86400) + " days ago";
    const rows = (d.peers || []).map(p => h("tr", null, h("td", null, h("strong", null, p.name)), h("td", { class: "mono" }, p.address), h("td", null, ago(p.handshake)),
      h("td", { class: "act" }, h("button", { class: "sm", onclick: () => showDevice(p.name) }, "Show setup"), " ",
        h("button", { class: "sm danger", onclick: () => confirmBox(`Remove ${p.name}?`, "That device can no longer connect.", "Remove", async () => { await act(() => api("/api/wg", { action: "remove", name: p.name }), "Removed"); load(); }, true) }, "Remove"))));
    put(el, h("h1", null, "Remote access"), h("p", { class: "sub" }, "Connect your phone or laptop to your home network and its Pi-hole from anywhere, over WireGuard."),
      d.error ? h("div", { class: "banner" }, d.error) : null,
      h("div", { class: "card" }, h("div", { class: "toolbar" },
        h("div", { class: "grow" }, h("strong", null, "Remote access is "), badge(d.configured ? (on ? "on" : "off") : "not set up", on ? "ok" : "warn"), d.endpoint ? h("span", { class: "muted mono" }, "  " + d.endpoint + ":" + d.port) : null),
        !d.configured || !on ? h("button", { class: "primary", onclick: setup }, d.configured ? "Turn on" : "Set up") : h("button", { onclick: () => confirmBox("Turn off remote access?", "Devices can't connect until you turn it back on. Their keys are kept.", "Turn off", async () => { await act(() => api("/api/wg", { action: "off" }), "Turned off"); load(); }, true) }, "Turn off")),
        h("p", { class: "muted", style: "font-size:.9rem" }, "On your router, forward UDP port 51820 to this server. Only devices with a key from here can connect.")),
      d.configured ? [h("div", { class: "toolbar" }, h("button", { class: "primary", onclick: addForm }, "Add a device")),
        h("div", { class: "card tight" }, table(["Device", "Address", "Last seen", ""], rows, "No devices yet."))] : null);
    function setup() {
      const ep = h("input", { class: "mono", placeholder: "home.example.com or your public IP" });
      modal("Set up remote access", h("div", null, field("Your home's public address", ep),
        h("p", { class: "muted", style: "font-size:.85rem" }, "Use a dynamic-DNS name if your internet provider changes your IP. Find your current one at any \"what is my IP\" site.")),
        [{ label: "Cancel" }, { label: "Set up", primary: true, close: false, fn: async close => { close(); startJob("/api/wg", { action: "init", endpoint: ep.value.trim() }, "Setting up remote access", load); return false; } }]);
    }
    function addForm() {
      const name = h("input", { placeholder: "chris-phone", autocomplete: "off" });
      modal("Add a device", h("div", null, field("Name (lowercase letters, digits, dashes)", name)),
        [{ label: "Cancel" }, { label: "Add", primary: true, close: false, fn: async close => {
          const n = name.value.trim().toLowerCase(); const r = await act(() => api("/api/wg", { action: "add", name: n })); if (r) { close(); load(); showDevice(n); } return false; } }]);
    }
    async function showDevice(n) {
      let r; try { r = await api("/api/wg", { action: "show", name: n }); } catch (e) { toast(e.message, true); return; }
      const qr = h("div", { style: "background:#fff;padding:8px;border-radius:10px;width:230px;margin:0 auto" });
      if (r.qr) { try { const doc = new DOMParser().parseFromString(r.qr, "image/svg+xml").documentElement; doc.setAttribute("width", "214"); doc.setAttribute("height", "214"); qr.append(document.importNode(doc, true)); } catch { /* no QR */ } }
      modal(`Set up ${n}`, h("div", null, h("p", { class: "muted" }, "On a phone: install the WireGuard app, tap + and scan this code. On a computer: import the config below."), qr,
        h("pre", { class: "log", style: "margin-top:12px;font-size:.78rem;user-select:all" }, r.config), h("p", { class: "muted", style: "font-size:.82rem" }, "This config contains the device's private key. Don't share it.")), [{ label: "Close" }], true);
    }
  });
};

PAGES.ups = el => {
  const load = live(el, 10000, async () => {
    const d = await api("/api/ups"), r = d.readings || {};
    const st = r["ups.status"] || "", onBatt = /OB/.test(st), low = /LB/.test(st);
    const dur = s => { const m = Math.round(Number(s) / 60); return isNaN(m) ? "–" : m + " min"; };
    const tile = (label, val) => h("div", { class: "card stat" }, h("div", { class: "lbl" }, label), h("div", { class: "val" }, val));
    put(el, h("h1", null, "UPS"), h("p", { class: "sub" }, "Battery backup monitoring. If the power fails and the battery runs low, the server shuts down cleanly and sends you an alert."),
      d.error ? h("div", { class: "banner" }, d.error) : null,
      h("div", { class: "card" }, h("div", { class: "toolbar" },
        h("div", { class: "grow" }, h("strong", null, "UPS monitoring is "), badge(d.configured ? (d.reachable ? "on" : "not responding") : "off", d.configured && d.reachable ? "ok" : "warn")),
        d.configured ? h("button", { class: "danger", onclick: () => confirmBox("Turn off UPS monitoring?", "The server will no longer shut itself down when the battery is low.", "Turn off", async () => { await act(() => api("/api/ups", { action: "disable" }), "Turned off"); load(); }, true) }, "Turn off")
          : h("button", { class: "primary", onclick: () => startJob("/api/ups", { action: "setup" }, "Setting up UPS monitoring", load) }, "Detect and set up")),
        d.configured ? null : h("p", { class: "muted", style: "font-size:.9rem" }, "Plug the UPS into this server with its USB cable first. Most APC, CyberPower, Eaton and Tripp Lite models work.")),
      d.configured && d.reachable ? [h("div", { class: "gap" }),
        onBatt ? h("div", { class: "banner" }, low ? "Running on battery and the battery is low. The server is about to shut down." : "Running on battery. Power has failed.") : null,
        h("div", { class: "grid g4" }, tile("Status", onBatt ? "On battery" : /OL/.test(st) ? "On mains power" : st || "–"), tile("Battery", (r["battery.charge"] || "–") + "%"),
          tile("Runtime left", dur(r["battery.runtime"])), tile("Load", (r["ups.load"] || "–") + "%")),
        h("p", { class: "muted", style: "font-size:.9rem" }, [r["ups.mfr"], r["ups.model"]].filter(Boolean).join(" "))] : null);
  });
};

PAGES.wol = el => {
  const load = live(el, 15000, async () => {
    const d = await api("/api/wol"), ms = d.machines || [];
    const name = h("input", { placeholder: "Name, e.g. Desktop", maxlength: 32 }), mac = h("input", { placeholder: "MAC address, aa:bb:cc:dd:ee:ff", maxlength: 17 });
    put(el, h("h1", null, "Wake-on-LAN"), h("p", { class: "sub" }, "Wake computers on your network with a magic packet, and let other computers wake this one."),
      d.error ? h("div", { class: "banner" }, d.error) : null,
      h("div", { class: "card" }, h("h2", null, "This machine"),
        d.interface ? [h("dl", { class: "kv" }, h("dt", null, "Network port"), h("dd", null, d.interface), h("dt", null, "MAC address"), h("dd", null, d.mac),
          h("dt", null, "Wake on magic packet"), h("dd", null, badge(d.enabled ? "on" : d.supported ? "off" : "not supported", d.enabled ? "ok" : "warn"))),
          d.supported ? h("div", { class: "row wrap" }, h("button", { class: d.enabled ? "" : "primary", onclick: async () => { await act(() => api("/api/wol", { action: d.enabled ? "disable" : "enable" }), d.enabled ? "Turned off" : "Turned on"); load(); } }, d.enabled ? "Turn off" : "Turn on")) : null,
          h("p", { class: "muted", style: "font-size:.85rem" }, "Also enable Wake on LAN in the BIOS if the machine doesn't wake. It works over Ethernet, not Wi-Fi.")]
          : h("p", { class: "muted" }, "No wired network port found. Wake-on-LAN needs Ethernet.")),
      h("div", { class: "gap" }),
      h("div", { class: "card" }, h("h2", null, "Machines to wake"),
        ms.length ? h("table", null, h("tbody", null, ms.map(m => h("tr", null, h("td", null, m.name), h("td", { class: "muted" }, m.mac),
          h("td", { class: "act" }, h("button", { class: "sm primary", onclick: async () => { await act(() => api("/api/wol", { action: "wake", name: m.name }), "Wake-up sent to " + m.name); } }, "Wake"), " ",
            h("button", { class: "sm danger", onclick: () => confirmBox("Remove " + m.name + "?", "It is only removed from this list.", "Remove", async () => { await act(() => api("/api/wol", { action: "remove", name: m.name }), "Removed"); load(); }, true) }, "Remove")))))) : h("p", { class: "muted" }, "No machines yet."),
        h("div", { class: "row wrap", style: "margin-top:12px" }, name, mac, h("button", { onclick: async () => { await act(() => api("/api/wol", { action: "add", name: name.value.trim(), mac: mac.value.trim() }), "Added"); load(); } }, "Add"))));
  });
};

PAGES.schedule = el => {
  const PRESETS = [["", "Custom command"], ["/usr/sbin/aouateos-backup run", "Back up now"], ["/usr/sbin/aouateos-snapshot create --kind manual Scheduled restore point", "Take a restore point"], ["/usr/sbin/aouateos-check", "Security and health check"], ["/usr/sbin/aouateos-autoupdate now", "Update AouateOS from GitHub"], ["/usr/sbin/shutdown -r now", "Restart this machine"]];
  const load = live(el, 30000, async () => {
    const d = await api("/api/schedule"), ts = d.tasks || [];
    const name = h("input", { placeholder: "Name", maxlength: 40 }), cmd = h("input", { placeholder: "Command to run as root", maxlength: 500, style: "flex:1;min-width:260px" });
    const kind = h("select", null, [["daily", "Every day"], ["weekly", "Every week"], ["monthly", "Every month"], ["hourly", "Every hour"], ["boot", "A few minutes after boot"]].map(([v, l]) => h("option", { value: v }, l)));
    const day = h("select", null, ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].map(x => h("option", { value: x }, x)));
    const dom = h("input", { type: "number", min: 1, max: 28, value: 1, style: "width:70px" });
    const time = h("input", { type: "time", value: "03:30" });
    const preset = h("select", { onchange: () => { if (preset.value) { cmd.value = preset.value; if (!name.value) name.value = preset.selectedOptions[0].textContent; } } }, PRESETS.map(([v, l]) => h("option", { value: v }, l)));
    const sync = () => { day.style.display = kind.value === "weekly" ? "" : "none"; dom.style.display = kind.value === "monthly" ? "" : "none"; time.style.display = ["daily", "weekly", "monthly"].includes(kind.value) ? "" : "none"; };
    kind.onchange = sync; sync();
    put(el, h("h1", null, "Scheduled tasks"), h("p", { class: "sub" }, "Run a command on a schedule. A task that fails sends you an alert."),
      d.error ? h("div", { class: "banner" }, d.error) : null,
      h("div", { class: "card" }, h("h2", null, "Tasks"),
        ts.length ? h("table", null, h("thead", null, h("tr", null, ["Name", "When", "Next run", "Last run", ""].map(x => h("th", null, x)))),
          h("tbody", null, ts.map(t => h("tr", null, h("td", null, t.name, " ", t.on ? null : badge("off", "warn")), h("td", null, t.schedule), h("td", { class: "muted" }, t.next || "–"), h("td", { class: "muted" }, t.last),
            h("td", { class: "act" },
              h("button", { class: "sm", onclick: async () => { await act(() => api("/api/schedule", { action: "run", id: t.id }), "Started"); setTimeout(load, 2000); } }, "Run now"), " ",
              h("button", { class: "sm", onclick: async () => { const r = await api("/api/schedule", { action: "logs", id: t.id }); modal("Output: " + t.name, h("pre", { class: "log" }, r.log || "Nothing yet."), [{ label: "Close" }], true); } }, "Output"), " ",
              h("button", { class: "sm", onclick: async () => { await act(() => api("/api/schedule", { action: t.on ? "disable" : "enable", id: t.id }), t.on ? "Paused" : "Resumed"); load(); } }, t.on ? "Pause" : "Resume"), " ",
              h("button", { class: "sm danger", onclick: () => confirmBox("Delete " + t.name + "?", "It will no longer run.", "Delete", async () => { await act(() => api("/api/schedule", { action: "remove", id: t.id }), "Deleted"); load(); }, true) }, "Delete")))))) : h("p", { class: "muted" }, "No tasks yet.")),
      h("div", { class: "gap" }),
      h("div", { class: "card" }, h("h2", null, "New task"),
        h("div", { class: "row wrap" }, name, kind, day, dom, time),
        h("div", { class: "row wrap", style: "margin-top:8px" }, preset, cmd),
        h("div", { class: "row wrap", style: "margin-top:8px" }, h("button", { class: "primary", onclick: async () => {
          await act(() => api("/api/schedule", { action: "add", name: name.value.trim(), kind: kind.value, day: kind.value === "monthly" ? dom.value : day.value, time: time.value, command: cmd.value }), "Task added"); load(); } }, "Add task")),
        h("p", { class: "muted", style: "font-size:.85rem" }, "Commands run as root, so only add commands you trust.")));
  });
};

const loadScript = src => new Promise((ok, no) => { const s = document.createElement("script"); s.src = src; s.onload = ok; s.onerror = no; document.head.appendChild(s); });
const ensureLib = async () => {
  if (window.Terminal) return;
  if (!document.querySelector("link[data-xterm]")) { const l = document.createElement("link"); l.rel = "stylesheet"; l.href = "/xterm/css/xterm.css"; l.dataset.xterm = 1; document.head.appendChild(l);
    const l2 = document.createElement("link"); l2.rel = "stylesheet"; l2.href = "/xterm/xterm.css"; l2.dataset.xterm = 1; document.head.appendChild(l2); }
  try { await loadScript("/xterm/lib/xterm.js"); } catch { await loadScript("/xterm/xterm.js"); }
};

/* a terminal in a pop-up window, connected to a websocket path (container shells) */
async function termModal(title, wsPath, note) {
  try { await ensureLib(); } catch { toast("The terminal display library isn't installed (package libjs-xterm).", true); return; }
  const holder = h("div", { style: "height:60vh;min-height:320px;background:#000;padding:6px" });
  const status = h("span", { class: "muted" }, "Connecting…");
  let ws = null, term = null, onResize = null;
  const closeAll = () => { try { ws && ws.close(); } catch {} try { term && term.dispose(); } catch {} if (onResize) window.removeEventListener("resize", onResize); };
  const m = modal(title, h("div", null, note ? h("p", { class: "muted", style: "font-size:.85rem" }, note) : null, holder, h("div", { style: "margin-top:6px" }, status)),
    [{ label: "Close", fn: () => { closeAll(); } }], true);
  const veilClose = m.close; m.veil.addEventListener("mousedown", e => { if (e.target === m.veil) closeAll(); });
  term = new window.Terminal({ cursorBlink: true, fontSize: 14, fontFamily: "ui-monospace, Menlo, Consolas, monospace", scrollback: 5000 });
  term.open(holder);
  const probe = h("span", { style: "position:absolute;visibility:hidden;font:14px ui-monospace,Menlo,Consolas,monospace;white-space:pre" }, "W".repeat(50)); document.body.appendChild(probe);
  const cw = probe.getBoundingClientRect().width / 50 || 8, ch = probe.getBoundingClientRect().height || 17; probe.remove();
  const size = () => ({ cols: Math.max(20, Math.floor(holder.clientWidth / cw)), rows: Math.max(5, Math.floor(holder.clientHeight / ch)) });
  if (!(await ensureElevated())) { status.textContent = "Unlock with your password to open this."; return; }
  ws = new WebSocket((location.protocol === "https:" ? "wss://" : "ws://") + location.host + wsPath);
  ws.binaryType = "arraybuffer";
  const sendSize = () => { const z = size(); term.resize(z.cols, z.rows); if (ws && ws.readyState === 1) ws.send(JSON.stringify(z)); };
  ws.onopen = () => { status.textContent = "Connected."; sendSize(); term.focus(); };
  ws.onmessage = e => term.write(new Uint8Array(e.data));
  ws.onclose = () => { status.textContent = "Session ended."; };
  ws.onerror = () => { status.textContent = "Couldn't connect. Is the web terminal turned on (Terminal page)?"; };
  const enc = new TextEncoder();
  term.onData(x => { if (ws && ws.readyState === 1) ws.send(enc.encode(x)); });
  onResize = sendSize; window.addEventListener("resize", onResize);
}

PAGES.terminal = el => {
  let term = null, ws = null, onResize = null;
  const stop = () => { try { ws && ws.close(); } catch {} try { term && term.dispose(); } catch {} ws = term = null; if (onResize) { window.removeEventListener("resize", onResize); onResize = null; } };
  const load = async () => {
    stop();
    const d = await api("/api/terminal");
    const box = h("div", { class: "card", style: "padding:6px;background:#000" });
    const status = h("span", { class: "muted" }, "");
    const connect = async () => {
      stop(); box.textContent = ""; status.textContent = "Connecting…";
      try { await ensureLib(); } catch { status.textContent = "The terminal display library isn't installed (package libjs-xterm)."; return; }
      term = new window.Terminal({ cursorBlink: true, fontSize: 14, fontFamily: "ui-monospace, Menlo, Consolas, monospace", scrollback: 5000 });
      const holder = h("div", { style: "height:60vh;min-height:320px" }); box.appendChild(holder);
      term.open(holder);
      const probe = h("span", { style: "position:absolute;visibility:hidden;font:14px ui-monospace,Menlo,Consolas,monospace;white-space:pre" }, "W".repeat(50)); document.body.appendChild(probe);
      const cw = probe.getBoundingClientRect().width / 50 || 8, ch = probe.getBoundingClientRect().height || 17; probe.remove();
      const size = () => ({ cols: Math.max(20, Math.floor(holder.clientWidth / cw)), rows: Math.max(5, Math.floor(holder.clientHeight / ch)) });
      if (!(await ensureElevated())) { status.textContent = "Unlock with your password to open the terminal."; return; }
      ws = new WebSocket((location.protocol === "https:" ? "wss://" : "ws://") + location.host + "/api/terminal/ws");
      ws.binaryType = "arraybuffer";
      const sendSize = () => { const z = size(); term.resize(z.cols, z.rows); if (ws && ws.readyState === 1) ws.send(JSON.stringify(z)); };
      ws.onopen = () => { status.textContent = "Connected. Sign in with your Linux account."; sendSize(); term.focus(); };
      ws.onmessage = e => term.write(new Uint8Array(e.data));
      ws.onclose = () => { status.textContent = "Session ended."; };
      ws.onerror = () => { status.textContent = "Couldn't connect to the terminal."; };
      const enc = new TextEncoder();
      term.onData(x => { if (ws && ws.readyState === 1) ws.send(enc.encode(x)); });
      onResize = sendSize; window.addEventListener("resize", onResize);
    };
    put(el, h("h1", null, "Terminal"), h("p", { class: "sub" }, "A command line in your browser. It asks for a Linux user name and password, so being signed in to this panel is not enough to get a shell."),
      d.error ? h("div", { class: "banner" }, d.error) : null,
      h("div", { class: "card" }, h("div", { class: "toolbar" },
        h("div", { class: "grow" }, h("strong", null, "Web terminal is "), badge(d.enabled ? "on" : "off", d.enabled ? "ok" : "warn")),
        h("button", { class: d.enabled ? "" : "primary", onclick: async () => { await act(() => api("/api/terminal", { enabled: !d.enabled }), d.enabled ? "Turned off" : "Turned on"); load(); } }, d.enabled ? "Turn off" : "Turn on")),
        d.enabled ? null : h("p", { class: "muted", style: "font-size:.9rem" }, "It is off until you turn it on. Use it only on networks you trust, and keep two-step sign-in enabled on this panel.")),
      d.enabled ? [h("div", { class: "gap" }), h("div", { class: "row wrap" }, h("button", { class: "primary", onclick: connect }, "Open a terminal"), status), h("div", { class: "gap" }), box] : null);
  };
  load();
  return stop;
};

PAGES.screen = el => {
  const load = async () => {
    const d = await api("/api/screen");
    const openIt = async () => {
      if (!(await ensureElevated())) { toast("Unlock with your password to open the screen.", true); return; }
      window.open("/novnc/vnc.html?autoconnect=true&resize=scale&reconnect=true&path=api/screen/ws", "_blank", "noopener");
    };
    let note = null;
    if (!d.server) note = "The screen-sharing program isn't installed yet (package x11vnc). Run: sudo apt install x11vnc";
    else if (!d.viewer) note = "The browser viewer isn't installed yet (package novnc). Run: sudo apt install novnc";
    else if (d.enabled && !d.sharing) note = "Turned on, but nothing is being shared yet. It starts once the login screen or desktop is up; give it a few seconds, then reload this page.";
    put(el, h("h1", null, "Screen"), h("p", { class: "sub" }, "See and control this computer's own screen from your browser, like a KVM: the login screen, the desktop, the mouse and the keyboard. It is not reachable any other way: there is no extra network port, only this panel."),
      note ? h("div", { class: "banner" }, note) : null,
      h("div", { class: "card" }, h("div", { class: "toolbar" },
        h("div", { class: "grow" }, h("strong", null, "Remote screen is "), badge(d.enabled ? "on" : "off", d.enabled ? "ok" : "warn"), d.enabled && d.viewers ? h("span", { class: "muted" }, ` (${d.viewers} watching)`) : null),
        h("button", { class: d.enabled ? "" : "primary", onclick: async () => { await act(() => api("/api/screen", { enabled: !d.enabled }), d.enabled ? "Turned off" : "Turned on"); setTimeout(load, 1500); } }, d.enabled ? "Turn off" : "Turn on")),
        h("p", { class: "muted", style: "font-size:.9rem" }, "Anyone who can sign in to this panel and knows the password can take over the screen while this is on, so keep two-step sign-in enabled. Each time someone opens it, it is written to the audit log.")),
      d.enabled ? [h("div", { class: "gap" }), h("div", { class: "row wrap" }, h("button", { class: "primary", onclick: openIt, disabled: !d.sharing }, "Open the screen"))] : null);
  };
  load();
};

PAGES.kernel = el => {
  const load = live(el, 8000, async () => {
    const d = await api("/api/kernel"), pf = await api("/api/perf").catch(() => ({}));
    const rt = d.running_flavour === "rt";
    const pick = (flavour, label) => async () => { await startJob("/api/kernel", { flavour }, label, load); };
    const card = (flavour, title, text, installed) => h("div", { class: "card" },
      h("div", { class: "row sp" }, h("strong", null, title), d.chosen === flavour ? badge("chosen", "ok") : ((d.running_flavour === flavour && d.chosen === "auto") ? badge("running", "ok") : null)),
      h("p", { class: "muted", style: "font-size:.9rem" }, text),
      h("button", { class: d.chosen === flavour ? "" : "primary", onclick: () => confirmBox(`Use the ${title.toLowerCase()}?`, installed ? "It becomes the kernel the computer starts with. Restart to switch." : "It is downloaded and installed first, then becomes the kernel the computer starts with. Restart to switch.", "Use it", pick(flavour, "Kernel: " + title)) }, d.chosen === flavour ? "Re-apply" : (installed ? "Use this kernel" : "Install and use")));
    put(el, h("h1", null, "Kernel"), h("p", { class: "sub" }, `Running ${d.running || "?"}`),
      d.error ? h("div", { class: "banner" }, d.error) : null,
      rt ? h("div", { class: "banner" }, "This computer is running the real-time kernel. It is built for the lowest delay, not the most speed. For a desktop, games, virtual machines and compiling, the standard kernel is faster.") : null,
      h("div", { class: "grid g2" },
        card("standard", "Standard kernel", "Debian's normal kernel. Best speed for the desktop, games, virtual machines, builds and file serving.", d.standard_installed === "yes"),
        card("rt", "Real-time kernel", "PREEMPT_RT. Predictable, very short delays for audio work and machine control. Costs some throughput.", d.rt_installed === "yes"),
        card("xanmod", "XanMod kernel", `A performance-tuned kernel for desktops and gaming, built for your CPU (${d.xanmod_package || "linux-xanmod"}). It comes from XanMod's own download server, not Debian, and is added to your software sources. ` + (d.secureboot === "on" ? "Secure Boot is ON: XanMod isn't signed for it, so turn Secure Boot off in the BIOS first. " : "") + "Add-on drivers built from source (NVIDIA, v4l2loopback) are rebuilt for it automatically when their headers are present.", d.xanmod_installed === "yes")),
      h("div", { class: "gap" }),
      h("div", { class: "row wrap" }, h("button", { onclick: pick("auto", "Kernel: automatic") }, "Automatic (newest installed kernel)")),
      h("div", { class: "gap" }),
      h("div", { class: "card" }, h("div", { class: "row sp" }, h("strong", null, "Performance tuning"), badge(pf.state === "on" ? "on" : "off", pf.state === "on" ? "ok" : "warn")),
        h("p", { class: "muted", style: "font-size:.9rem" }, "A CachyOS-style set of tweaks on Debian's own kernel: BBR network congestion control, bigger write buffers, less eager cache dropping, the best I/O scheduler for each drive (NVMe, SSD, hard disk), huge pages only when programs ask, faster shutdown. Security mitigations stay on."),
        pf.state === "on" ? h("p", { class: "mono muted", style: "font-size:.8rem" }, `network: ${pf.congestion || "?"}${pf.bbr_version ? " v" + pf.bbr_version : ""}/${pf.qdisc || "?"} · huge pages: ${pf.thp || "?"}${pf.hz ? " · timer " + pf.hz + " Hz" : ""}${pf.preempt ? " · preemption " + pf.preempt.toLowerCase() : ""}`) : null,
        h("button", { class: pf.state === "on" ? "" : "primary", onclick: async () => { await act(() => api("/api/perf", { state: pf.state === "on" ? "off" : "on" }), pf.state === "on" ? "Turned off" : "Turned on"); load(); } }, pf.state === "on" ? "Turn off" : "Turn on")),
      h("p", { class: "muted", style: "font-size:.85rem" }, "The choice is kept across kernel updates. Both kernels stay installed, so you can also pick one in the boot menu under Advanced options."));
  });
};

PAGES.sources = el => {
  const COMP = [
    ["contrib", "contrib", "Free software that needs non-free parts to work, for example the Steam installer."],
    ["non-free", "non-free", "Proprietary software, for example the NVIDIA driver."],
    ["non-free-firmware", "non-free-firmware", "Firmware for Wi-Fi, graphics and other hardware."],
  ];
  const load = live(el, 60000, async () => {
    const d = await api("/api/sources"), on = new Set(d.components || []);
    const job = (body, title) => startJob("/api/sources", body, title, load);
    const toggle = (c, label, blurb) => h("div", { class: "toolbar" },
      h("div", { class: "grow" }, h("strong", null, label), h("div", { class: "muted", style: "font-size:.85rem" }, blurb)),
      h("button", { class: on.has(c) ? "primary" : "", disabled: on.has(c), onclick: () => job({ action: "component", name: c, value: "on" }, `Turning on ${label}`) }, "On"),
      h("button", { class: on.has(c) ? "" : "primary", disabled: !on.has(c), onclick: () => confirmBox(`Turn off ${label}?`, "Software that came from it stays installed but will not get updates.", "Turn off", () => job({ action: "component", name: c, value: "off" }, `Turning off ${label}`), true) }, "Off"));
    const mirror = h("input", { type: "text", placeholder: "https://mirror.example.org/debian", value: d.mirror || "", style: "min-width:260px" });
    const others = d.sources || [];
    put(el, h("h1", null, "Software sources"),
      h("p", { class: "sub" }, "Where this machine gets its software. Every change is checked with a package list refresh and undone if apt can't use it. Old files are kept in /var/backups/aouateos-sources."),
      d.error ? h("div", { class: "banner" }, d.error) : null,
      d.format === "legacy" ? h("div", { class: "card" }, h("h2", null, "Old source file format"),
        h("p", { class: "muted", style: "font-size:.9rem" }, "The Debian sources are still in the old one-line /etc/apt/sources.list. Convert them to the modern format to manage them here."),
        h("button", { class: "primary", onclick: () => confirmBox("Convert the sources?", "apt rewrites the file in the modern format and keeps the old one as a backup.", "Convert", () => job({ action: "convert" }, "Converting software sources")) }, "Convert")) : null,
      d.format === "none" ? h("div", { class: "banner" }, "No Debian software source was found. A reboot runs the first-boot repair, or add the Debian sources by hand.") : null,
      d.format === "deb822" ? h("div", { class: "grid g2" },
        h("div", { class: "card" }, h("h2", null, "Debian components"), h("p", { class: "muted", style: "font-size:.9rem" }, "main is always on. The others add software that is not fully free."),
          COMP.map(([c, l, b]) => toggle(c, l, b))),
        h("div", { class: "card" }, h("h2", null, "Download server (mirror)"),
          h("p", { class: "muted", style: "font-size:.9rem" }, "Security updates always come from security.debian.org. The default is deb.debian.org, which picks a nearby server."),
          field("Address", mirror),
          h("div", { class: "row wrap", style: "margin-top:8px" },
            h("button", { class: "primary", onclick: () => job({ action: "mirror", value: mirror.value.trim() }, "Changing the download server") }, "Use this address"),
            h("button", { onclick: () => job({ action: "mirror", value: "default" }, "Using the default download server") }, "Use the default"))),
        h("div", { class: "card" }, h("h2", null, "Backports"),
          h("p", { class: "muted", style: "font-size:.9rem" }, "Newer versions of some software for Debian 13. Nothing installs from backports unless you ask for it by name."),
          h("div", { class: "row wrap" },
            h("button", { class: d.backports === "on" ? "primary" : "", disabled: d.backports === "on", onclick: () => job({ action: "backports", value: "on" }, "Turning on backports") }, "On"),
            h("button", { class: d.backports === "on" ? "" : "primary", disabled: d.backports !== "on", onclick: () => job({ action: "backports", value: "off" }, "Turning off backports") }, "Off"))),
        h("div", { class: "card" }, h("h2", null, "Package lists"), h("p", { class: "muted", style: "font-size:.9rem" }, "Download the newest package lists from every source that is on."),
          h("button", { onclick: () => job({ action: "refresh" }, "Refreshing package lists") }, "Refresh now"))) : null,
      h("div", { class: "gap" }),
      h("div", { class: "card" }, h("h2", null, "Other software sources"),
        h("p", { class: "muted", style: "font-size:.9rem" }, "Added by toolkits and apps (Tailscale, Visual Studio Code, Claude Desktop and others). A source can replace any package on this machine, so new ones are added only by an install you run yourself. Turning one off stops its updates and keeps the software."),
        table(["Source", "Address", ""], others.map(x => h("tr", null, h("td", null, x.name), h("td", { class: "mono" }, x.url),
          h("td", null, h("button", { class: x.enabled ? "" : "primary", onclick: () => job({ action: "source", name: x.name, value: x.enabled ? "off" : "on" }, `${x.enabled ? "Turning off" : "Turning on"} ${x.name}`) }, x.enabled ? "Turn off" : "Turn on")))), "No other sources.")));
  });
};

PAGES.settings = el => {
  const load = live(el, 20000, async () => {
    const d = await api("/api/settings"), v = d.values || {};
    const set = async (key, value, ok) => {
      if (key === "printing" && value === "on") { startJob("/api/settings", { key, value }, "Turning on printing", load); return; }
      await act(() => api("/api/settings", { key, value }), ok || "Saved"); load();
    };
    const choice = (title, blurb, key, opts, disabled) => h("div", { class: "card" }, h("h2", null, title), h("p", { class: "muted", style: "font-size:.9rem" }, blurb),
      h("div", { class: "row wrap" }, opts.map(([val, label]) => h("button", { class: v[key] === val ? "primary" : "", disabled: disabled || v[key] === val, onclick: () => set(key, val) }, label))));
    const unavailable = what => h("div", { class: "card" }, h("h2", null, what), h("p", { class: "muted" }, "Not available on this machine."));
    put(el, h("h1", null, "Settings"), h("p", { class: "sub" }, "Power and hardware. By default this machine never sleeps and ignores the lid, so your services and game streams keep running."),
      d.error ? h("div", { class: "banner" }, d.error) : null,
      h("div", { class: "grid g2" },
        choice("Sleep", "Allow the machine to suspend. Leave off for a server; turn on for a laptop you carry around.", "sleep", [["off", "Never sleep"], ["on", "Allow sleep"]]),
        choice("Closing the lid", v.sleep === "on" ? "What happens when the lid closes." : "Turn sleep on first to be able to suspend when the lid closes.", "lid", [["ignore", "Keep running"], ["suspend", "Suspend"]], v.sleep !== "on"),
        v.laptop === "yes" ? choice("Laptop mode", "One switch for battery life: allow sleep, suspend when the lid closes, power saver on battery, and Wi-Fi power saving. Turn it off to run as a server.", "laptop", [["off", "Off (server)"], ["on", "On (laptop)"]]) : null,
        v.laptop === "yes" && v.chargelimit && v.chargelimit !== "unsupported" ? choice("Battery charge limit", "Stopping the charge below 100% makes the battery last more years. Pick 100% before a long trip.", "chargelimit", [["80", "80%"], ["90", "90%"], ["70", "70%"], ["off", "100%"]]) : null,
        v.laptop === "yes" ? choice("Wi-Fi power saving", "Lets the Wi-Fi chip sleep between packets. Saves battery; it can add a little delay.", "wifisave", [["on", "On"], ["off", "Off"]]) : null,
        choice("Power button", "A short press of the power button.", "powerkey", [["poweroff", "Shut down"], ["ignore", "Do nothing"]]),
        v.profile && v.profile !== "unavailable" ? choice("Power profile", "Performance uses more power and runs hotter; power saver is for battery.", "profile", [["power-saver", "Power saver"], ["balanced", "Balanced"], ["performance", "Performance"]]) : unavailable("Power profile"),
        v.bluetooth !== "absent" ? choice("Bluetooth", "Headsets, controllers and keyboards.", "bluetooth", [["on", "On"], ["off", "Off"]]) : unavailable("Bluetooth"),
        choice("Printing", v.printing === "absent" ? "Not installed yet. Turning it on installs the print system (CUPS), reachable from this machine only." : "Print system (CUPS), reachable from this machine only.", "printing", [["on", v.printing === "absent" ? "Install and turn on" : "On"], ["off", "Off"]]),
        h("div", { class: "card" }, h("h2", null, "Firmware updates"), h("p", { class: "muted", style: "font-size:.9rem" }, "BIOS, SSD and device firmware from the Linux Vendor Firmware Service. Some updates finish at the next restart."),
          v.fwupd === "yes" ? h("div", { class: "row wrap" }, h("button", { onclick: () => startJob("/api/settings/firmware", { action: "check" }, "Checking for firmware updates") }, "Check"),
            h("button", { class: "primary", onclick: () => confirmBox("Install firmware updates?", "Keep the machine plugged in and don't turn it off while this runs.", "Install", () => startJob("/api/settings/firmware", { action: "update" }, "Installing firmware updates")) }, "Install updates")) : h("p", { class: "muted" }, "fwupd isn't installed.")),
        h("div", { class: "card" }, h("h2", null, "This machine"), h("dl", { class: "kv" },
          h("dt", null, "Type"), h("dd", null, v.laptop === "yes" ? `Laptop, battery ${v.battery}% (${(v.charging || "").toLowerCase()})` : "Desktop or server"),
          h("dt", null, "Secure Boot"), h("dd", null, { on: "On", off: "Off", bios: "Not used (legacy BIOS boot)", unknown: "Unknown" }[v.secureboot] || "–")),
          v.secureboot === "on" ? h("p", { class: "muted", style: "font-size:.85rem" }, "Secure Boot is on. The NVIDIA driver can't load with it, so it isn't installed automatically. Turn Secure Boot off in the firmware settings if you want it.") : null)));
  });
};

PAGES.notifications = el => {
  const KINDS = [["backup", "Backups", "A backup failed or is overdue"], ["service", "Services", "Plex, Pi-hole, Samba and other key services stop"], ["disk", "Disks", "Disk health warnings, RAID problems, a disk nearly full"], ["ups", "Power", "The UPS runs on battery or power returns"], ["system", "System", "First-boot problems and other system messages"]];
  const load = live(el, 30000, async () => {
    const d = await api("/api/notify"), muted = new Set(d.mute || []), on = !!d.url, mail = d.mail || {}, anyOn = on || !!d.webhook || !!mail.configured;
    const save = async k => { const m = new Set(muted); m.has(k) ? m.delete(k) : m.add(k); await act(() => api("/api/notify", { action: "mute", mute: [...m] }), "Saved"); load(); };
    put(el, h("h1", null, "Alerts"), h("p", { class: "sub" }, "Get a message on your phone, by email or to a webhook when something needs you. Everything is also kept in the system log."),
      h("div", { class: "card" }, h("div", { class: "toolbar" },
        h("div", { class: "grow" }, h("strong", null, "Phone alerts are "), badge(on ? "on" : "off", on ? "ok" : "warn")),
        on ? [h("button", { onclick: async () => { await act(() => api("/api/notify", { action: "test" }), "Test alert sent"); } }, "Send a test"),
          h("button", { class: "danger", onclick: () => confirmBox("Turn off phone alerts?", "You will no longer get messages on your phone. The system log still records them.", "Turn off", async () => { await act(() => api("/api/notify", { action: "off" }), "Turned off"); load(); }, true) }, "Turn off")]
          : [h("button", { class: "primary", onclick: async () => { const r = await act(() => api("/api/notify", { action: "enable" }), "Alerts turned on"); if (r) load(); } }, "Turn on"),
            h("button", { onclick: ownServer }, "Use my own ntfy server")]),
        on ? h("div", null, h("p", { class: "muted", style: "font-size:.9rem;margin:8px 0 4px" }, "Install the free ntfy app on your phone and subscribe to this topic:"), h("code", { class: "mono", style: "word-break:break-all" }, d.url))
          : h("p", { class: "muted", style: "font-size:.9rem" }, "Turning on creates a private topic on ntfy.sh. Anyone who knows its address can read the alerts, so keep it to yourself.")),
      h("div", { class: "gap" }),
      h("div", { class: "card" }, h("div", { class: "toolbar" },
        h("div", { class: "grow" }, h("strong", null, "Email alerts are "), badge(mail.configured ? "on" : "off", mail.configured ? "ok" : "warn")),
        mail.configured ? [h("button", { onclick: async () => { await act(() => api("/api/notify", { action: "mail-test" }), "Test email sent"); } }, "Send a test"),
          h("button", { onclick: mailForm }, "Change…"),
          h("button", { class: "danger", onclick: () => confirmBox("Turn off email alerts?", "The mail server settings, including the saved password, are forgotten.", "Turn off", async () => { await act(() => api("/api/notify", { action: "mail-off" }), "Email alerts off"); load(); }) }, "Turn off")]
          : h("button", { class: "primary", onclick: mailForm }, "Set up email…")),
        mail.configured ? h("p", { class: "muted", style: "font-size:.9rem" }, `Sent through ${mail.host}:${mail.port} (${mail.security}) from ${mail.from} to ${(mail.to || []).join(", ")}.`)
          : h("p", { class: "muted", style: "font-size:.9rem" }, "Use any mail account that allows SMTP (your provider's, or a mail server on your network). The password is stored on this server, readable only by the administrator account, and is never shown again. Use an app password if your provider offers one.")),
      h("div", { class: "gap" }),
      h("div", { class: "card" }, h("div", { class: "toolbar" },
        h("div", { class: "grow" }, h("strong", null, "Webhook is "), badge(d.webhook ? "on" : "off", d.webhook ? "ok" : "warn")),
        d.webhook ? h("button", { class: "danger", onclick: async () => { await act(() => api("/api/notify", { action: "webhook", url: "" }), "Webhook off"); load(); } }, "Turn off") : null,
        h("button", { class: d.webhook ? "" : "primary", onclick: hookForm }, d.webhook ? "Change…" : "Set up webhook…")),
        h("p", { class: "muted", style: "font-size:.9rem" }, "Every alert is also sent as a small JSON message (host, title, message, priority, kind) to this address, for Discord-style bridges, Home Assistant, n8n and similar. Anyone who knows the address can post to it, so keep it private."),
        d.webhook ? h("code", { class: "mono", style: "word-break:break-all" }, d.webhook) : null),
      h("div", { class: "gap" }),
      h("div", { class: "card" }, h("h2", null, "What to tell me about"),
        KINDS.map(([k, name, blurb]) => h("label", { class: "chk", style: "display:flex;gap:10px;align-items:flex-start;margin:10px 0" },
          h("input", { type: "checkbox", checked: !muted.has(k), disabled: !anyOn, onchange: () => save(k) }),
          h("span", null, h("strong", null, name), h("div", { class: "muted", style: "font-size:.88rem" }, blurb))))));
    function hookForm() {
      const url = h("input", { class: "mono", placeholder: "https://hooks.example.com/alerts", value: d.webhook || "" });
      modal("Webhook", h("div", null, field("Address (https://…)", url)),
        [{ label: "Cancel" }, { label: "Save", primary: true, close: false, fn: async close => { const r = await act(() => api("/api/notify", { action: "webhook", url: url.value.trim() }), "Saved"); if (r) { close(); load(); } } }]);
    }
    function mailForm() {
      const host = h("input", { placeholder: "smtp.example.com", value: mail.host || "" }), port = h("input", { type: "number", value: mail.port || 587, style: "width:110px" });
      const sec = h("select", null, [["starttls", "STARTTLS (usually port 587)"], ["ssl", "SSL/TLS (usually port 465)"], ["none", "None (only on your own network)"]].map(([v, t]) => h("option", { value: v, selected: (mail.security || "starttls") === v }, t)));
      const user = h("input", { autocomplete: "off", value: mail.user || "", placeholder: "Usually your email address" }), pw = h("input", { type: "password", autocomplete: "new-password", placeholder: mail.configured ? "Leave empty to keep the saved one" : "" });
      const from = h("input", { value: mail.from || "", placeholder: "alerts@example.com" }), to = h("input", { value: (mail.to || []).join(", "), placeholder: "you@example.com (up to five, separated by commas)" });
      modal("Email alerts", h("div", null, field("Mail server", host), field("Port", port), field("Security", sec), field("User name (leave empty if the server needs none)", user), field("Password", pw), field("Send from", from), field("Send to", to)),
        [{ label: "Cancel" }, { label: "Save", primary: true, close: false, fn: async close => {
          const r = await act(() => api("/api/notify", { action: "mail-set", host: host.value.trim(), port: parseInt(port.value, 10) || 0, security: sec.value, user: user.value.trim(), password: pw.value, from: from.value.trim(), to: to.value.trim() }), "Saved. Send a test to check it");
          if (r) { close(); load(); } } }]);
    }
    function ownServer() {
      const url = h("input", { class: "mono", placeholder: "https://ntfy.example.com/my-topic" });
      modal("Your own ntfy server", h("div", null, h("p", { class: "muted" }, "The full address of a topic on a ntfy server you run or trust."), field("Topic address", url)),
        [{ label: "Cancel" }, { label: "Save", primary: true, close: false, fn: async close => { const r = await act(() => api("/api/notify", { action: "enable", url: url.value.trim() }), "Saved"); if (r) { close(); load(); } return false; } }]);
    }
  });
};

PAGES.security = el => {
  const load = live(el, 15000, async () => {
    const d = await api("/api/2fa");
    let rep = { none: true }; try { rep = await api("/api/secreport"); } catch (e) { /* no report yet */ }
    const lyn = rep.lynis || {}, vul = rep.vulnerabilities || {};
    const reportCard = h("div", { class: "card" }, h("div", { class: "toolbar" },
      h("div", { class: "grow" }, h("strong", null, "Weekly security report")),
      h("button", { onclick: () => startJob("/api/secreport", {}, "Security report", () => load()) }, rep.none ? "Run the first report" : "Run again")),
      rep.none ? h("p", { class: "muted", style: "font-size:.9rem" }, "Checks how hardened this server is (Lynis) and which installed packages have a known security fix waiting (debsecan). It runs every Sunday night and only reads the system. Running it now takes a few minutes.")
        : h("div", null,
          h("p", { class: "muted", style: "font-size:.85rem" }, `Last run ${rep.time || "?"}.`),
          h("div", { class: "row wrap" },
            lyn.error ? badge("Hardening audit unavailable", "warn") : badge(`Hardening index ${lyn.index ?? "?"}/100`, (lyn.index ?? 0) >= 70 ? "ok" : "warn"),
            lyn.error ? null : badge(`${(lyn.warnings || []).length} warning${(lyn.warnings || []).length === 1 ? "" : "s"}`, (lyn.warnings || []).length ? "warn" : "ok"),
            vul.error ? badge("Vulnerability list unavailable", "warn") : badge(`${vul.package_count || 0} package${vul.package_count === 1 ? "" : "s"} to update`, vul.package_count ? "warn" : "ok")),
          lyn.error ? h("p", { class: "muted", style: "font-size:.85rem" }, lyn.error) : null,
          vul.error ? h("p", { class: "muted", style: "font-size:.85rem" }, vul.error) : null,
          (lyn.warnings || []).length ? h("div", null, h("strong", null, "Warnings"), h("ul", { style: "font-size:.9rem" }, (lyn.warnings || []).map(w => h("li", null, `${w.text} `, h("span", { class: "muted" }, `(${w.id})`))))) : null,
          (vul.packages || []).length ? h("div", null, h("strong", null, "Packages with a fix waiting"), h("p", { class: "muted", style: "font-size:.85rem" }, "Security updates install by themselves every day; anything still listed after a few days usually needs a restart or a newer Debian release."),
            h("ul", { style: "font-size:.9rem" }, (vul.packages || []).slice(0, 15).map(pk => h("li", null, `${pk.name}: ${pk.cves} issue${pk.cves === 1 ? "" : "s"}, e.g. ${(pk.examples || []).join(", ")}`)))) : null,
          (lyn.suggestion_count || 0) ? h("p", { class: "muted", style: "font-size:.85rem" }, `${lyn.suggestion_count} hardening suggestions are in the full report (sudo aouateos-secreport text shows warnings and packages).`) : null));
    put(el, h("h1", null, "Security"), h("p", { class: "sub" }, "Protect your administrator sign-in."),
      h("div", { class: "card" }, h("div", { class: "toolbar" },
        h("div", { class: "grow" }, h("strong", null, "Two-factor sign-in is "), badge(d.enabled ? "on" : "off", d.enabled ? "ok" : "warn")),
        h("button", { class: d.enabled ? "danger" : "primary", onclick: d.enabled ? turnOff : turnOn }, d.enabled ? "Turn off" : "Turn on")),
        h("p", { class: "muted", style: "font-size:.9rem" }, "After your password you also enter a 6-digit code from an authenticator app (Aegis, Google Authenticator, Bitwarden, 1Password and others). This applies to your account only."),
        d.enabled ? h("p", { class: "muted", style: "font-size:.9rem" }, `${d.recoveryLeft} recovery code${d.recoveryLeft === 1 ? "" : "s"} left. If you lose your phone, run on the server: sudo aouateos-2fa reset ${me}`) : null),
      h("div", { class: "gap" }),
      reportCard, h("div", { class: "gap" }),
      h("div", { class: "card" }, h("strong", null, "Get rid of the “Not secure” warning"),
        h("p", { class: "muted", style: "font-size:.9rem" }, "This panel signs its own HTTPS certificate with a small certificate authority that lives only on this computer, and that can only vouch for this computer's own names and private addresses. Browsers show a warning until you tell them to trust it. Download it and install it once on each device (the private key never leaves this computer):"),
        h("div", { class: "row wrap" }, h("a", { class: "btn primary", href: "/ca.crt", download: "aouateos-panel-ca.crt" }, "Download the certificate")),
        h("ul", { class: "muted", style: "font-size:.9rem" },
          h("li", null, "Windows: open the file, Install Certificate, Local Machine, “Trusted Root Certification Authorities”. Firefox has its own list: Settings, Certificates, View Certificates, Authorities, Import."),
          h("li", null, "Mac: open the file, then in Keychain Access double-click it, open Trust and choose Always Trust."),
          h("li", null, "iPhone or iPad: open the file in Safari and allow the download, install it in Settings (Profile Downloaded), then turn it on under General, About, Certificate Trust Settings."),
          h("li", null, "Android: Settings, Security, Encryption and credentials, Install a certificate, CA certificate."),
          h("li", null, "Linux: Chrome or Chromium, Settings, Privacy and security, Manage certificates, Authorities, Import. Firefox as above.")),
        h("p", { class: "muted", style: "font-size:.9rem" }, "Then open the panel by this computer's name or one of its home-network addresses. If you change the computer's name, or its address changes, the panel fixes its certificate by itself; only a name change needs the new file.")));
    async function turnOn() {
      const s = await act(() => api("/api/2fa/setup", {})); if (!s) return;
      const code = h("input", { inputmode: "numeric", autocomplete: "off", placeholder: "6-digit code", maxlength: 7 });
      const qr = h("div", { style: "background:#fff;padding:8px;border-radius:10px;width:230px;margin:0 auto 12px" });
      if (s.qr) { try { const doc = new DOMParser().parseFromString(s.qr, "image/svg+xml").documentElement; doc.setAttribute("width", "214"); doc.setAttribute("height", "214"); qr.append(document.importNode(doc, true)); } catch { /* no QR */ } }
      modal("Set up two-factor sign-in", h("div", null,
        s.qr ? [h("p", { class: "muted" }, "Scan this with your authenticator app (Aegis, Google Authenticator, Bitwarden, 1Password):"), qr] : null,
        h("p", { class: "muted" }, s.qr ? "Or choose “Enter a setup key” in the app and use:" : "In your authenticator app choose “Enter a setup key” (or open the link on your phone) and use:"),
        h("div", { class: "card tight", style: "padding:12px" }, h("div", { class: "mono", style: "font-size:1.05rem;letter-spacing:.06em;word-break:break-all" }, s.secret.replace(/(.{4})/g, "$1 ").trim()),
          h("div", { class: "muted", style: "font-size:.82rem;margin-top:6px" }, "Time based, 6 digits, SHA-1. ", h("a", { href: s.uri }, "Open in app"))),
        field("Then enter the code it shows", code)),
        [{ label: "Cancel" }, { label: "Turn on", primary: true, close: false, fn: async close => {
          const r = await act(() => api("/api/2fa/enable", { code: code.value }));
          if (r) { close(); recovery(r.recovery); load(); } return false; } }]);
    }
    function recovery(codes) {
      modal("Save your recovery codes", h("div", null, h("p", { class: "muted" }, "Each code works once if you can't use your phone. They are shown only now. Store them somewhere safe, like your password manager."),
        h("pre", { class: "log", style: "font-size:1rem;line-height:1.7" }, codes.join("\n"))), [{ label: "I've saved them", primary: true }]);
    }
    function turnOff() {
      const code = h("input", { autocomplete: "off", placeholder: "Authenticator or recovery code" });
      modal("Turn off two-factor sign-in", h("div", null, field("Enter a current code to confirm", code)),
        [{ label: "Cancel" }, { label: "Turn off", danger: true, close: false, fn: async close => {
          const r = await act(() => api("/api/2fa/disable", { code: code.value }), "Two-factor sign-in is off"); if (r) { close(); load(); } return false; } }]);
    }
  });
};

PAGES.snapshots = el => {
  const KINDS = { manual: ["Manual", ""], auto: ["Before updates", "warn"], weekly: ["Weekly", "ok"], fresh: ["Fresh install", "ok"], rollback: ["Before a rollback", "bad"] };
  const load = live(el, 15000, async () => {
    const d = await api("/api/snapshots");
    const rows = d.items.map(i => h("tr", null,
      h("td", { class: "mono" }, "#" + i.id), h("td", null, i.time ? new Date(i.time * 1000).toLocaleString() : "–"),
      h("td", null, badge((KINDS[i.kind] || [i.kind])[0], (KINDS[i.kind] || [])[1])), h("td", null, i.note),
      h("td", { class: "act" }, h("button", { class: "sm", onclick: () => rollback(i) }, "Roll back"), " ",
        h("button", { class: "sm danger", onclick: () => confirmBox(`Delete snapshot #${i.id}?`, "You can't get this restore point back.", "Delete", async () => { await act(() => api("/api/snapshots", { action: "delete", id: i.id }), "Deleted"); load(); }, true) }, "Delete"))));
    put(el, h("h1", null, "Snapshots"),
      h("p", { class: "sub" }, "Restore points for the system itself. A bad update or a broken setting can be undone by rolling back."),
      d.enabled ? null : h("div", { class: "banner" }, h("span", null, "Snapshots aren't available on this install: " + (d.reason || "unknown reason") + ".")),
      d.enabled ? h("div", { class: "toolbar" }, h("button", { class: "primary", onclick: createForm }, "Take a snapshot now")) : null,
      d.enabled ? h("div", { class: "card tight" }, table(["#", "When", "Type", "What", ""], rows, "No snapshots yet.")) : null,
      h("div", { class: "gap" }),
      h("div", { class: "card" }, h("h2", null, "What a rollback covers"),
        h("p", { class: "muted" }, "Snapshots cover the operating system: installed programs, settings in /etc, and the panel itself. Your files (/home, /srv), virtual machines, containers, Plex data and logs are kept separately and are never rolled back."),
        h("p", { class: "muted" }, "One is taken automatically before packages change, one every Sunday, and one after the first setup. Rolling back keeps the current state as its own snapshot, so you can undo a rollback. Use Backups for your files.")));
    function createForm() {
      const note = h("input", { placeholder: "Before I try the new Pi-hole config" });
      modal("Take a snapshot", h("div", null, field("What is this for? (optional)", note)),
        [{ label: "Cancel" }, { label: "Take snapshot", primary: true, close: false, fn: async close => {
          const r = await act(() => api("/api/snapshots", { action: "create", note: note.value }), "Snapshot taken"); if (r) { close(); load(); } return false; } }]);
    }
    function rollback(i) {
      confirmBox(`Roll back to snapshot #${i.id}?`,
        `The system returns to how it was on ${i.time ? new Date(i.time * 1000).toLocaleString() : "that day"}. Programs and settings installed since then are removed. Your files, VMs and containers are not touched. The server must restart to finish, and the current state is kept as a snapshot so you can undo this.`,
        "Roll back", async () => {
          const r = await act(() => api("/api/snapshots", { action: "rollback", id: i.id }));
          if (!r) return;
          load();
          modal("Restart to finish", h("p", { class: "muted" }, r.message || "Rolled back."), [{ label: "Later" },
            { label: "Restart now", primary: true, fn: async () => { await act(() => api("/api/power", { action: "reboot" }), "Restarting…"); } }]);
        }, true);
    }
  });
};

async function wifiPicker(w, reload) {
  const list = h("div", null, h("p", { class: "muted" }, "Scanning…"));
  const pass = h("input", { type: "password", placeholder: "Wi-Fi password", autocomplete: "off" });
  let chosen = null;
  const pick = n => { chosen = n; pass.style.display = n.security === "open" ? "none" : ""; put(list, h("p", null, h("strong", null, n.ssid), h("span", { class: "muted" }, ` · ${n.signal}% · ${n.security}`)), pass); };
  modal("Wi-Fi networks", h("div", null, list), [{ label: "Close" }, { label: "Connect", primary: true, close: false, fn: async close => {
    if (!chosen) { toast("Pick a network first", true); return false; }
    const r = await act(() => api("/api/wifi/connect", { ssid: chosen.ssid, password: chosen.security === "open" ? "" : pass.value }), "Connected");
    if (r) { close(); reload(); } return false; } }]);
  try {
    const r = await api("/api/wifi/scan", {});
    put(list, r.networks.length ? h("div", null, r.networks.map(n => h("button", { class: "btn", style: "display:flex;width:100%;justify-content:space-between;margin-bottom:6px", onclick: () => pick(n) },
      h("span", null, n.ssid), h("span", { class: "muted" }, `${n.signal}% · ${n.security}`)))) : h("p", { class: "muted" }, "No networks found."));
  } catch (e) { put(list, h("p", { class: "err" }, e.message)); }
}

PAGES.network = el => {
  const BACKENDS = { networkd: "systemd-networkd", networkmanager: "NetworkManager", ifupdown: "Plain ifupdown (bridge setup failed)", unknown: "Unknown" };
  const load = live(el, 4000, async () => {
    const n = await api("/api/network");
    const canEdit = n.backend === "networkd" || n.backend === "networkmanager";
    const rows = n.ifaces.map(i => h("tr", null,
      h("td", null, h("strong", null, i.name), i.master ? h("div", { class: "muted" }, "port of " + i.master) : null),
      h("td", null, i.kind === "bridge" ? "Bridge (VMs)" : i.kind === "wifi" ? "Wi-Fi" : i.kind === "ethernet" ? "Ethernet" : "Virtual"),
      h("td", null, badge(i.state === "up" ? "Up" : i.state || "?", i.state === "up" ? "ok" : "")),
      h("td", { class: "mono" }, i.addrs.length ? i.addrs.join(", ") : "–"),
      h("td", { class: "mono" }, i.mac || "–")));
    const pending = n.pending > 0 ? h("div", { class: "banner" },
      h("span", null, `Network change waiting: confirm within ${n.pending} seconds or it is undone automatically. If you can see this page, the new settings work.`),
      h("span", { style: "white-space:nowrap" }, h("button", { class: "sm primary", onclick: async () => { await act(() => api("/api/network/confirm", {}), "Network change kept"); load(); } }, "Keep it"), " ",
        h("button", { class: "sm", onclick: async () => { await act(() => api("/api/network/revert", {}), "Undone"); load(); } }, "Undo"))) : null;
    const other = n.backend === "networkmanager" ? "networkd" : "networkmanager";
    const hasWifi = n.ifaces.some(i => i.kind === "wifi");
    const w = hasWifi ? await api("/api/wifi").catch(() => null) : null;
    const wifiCard = w && w.available ? [h("div", { class: "gap" }), h("div", { class: "card" },
      h("div", { class: "row sp" }, h("h2", { style: "margin:0" }, "Wi-Fi"), h("button", { class: "sm primary", onclick: () => wifiPicker(w, load) }, "Find networks")),
      h("dl", { class: "kv", style: "margin-top:12px" }, h("dt", null, "Adapter"), h("dd", { class: "mono" }, w.device || "–"),
        h("dt", null, "Connected to"), h("dd", null, w.connected ? `${w.connected} (${w.signal}%)` : "Not connected")),
      w.manager ? null : h("p", { class: "muted", style: "font-size:.9rem" }, "Wi-Fi needs NetworkManager. It is installed the first time you connect."),
      (w.saved || []).length ? h("div", null, h("div", { class: "muted", style: "margin:8px 0 4px" }, "Saved networks"),
        h("div", { class: "row wrap" }, w.saved.map(x => h("span", { class: "row", style: "gap:6px;margin-right:12px" }, x,
          h("button", { class: "sm danger", onclick: () => confirmBox(`Forget ${x}?`, "This server will no longer join it automatically.", "Forget", async () => { await act(() => api("/api/wifi/forget", { ssid: x }), "Forgotten"); load(); }, true) }, "Forget"))))) : null)] : [];
    put(el, h("h1", null, "Network"), h("p", { class: "sub" }, "How this server connects to your network. VMs share this connection through the br0 bridge."),
      pending,
      h("div", { class: "grid g2" },
        h("div", { class: "card" }, h("div", { class: "row sp" }, h("h2", { style: "margin:0" }, "LAN connection"), canEdit ? h("button", { class: "sm primary", onclick: editForm }, "Change") : null),
          h("dl", { class: "kv", style: "margin-top:12px" },
            h("dt", null, "Managed by"), h("dd", null, BACKENDS[n.backend] || n.backend),
            h("dt", null, "Setting"), h("dd", null, n.mode === "static" ? "Fixed address" : "Automatic (DHCP)"),
            h("dt", null, "Address"), h("dd", { class: "mono" }, (n.ifaces.find(i => i.name === "br0") || { addrs: [] }).addrs.join(", ") || "–"),
            h("dt", null, "Gateway"), h("dd", { class: "mono" }, n.routeVia || "–"),
            h("dt", null, "DNS"), h("dd", { class: "mono" }, (n.resolvers.length ? n.resolvers : n.dns).join(", ") || "–")),
          canEdit ? null : h("p", { class: "muted" }, hasWifi ? "This machine is on Wi-Fi, which can't be bridged, so there is no br0 and virtual machines use the NAT network. Manage the connection under Wi-Fi below." : "The br0 bridge isn't set up, so the network can't be changed here. Run aouateos-check on the console.")),
        h("div", { class: "card" }, h("h2", null, "Network manager"),
          h("p", { class: "muted" }, n.backend === "networkmanager"
            ? "NetworkManager runs the connection, so the desktop's network icon and this page show the same thing. Good for desktop installs and Wi-Fi."
            : "systemd-networkd runs the connection. This is the lean choice for a headless server. On a desktop, NetworkManager makes the network icon work."),
          canEdit ? h("button", { onclick: () => confirmBox(`Switch to ${BACKENDS[other]}?`,
            "The connection drops for up to a minute while it switches, then comes back at the same address. If it can't, it goes back automatically. Shut down your virtual machines first.",
            "Switch", async () => { const r = await act(() => api("/api/network/backend", { backend: other })); if (r) toast(r.message || "Switching…"); }) }, `Switch to ${BACKENDS[other]}`) : null)),
      ...wifiCard,
      ...teamCard(),
      h("div", { class: "gap" }), h("h2", null, "Interfaces"),
      h("div", { class: "card tight" }, table(["Name", "Type", "State", "Address", "MAC"], rows, "No interfaces found.")));
    function teamCard() {
      const t = n.team || {};
      const wired = n.ifaces.filter(i => i.kind === "ethernet");
      if (!canEdit && !t.enabled) return [];
      const head = h("div", { class: "row sp" }, h("h2", { style: "margin:0" }, "NIC teaming"),
        canEdit && n.backend === "networkd" ? (t.enabled
          ? h("span", null, h("button", { class: "sm", onclick: () => teamForm() }, "Change"), " ", h("button", { class: "sm danger", onclick: () => confirmBox("Remove the team?", "The server goes back to a single network port. The connection drops for a few seconds; if it can't come back, the old setup returns by itself.", "Remove team", async () => { const r = await act(() => api("/api/network/team", { action: "remove" })); if (r) { toast("Applying. Press Keep it within " + r.seconds + " seconds."); setTimeout(load, 6000); } }) }, "Remove"))
          : (wired.length >= 2 ? h("button", { class: "sm primary", onclick: () => teamForm() }, "Set up a team") : null)) : null);
      let body;
      if (t.enabled) {
        const ports = (t.ports || []).map(p => h("tr", null, h("td", { class: "mono" }, p.name), h("td", null, badge(p.up ? "Link up" : "No link", p.up ? "ok" : "bad")),
          h("td", null, p.speed || "–"), h("td", null, p.active ? badge("Carrying traffic", "ok") : "")));
        body = [h("dl", { class: "kv", style: "margin-top:12px" }, h("dt", null, "Mode"), h("dd", null, (t.modes || {})[t.mode] || t.mode),
          h("dt", null, "Ports"), h("dd", { class: "mono" }, (t.nics || []).join(", "))),
          ports.length ? h("div", { class: "card tight" }, table(["Port", "Link", "Speed", ""], ports, "")) : null];
      } else if (n.backend !== "networkd") {
        body = [h("p", { class: "muted", style: "margin-top:10px" }, "Teaming runs on systemd-networkd. Switch to it under Network manager above first.")];
      } else if (wired.length < 2) {
        body = [h("p", { class: "muted", style: "margin-top:10px" }, "Teaming needs two wired network ports; only one was found.")];
      } else {
        body = [h("p", { class: "muted", style: "margin-top:10px" }, "Join both network ports into one connection. The server keeps its address; if one cable or switch port fails, the other takes over.")];
      }
      return [h("div", { class: "gap" }), h("div", { class: "card" }, head, ...body)];
    }
    function teamForm() {
      const t = n.team || {};
      const wired = n.ifaces.filter(i => i.kind === "ethernet");
      const used = new Set(t.enabled ? t.nics : wired.filter(i => i.master === "br0").map(i => i.name));
      const boxes = wired.map(i => { const c = h("input", { type: "checkbox", checked: used.has(i.name) }); c.dataset.nic = i.name; return h("label", { class: "chk" }, c, h("span", { class: "mono" }, i.name), ` ${i.state === "up" ? "(cable connected)" : "(no link)"}${used.has(i.name) ? " – in use now" : ""}`); });
      const sel = h("select", null, Object.entries(t.modes || {}).map(([k, v]) => h("option", { value: k, selected: k === (t.mode || "active-backup") }, v)));
      modal(t.enabled ? "Change the team" : "Set up NIC teaming", h("div", null,
        field("Ports in the team (keep the one you are connected through)", h("div", null, boxes)),
        field("How to share the ports", sel),
        h("p", { class: "muted", style: "font-size:.85rem" }, "Plug both ports into your network first. “Failover” needs nothing on the switch. LACP needs a matching link-aggregation group set up on it, or the server drops off the network. If you can't reach this page after the change, the old setup returns by itself after 90 seconds; otherwise press Keep it.")),
        [{ label: "Cancel" }, { label: "Apply", primary: true, close: false, fn: async close => {
          const nics = boxes.map(b => b.querySelector("input")).filter(c => c.checked).map(c => c.dataset.nic);
          if (nics.length < 2) { toast("Choose at least two ports"); return false; }
          const r = await act(() => api("/api/network/team", { action: "create", mode: sel.value, nics }));
          if (r) { close(); toast("Applying. Press Keep it within " + r.seconds + " seconds."); setTimeout(load, 6000); } return false; } }]);
    }
    function editForm() {
      const cur = (n.ifaces.find(i => i.name === "br0") || { addrs: [] }).addrs[0] || "";
      const dhcp = h("input", { type: "radio", name: "m", checked: n.mode !== "static" }), stat = h("input", { type: "radio", name: "m", checked: n.mode === "static" });
      const addr = h("input", { class: "mono", value: n.mode === "static" ? n.address : cur, placeholder: "192.168.1.20/24" }),
        gw = h("input", { class: "mono", value: n.routeVia || "", placeholder: "192.168.1.1" }),
        dns = h("input", { class: "mono", value: (n.dns.length ? n.dns : ["1.1.1.1", "9.9.9.9"]).join(" "), placeholder: "1.1.1.1 9.9.9.9" });
      const box = h("div", { style: "display:none" }, field("Address with prefix", addr), field("Gateway (your router)", gw), field("DNS servers for this server (space separated)", dns));
      const sync = () => { box.style.display = stat.checked ? "" : "none"; };
      dhcp.onchange = sync; stat.onchange = sync; sync();
      modal("LAN connection", h("div", null,
        h("label", { class: "chk" }, dhcp, "Automatic (DHCP from your router)"),
        h("label", { class: "chk" }, stat, "Fixed address (best for a server)"), box,
        h("p", { class: "muted", style: "font-size:.85rem" }, "If the address changes, open this page at the new address and press Keep it within 90 seconds. Otherwise the old settings come back by themselves.")),
        [{ label: "Cancel" }, { label: "Apply", primary: true, close: false, fn: async close => {
          const body = stat.checked ? { mode: "static", address: addr.value, gateway: gw.value, dns: dns.value } : { mode: "dhcp" };
          const r = await act(() => api("/api/network", body));
          if (r) { close(); toast(stat.checked && addr.value.split("/")[0] !== (cur.split("/")[0]) ? `Applying. Reconnect at ${addr.value.split("/")[0]}, then press Keep it.` : "Applying…"); setTimeout(load, 5000); }
          return false; } }]);
    }
  });
};

PAGES.services = el => {
  const load = live(el, 5000, async () => {
    const sv = await api("/api/services");
    const call = (unit, action, ok) => async () => { await act(() => api("/api/services", { unit, action }), ok); load(); };
    const rows = sv.map(s => h("tr", null, h("td", null, h("strong", null, s.label), h("div", { class: "muted mono" }, s.unit)),
      h("td", null, badge(s.active === "active" ? "Running" : s.active === "failed" ? "Failed" : s.active === "activating" ? "Starting" : "Stopped", s.active === "active" ? "ok" : s.active === "failed" ? "bad" : s.active === "activating" ? "warn" : "")),
      h("td", null, h("label", { class: "chk", style: "margin:0" }, h("input", { type: "checkbox", checked: s.enabled === "enabled", onchange: call(s.unit, s.enabled === "enabled" ? "disable" : "enable") }), "At boot")),
      h("td", { class: "act" }, h("button", { class: "sm", onclick: () => { location.hash = "logs"; sessionStorage.setItem("logUnit", s.unit); } }, "Logs"), " ",
        s.active === "active" ? [h("button", { class: "sm", onclick: call(s.unit, "restart", "Restarted") }, "Restart"), " ", h("button", { class: "sm danger", onclick: () => confirmBox(`Stop ${s.label}?`, "It stays stopped until you start it again or restart the server.", "Stop", call(s.unit, "stop", "Stopped"), true) }, "Stop")]
          : h("button", { class: "sm primary", onclick: call(s.unit, "start", "Started") }, "Start"))));
    put(el, h("h1", null, "Services"), h("p", { class: "sub" }, "Everything AouateOS runs for you."), h("div", { class: "card tight" }, table(["Service", "Status", "Start", ""], rows)));
  });
};

PAGES.firewall = el => {
  const load = live(el, 15000, async () => {
    const f = await api("/api/firewall");
    const nice = { ssh: "SSH", smb: "File sharing (SMB)", nfs: "File sharing (NFS)", mdns: "Name discovery", plex: "Plex (home network)", "plex-remote": "Plex remote streaming (any network)", pihole: "Pi-hole DNS and admin", "pihole-dhcp": "Pi-hole as DHCP server", panel: "This web panel", rdp: "Remote desktop (RDP)", steam: "Steam streaming", sunshine: "Sunshine (Moonlight) streaming", homeassistant: "Home Assistant", jellyfin: "Jellyfin", arr: "Media automation", torrent: "Torrent peers", "virt-internal": "VM networking" };
    const rows = f.map(p => h("tr", null, h("td", null, h("strong", null, nice[p.name] || p.name), h("div", { class: "muted" }, p.desc)),
      h("td", null, badge(p.on ? "Open" : "Closed", p.on ? "ok" : "")),
      h("td", { class: "act" }, p.name === "panel" ? h("span", { class: "muted" }, "locked on") : h("button", { class: "sm " + (p.on ? "" : "primary"), onclick: async () => { await act(() => api("/api/firewall", { preset: p.name, on: !p.on }), p.on ? "Closed" : "Opened"); load(); } }, p.on ? "Close" : "Open"))));
    put(el, h("h1", null, "Firewall"), h("p", { class: "sub" }, "Everything is blocked by default. These are the doors you've opened, and they only open to your home network unless noted."),
      h("div", { class: "card tight" }, table(["Service", "State", ""], rows)));
  });
};

PAGES.updates = el => {
  const load = live(el, 60000, async () => {
    const u = await api("/api/updates"), a = u.auto || {}, sn = u.snapshots || {};
    const rows = u.packages.map(p => h("tr", null, h("td", null, p.name, " ", p.security ? badge("security", "warn") : null), h("td", { class: "mono muted" }, p.old), h("td", { class: "mono" }, p.new)));
    const set = async (key, value) => { await act(() => api("/api/updates", { action: "set", key, value }), "Saved"); load(); };
    const modes = [["security", "Security updates only"], ["all", "All updates"], ["off", "Off"]];
    const restore = sn.enabled
      ? (sn.last ? `A restore point is taken before every update. The latest was ${new Date(sn.last.time * 1000).toLocaleString()}.` : "A restore point is taken before every update.")
      : "Restore points are not available on this disk, so an update can't be rolled back (see Snapshots).";
    put(el, h("h1", null, "Updates"), h("p", { class: "sub" }, u.lastCheck ? "Last checked " + new Date(u.lastCheck).toLocaleString() : "Not checked yet."),
      u.rebootNeeded ? h("div", { class: "banner" }, h("span", null, "A restart is needed to finish installing updates."), h("button", { onclick: powerMenu }, "Restart…")) : null,
      h("div", { class: "toolbar" }, h("button", { onclick: () => startJob("/api/updates", { action: "check" }, "Checking for updates", load) }, "Check now"),
        u.packages.length ? h("button", { class: "primary", onclick: () => confirmBox(`Install ${u.packages.length} updates?`, "A restore point is taken first. Services may restart briefly." + (u.security ? ` ${u.security} of these are security fixes.` : ""), "Install", () => startJob("/api/updates", { action: "apply" }, "Installing updates", load)) }, `Install ${u.packages.length} updates`) : null,
        h("button", { onclick: () => confirmBox("Update apps?", "Updates Flatpak apps and pulls newer images for your container apps, which then restart.", "Update apps", () => startJob("/api/updates", { action: "apps" }, "Updating apps", load)) }, "Update apps")),
      h("p", { class: "muted", style: "font-size:.9rem" }, restore, " ", sn.enabled ? h("a", { href: "#snapshots" }, "Restore points") : null),
      h("div", { class: "card tight" }, table(["Package", "Installed", "Available"], rows, "Everything is up to date.")),
      h("div", { class: "card" }, h("h2", null, "Automatic updates"),
        h("p", { class: "muted", style: "font-size:.9rem" }, "Choose what installs by itself every night. Updates that need a restart wait until you restart, unless you turn on automatic restarts."),
        h("div", { class: "row wrap" }, modes.map(([val, label]) => h("button", { class: a.mode === val ? "primary" : "", disabled: a.mode === val, onclick: () => set("mode", val) }, label))),
        h("div", { class: "row wrap", style: "margin-top:12px" },
          h("span", { class: "muted" }, "Restart automatically when needed:"),
          h("button", { class: a.reboot === "on" ? "primary" : "", disabled: a.reboot === "on", onclick: () => set("reboot", "on") }, "On"),
          h("button", { class: a.reboot === "off" ? "primary" : "", disabled: a.reboot === "off", onclick: () => set("reboot", "off") }, "Off"),
          a.reboot === "on" ? h("input", { type: "time", value: a.reboottime, onchange: ev => ev.target.value && set("reboottime", ev.target.value) }) : null)));
  });
};

PAGES.backups = el => {
  const load = live(el, 30000, async () => {
    const b = await api("/api/backup");
    put(el, h("h1", null, "Backups"), h("p", { class: "sub" }, "Daily snapshots with Back In Time, or encrypted cloud backups."),
      h("div", { class: "toolbar" }, h("button", { class: "primary", onclick: () => startJob("/api/backup", { action: "run" }, "Backing up", load) }, "Back up now"),
        h("button", { onclick: () => setupForm(load) }, "Choose where backups go"),
        h("button", { onclick: showPassword }, "Show cloud password"),
        h("button", { onclick: () => startJob("/api/backup", { action: "check" }, "Verifying backups") }, "Verify"),
        h("button", { onclick: showList }, "Show snapshots")),
      b.error ? h("div", { class: "banner" }, b.error) : null,
      h("div", { class: "card" }, h("h2", null, "Status"), h("pre", { class: "log" }, b.status || "Backups are not set up yet. Run: sudo aouateos-backup setup /mnt/backup")),
      h("div", { class: "card" }, h("h2", null, "Save and restore settings"),
        h("p", { class: "muted", style: "font-size:.9rem" }, "Save this server's settings (shares, firewall, apps, alerts, 2FA, Wi-Fi, VPN and the keys for encrypted disks) to one encrypted file. After a reinstall, restore it to get everything back. It doesn't include your files or app data; backups cover those."),
        h("div", { class: "row wrap" }, h("button", { onclick: exportSettings }, "Save settings…"), h("button", { onclick: importSettings }, "Restore settings…"))),
      h("p", { class: "muted" }, "Cloud and SSH-server backups are encrypted before they leave this server."));
  });
  function exportSettings() {
    const pw = h("input", { type: "password", autocomplete: "new-password", placeholder: "At least 8 characters" }), pw2 = h("input", { type: "password", autocomplete: "new-password" });
    modal("Save settings", h("div", null, h("p", { class: "muted" }, "The file contains secrets, so it is encrypted with a passphrase you choose. Without the passphrase it can't be opened, and it can't be recovered if you lose it."), field("Passphrase", pw), field("Type it again", pw2)),
      [{ label: "Cancel" }, { label: "Save file", primary: true, fn: async () => {
        if (pw.value.length < 8) { toast("Use at least 8 characters", true); return false; }
        if (pw.value !== pw2.value) { toast("The passphrases don't match", true); return false; }
        try {
          const r = await fetch("/api/config/export", { method: "POST", headers: { "Content-Type": "application/json", "X-CSRF-Token": csrf }, body: JSON.stringify({ passphrase: pw.value }) });
          if (!r.ok) { let d = {}; try { d = await r.json(); } catch (e) { /* not json */ } throw new Error(d.error || `Request failed (${r.status})`); }
          const url = URL.createObjectURL(await r.blob());
          const a = h("a", { href: url, download: `aouateos-settings-${new Date().toISOString().slice(0, 10)}.aoc` });
          document.body.append(a); a.click(); a.remove(); setTimeout(() => URL.revokeObjectURL(url), 10000);
          toast("Settings file saved");
        } catch (e) { toast(e.message, true); return false; }
      } }]);
  }
  function importSettings() {
    const file = h("input", { type: "file", accept: ".aoc" }), pw = h("input", { type: "password", autocomplete: "off" });
    modal("Restore settings", h("div", null, h("p", { class: "muted" }, "This replaces the current settings with the ones in the file. A restore point is taken first. Restart the machine afterwards so everything applies."), field("Settings file", file), field("Passphrase", pw)),
      [{ label: "Cancel" }, { label: "Restore", danger: true, fn: async () => {
        if (!file.files[0]) { toast("Choose the settings file", true); return false; }
        const fd = new FormData(); fd.append("file", file.files[0]); fd.append("passphrase", pw.value);
        try {
          const r = await fetch("/api/config/import", { method: "POST", headers: { "X-CSRF-Token": csrf }, body: fd });
          let d = {}; try { d = await r.json(); } catch (e) { /* not json */ }
          if (!r.ok) throw new Error(d.error || `Request failed (${r.status})`);
          toast(d.message || "Settings restored");
        } catch (e) { toast(e.message, true); return false; }
      } }]);
  }
  async function showPassword() {
    try { const r = await api("/api/backup", { action: "password" }); modal("Cloud backup password", h("div", null, h("p", { class: "muted" }, "Without this password a cloud backup can't be restored. Keep a copy somewhere that isn't this server."), h("pre", { class: "log", style: "user-select:all" }, r.password)), [{ label: "Close" }]); }
    catch (e) { toast(e.message, true); }
  }
  function setupForm(reload) {
    const kind = h("select", null, [["local", "A drive on this server (USB or disk)"], ["ssh", "Another computer over SSH (Back In Time)"], ["sftp", "Another computer over SSH, encrypted (restic)"], ["b2", "Backblaze B2, encrypted"], ["s3", "Amazon S3 or compatible, encrypted"]].map(([v, t]) => h("option", { value: v }, t)));
    const a = h("input", { class: "mono", autocomplete: "off" }), b = h("input", { class: "mono", autocomplete: "off" }), k1 = h("input", { class: "mono", autocomplete: "off" }), k2 = h("input", { type: "password", class: "mono", autocomplete: "new-password" });
    const labels = { local: ["Folder of the mounted drive", "/mnt/backup", null, null, null],
      ssh: ["user@host:/path", "chris@t-plex:/backups", null, null, null], sftp: ["user@host:/path", "chris@nas:/restic", null, null, null],
      b2: ["Bucket", "my-bucket", "Folder in the bucket", "Key ID", "Application key"], s3: ["Endpoint/bucket/folder", "s3.amazonaws.com/my-bucket/server", null, "Access key ID", "Secret access key"] };
    const rows = [h("div", null), h("div", null), h("div", null), h("div", null)];
    const lab = [h("label", null), h("label", null), h("label", null), h("label", null)];
    const draw = () => { const [l1, p1, l2, l3, l4] = labels[kind.value]; a.placeholder = p1;
      rows[0].replaceChildren(h("label", null, l1), a);
      rows[1].replaceChildren(...(l2 ? [h("label", null, l2), b] : [])); rows[2].replaceChildren(...(l3 ? [h("label", null, l3), k1] : [])); rows[3].replaceChildren(...(l4 ? [h("label", null, l4), k2] : [])); };
    kind.onchange = draw; draw();
    const note = h("p", { class: "muted", style: "font-size:.85rem" }, "Servers over SSH need this server's root to log in with a key first; if it can't, the job tells you the commands to run. The daily backup runs at about 02:30.");
    modal("Where should backups go?", h("div", null, field("Destination", kind), ...rows, note),
      [{ label: "Cancel" }, { label: "Save and set up", primary: true, close: false, fn: async close => {
        const t = a.value.trim(), kd = kind.value; let target = t, creds = {};
        if (kd === "b2") { target = `b2:${t}:${b.value.trim() || "server"}`; creds = { B2_ACCOUNT_ID: k1.value.trim(), B2_ACCOUNT_KEY: k2.value.trim() }; }
        else if (kd === "s3") { target = `s3:${t}`; creds = { AWS_ACCESS_KEY_ID: k1.value.trim(), AWS_SECRET_ACCESS_KEY: k2.value.trim() }; }
        else if (kd === "sftp") target = `sftp:${t}`;
        if ((kd === "b2" || kd === "s3") && (!creds[Object.keys(creds)[0]] || !creds[Object.keys(creds)[1]])) { toast("Enter both keys", true); return false; }
        close(); startJob("/api/backup", { action: "setup", target, creds }, "Setting up backups", reload); return false; } }], true);
  }
  async function showList() {
    const pre = h("pre", { class: "log" }, "Loading…"); modal("Snapshots", pre, [{ label: "Close" }], true);
    try { pre.textContent = (await api("/api/backup?list=1")).list || "(none yet)"; } catch (e) { pre.textContent = e.message; }
  }
};

/* ---------- history ---------- */
function lineChart(series, fmt, fixedMax) {
  const W = 600, H = 150, box = h("div", { class: "chart" });
  const pts = series.flatMap(x => x.values);
  const max = fixedMax || Math.max(...pts, 1) * 1.1;
  const s = svg("svg", { class: "linechart", viewBox: `0 0 ${W} ${H}`, preserveAspectRatio: "none" });
  for (let i = 1; i < 4; i++) s.append(svg("line", { x1: 0, x2: W, y1: H / 4 * i, y2: H / 4 * i, stroke: "currentColor", opacity: ".08", "vector-effect": "non-scaling-stroke" }));
  series.forEach(x => {
    if (x.values.length < 2) return;
    const step = W / (x.values.length - 1);
    const line = x.values.map((v, i) => `${(i * step).toFixed(1)},${(H - Math.min(v, max) / max * (H - 6) - 3).toFixed(1)}`).join(" ");
    s.append(svg("polyline", { points: line, fill: "none", stroke: x.color, "stroke-width": "2", "stroke-linejoin": "round", "vector-effect": "non-scaling-stroke" }));
  });
  box.append(h("span", { class: "ymax muted" }, fmt(max)), s, h("span", { class: "ymin muted" }, fmt(0)));
  return box;
}
PAGES.history = el => {
  let range = "24h";
  const body = h("div");
  const tabs = h("div", { class: "row wrap" });
  const label = t => new Date(t * 1000).toLocaleString([], range === "7d" ? { weekday: "short", hour: "2-digit", minute: "2-digit" } : { hour: "2-digit", minute: "2-digit" });
  const stats = v => v.length ? `avg ${(v.reduce((a, b) => a + b, 0) / v.length).toFixed(0)}% · peak ${Math.max(...v).toFixed(0)}%` : "";
  const load = async () => {
    const r = await api("/api/metrics/history?range=" + range);
    const P = r.points || [];
    put(tabs, ...["1h", "6h", "24h", "7d"].map(k => h("button", { class: k === range ? "primary" : "", onclick: () => { range = k; load().catch(e => toast(e.message, true)); } }, { "1h": "1 hour", "6h": "6 hours", "24h": "24 hours", "7d": "7 days" }[k])));
    if (P.length < 2) { put(body, h("div", { class: "card" }, h("p", { class: "muted" }, "Not enough history yet. The panel records one point a minute, so charts fill in over the first few minutes."))); return; }
    const cpu = P.map(p => p.cpu), mem = P.map(p => p.mem), rx = P.map(p => p.rx), tx = P.map(p => p.tx);
    const axis = h("div", { class: "row sp muted", style: "font-size:.8rem" }, h("span", null, label(P[0].t)), h("span", null, label(P[P.length - 1].t)));
    const key = items => h("div", { class: "row wrap", style: "gap:16px;font-size:.85rem" }, items.map(([c, n, extra]) => h("span", null, h("i", { style: `display:inline-block;width:10px;height:10px;border-radius:50%;background:${c};margin-right:6px` }), n, extra ? h("span", { class: "muted" }, " · " + extra) : null)));
    put(body,
      h("div", { class: "card" }, h("h2", null, "CPU and memory"), key([["#3b82f6", "CPU", stats(cpu)], ["#a78bfa", "Memory", stats(mem)]]), lineChart([{ values: mem, color: "#a78bfa" }, { values: cpu, color: "#3b82f6" }], v => v.toFixed(0) + "%", 100), axis),
      h("div", { class: "gap" }),
      h("div", { class: "card" }, h("h2", null, "Network"), key([["#22c55e", "In", `avg ${rate(rx.reduce((a, b) => a + b, 0) / rx.length)}`], ["#f59e0b", "Out", `avg ${rate(tx.reduce((a, b) => a + b, 0) / tx.length)}`]]), lineChart([{ values: rx, color: "#22c55e" }, { values: tx, color: "#f59e0b" }], rate), axis.cloneNode(true)),
      P.some(p => p.disk > 0) ? [h("div", { class: "gap" }), h("div", { class: "card" }, h("h2", null, "Disk space"),
        h("p", { class: "muted", style: "font-size:.85rem" }, "The fullest drive. You get an alert at 90%."),
        key([["#ef4444", "Fullest drive", `now ${P[P.length - 1].disk.toFixed(0)}%`]]), lineChart([{ values: P.map(p => p.disk), color: "#ef4444" }], v => v.toFixed(0) + "%", 100), axis.cloneNode(true))] : null,
      P.some(p => p.temp > 0) ? [h("div", { class: "gap" }), h("div", { class: "card" }, h("h2", null, "Temperature"),
        h("p", { class: "muted", style: "font-size:.85rem" }, "The hottest sensor. You get an alert if it stays above 85 °C."),
        key([["#f97316", "Hottest sensor", `now ${P[P.length - 1].temp.toFixed(0)} °C · peak ${Math.max(...P.map(p => p.temp)).toFixed(0)} °C`]]), lineChart([{ values: P.map(p => p.temp), color: "#f97316" }], v => v.toFixed(0) + " °C", 100), axis.cloneNode(true))] : null);
  };
  put(el, h("h1", null, "History"), h("p", { class: "sub" }, "Averages, one point a minute, kept for 7 days."), tabs, h("div", { class: "gap" }), body);
  live(el, 60000, load);
};

PAGES.remote = el => {
  const wg = h("div"), ts = h("div");
  put(el, wg, h("div", { class: "gap" }), ts);
  remoteWG(wg);
  const load = async () => {
    const d = await api("/api/tailscale").catch(e => ({ error: e.message })), up = d.state === "Running";
    put(ts, h("div", { class: "card" }, h("div", { class: "toolbar" },
      h("div", { class: "grow" }, h("strong", null, "Tailscale is "), badge(!d.installed ? "not installed" : up ? "connected" : d.state === "NeedsLogin" ? "needs sign-in" : "off", up ? "ok" : "warn"),
        d.ip ? h("span", { class: "muted mono" }, "  " + d.ip + (d.name ? "  " + d.name : "")) : null),
      up ? [h("button", { onclick: async () => { await act(() => api("/api/tailscale", { action: "down" }), "Disconnected"); load(); } }, "Disconnect"),
        h("button", { class: "danger", onclick: () => confirmBox("Remove this server from Tailscale?", "It leaves your tailnet and you sign in again to add it back.", "Remove", async () => { await act(() => api("/api/tailscale", { action: "logout" }), "Removed"); load(); }, true) }, "Sign out")]
        : h("button", { class: "primary", onclick: () => startJob("/api/tailscale", { action: "up" }, "Connecting to Tailscale", load) }, d.installed ? "Connect" : "Install and connect")),
      h("p", { class: "muted", style: "font-size:.9rem" }, "An easier alternative to WireGuard: no router port to open. Install the Tailscale app on your phone or laptop, sign in with the same account, and this server (and its panel) is reachable from anywhere. Tailscale is a separate company's service with a free personal plan."),
      d.error ? h("p", { class: "err" }, d.error) : null));
  };
  load();
};

PAGES.logs = el => {
  function supportBundle() {
    modal("Support bundle", h("p", { class: "muted" }, "Collects logs, disk, network and firewall state and service status into one .tar.gz file, for finding a problem. Passwords, keys and tokens are not included and lines that look like one are blanked. It is plain text: read it before you send it to anyone. It can take a minute."),
      [{ label: "Cancel" }, { label: "Make and download", primary: true, fn: async () => {
        try {
          const r = await fetch("/api/support", { method: "POST", headers: { "Content-Type": "application/json", "X-CSRF-Token": csrf }, body: "{}" });
          if (!r.ok) { let d = {}; try { d = await r.json(); } catch (e) { /* not json */ } throw new Error(d.error || `Request failed (${r.status})`); }
          const url = URL.createObjectURL(await r.blob());
          const a = h("a", { href: url, download: `aouateos-support-${new Date().toISOString().slice(0, 10)}.tar.gz` });
          document.body.append(a); a.click(); a.remove(); setTimeout(() => URL.revokeObjectURL(url), 10000);
          toast("Support bundle saved");
        } catch (e) { toast(e.message, true); return false; }
      } }]);
  }
  const units = ["kernel", "aouateos-firstboot", "aouateos-backup", "aouateos-panel"];
  let sv = [];
  (async () => {
    try { sv = await api("/api/services"); } catch (e) { /* ignore */ }
    const sel = h("select", null, [...units.map(u => h("option", { value: u }, u === "kernel" ? "Kernel" : u)), ...sv.map(s => h("option", { value: s.unit }, s.label))]);
    const want = sessionStorage.getItem("logUnit"); sessionStorage.removeItem("logUnit");
    if (want) sel.value = want; else sel.value = "aouateos-firstboot";
    const n = h("select", null, [100, 200, 500, 1000].map(x => h("option", { value: x, selected: x === 200 }, `${x} lines`)));
    const pre = h("pre", { class: "log", style: "max-height:70vh" }, "Loading…");
    const load = async () => {
      try { const r = await api(`/api/logs?unit=${encodeURIComponent(sel.value)}&lines=${n.value}`); pre.textContent = r.log || "(empty)"; pre.scrollTop = pre.scrollHeight; }
      catch (e) { pre.textContent = e.message; }
    };
    sel.onchange = n.onchange = load;
    put(el, h("h1", null, "Logs"), h("p", { class: "sub" }, "Recent messages from the system journal."),
      h("div", { class: "toolbar" }, h("div", { style: "width:260px" }, sel), h("div", { style: "width:140px" }, n), h("button", { onclick: load }, "Refresh"), h("button", { onclick: supportBundle, title: "Logs and settings in one file, without passwords, for finding a problem" }, "Support bundle…")), pre);
    load();
  })();
};

boot();
