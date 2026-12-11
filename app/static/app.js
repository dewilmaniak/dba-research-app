const $ = (s, el = document) => el.querySelector(s);
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
let STATUS = {};
let LIB = [];
let lastResults = [];

async function api(path, opts = {}) {
  const r = await fetch(path, {
    headers: opts.body && !(opts.body instanceof FormData) ? { "Content-Type": "application/json" } : {},
    ...opts,
    body: opts.body && !(opts.body instanceof FormData) ? JSON.stringify(opts.body) : opts.body,
  });
  const data = await r.json().catch(() => ({}));
  if (!r.ok) {
    const err = new Error(data.detail || `Request failed (${r.status})`);
    err.status = r.status;
    throw err;
  }
  return data;
}

function banner(msg, isErr = false) {
  const b = $("#banner");
  b.innerHTML = msg;
  b.className = "banner" + (isErr ? " err" : "");
  clearTimeout(banner.t);
  banner.t = setTimeout(() => b.classList.add("hidden"), isErr ? 12000 : 6000);
}

// ---------- external links: always open in the real browser (Warwick login lives there) ----------
function openExternal(url) {
  return api("/api/open-url", { method: "POST", body: { url } });
}
document.addEventListener("click", (e) => {
  const a = e.target.closest("a[target=_blank]");
  if (!a || !/^https?:/.test(a.href) || a.href.startsWith(location.origin)) return;
  e.preventDefault();
  openExternal(a.href).catch((err) => banner(esc(err.message), true));
});

// ---------- tabs ----------
document.querySelectorAll(".tab").forEach((t) =>
  t.addEventListener("click", () => {
    document.querySelectorAll(".tab").forEach((x) => x.classList.toggle("active", x === t));
    document.querySelectorAll(".panel").forEach((p) => p.classList.toggle("hidden", p.id !== "tab-" + t.dataset.tab));
    if (t.dataset.tab === "library") loadLibrary();
    if (t.dataset.tab === "settings") renderSettings();
    if (t.dataset.tab === "history") loadHistory();
    if (t.dataset.tab === "mendeley") openMendeley();
  })
);

// ---------- status / login prompts ----------
async function loadStatus() {
  STATUS = await api("/api/status");
  const c = $("#connections");
  const parts = [];
  parts.push(STATUS.scopus ? '<span class="pill ok">Scopus</span>' : '<span class="pill err" title="Set SCOPUS_API_KEY in .env">Scopus key missing</span>');
  if (!STATUS.mendeley_configured) parts.push('<span class="pill grey" title="Set MENDELEY_CLIENT_ID and MENDELEY_CLIENT_SECRET in .env">Mendeley not set up</span>');
  else if (STATUS.mendeley_connected) parts.push('<span class="pill ok">Mendeley</span>');
  else parts.push('<a class="pill warn" href="/auth/mendeley">Sign in to Mendeley</a>');
  c.innerHTML = parts.join("");

  const r = STATUS.rankings;
  if (!r.ajg_journals && !r.vhb_journals) {
    $("#search-info").innerHTML = 'No journal ranking lists loaded yet. Add them under <a href="#" onclick="document.querySelector(\'[data-tab=settings]\').click();return false">Settings</a> to filter by AJG / VHB.';
  }
}

function renderSettings() {
  const s = STATUS;
  $("#gs-redirect").textContent = s.mendeley_redirect_uri;
  if (!s.scopus) $("#getting-started").open = true;
  const yes = (b, ok = "OK", no = "missing") => `<span class="pill ${b ? "ok" : "err"}">${b ? ok : no}</span>`;
  $("#settings-status").innerHTML = `
    <div class="kv">
      <div>Scopus API key</div><div>${yes(s.scopus, "set", "missing")}</div>
      <div>Scopus Insttoken</div><div>${s.scopus_insttoken ? yes(true, "set") : '<span class="pill grey">not set (abstracts unavailable)</span>'}</div>
      <div>Mendeley app</div><div>${yes(s.mendeley_configured, "configured", "not set up")} <span class="muted">Redirect URL: <code>${esc(s.mendeley_redirect_uri)}</code></span></div>
      <div>Mendeley login</div><div>${s.mendeley_connected ? yes(true, "connected") + ' <button id="mdl-out">Disconnect</button>' : s.mendeley_configured ? '<a href="/auth/mendeley">Sign in to Mendeley</a>' : "–"} <span class="muted">Folder: ${esc(s.mendeley_folder)}</span></div>
      <div>Unpaywall (open access)</div><div>${s.unpaywall ? yes(true, "on") : '<span class="pill grey">off (add an e-mail below)</span>'}</div>
      <div>PDF library folder</div><div><code>${esc(s.library_dir)}</code></div>
      <div>Watched downloads</div><div><code>${esc(s.downloads_dir)}</code></div>
      <div>GoodNotes folder</div><div><code>${esc(s.goodnotes_dir)}</code> ${s.goodnotes_auto ? '<span class="pill ok">auto</span>' : '<span class="pill grey">manual</span>'}</div>
    </div>`;
  const out = $("#mdl-out");
  if (out) out.onclick = async () => { await api("/auth/mendeley/logout", { method: "POST" }); await loadStatus(); renderSettings(); };
  renderRankStatus(s.rankings);
  renderConfig();
}

// ---------- settings editor ----------
let CONFIG = [];
const toClear = new Set();

async function renderConfig() {
  CONFIG = await api("/api/config");
  toClear.clear();
  const f = $("#config-form");
  f.innerHTML = "";
  for (const c of CONFIG) {
    const label = document.createElement("label");
    label.textContent = c.label;
    label.htmlFor = "cfg-" + c.key;
    const input = document.createElement("input");
    input.id = "cfg-" + c.key;
    input.dataset.key = c.key;
    input.autocomplete = "off";
    input.spellcheck = false;
    if (c.secret) {
      input.type = "password";
      input.placeholder = c.set ? `${c.value}  (unchanged)` : "not set";
    } else {
      input.value = c.value;
      input.placeholder = c.default ? `${c.default}  (default)` : "";
    }
    const clear = document.createElement("button");
    clear.type = "button";
    clear.textContent = "Clear";
    clear.disabled = !c.set;
    clear.onclick = () => {
      toClear.add(c.key);
      input.value = "";
      input.placeholder = "will be cleared on save";
      clear.disabled = true;
    };
    input.oninput = () => toClear.delete(c.key);
    f.append(label, input, clear);
  }
}

$("#config-form").addEventListener("submit", (e) => e.preventDefault());
$("#config-save").addEventListener("click", async () => {
  const values = {};
  for (const input of document.querySelectorAll("#config-form input")) {
    const c = CONFIG.find((x) => x.key === input.dataset.key);
    if (c.secret ? input.value.trim() : input.value !== c.value) values[c.key] = input.value;
  }
  try {
    const r = await api("/api/config", { method: "POST", body: { values, clear: [...toClear] } });
    $("#config-msg").textContent = r.changed.length ? `Saved: ${r.changed.join(", ")}` : "Nothing changed.";
    STATUS = r.status;
    await loadStatus();
    renderSettings();
  } catch (err) { banner(esc(err.message), true); }
});
$("#scopus-test").addEventListener("click", async () => {
  $("#config-msg").textContent = "Testing…";
  const r = await api("/api/config/test-scopus", { method: "POST" });
  $("#config-msg").innerHTML = `<span style="color:var(${r.ok ? "--ok" : "--err"})">${esc(r.message)}</span>`;
});

function renderRankStatus(r) {
  $("#rank-status").innerHTML = `Loaded: <b>${r.ajg_journals}</b> AJG journals, <b>${r.vhb_journals}</b> VHB journals. Folder: <code>${esc(r.folder)}</code>` +
    (r.errors.length ? `<br><span style="color:var(--err)">${r.errors.map(esc).join("<br>")}</span>` : "");
}

for (const kind of ["ajg", "vhb"]) {
  $(`#${kind}-file`).addEventListener("change", async (e) => {
    const f = e.target.files[0];
    if (!f) return;
    const fd = new FormData();
    fd.append("file", f);
    try {
      const r = await api(`/api/rankings/upload?kind=${kind}`, { method: "POST", body: fd });
      renderRankStatus(r);
      await loadStatus();
    } catch (err) { banner(esc(err.message), true); }
  });
}

// ---------- search ----------
$("#search-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const btn = e.submitter;
  btn.disabled = true;
  $("#search-info").textContent = "Searching Scopus…";
  const subj = $("#subj").value;
  try {
    const res = await api("/api/search", {
      method: "POST",
      body: {
        keywords: $("#q").value,
        raw: $("#raw").checked,
        year_from: +$("#yf").value || null,
        year_to: +$("#yt").value || null,
        subject_areas: subj ? subj.split(",") : [],
        min_quality: QUALITY,
        quality_source: $("#q-src").value,
        min_citations: +$("#min-cit").value || 0,
        max_results: +$("#max").value,
      },
    });
    lastResults = res.results;
    lastQuery = res;
    renderResults();
  } catch (err) {
    $("#search-info").textContent = "";
    banner(esc(err.message), true);
  } finally {
    btn.disabled = false;
  }
});

const rankPill = (v) => (v ? `<span class="pill">${esc(v)}</span>` : '<span class="muted">–</span>');

// ---------- journal quality filter (instant, no new search) ----------
let QUALITY = +(localStorage.getItem("quality") || 0);
let lastQuery = null;
const AJG_LVL = { "4*": 5, "4": 4, "3": 3, "2": 2, "1": 1 };
const VHB_LVL = { "A+": 5, "A": 4, "B": 3, "C": 2, "D": 1 };
const MEANING = { 1: "AJG 1 / VHB D", 2: "AJG 2 / VHB C", 3: "AJG 3 / VHB B", 4: "AJG 4 / VHB A", 5: "AJG 4* / VHB A+" };
function qualityLevel(a, src = $("#q-src").value) {
  const l = [];
  if (src !== "vhb") l.push(AJG_LVL[a.ajg] || 0);
  if (src !== "ajg") l.push(VHB_LVL[a.vhb] || 0);
  return Math.max(0, ...l);
}
function setQuality(q) {
  QUALITY = q;
  localStorage.setItem("quality", q);
  document.querySelectorAll("#quality-seg button").forEach((b) => b.classList.toggle("active", +b.dataset.q === q));
  $("#q-meaning").textContent = q ? `= ${MEANING[q]} or better` : "all journals, also unranked";
  if (lastResults.length) renderResults();
}
document.querySelectorAll("#quality-seg button").forEach((b) => {
  if (+b.dataset.q) b.title = `${MEANING[+b.dataset.q]} or better`;
  b.addEventListener("click", () => setQuality(+b.dataset.q));
});
$("#q-src").value = localStorage.getItem("qsrc") || "either";
$("#q-src").addEventListener("change", () => { localStorage.setItem("qsrc", $("#q-src").value); renderResults(); });
$("#sort-by").addEventListener("change", renderResults);
setQuality(QUALITY);

function visibleResults() {
  const list = lastResults.filter((a) => !QUALITY || qualityLevel(a) >= QUALITY);
  const by = $("#sort-by").value;
  const key = {
    cited: (a) => [a.cited_by],
    quality: (a) => [qualityLevel(a, "either"), a.cited_by],
    citescore: (a) => [a.citescore ?? -1, a.cited_by],
    year: (a) => [a.year ?? 0, a.cited_by],
  }[by];
  return list.sort((x, y) => { const a = key(x), b = key(y); return b[0] - a[0] || (b[1] ?? 0) - (a[1] ?? 0); });
}

function renderResults() {
  const shown = visibleResults();
  if (lastQuery) {
    $("#search-info").innerHTML = `${lastQuery.total.toLocaleString()} results in Scopus, ${lastQuery.fetched} fetched, <b>${shown.length}</b> shown` +
      (QUALITY ? ` with journal quality ${QUALITY === 5 ? "4*" : QUALITY + "+"}` : "") +
      `. <span class="muted">Query: <code>${esc(lastQuery.query)}</code></span>` +
      (QUALITY && !STATUS.rankings?.ajg_journals && !STATUS.rankings?.vhb_journals
        ? '<br><span style="color:var(--err)">No ranking lists loaded yet: upload the AJG / VHB lists in Settings to use the quality filter.</span>' : "");
  }
  const tb = $("#results tbody");
  $("#results").classList.toggle("hidden", !shown.length);
  tb.innerHTML = shown.map((a, i) => `
    <tr>
      <td><div class="t">${esc(a.title)}</div>
        <div class="muted">${esc((a.authors || []).join("; "))}${a.authors?.length ? " et al." : ""} · ${a.year ?? ""}
        ${a.doi ? ` · <a href="https://doi.org/${esc(a.doi)}" target="_blank">DOI</a>` : ""}
        ${a.scopus_url ? ` · <a href="${esc(a.scopus_url)}" target="_blank">Scopus</a>` : ""}
        ${a.citedby_url ? ` · <a href="${esc(a.citedby_url)}" target="_blank">Cited by ${a.cited_by}</a>` : ""}
        ${a.scholar_url ? ` · <a href="${esc(a.scholar_url)}" target="_blank">Google Scholar</a>` : ""}
        ${a.library_link ? ` · <a href="${esc(a.library_link)}" target="_blank">Warwick Library</a>` : ""}
        ${a.open_access ? ' · <span class="pill ok">Open access</span>' : ""}</div></td>
      <td>${esc(a.journal)}</td>
      <td>${rankPill(a.ajg)}</td>
      <td>${rankPill(a.vhb)}</td>
      <td class="num">${a.citescore ?? "–"}</td>
      <td class="num">${a.citedby_url ? `<a href="${esc(a.citedby_url)}" target="_blank" title="Show citing articles in Scopus">${a.cited_by.toLocaleString()}</a>` : a.cited_by}</td>
      <td><button data-i="${i}" ${a.saved ? "disabled" : ""}>${a.saved ? "Saved" : "+ Save"}</button></td>
    </tr>`).join("");
  tb.querySelectorAll("button[data-i]").forEach((b) =>
    b.addEventListener("click", async () => {
      const a = shown[+b.dataset.i];
      await api("/api/library", { method: "POST", body: a });
      a.saved = true;
      b.disabled = true;
      b.textContent = "Saved";
      refreshCount();
    })
  );
}

// ---------- history ----------
let HIST = [];
async function loadHistory() {
  HIST = (await api("/api/history")).searches;
  $("#history").classList.toggle("hidden", !HIST.length);
  $("#hist-empty").classList.toggle("hidden", !!HIST.length);
  const fmt = (ts) => new Date(ts * 1000).toLocaleString("en-GB", { day: "2-digit", month: "short", year: "numeric", hour: "2-digit", minute: "2-digit" });
  $("#history tbody").innerHTML = HIST.map((h, i) => `
    <tr class="clickable" data-i="${i}" title="Run this search again">
      <td style="white-space:nowrap">${fmt(h.ts)}</td>
      <td><div class="t">${esc(h.keywords)}</div><div class="muted"><code>${esc(h.query)}</code></div></td>
      <td>${esc(h.filters_text)}</td>
      <td class="num">${h.total.toLocaleString()}</td>
      <td class="num">${h.kept.toLocaleString()}</td>
      <td><button data-del="${h.id}" title="Remove from history">✕</button></td>
    </tr>`).join("");
  $("#history tbody").querySelectorAll("tr").forEach((tr) => tr.addEventListener("click", async (e) => {
    const del = e.target.closest("button[data-del]");
    if (del) { await api(`/api/history/${del.dataset.del}`, { method: "DELETE" }); return loadHistory(); }
    rerun(HIST[+tr.dataset.i]);
  }));
}

function rerun(h) {
  const f = h.filters || {};
  $("#q").value = h.keywords;
  $("#raw").checked = h.raw;
  $("#yf").value = f.year_from || "";
  $("#yt").value = f.year_to || "";
  const oldAjg = { "4*": 5, "4": 4, "3": 3, "2": 2, "1": 1 }[f.min_ajg] || 0;
  if (f.quality_source) $("#q-src").value = f.quality_source;
  setQuality(f.min_quality ?? oldAjg);
  $("#min-cit").value = f.min_citations || 0;
  const subj = (f.subject_areas || []).join(",");
  if ([...$("#subj").options].some((o) => o.value === subj)) $("#subj").value = subj;
  document.querySelector("[data-tab=search]").click();
  $("#search-form").requestSubmit($("#search-form button[type=submit]"));
}

$("#hist-export").addEventListener("click", async (e) => {
  e.target.disabled = true;
  try {
    const r = await api("/api/history/export", { method: "POST", body: { include_articles: $("#hist-articles").checked } });
    banner(`PDF saved: <code>${esc(r.path)}</code>`);
  } catch (err) { banner(esc(err.message), true); } finally { e.target.disabled = false; }
});
$("#hist-csv").addEventListener("click", () => api("/api/history/reveal-csv", { method: "POST" }).catch((err) => banner(esc(err.message), true)));

// ---------- library ----------
async function refreshCount() {
  LIB = await api("/api/library");
  $("#lib-count").textContent = LIB.length || "";
}

async function loadLibrary() {
  await refreshCount();
  renderLibrary();
}

function statusBadges(a) {
  const b = [];
  if (a.ajg) b.push(`<span class="pill">AJG ${esc(a.ajg)}</span>`);
  if (a.vhb) b.push(`<span class="pill">VHB ${esc(a.vhb)}</span>`);
  if (a.status === "awaiting_pdf") b.push('<span class="pill warn">Waiting for download…</span>');
  if (a.pdf_exists) b.push('<span class="pill ok">PDF</span>');
  if (a.mendeley_id) b.push('<span class="pill ok">Mendeley</span>');
  if (a.goodnotes_path) b.push('<span class="pill ok">GoodNotes</span>');
  return b.join("");
}

function renderLibrary() {
  const q = $("#lib-filter").value.toLowerCase();
  const box = $("#library");
  box.innerHTML = "";
  const items = LIB.filter((a) => !q || `${a.title} ${a.journal} ${a.authors} ${a.notes}`.toLowerCase().includes(q));
  if (!items.length) box.innerHTML = '<p class="muted">Nothing saved yet. Save articles from the Search tab.</p>';
  for (const a of items) {
    const el = $("#lib-item").content.firstElementChild.cloneNode(true);
    $(".title", el).textContent = a.title;
    $(".meta", el).innerHTML = `${esc(a.authors)} · ${a.year ?? ""} · <i>${esc(a.journal)}</i> · ` +
      (a.citedby_url ? `<a href="${esc(a.citedby_url)}" target="_blank">cited ${a.cited_by}</a>` : `cited ${a.cited_by}`) +
      (a.doi ? ` · <a href="https://doi.org/${esc(a.doi)}" target="_blank">DOI</a>` : "") +
      (a.scopus_url ? ` · <a href="${esc(a.scopus_url)}" target="_blank">Scopus</a>` : "") +
      (a.scholar_url ? ` · <a href="${esc(a.scholar_url)}" target="_blank">Google Scholar</a>` : "");
    $(".badges", el).innerHTML = statusBadges(a);
    const act = $(".actions", el);
    const btn = (label, fn, primary = false) => {
      const b = document.createElement("button");
      b.textContent = label;
      if (primary) b.className = "primary";
      b.onclick = async () => { b.disabled = true; try { await fn(); } catch (err) { handleErr(err); } finally { b.disabled = false; } };
      act.appendChild(b);
      return b;
    };
    if (!a.pdf_exists) {
      btn("Get PDF", () => getPdf(a), true);
      if (a.status === "awaiting_pdf") btn("Stop waiting", async () => { await api(`/api/library/${encodeURIComponent(a.eid)}/cancel-wait`, { method: "POST" }); loadLibrary(); });
      const up = document.createElement("label");
      up.innerHTML = '<button type="button">Attach PDF file…</button><input type="file" accept="application/pdf" class="hidden">';
      $("button", up).onclick = () => $("input", up).click();
      $("input", up).onchange = async (e) => {
        const fd = new FormData();
        fd.append("file", e.target.files[0]);
        try { const r = await api(`/api/library/${encodeURIComponent(a.eid)}/upload`, { method: "POST", body: fd }); report(r); } catch (err) { handleErr(err); }
        loadLibrary();
      };
      act.appendChild(up);
    } else {
      btn("Open PDF", () => api(`/api/library/${encodeURIComponent(a.eid)}/open-pdf`, { method: "POST" }), true);
      btn("Show in Finder", () => api(`/api/library/${encodeURIComponent(a.eid)}/open-pdf?reveal=true`, { method: "POST" }));
      btn(a.goodnotes_path ? "Send to GoodNotes again" : "Send to GoodNotes", async () => {
        const r = await api(`/api/library/${encodeURIComponent(a.eid)}/goodnotes`, { method: "POST" });
        banner(`Copied to <code>${esc(r.path)}</code>. In GoodNotes, import it from that iCloud Drive folder.`);
        loadLibrary();
      });
    }
    if (a.library_link) {
      const l = document.createElement("a");
      l.href = a.library_link; l.target = "_blank"; l.innerHTML = "<button>Warwick Library</button>";
      act.appendChild(l);
    }
    btn(a.mendeley_id ? "Sync to Mendeley" : "Add to Mendeley", async () => {
      const r = await api(`/api/library/${encodeURIComponent(a.eid)}/mendeley`, { method: "POST" });
      banner(r.file_uploaded ? "Saved in Mendeley with PDF." : "Saved in Mendeley.");
      loadLibrary();
    });
    btn("Remove", async () => { if (confirm("Remove from library? (the PDF file stays on disk)")) { await api(`/api/library/${encodeURIComponent(a.eid)}`, { method: "DELETE" }); loadLibrary(); } });
    const notes = $(".notes", el);
    notes.value = a.notes || "";
    notes.onchange = () => api(`/api/library/${encodeURIComponent(a.eid)}/notes`, { method: "POST", body: { notes: notes.value } });
    box.appendChild(el);
  }
}

function handleErr(err) {
  if (err.status === 401) banner('Mendeley needs you to sign in. <a href="/auth/mendeley">Sign in to Mendeley</a>', true);
  else banner(esc(err.message), true);
}

function report(r) {
  let msg = `PDF saved as <code>${esc(r.pdf?.split("/").pop())}</code>.`;
  if (r.mendeley) msg += " Uploaded to Mendeley.";
  if (r.mendeley_error) msg += ` Mendeley: ${esc(r.mendeley_error)}`;
  banner(msg);
}

async function getPdf(a) {
  const r = await api(`/api/library/${encodeURIComponent(a.eid)}/fetch`, { method: "POST" });
  if (r.source === "open_access") {
    report(r);
  } else if (r.library_link) {
    await openExternal(r.library_link);
    banner("No open-access copy found. Warwick Library opened in your browser: sign in if asked, then download the PDF. The app will pick it up from your Downloads folder automatically.");
  } else {
    banner("No DOI for this article. Find it in Warwick Library and use “Attach PDF file…”.", true);
  }
  loadLibrary();
}

$("#lib-filter").addEventListener("input", renderLibrary);
$("#scan-btn").addEventListener("click", async () => {
  const r = await api("/api/scan", { method: "POST" });
  banner(r.matched.length ? `Matched ${r.matched.length} new PDF(s).` : "No new matching PDFs in your Downloads folder.");
  loadLibrary();
});

// poll while something is waiting for a download
setInterval(async () => {
  if (!LIB.some((a) => a.status === "awaiting_pdf")) return;
  const before = LIB.filter((a) => a.pdf_exists).length;
  await refreshCount();
  if (LIB.filter((a) => a.pdf_exists).length > before) banner("New PDF picked up from Downloads.");
  if (!$("#tab-library").classList.contains("hidden")) renderLibrary();
}, 5000);

// ---------- Mendeley library (read-only) ----------
let MDL = { folders: [], papers: [], synced_at: null };
let MDL_FOLDER = localStorage.getItem("mdlFolder") || "";
let mdlSyncedThisSession = false;

async function openMendeley() {
  const signedIn = STATUS.mendeley_connected;
  $("#mdl-signin").classList.toggle("hidden", signedIn);
  $("#mdl-main").classList.toggle("hidden", !signedIn);
  if (!signedIn) return;
  await loadMendeley();
  // first visit in this session: fetch fresh data from Mendeley in the background
  if (!mdlSyncedThisSession) syncMendeley(true);
}

async function loadMendeley() {
  try {
    MDL = await api(`/api/mendeley/library${MDL_FOLDER ? `?folder=${encodeURIComponent(MDL_FOLDER)}` : ""}`);
  } catch (err) { return handleErr(err); }
  if (MDL_FOLDER && !findFolder(MDL.folders, MDL_FOLDER)) { MDL_FOLDER = ""; localStorage.removeItem("mdlFolder"); return loadMendeley(); }
  renderMendeley();
}

async function syncMendeley(quiet = false) {
  const b = $("#mdl-sync");
  b.disabled = true;
  b.textContent = "Syncing…";
  try {
    const r = await api("/api/mendeley/sync", { method: "POST" });
    mdlSyncedThisSession = true;
    if (!quiet) banner(`Mendeley synced: ${r.documents} papers, ${r.folders} folders, ${r.files} PDFs.`);
    await loadMendeley();
  } catch (err) {
    if (err.status === 401) { await loadStatus(); openMendeley(); }
    handleErr(err);
  } finally {
    b.disabled = false;
    b.textContent = "Sync now";
  }
}

function findFolder(list, id) {
  for (const f of list) {
    if (f.id === id) return f;
    const sub = findFolder(f.children, id);
    if (sub) return sub;
  }
  return null;
}

function folderList(list) {
  return "<ul>" + list.map((f) => `<li>
      <div class="mdl-folder${f.id === MDL_FOLDER ? " active" : ""}" data-folder="${esc(f.id)}"><span>${esc(f.name)}</span><span class="n">${f.count}</span></div>
      ${f.children.length ? folderList(f.children) : ""}</li>`).join("") + "</ul>";
}

function mdlVisible() {
  const q = $("#mdl-filter").value.toLowerCase().trim();
  const list = MDL.papers.filter((p) => !q ||
    `${p.title} ${p.authors} ${p.source} ${p.year} ${(p.tags || []).join(" ")}`.toLowerCase().includes(q));
  const by = $("#mdl-sort").value;
  const cmp = {
    added: (a, b) => String(b.created).localeCompare(String(a.created)),
    year: (a, b) => (b.year ?? 0) - (a.year ?? 0),
    title: (a, b) => String(a.title).localeCompare(String(b.title), undefined, { sensitivity: "base" }),
    quality: (a, b) => (b.quality - a.quality) || (b.year ?? 0) - (a.year ?? 0),
  }[by];
  return list.sort(cmp);
}

function renderMendeley() {
  $("#mdl-folders").innerHTML =
    `<div class="mdl-folder${MDL_FOLDER ? "" : " active"}" data-folder=""><span>All papers</span><span class="n">${MDL_FOLDER ? "" : MDL.papers.length}</span></div>` +
    (MDL.folders.length ? folderList(MDL.folders) : '<p class="muted" style="padding:4px 8px;margin:0">No folders</p>');
  $("#mdl-folders").querySelectorAll("[data-folder]").forEach((el) => el.addEventListener("click", () => {
    MDL_FOLDER = el.dataset.folder;
    MDL_FOLDER ? localStorage.setItem("mdlFolder", MDL_FOLDER) : localStorage.removeItem("mdlFolder");
    loadMendeley();
  }));
  if (!MDL_FOLDER) $("#mdl-count").textContent = MDL.papers.length || "";  // whole library size

  const shown = mdlVisible();
  const when = MDL.synced_at ? new Date(MDL.synced_at * 1000).toLocaleString("en-GB", { day: "2-digit", month: "short", hour: "2-digit", minute: "2-digit" }) : null;
  $("#mdl-info").textContent = when
    ? `${shown.length} of ${MDL.papers.length} papers · last synced ${when}`
    : "Not synced yet. Click “Sync now” to load your Mendeley library.";

  const box = $("#mdl-papers");
  box.innerHTML = shown.map((p, i) => {
    const pdfs = p.files.map((f, j) => `
        <button class="primary" data-open="${esc(f.id)}">${p.files.length > 1 ? `Open PDF ${j + 1}` : "Open PDF"}</button>
        <button data-reveal="${esc(f.id)}">Show in Finder</button>`).join("");
    return `
    <article class="paper${p.read ? " read" : ""}" data-i="${i}">
      <div class="head">
        <div>
          <h3>${p.starred ? '<span class="star" title="Favourite">★</span> ' : ""}${esc(p.title || "Untitled")}</h3>
          <p class="meta">${esc(p.authors)}${p.year ? ` · ${p.year}` : ""}${p.source ? ` · <i>${esc(p.source)}</i>` : ""}</p>
        </div>
        <div class="badges">
          ${p.ajg ? `<span class="pill">AJG ${esc(p.ajg)}</span>` : ""}
          ${p.vhb ? `<span class="pill">VHB ${esc(p.vhb)}</span>` : ""}
          ${p.files.length ? `<span class="pill ${p.files.some((f) => f.cached) ? "ok" : "grey"}" title="${p.files.some((f) => f.cached) ? "PDF is on this Mac" : "PDF in Mendeley, downloaded when you open it"}">PDF</span>` : '<span class="pill grey">no PDF</span>'}
          ${p.in_dba ? '<span class="pill ok" title="Saved from this app\'s search">DBA</span>' : ""}
        </div>
      </div>
      <div class="more hidden">
        ${p.abstract ? `<p class="abstract">${esc(p.abstract)}</p>` : '<p class="muted">No abstract in Mendeley.</p>'}
        <p class="meta">${p.doi ? `<a href="https://doi.org/${esc(p.doi)}" target="_blank">DOI ${esc(p.doi)}</a>` : ""}
          ${(p.tags || []).map((t) => `<span class="pill grey">${esc(t)}</span>`).join(" ")}</p>
        <div class="actions">${pdfs}</div>
      </div>
    </article>`;
  }).join("") || (MDL.synced_at ? '<p class="muted">No papers here.</p>' : "");

  box.querySelectorAll(".paper .head").forEach((h) => h.addEventListener("click", (e) => {
    if (e.target.closest("a")) return;
    $(".more", h.parentElement).classList.toggle("hidden");
  }));
  box.querySelectorAll("[data-open],[data-reveal]").forEach((b) => b.addEventListener("click", async () => {
    const id = b.dataset.open || b.dataset.reveal;
    const label = b.textContent;
    b.disabled = true;
    b.textContent = "Downloading…";
    try {
      await api(`/api/mendeley/files/${encodeURIComponent(id)}/open${b.dataset.reveal ? "?reveal=true" : ""}`, { method: "POST" });
      const f = MDL.papers.flatMap((p) => p.files).find((x) => x.id === id);
      if (f && !f.cached) { f.cached = true; renderMendeley(); }
    } catch (err) { handleErr(err); } finally { b.disabled = false; b.textContent = label; }
  }));
}

$("#mdl-filter").addEventListener("input", renderMendeley);
$("#mdl-sort").value = localStorage.getItem("mdlSort") || "added";
$("#mdl-sort").addEventListener("change", () => { localStorage.setItem("mdlSort", $("#mdl-sort").value); renderMendeley(); });
$("#mdl-sync").addEventListener("click", () => syncMendeley(false));

// ---------- boot ----------
(async () => {
  const p = new URLSearchParams(location.search);
  if (p.get("mendeley") === "connected") banner("Mendeley connected.");
  if (p.get("mendeley") === "error") banner("Mendeley sign-in failed. Check the client ID/secret and redirect URL in Settings.", true);
  if (p.has("mendeley")) history.replaceState({}, "", "/");
  await loadStatus();
  await refreshCount();
  if (!STATUS.scopus) {
    document.querySelector("[data-tab=settings]").click();
    banner("Welcome! Add your Scopus API key below to get started.");
  }
})();
