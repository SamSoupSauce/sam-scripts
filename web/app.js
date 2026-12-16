const STORAGE_KEY = "ss_webui_state_v1";
const SESSION_KEY = "ss_consistent_session_v1";
const TOKEN_KEY = "ss_daemon_token";
const WIPE_PHRASE = "DELETE EVERYTHING";

const DEFAULT_CONFIG_LUA = `-- ss config.lua.default
return {
  provider = {
    url = "https://api.openai.com/v1",
    token = "",
    model = "gpt-4o-mini"
  },
  server = {
    host = "127.0.0.1",
    port = 7742,
    stream = true
  },
  persona = {
    systemPrompt = "You are a helpful, direct engineering collaborator.",
    userPersona = ""
  },
  sampling = {
    temperature = 0.7,
    top_p = 1.0,
    max_tokens = 2048,
    presence_penalty = 0,
    frequency_penalty = 0
  },
  turns = {
    initialTurns = 10
  },
  debug = {
    printDebugInfo = false
  }
}
`;

function deepClone(obj) {
  return JSON.parse(JSON.stringify(obj));
}

function getStoredToken() {
  const q = new URLSearchParams(window.location.search);
  const urlTok = q.get("token") || q.get("auth");
  if (urlTok && urlTok.trim() !== "") {
    localStorage.setItem(TOKEN_KEY, urlTok.trim());
    return urlTok.trim();
  }
  const lsTok = localStorage.getItem(TOKEN_KEY);
  return lsTok ? lsTok.trim() : "";
}

function setAuthLocked(locked, errMsg) {
  const modal = document.getElementById("auth-gate-modal");
  const errEl = document.getElementById("auth-gate-error");
  if (locked) {
    document.body.classList.add("auth-locked");
    if (modal) modal.classList.add("open");
    if (errEl) errEl.textContent = errMsg || "Valid daemon token required.";
  } else {
    document.body.classList.remove("auth-locked");
    if (modal) modal.classList.remove("open");
    if (errEl) errEl.textContent = "";
  }
}

async function verifyDaemonToken(candidateTok) {
  const tok = String(candidateTok || "").trim();
  if (!tok) return false;
  try {
    const r = await fetch("/api/status?_auth_check=" + Date.now(), {
      cache: "no-store",
      headers: { Authorization: "Bearer " + tok }
    });
    if (!r.ok) return false;
    const j = await r.json();
    return Boolean(j && j.ok === true);
  } catch (_) {
    return false;
  }
}

async function submitDaemonToken() {
  const inp = document.getElementById("daemon-token-input");
  const errEl = document.getElementById("auth-gate-error");
  const tok = (inp && inp.value || "").trim();
  if (!tok) {
    if (errEl) errEl.textContent = "Please enter a daemon token.";
    return;
  }
  if (errEl) errEl.textContent = "Verifying token...";
  const valid = await verifyDaemonToken(tok);
  if (!valid) {
    if (errEl) errEl.textContent = "Invalid daemon token or daemon unreachable (401 / network error).";
    return;
  }
  localStorage.setItem(TOKEN_KEY, tok);
  setAuthLocked(false, "");
  await fetchAndHydrateSettings();
}

function authHeaders(extra) {
  const h = Object.assign({}, extra || {});
  const tok = getStoredToken();
  if (tok && !h["Authorization"]) {
    h["Authorization"] = "Bearer " + tok;
  }
  return h;
}

async function authedFetch(url, init = {}) {
  const tok = getStoredToken();
  if (!tok) {
    setAuthLocked(true, "No daemon token provided. Enter your token to continue.");
    throw new Error("Unauthorized: daemon token required");
  }
  const mergedInit = Object.assign({}, init, {
    headers: authHeaders(init.headers)
  });
  const r = await fetch(url, mergedInit);
  if (r.status === 401 || r.status === 403) {
    localStorage.removeItem(TOKEN_KEY);
    setAuthLocked(true, "Token rejected (401 Unauthorized). Enter a valid daemon token.");
    throw new Error("Unauthorized (401)");
  }
  return r;
}

window.ssApi = {
  async getStatus(sid = "default") {
    const r = await authedFetch("/api/status?session_id=" + encodeURIComponent(sid), { cache: "no-store" });
    return r.json();
  },
  async getSession(sid = "default") {
    const r = await authedFetch("/api/session?session_id=" + encodeURIComponent(sid), { cache: "no-store" });
    return r.json();
  },
  async updateSession(payload) {
    const r = await authedFetch("/api/session", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload || {})
    });
    return r.json();
  },
  async getConfig() {
    const r = await authedFetch("/api/config?_t=" + Date.now(), { cache: "no-store" });
    return r.json();
  },
  async saveConfig(rawLua) {
    const r = await authedFetch("/api/config", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ raw: rawLua })
    });
    return r.json();
  },
  async getTools(sid = "default") {
    const r = await authedFetch("/api/tools?session_id=" + encodeURIComponent(sid), { cache: "no-store" });
    return r.json();
  },
  async setTools(payload) {
    const r = await authedFetch("/api/tools", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload || {})
    });
    return r.json();
  },
  async getSkills(sid = "default") {
    const r = await authedFetch("/api/skills?session_id=" + encodeURIComponent(sid), { cache: "no-store" });
    return r.json();
  },
  async mutateSkills(payload) {
    const r = await authedFetch("/api/skills", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload || {})
    });
    return r.json();
  },
  async refreshPackages(osName = "") {
    const qs = osName ? "?refresh=1&os=" + encodeURIComponent(osName) : "?refresh=1";
    const r = await authedFetch("/api/packages" + qs + "&_t=" + Date.now(), { cache: "no-store" });
    return r.json();
  },
  async runPkg(payload) {
    const r = await authedFetch("/api/pkg", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload || {})
    });
    return r.json();
  },
  async getJournal(sid = "default") {
    const r = await authedFetch("/api/journal?session_id=" + encodeURIComponent(sid), { cache: "no-store" });
    return r.json();
  },
  async mutateJournal(payload) {
    const r = await authedFetch("/api/journal", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload || {})
    });
    return r.json();
  }
};

function parseLuaConfig(src) {
  const len = src.length;
  let pos = 0;

  function skipWhitespaceAndComments() {
    while (pos < len) {
      const ch = src[pos];
      if (ch === " " || ch === "\t" || ch === "\r" || ch === "\n" || ch === ",") {
        pos++;
        continue;
      }
      if (src.slice(pos, pos + 2) === "--") {
        pos += 2;
        if (src.slice(pos, pos + 2) === "[[") {
          const endIdx = src.indexOf("]]", pos + 2);
          pos = endIdx >= 0 ? endIdx + 2 : len;
        } else {
          while (pos < len && src[pos] !== "\n") pos++;
        }
        continue;
      }
      break;
    }
  }

  function readIdent() {
    const m = src.slice(pos).match(/^[A-Za-z_][A-Za-z0-9_]*/);
    if (!m) return null;
    pos += m[0].length;
    return m[0];
  }

  function readString(quote) {
    pos++;
    let out = "";
    while (pos < len) {
      const ch = src[pos++];
      if (ch === "\\") {
        const esc = src[pos++] || "";
        if (esc === "n") out += "\n";
        else if (esc === "r") out += "\r";
        else if (esc === "t") out += "\t";
        else out += esc;
      } else if (ch === quote) {
        return out;
      } else {
        out += ch;
      }
    }
    throw new Error("Unterminated string in config.lua");
  }

  function readLongString() {
    const m = src.slice(pos).match(/^\[(=*)\[/);
    if (!m) return null;
    const eq = m[1];
    pos += m[0].length;
    const closeTag = "]" + eq + "]";
    const idx = src.indexOf(closeTag, pos);
    if (idx < 0) throw new Error("Unterminated [[...]] string in config.lua");
    const val = src.slice(pos, idx);
    pos = idx + closeTag.length;
    return val;
  }

  function readTable() {
    pos++;
    const arr = [];
    const obj = {};
    let hasNamedKey = false;
    let autoIndex = 0;

    while (pos < len) {
      skipWhitespaceAndComments();
      if (pos >= len) throw new Error("Unterminated table in config.lua");
      if (src[pos] === "}") {
        pos++;
        return hasNamedKey ? obj : arr;
      }

      let key = null;
      if (src[pos] === "[") {
        pos++;
        skipWhitespaceAndComments();
        if (src[pos] === '"' || src[pos] === "'") {
          key = readString(src[pos]);
        } else {
          const numM = src.slice(pos).match(/^-?\d+(?:\.\d+)?/);
          if (numM) {
            key = numM[0];
            pos += numM[0].length;
          }
        }
        skipWhitespaceAndComments();
        if (src[pos] !== "]") throw new Error("Expected ']' in table key");
        pos++;
        skipWhitespaceAndComments();
        if (src[pos] !== "=") throw new Error("Expected '=' after [key]");
        pos++;
        hasNamedKey = true;
      } else {
        const savePos = pos;
        const maybeKey = readIdent();
        skipWhitespaceAndComments();
        if (maybeKey && src[pos] === "=") {
          key = maybeKey;
          pos++;
          hasNamedKey = true;
        } else {
          pos = savePos;
        }
      }

      const val = readValue();
      if (key !== null) {
        obj[key] = val;
      } else {
        arr[autoIndex++] = val;
      }
    }
    throw new Error("Unterminated '{' in config.lua");
  }

  function readValue() {
    skipWhitespaceAndComments();
    if (pos >= len) throw new Error("Unexpected end of config.lua");
    const ch = src[pos];
    if (ch === "{") return readTable();
    if (ch === '"' || ch === "'") return readString(ch);
    if (ch === "[") {
      const ls = readLongString();
      if (ls !== null) return ls;
    }
    const ident = readIdent();
    if (ident === "true") return true;
    if (ident === "false") return false;
    if (ident === "nil") return null;

    const numM = src.slice(pos - (ident ? ident.length : 0)).match(/^-?(?:0x[0-9a-fA-F]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)/);
    if (numM) {
      if (ident) pos -= ident.length;
      pos += numM[0].length;
      return numM[0].toLowerCase().startsWith("0x") ? parseInt(numM[0], 16) : Number(numM[0]);
    }
    if (ident) return ident;
    throw new Error("Unexpected token near '" + src.slice(pos, pos + 20) + "'");
  }

  const root = {};
  while (pos < len) {
    skipWhitespaceAndComments();
    if (pos >= len) break;
    if (src.slice(pos, pos + 6) === "return" && !/[A-Za-z0-9_]/.test(src[pos + 6] || "")) {
      pos += 6;
      const val = readValue();
      if (val && typeof val === "object" && !Array.isArray(val)) {
        Object.assign(root, val);
      } else {
        root.config = val;
      }
      break;
    }
    const name = readIdent();
    if (!name) {
      pos++;
      continue;
    }
    skipWhitespaceAndComments();
    if (src[pos] === "=") {
      pos++;
      const val = readValue();
      if (name === "local" || name === "M") {
        if (val && typeof val === "object" && !Array.isArray(val)) {
          Object.assign(root, val);
        }
      } else {
        root[name] = val;
      }
    }
  }
  return root;
}

function escapeLuaString(s) {
  return String(s)
    .replace(/\\/g, "\\\\")
    .replace(/"/g, '\\"')
    .replace(/\n/g, "\\n")
    .replace(/\r/g, "\\r")
    .replace(/\t/g, "\\t");
}

function formatLuaKey(k) {
  if (/^[A-Za-z_][A-Za-z0-9_]*$/.test(k)) return k;
  return '["' + escapeLuaString(k) + '"]';
}

function serializeLuaValue(val, indent = 0) {
  const pad = "  ".repeat(indent);
  const innerPad = "  ".repeat(indent + 1);
  if (val === null || val === undefined) return "nil";
  if (typeof val === "boolean") return val ? "true" : "false";
  if (typeof val === "number") return Number.isFinite(val) ? String(val) : "0";
  if (typeof val === "string") return '"' + escapeLuaString(val) + '"';

  if (Array.isArray(val)) {
    if (val.length === 0) return "{}";
    const allPrimitive = val.every(v => v === null || typeof v !== "object");
    if (allPrimitive) {
      return "{ " + val.map(v => serializeLuaValue(v, indent + 1)).join(", ") + " }";
    }
    const items = val.map(v => innerPad + serializeLuaValue(v, indent + 1));
    return "{\n" + items.join(",\n") + "\n" + pad + "}";
  }

  if (typeof val === "object") {
    const keys = Object.keys(val);
    if (keys.length === 0) return "{}";
    const lines = keys.map(k => innerPad + formatLuaKey(k) + " = " + serializeLuaValue(val[k], indent + 1));
    return "{\n" + lines.join(",\n") + "\n" + pad + "}";
  }
  return '"' + escapeLuaString(String(val)) + '"';
}

function generateConfigLua(configObj) {
  return "-- Generated by ss WebUI\nreturn " + serializeLuaValue(configObj, 0) + "\n";
}

function mergeWithTemplate(parsed, templateObj) {
  const out = deepClone(parsed && typeof parsed === "object" ? parsed : {});
  for (const [sec, fields] of Object.entries(templateObj || {})) {
    if (fields && typeof fields === "object" && !Array.isArray(fields)) {
      if (!out[sec] || typeof out[sec] !== "object" || Array.isArray(out[sec])) {
        out[sec] = deepClone(fields);
      } else {
        for (const [k, defVal] of Object.entries(fields)) {
          if (out[sec][k] === undefined || out[sec][k] === null) {
            out[sec][k] = deepClone(defVal);
          }
        }
      }
    } else if (out[sec] === undefined || out[sec] === null) {
      out[sec] = deepClone(fields);
    }
  }
  return out;
}

const TEMPLATE_PARSED = parseLuaConfig(DEFAULT_CONFIG_LUA);

function buildDefaultState() {
  const cfgParsed = deepClone(TEMPLATE_PARSED);
  const sessionObj = {
    version: 3,
    updatedAt: new Date().toISOString(),
    provider: deepClone(cfgParsed.provider),
    persona: deepClone(cfgParsed.persona),
    sampling: deepClone(cfgParsed.sampling),
    debug: deepClone(cfgParsed.debug || { printDebugInfo: false }),
    history: {
      messages: []
    }
  };
  return {
    version: 3,
    configLua: {
      raw: generateConfigLua(cfgParsed),
      parsed: cfgParsed
    },
    session: sessionObj,
    skills: {
      installed: [],
      activeIds: []
    },
    packages: [],
    tools: []
  };
}

function loadState() {
  const base = buildDefaultState();
  try {
    const rawState = localStorage.getItem(STORAGE_KEY);
    const rawSession = localStorage.getItem(SESSION_KEY);
    if (!rawState && !rawSession) return base;

    const parsedState = rawState ? JSON.parse(rawState) : {};
    const parsedSession = rawSession ? JSON.parse(rawSession) : (parsedState.session || {});

    const cfgRaw = parsedState.configLua?.raw || base.configLua.raw;
    let cfgParsed = parsedState.configLua?.parsed;
    if (!cfgParsed || typeof cfgParsed !== "object") {
      try {
        cfgParsed = parseLuaConfig(cfgRaw);
      } catch (_) {
        cfgParsed = deepClone(TEMPLATE_PARSED);
      }
    }
    cfgParsed = mergeWithTemplate(cfgParsed, TEMPLATE_PARSED);

    const sessionObj = {
      version: 3,
      updatedAt: parsedSession.updatedAt || new Date().toISOString(),
      provider: Object.assign({}, cfgParsed.provider, parsedSession.provider || {}),
      persona: Object.assign({}, cfgParsed.persona, parsedSession.persona || {}),
      sampling: Object.assign({}, cfgParsed.sampling, parsedSession.sampling || {}),
      history: {
        messages: Array.isArray(parsedSession.history?.messages)
          ? parsedSession.history.messages
          : (Array.isArray(parsedState.messages) ? parsedState.messages : [])
      }
    };

    cfgParsed.provider = deepClone(sessionObj.provider);
    cfgParsed.persona = deepClone(sessionObj.persona);
    sessionObj.debug = Object.assign({ printDebugInfo: false }, cfgParsed.debug || {}, parsedSession.debug || {});
    cfgParsed.debug = deepClone(sessionObj.debug);
    cfgParsed.sampling = deepClone(sessionObj.sampling);

    return {
      version: 3,
      configLua: {
        raw: generateConfigLua(cfgParsed),
        parsed: cfgParsed
      },
      session: sessionObj,
      skills: {
        installed: Array.isArray(parsedState.skills?.installed) ? parsedState.skills.installed : [],
        activeIds: Array.isArray(parsedState.skills?.activeIds) ? parsedState.skills.activeIds : []
      },
      packages: Array.isArray(parsedState.packages) ? parsedState.packages : [],
      tools: Array.isArray(parsedState.tools) ? parsedState.tools : []
    };
  } catch (_) {
    return base;
  }
}

let state = loadState();
let settingsBaseline = deepClone(state.configLua.parsed);
let settingsDraft = deepClone(state.configLua.parsed);

function saveState() {
  state.configLua.parsed = mergeWithTemplate(state.configLua.parsed, TEMPLATE_PARSED);
  state.configLua.raw = generateConfigLua(state.configLua.parsed);
  state.session.provider = deepClone(state.configLua.parsed.provider);
  state.session.persona = deepClone(state.configLua.parsed.persona);
  state.configLua.parsed.debug = Object.assign({ printDebugInfo: false }, state.session.debug || {}, state.configLua.parsed.debug || {});
  state.session.debug = deepClone(state.configLua.parsed.debug);
  state.session.sampling = deepClone(state.configLua.parsed.sampling);
  state.session.updatedAt = new Date().toISOString();

  localStorage.setItem(STORAGE_KEY, JSON.stringify(state, null, 2));
  localStorage.setItem(SESSION_KEY, JSON.stringify(state.session, null, 2));
  renderAll();
}

function switchSettingsSubtab(sub) {
  const activeSub = ["config", "session", "packages"].includes(sub) ? sub : "config";
  for (const s of ["config", "session", "packages"]) {
    const panel = document.getElementById("settings-panel-" + s);
    const btn = document.getElementById("subtab-cfg-" + s);
    if (panel) panel.classList.toggle("hidden", s !== activeSub);
    if (btn) btn.classList.toggle("active", s === activeSub);
  }
  if (activeSub === "session") {
    syncSessionJsonEditor();
  } else if (activeSub === "packages") {
    refreshPackagesCatalog();
  }
}

function switchView(name) {
  const activeView = ["chat", "settings"].includes(name) ? name : "chat";
  for (const v of ["chat", "settings"]) {
    const elView = document.getElementById("view-" + v);
    const elTab = document.getElementById("tab-" + v);
    if (elView) elView.classList.toggle("hidden", v !== activeView);
    if (elTab) elTab.classList.toggle("active", v === activeView);
  }
  if (activeView === "settings") {
    switchSettingsSubtab("config");
    fetchAndHydrateSettings();
  }
}

function flattenLeaves(obj, prefix = "", out = {}) {
  for (const [k, v] of Object.entries(obj || {})) {
    const path = prefix ? prefix + "." + k : k;
    if (v !== null && typeof v === "object" && !Array.isArray(v)) {
      flattenLeaves(v, path, out);
    } else {
      out[path] = Array.isArray(v) ? JSON.stringify(v) : v;
    }
  }
  return out;
}

function collectSettingChanges() {
  const baseFlat = flattenLeaves(settingsBaseline);
  const draftFlat = flattenLeaves(settingsDraft);
  const allPaths = new Set([...Object.keys(baseFlat), ...Object.keys(draftFlat)]);
  const changes = [];
  for (const path of allPaths) {
    if (baseFlat[path] !== draftFlat[path]) {
      changes.push({
        path,
        original: baseFlat[path] === undefined ? "<unset>" : baseFlat[path],
        current: draftFlat[path] === undefined ? "<unset>" : draftFlat[path]
      });
    }
  }
  return changes;
}

async function fetchAndHydrateSettings() {
  const statusEl = document.getElementById("settings-fetch-status");
  statusEl.textContent = "Fetching config.lua from server...";
  let serverLua = null;
  try {
    const res = await window.ssApi.getConfig();
    if (res && res.ok && typeof res.raw === "string" && res.raw.trim() !== "") {
      serverLua = res.raw;
    }
  } catch (_) {}

  let hydrated = state.configLua.parsed;
  if (serverLua) {
    try {
      hydrated = parseLuaConfig(serverLua);
    } catch (_) {}
  }
  hydrated = mergeWithTemplate(hydrated, TEMPLATE_PARSED);

  state.configLua.parsed = deepClone(hydrated);
  state.configLua.raw = generateConfigLua(hydrated);
  settingsBaseline = deepClone(hydrated);
  settingsDraft = deepClone(hydrated);
  saveState();

  statusEl.textContent = serverLua
    ? "Loaded fresh config.lua from server (missing fields populated from config.lua.default)."
    : "Hydrated from local config.lua & config.lua.default.";
  renderSettingsView();
}

function syncSettingsDirtyIndicators() {
  const changes = collectSettingChanges();
  const changedSet = new Set(changes.map(c => c.path));

  const saveBtn = document.getElementById("big-save-btn");
  if (saveBtn) {
    const hasChanges = changes.length > 0;
    saveBtn.disabled = !hasChanges;
    saveBtn.classList.toggle("shiny-ready", hasChanges);
    saveBtn.textContent = hasChanges ? ("SAVE (" + changes.length + " changed)") : "SAVE";
    saveBtn.style.display = hasChanges ? "inline-flex" : "none";
  }

  document.querySelectorAll(".cfg-field[data-field-path]").forEach(card => {
    const p = card.getAttribute("data-field-path");
    const isMod = changedSet.has(p);
    card.classList.toggle("is-modified", isMod);
    const head = card.querySelector(".cfg-field-head, .cfg-check-row");
    if (!head) return;
    let badge = card.querySelector(".mod-pill");
    if (isMod && !badge) {
      badge = document.createElement("span");
      badge.className = "mod-pill";
      badge.textContent = "Modified";
      const targetSlot = card.querySelector(".cfg-check-row .row") || head;
      targetSlot.appendChild(badge);
    } else if (!isMod && badge) {
      badge.remove();
    }
  });

  const srcBox = document.getElementById("config-lua-source");
  if (srcBox && document.activeElement !== srcBox) {
    srcBox.value = generateConfigLua(settingsDraft);
  }
  refreshObjectsInspector();
}

function setDraftValue(pathArr, val) {
  let cur = settingsDraft;
  for (let i = 0; i < pathArr.length - 1; i++) {
    const k = pathArr[i];
    if (!cur[k] || typeof cur[k] !== "object") cur[k] = {};
    cur = cur[k];
  }
  cur[pathArr[pathArr.length - 1]] = val;
  syncSettingsDirtyIndicators();
}

function renderFieldControl(pathArr, val, changedSet) {
  const pathStr = pathArr.join(".");
  const pathEncoded = encodeURIComponent(JSON.stringify(pathArr));
  const keyName = pathArr[pathArr.length - 1];
  const isMod = changedSet.has(pathStr);
  const modBadge = isMod ? '<span class="mod-pill">Modified</span>' : "";

  if (typeof val === "boolean") {
    return (
      '<div data-field-path="' + escapeHtml(pathStr) + '" class="cfg-field ' + (isMod ? "is-modified" : "") + '">' +
      '<div class="cfg-check-row">' +
      '<label class="mono" style="font-size:12px;">' + escapeHtml(keyName) + '</label>' +
      '<div class="row">' + modBadge +
      '<input type="checkbox" ' + (val ? "checked" : "") + ' onchange="onDraftCheckbox(\'' + pathEncoded + '\', this.checked)" />' +
      '</div></div><span class="small mono">type: boolean</span></div>'
    );
  }

  if (Array.isArray(val)) {
    const isPrimArr = val.every(item => item === null || typeof item !== "object");
    const textVal = isPrimArr ? val.join(", ") : JSON.stringify(val);
    return (
      '<div data-field-path="' + escapeHtml(pathStr) + '" class="cfg-field ' + (isMod ? "is-modified" : "") + '">' +
      '<div class="cfg-field-head"><label class="mono" style="font-size:12px;">' + escapeHtml(keyName) + '</label>' + modBadge + '</div>' +
      '<input type="text" value="' + escapeHtml(textVal) + '" oninput="onDraftArray(\'' + pathEncoded + '\', this.value, ' + isPrimArr + ')" />' +
      '</div>'
    );
  }

  if (val !== null && typeof val === "object") {
    const inner = Object.entries(val).map(([k, v]) => renderFieldControl([...pathArr, k], v, changedSet)).join("");
    return (
      '<div class="card" style="background: var(--bg); padding: 10px;">' +
      '<div class="card-title"><span>' + escapeHtml(keyName) + '</span><span class="mono">subsection</span></div>' +
      '<div class="cfg-grid">' + (inner || '<div class="small">Empty subsection</div>') + '</div></div>'
    );
  }

  const typeLabel = typeof val === "number" ? "number" : "string";
  const strVal = val == null ? "" : String(val);
  const isLong = strVal.length > 64 || strVal.includes("\n");
  const controlHtml = isLong
    ? '<textarea rows="2" class="mono" oninput="onDraftScalar(\'' + pathEncoded + '\', this.value, \'' + typeLabel + '\')">' + escapeHtml(strVal) + '</textarea>'
    : '<input type="' + (typeLabel === "number" ? "number" : "text") + '" step="any" value="' + escapeHtml(strVal) + '" oninput="onDraftScalar(\'' + pathEncoded + '\', this.value, \'' + typeLabel + '\')" />';

  return (
    '<div data-field-path="' + escapeHtml(pathStr) + '" class="cfg-field ' + (isMod ? "is-modified" : "") + '">' +
    '<div class="cfg-field-head"><label class="mono" style="font-size:12px;">' + escapeHtml(keyName) + ' <span class="small">(' + typeLabel + ')</span></label>' + modBadge + '</div>' +
    controlHtml + '</div>'
  );
}

function onDraftCheckbox(encodedPath, checked) {
  setDraftValue(JSON.parse(decodeURIComponent(encodedPath)), Boolean(checked));
}

function onDraftScalar(encodedPath, rawVal, origType) {
  let parsed = rawVal;
  if (origType === "number") {
    const n = Number(rawVal);
    parsed = rawVal.trim() !== "" && !Number.isNaN(n) ? n : rawVal;
  }
  setDraftValue(JSON.parse(decodeURIComponent(encodedPath)), parsed);
}

function onDraftArray(encodedPath, rawVal, isPrimArr) {
  const pathArr = JSON.parse(decodeURIComponent(encodedPath));
  if (isPrimArr) {
    const items = rawVal.split(",").map(s => s.trim()).filter(Boolean).map(s => {
      if (s === "true") return true;
      if (s === "false") return false;
      if (/^-?\d+(\.\d+)?$/.test(s)) return Number(s);
      return s;
    });
    setDraftValue(pathArr, items);
  } else {
    try {
      const arr = JSON.parse(rawVal);
      if (Array.isArray(arr)) setDraftValue(pathArr, arr);
    } catch (_) {}
  }
}

function renderSettingsView() {
  const changes = collectSettingChanges();
  const changedSet = new Set(changes.map(c => c.path));

  const saveBtn = document.getElementById("big-save-btn");
  saveBtn.disabled = changes.length === 0;
  saveBtn.classList.toggle("shiny-ready", changes.length > 0);
  saveBtn.style.display = changes.length > 0 ? "inline-flex" : "none";
  saveBtn.style.display = changes.length > 0 ? "inline-flex" : "none";
  saveBtn.textContent = changes.length > 0 ? ("SAVE (" + changes.length + " changed)") : "SAVE";

  const container = document.getElementById("dynamic-config-sections");
  const sections = Object.entries(settingsDraft || {});
  container.innerHTML = sections.map(([secName, secVal]) => {
    if (secVal !== null && typeof secVal === "object" && !Array.isArray(secVal)) {
      const fieldsHtml = Object.entries(secVal).map(([k, v]) => renderFieldControl([secName, k], v, changedSet)).join("");
      return (
        '<div class="card"><div class="card-title"><span>Section: ' + escapeHtml(secName) + '</span>' +
        '<span class="badge">' + Object.keys(secVal).length + ' setting(s)</span></div>' +
        '<div class="cfg-grid">' + (fieldsHtml || '<div class="small">Empty section</div>') + '</div></div>'
      );
    }
    return (
      '<div class="card"><div class="card-title"><span>Section: ' + escapeHtml(secName) + '</span><span class="badge">top-level</span></div>' +
      '<div class="cfg-grid">' + renderFieldControl([secName], secVal, changedSet) + '</div></div>'
    );
  }).join("");

  const srcBox = document.getElementById("config-lua-source");
  if (srcBox && document.activeElement !== srcBox) {
    srcBox.value = generateConfigLua(settingsDraft);
  }
  refreshObjectsInspector();
}

function openSaveConfirmModal() {
  const changes = collectSettingChanges();
  if (changes.length === 0) return;
  const listEl = document.getElementById("save-changed-list");
  listEl.innerHTML = changes.map(c => (
    '<div class="cfg-field is-modified">' +
    '<div class="mono" style="font-weight:700;color:#fcd34d;">' + escapeHtml(c.path) + '</div>' +
    '<div class="small" style="color:#fca5a5;">Original value: <code>' + escapeHtml(String(c.original)) + '</code></div>' +
    '<div class="small" style="color:#86efac;">New value: <code>' + escapeHtml(String(c.current)) + '</code></div></div>'
  )).join("");
  document.getElementById("save-confirm-modal").classList.add("open");
}

function closeSaveConfirmModal() {
  document.getElementById("save-confirm-modal").classList.remove("open");
}

async function confirmSaveSettings() {
  closeSaveConfirmModal();
  state.configLua.parsed = mergeWithTemplate(deepClone(settingsDraft), TEMPLATE_PARSED);
  state.configLua.raw = generateConfigLua(state.configLua.parsed);
  settingsBaseline = deepClone(state.configLua.parsed);
  settingsDraft = deepClone(state.configLua.parsed);
  saveState();

  try {
    await window.ssApi.saveConfig(state.configLua.raw);
    await window.ssApi.updateSession({
      provider: state.session.provider,
      persona: state.session.persona,
      sampling: state.session.sampling
    });
    document.getElementById("settings-fetch-status").textContent = "Saved settings to localStorage and synced with server.";
  } catch (_) {
    document.getElementById("settings-fetch-status").textContent = "Saved settings to localStorage (server endpoint offline).";
  }
  renderSettingsView();
}

function applyConfigLuaSource() {
  const status = document.getElementById("config-lua-status");
  const raw = document.getElementById("config-lua-source").value;
  try {
    const parsed = mergeWithTemplate(parseLuaConfig(raw), TEMPLATE_PARSED);
    settingsDraft = deepClone(parsed);
    renderSettingsView();
    status.textContent = "Parsed " + Object.keys(parsed).length + " section(s). Click SAVE to commit changes.";
  } catch (err) {
    status.textContent = "Parse error: " + err.message;
  }
}

function handleConfigFileUpload(ev) {
  const file = ev.target.files && ev.target.files[0];
  if (!file) return;
  const reader = new FileReader();
  reader.onload = () => {
    document.getElementById("config-lua-source").value = String(reader.result || "");
    applyConfigLuaSource();
  };
  reader.readAsText(file);
}

function downloadConfigLua() {
  const text = generateConfigLua(settingsDraft);
  const blob = new Blob([text], { type: "text/x-lua" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = "config.lua";
  a.click();
  URL.revokeObjectURL(url);
}

function copyConfigLua() {
  navigator.clipboard?.writeText(generateConfigLua(settingsDraft));
  document.getElementById("config-lua-status").textContent = "Copied generated config.lua to clipboard.";
}

function initWipeModalControls() {
  const inp = document.getElementById("nuke-phrase-input");
  const btn = document.getElementById("nuke-confirm-btn");
  if (!inp || !btn) return;

  function syncArmedState() {
    const match = inp.value === WIPE_PHRASE;
    btn.disabled = !match;
    btn.classList.toggle("armed", match);
  }

  inp.addEventListener("keydown", (e) => {
    if (e.key === "Enter") {
      e.preventDefault();
      e.stopPropagation();
    }
  });
  inp.addEventListener("input", syncArmedState);
  btn.addEventListener("click", async () => {
    if (inp.value !== WIPE_PHRASE || btn.disabled) return;
    closeNukeModal();
    await executeDeleteEverything();
  });
}

function openNukeModal() {
  const modal = document.getElementById("nuke-confirm-modal");
  const inp = document.getElementById("nuke-phrase-input");
  const btn = document.getElementById("nuke-confirm-btn");
  inp.value = "";
  btn.disabled = true;
  btn.classList.remove("armed");
  modal.classList.add("open");
  inp.focus();
}

function closeNukeModal() {
  document.getElementById("nuke-confirm-modal").classList.remove("open");
}

async function executeDeleteEverything() {
  const preservedTok = getStoredToken();
  try { localStorage.clear(); } catch (_) {}
  try { sessionStorage.clear(); } catch (_) {}
  if (preservedTok) {
    localStorage.setItem(TOKEN_KEY, preservedTok);
  }

  try {
    await window.ssApi.saveConfig(DEFAULT_CONFIG_LUA);
    await window.ssApi.updateSession({
      session_id: "default",
      clear_history: true,
      provider: TEMPLATE_PARSED.provider,
      persona: TEMPLATE_PARSED.persona,
      sampling: TEMPLATE_PARSED.sampling
    });
  } catch (_) {}

  state = buildDefaultState();
  settingsBaseline = deepClone(state.configLua.parsed);
  settingsDraft = deepClone(state.configLua.parsed);
  saveState();
  renderSettingsView();
}

function syncSessionJsonEditor() {
  const box = document.getElementById("session-json-editor");
  if (box) {
    box.value = JSON.stringify(state.session, null, 2);
  }
}

function exportSessionJson() {
  const blob = new Blob([JSON.stringify(state.session, null, 2)], { type: "application/json" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = "ss-session.json";
  a.click();
  URL.revokeObjectURL(url);
}

function importSessionJsonFile(ev) {
  const file = ev.target.files && ev.target.files[0];
  if (!file) return;
  const reader = new FileReader();
  reader.onload = () => {
    try {
      const imported = JSON.parse(String(reader.result || "{}"));
      applyImportedSessionObject(imported);
      document.getElementById("session-json-status").textContent = "Imported session JSON successfully.";
    } catch (err) {
      document.getElementById("session-json-status").textContent = "Import error: " + err.message;
    }
  };
  reader.readAsText(file);
  ev.target.value = "";
}

function applySessionJsonEditor() {
  try {
    const parsed = JSON.parse(document.getElementById("session-json-editor").value);
    applyImportedSessionObject(parsed);
    document.getElementById("session-json-status").textContent = "Applied session JSON.";
  } catch (err) {
    document.getElementById("session-json-status").textContent = "JSON parse error: " + err.message;
  }
}

function applyImportedSessionObject(imported) {
  const def = buildDefaultState().session;
  state.session = {
    version: 3,
    updatedAt: new Date().toISOString(),
    provider: Object.assign({}, def.provider, imported.provider || {}),
    persona: Object.assign({}, def.persona, imported.persona || {}),
    sampling: Object.assign({}, def.sampling, imported.sampling || {}),
    debug: Object.assign({ printDebugInfo: false }, def.debug || {}, imported.debug || {}),
    history: {
      messages: Array.isArray(imported.history?.messages)
        ? imported.history.messages
        : (Array.isArray(imported.chatHistory) ? imported.chatHistory : [])
    }
  };
  state.configLua.parsed.provider = deepClone(state.session.provider);
  state.configLua.parsed.persona = deepClone(state.session.persona);
  state.configLua.parsed.debug = Object.assign({ printDebugInfo: false }, state.session.debug || {});
  state.session.debug = deepClone(state.configLua.parsed.debug);
  state.configLua.parsed.sampling = deepClone(state.session.sampling);
  settingsBaseline = deepClone(state.configLua.parsed);
  settingsDraft = deepClone(state.configLua.parsed);
  saveState();
  syncSessionJsonEditor();
}

async function refreshPackagesCatalog() {
  const status = document.getElementById("packages-status");
  status.textContent = "Refreshing packages...";
  try {
    const res = await window.ssApi.refreshPackages();
    state.packages = Array.isArray(res.packages) ? res.packages : [];
    saveState();
    status.textContent = "Loaded " + state.packages.length + " package(s) from daemon.";
  } catch (err) {
    status.textContent = "Package refresh failed: " + err.message;
  }
}

async function installOrRemovePkg(name, action) {
  const status = document.getElementById("packages-status");
  status.textContent = (action === "install" ? "Installing " : "Removing ") + name + "...";
  try {
    const res = await window.ssApi.runPkg({ argv: [action, name] });
    if (!res.ok) throw new Error(res.error || "pkg operation failed");
    await refreshPackagesCatalog();
  } catch (err) {
    status.textContent = "Error: " + err.message;
  }
}

async function refreshDaemonSkills() {
  try {
    const res = await window.ssApi.getSkills();
    if (res && Array.isArray(res.skills)) {
      for (const ds of res.skills) {
        if (!state.skills.installed.some(s => s.name === ds.name)) {
          state.skills.installed.push({
            id: "daemon_" + ds.name,
            name: ds.name,
            description: ds.description || "",
            instructions: ds.body || ds.raw || "",
            source: ds.path || "daemon",
            files: ["SKILL.md"],
            installedAt: new Date().toISOString()
          });
        }
      }
      saveState();
    }
  } catch (_) {}
}

function readU16(view, off) { return view.getUint16(off, true); }
function readU32(view, off) { return view.getUint32(off, true); }

async function inflateRaw(bytes) {
  if (typeof DecompressionStream !== "undefined") {
    const ds = new DecompressionStream("deflate-raw");
    const writer = ds.writable.getWriter();
    writer.write(bytes);
    writer.close();
    const buf = await new Response(ds.readable).arrayBuffer();
    return new Uint8Array(buf);
  }
  throw new Error("DecompressionStream unavailable in browser for DEFLATE zip entry");
}

async function extractZipEntries(arrayBuffer) {
  const view = new DataView(arrayBuffer);
  const total = view.byteLength;
  let eocd = -1;
  for (let i = total - 22; i >= Math.max(0, total - 65557); i--) {
    if (readU32(view, i) === 0x06054b50) { eocd = i; break; }
  }
  if (eocd < 0) throw new Error("Not a valid ZIP archive (missing EOCD)");

  const cdEntries = readU16(view, eocd + 10);
  let cdOffset = readU32(view, eocd + 16);
  const decoder = new TextDecoder("utf-8");
  const files = {};

  for (let idx = 0; idx < cdEntries; idx++) {
    if (readU32(view, cdOffset) !== 0x02014b50) break;
    const method = readU16(view, cdOffset + 10);
    const compSize = readU32(view, cdOffset + 20);
    const nameLen = readU16(view, cdOffset + 28);
    const extraLen = readU16(view, cdOffset + 30);
    const commentLen = readU16(view, cdOffset + 32);
    const localHeaderOff = readU32(view, cdOffset + 42);
    const rawName = new Uint8Array(arrayBuffer, cdOffset + 46, nameLen);
    const name = decoder.decode(rawName).replace(/^\/+/, "");

    if (!name.endsWith("/")) {
      const lhNameLen = readU16(view, localHeaderOff + 26);
      const lhExtraLen = readU16(view, localHeaderOff + 28);
      const dataStart = localHeaderOff + 30 + lhNameLen + lhExtraLen;
      const compBytes = new Uint8Array(arrayBuffer, dataStart, compSize);
      let rawBytes;
      if (method === 0) {
        rawBytes = compBytes;
      } else if (method === 8) {
        rawBytes = await inflateRaw(compBytes);
      } else {
        throw new Error("Unsupported ZIP compression method " + method + " in " + name);
      }
      files[name] = decoder.decode(rawBytes);
    }
    cdOffset += 46 + nameLen + extraLen + commentLen;
  }
  return files;
}

function parseSkillMarkdown(mdText, fallbackName) {
  const lines = mdText.replace(/\r\n/g, "\n").split("\n");
  let name = fallbackName || "unnamed-skill";
  let description = "";
  if (lines[0] === "---") {
    for (let i = 1; i < lines.length; i++) {
      if (lines[i] === "---") break;
      const mName = lines[i].match(/^name:\s*(.+)$/i);
      const mDesc = lines[i].match(/^description:\s*(.+)$/i);
      if (mName) name = mName[1].trim().replace(/^["']|["']$/g, "");
      if (mDesc) description = mDesc[1].trim().replace(/^["']|["']$/g, "");
    }
  } else {
    const heading = lines.find(l => l.startsWith("# "));
    if (heading) name = heading.replace(/^#\s+/, "").trim();
  }
  return { name, description, content: mdText };
}

function findRootSkillDoc(entries, fallbackName) {
  const keys = Object.keys(entries);
  let hit = keys.find(k => !k.includes("/") && /^(skill\.md|skillmd)$/i.test(k));
  if (!hit) {
    hit = keys.find(k => /^[^/]+\/(skill\.md|skillmd)$/i.test(k));
  }
  if (!hit) {
    throw new Error("ZIP archive must contain SKILL.md or SKILLmd in root");
  }
  const parsed = parseSkillMarkdown(entries[hit], fallbackName);
  return {
    id: "skill_" + Date.now() + "_" + Math.random().toString(36).slice(2, 7),
    name: parsed.name,
    description: parsed.description,
    instructions: parsed.content,
    source: hit,
    files: Object.keys(entries),
    installedAt: new Date().toISOString()
  };
}

async function installSkillFromZipUpload() {
  const input = document.getElementById("skill-zip-input");
  const status = document.getElementById("skill-import-status");
  if (!input.files || !input.files[0]) {
    status.textContent = "Pick a .zip archive first.";
    return;
  }
  try {
    const file = input.files[0];
    const buf = await file.arrayBuffer();
    const entries = await extractZipEntries(buf);
    const skill = findRootSkillDoc(entries, file.name.replace(/\.zip$/i, ""));
    state.skills.installed.push(skill);
    saveState();
    input.value = "";
    status.textContent = 'Installed skill "' + skill.name + '" from zip (' + skill.source + ').';
  } catch (err) {
    status.textContent = "Zip install error: " + err.message;
  }
}

async function installSkillFromUrl() {
  const url = document.getElementById("skill-url-input").value.trim();
  const status = document.getElementById("skill-import-status");
  if (!url) {
    status.textContent = "Enter a skill URL first.";
    return;
  }
  try {
    status.textContent = "Fetching skill...";
    const res = await fetch(url);
    if (!res.ok) throw new Error("HTTP " + res.status);
    const ct = (res.headers.get("content-type") || "").toLowerCase();
    let skill;
    if (url.toLowerCase().endsWith(".zip") || ct.includes("zip")) {
      const buf = await res.arrayBuffer();
      const entries = await extractZipEntries(buf);
      const fallback = url.split("/").pop().replace(/\.zip$/i, "") || "remote-skill";
      skill = findRootSkillDoc(entries, fallback);
      skill.url = url;
    } else {
      const text = await res.text();
      const parsed = parseSkillMarkdown(text, url.split("/").pop() || "remote-skill");
      skill = {
        id: "skill_" + Date.now() + "_" + Math.random().toString(36).slice(2, 7),
        name: parsed.name,
        description: parsed.description,
        instructions: parsed.content,
        source: url,
        files: ["SKILL.md"],
        installedAt: new Date().toISOString()
      };
    }
    state.skills.installed.push(skill);
    saveState();
    document.getElementById("skill-url-input").value = "";
    status.textContent = 'Installed skill "' + skill.name + '" from URL.';
  } catch (err) {
    status.textContent = "URL install error: " + err.message;
  }
}

function toggleUseSkill(skillId) {
  const idx = state.skills.activeIds.indexOf(skillId);
  if (idx >= 0) {
    state.skills.activeIds.splice(idx, 1);
  } else {
    state.skills.activeIds.push(skillId);
  }
  saveState();
}

function removeSkill(skillId) {
  state.skills.installed = state.skills.installed.filter(s => s.id !== skillId);
  state.skills.activeIds = state.skills.activeIds.filter(id => id !== skillId);
  saveState();
}

function escapeHtml(s) {
  return String(s)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function renderInlineMd(line) {
  let out = escapeHtml(line);
  out = out.replace(/`([^`]+)`/g, "<code>$1</code>");
  out = out.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
  out = out.replace(/\*([^*]+)\*/g, "<em>$1</em>");
  return out;
}

function isTableSep(line) {
  const t = line.trim();
  if (!t.includes("|")) return false;
  const cells = t.replace(/^\|/, "").replace(/\|$/, "").split("|").map(c => c.trim());
  return cells.length > 0 && cells.every(c => /^:?-{3,}:?$/.test(c));
}

function splitTableRow(line) {
  return line.trim().replace(/^\|/, "").replace(/\|$/, "").split("|").map(c => c.trim());
}


function isPrintDebugInfoEnabled() {
  return Boolean(state?.session?.debug?.printDebugInfo ?? state?.configLua?.parsed?.debug?.printDebugInfo ?? false);
}

function extractThinkingAndContent(rawText) {
  const src = String(rawText || "");
  const thinkParts = [];
  const cleaned = src.replace(/<(?:think|ds_safety)>([\s\S]*?)<\/(?:think|ds_safety)>/gi, (_, inner) => {
    const t = String(inner || "").trim();
    if (t) thinkParts.push(t);
    return "";
  });
  return {
    content: cleaned.replace(/^\s*\n+/, ""),
    thinking: thinkParts.join("\n\n---\n\n")
  };
}

function renderObservabilityBlocks(msg) {
  if (!isPrintDebugInfoEnabled() || !msg || msg.role !== "assistant") return "";
  const blocks = [];
  const meta = msg._debugMeta || {};

  if (meta.thinking && String(meta.thinking).trim()) {
    blocks.push(
      '<details class="dbg-details">' +
      '<summary>Thinking (collapsed)</summary>' +
      '<pre>' + escapeHtml(String(meta.thinking)) + '</pre>' +
      '</details>'
    );
  }

  if (Array.isArray(meta.toolCalls) && meta.toolCalls.length > 0) {
    blocks.push(
      '<details class="dbg-details">' +
      '<summary>Tool Calls (' + meta.toolCalls.length + ') (collapsed)</summary>' +
      '<pre>' + escapeHtml(JSON.stringify(meta.toolCalls, null, 2)) + '</pre>' +
      '</details>'
    );
  }

  if (Array.isArray(meta.logs) && meta.logs.length > 0) {
    const hasErr = Boolean(meta.hasError);
    blocks.push(
      '<details class="dbg-details ' + (hasErr ? "dbg-error" : "") + '">' +
      '<summary>' + (hasErr ? "Debug &amp; API Error Logs" : "Debug Logs") + ' (' + meta.logs.length + ') (collapsed)</summary>' +
      '<pre>' + escapeHtml(meta.logs.join("\n")) + '</pre>' +
      '</details>'
    );
  }

  return blocks.join("\n");
}

function stripModelSafetyTags(s) {
  return String(s || "")
    .replace(/<(?:think|ds_safety)>[\s\S]*?<\/(?:think|ds_safety)>/gi, "")
    .replace(/\b([A-Za-z0-9']+)-\s+(?:[A-Za-z0-9']+\s+){0,2}\1\b/g, (m) => {
      const idx = m.indexOf("-");
      return idx >= 0 ? m.slice(idx + 1).trimStart() : m;
    })
    .replace(/^\s*\n+/, "");
}

function detectCodeLanguage(codeStr, explicitLang) {
  const raw = String(explicitLang || "").trim().toLowerCase().replace(/^language-|^lang-/, "");
  if (raw) return raw;
  const s = String(codeStr || "");
  if (/\b(local\s+\w+|function\s*\(|end\b|ipairs\s*\(|pairs\s*\(|table\.\w+|nil\b|elseif\b)/.test(s)) return "lua";
  if (/\b(func\s+\w+|package\s+\w+|:=|go\s+func|defer\s+)/.test(s)) return "go";
  if (/\b(#include\s*<|int\s+main\s*\(|size_t|uint32_t|nullptr|printf\s*\()/.test(s)) return "c";
  if (/\b(def\s+\w+\s*\(|import\s+\w+|from\s+\w+\s+import|elif\b|None\b|True\b|False\b)/.test(s)) return "python";
  if (/\b(const\s+\w+|let\s+\w+|async\s+function|=>|console\.\w+|JSON\.parse)/.test(s)) return "javascript";
  if (/^\s*(\$?\s*(bash|sh|curl|git|python3|go|gcc|ls|cat|echo)\b|#!\/bin\/(ba)?sh)/m.test(s)) return "bash";
  return "text";
}

const LANG_KEYWORDS = {
  lua: new Set(["and","break","do","else","elseif","end","false","for","function","goto","if","in","local","nil","not","or","repeat","return","then","true","until","while"]),
  go: new Set(["break","case","chan","const","continue","default","defer","else","fallthrough","for","func","go","goto","if","import","interface","map","package","range","return","select","struct","switch","type","var"]),
  c: new Set(["auto","break","case","char","const","continue","default","do","double","else","enum","extern","float","for","goto","if","inline","int","long","register","restrict","return","short","signed","sizeof","static","struct","switch","typedef","union","unsigned","void","volatile","while","NULL","true","false"]),
  python: new Set(["False","None","True","and","as","assert","async","await","break","class","continue","def","del","elif","else","except","finally","for","from","global","if","import","in","is","lambda","nonlocal","not","or","pass","raise","return","try","while","with","yield"]),
  javascript: new Set(["async","await","break","case","catch","class","const","continue","debugger","default","delete","do","else","export","extends","false","finally","for","from","function","if","import","in","instanceof","let","new","null","return","static","super","switch","this","throw","true","try","typeof","var","void","while","yield"])
};

function highlightCodeSource(codeStr, lang) {
  const src = String(codeStr ?? "");
  const kws = LANG_KEYWORDS[lang] || null;
  const isLua = lang === "lua";
  const isShellOrPy = lang === "bash" || lang === "python";

  const tokenRegex = isLua
    ? /(--\[\[[\s\S]*?\]\]|--[^\n]*|\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'|\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b|\b[A-Za-z_][A-Za-z0-9_]*\b)/g
    : isShellOrPy
      ? /(#[^\n]*|\"\"\"[\s\S]*?\"\"\"|'''[\s\S]*?'''|\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'|\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b|\b[A-Za-z_][A-Za-z0-9_]*\b)/g
      : /(\/\*[\s\S]*?\*\/|\/\/[^\n]*|\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`|\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b|\b[A-Za-z_][A-Za-z0-9_]*\b)/g;

  let out = "";
  let lastIndex = 0;
  let m;

  while ((m = tokenRegex.exec(src)) !== null) {
    if (m.index > lastIndex) {
      out += escapeHtml(src.slice(lastIndex, m.index));
    }
    const tok = m[0];
    const afterChar = src[tokenRegex.lastIndex] || "";

    if (tok.startsWith("--") || tok.startsWith("//") || tok.startsWith("/*") || tok.startsWith("#")) {
      out += '<span class="ss-tok-cmt">' + escapeHtml(tok) + "</span>";
    } else if (tok.startsWith('"') || tok.startsWith("'") || tok.startsWith("`")) {
      out += '<span class="ss-tok-str">' + escapeHtml(tok) + "</span>";
    } else if (/^\d/.test(tok)) {
      out += '<span class="ss-tok-num">' + escapeHtml(tok) + "</span>";
    } else if (kws && kws.has(tok)) {
      out += '<span class="ss-tok-kw">' + escapeHtml(tok) + "</span>";
    } else if (/^[A-Za-z_][A-Za-z0-9_]*$/.test(tok) && afterChar === "(") {
      out += '<span class="ss-tok-fn">' + escapeHtml(tok) + "</span>";
    } else {
      out += escapeHtml(tok);
    }
    lastIndex = tokenRegex.lastIndex;
  }

  if (lastIndex < src.length) {
    out += escapeHtml(src.slice(lastIndex));
  }
  return out;
}

function renderHighlightedCodeBlock(codeStr, explicitLang) {
  const rawCode = String(codeStr ?? "");
  const lang = detectCodeLanguage(rawCode, explicitLang);
  const highlighted = lang === "text" ? escapeHtml(rawCode) : highlightCodeSource(rawCode, lang);
  const encodedRaw = encodeURIComponent(rawCode);
  const badgeLabel = lang && lang !== "text" ? lang.toUpperCase() : "CODE";

  return (
    '<div class="ss-code-block-wrap" data-raw-code="' + encodedRaw + '">' +
    '<div class="ss-code-block-header">' +
    '<span class="mono">' + escapeHtml(badgeLabel) + "</span>" +
    '<button type="button" class="ss-code-copy-btn" aria-label="Copy code block" title="Copy code block" onclick="copyCodeBlockFromBtn(this)">Copy</button>' +
    "</div>" +
    '<pre class="mono"><code class="mono language-' + escapeHtml(lang) + '">' + highlighted + "</code></pre>" +
    "</div>"
  );
}

window.copyCodeBlockFromBtn = async function copyCodeBlockFromBtn(btn) {
  const wrap = btn && btn.closest ? btn.closest(".ss-code-block-wrap") : null;
  if (!wrap) return;
  let text = "";
  try {
    text = decodeURIComponent(wrap.getAttribute("data-raw-code") || "");
  } catch (_) {
    const codeEl = wrap.querySelector("code");
    text = codeEl ? (codeEl.textContent || "") : "";
  }
  let ok = false;
  try {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      await navigator.clipboard.writeText(text);
      ok = true;
    }
  } catch (_) {}
  if (!ok) {
    try {
      const ta = document.createElement("textarea");
      ta.value = text;
      ta.style.position = "fixed";
      ta.style.left = "-9999px";
      document.body.appendChild(ta);
      ta.select();
      ok = document.execCommand("copy");
      document.body.removeChild(ta);
    } catch (_) {}
  }
  if (btn) {
    const prev = btn.textContent;
    btn.textContent = ok ? "Copied!" : "Failed";
    setTimeout(() => { btn.textContent = prev || "Copy"; }, 1200);
  }
};

function renderMarkdown(md) {
  md = stripModelSafetyTags(md);
  const lines = String(md || "").replace(/\r\n/g, "\n").split("\n");
  const html = [];
  let i = 0;
  let inCode = false;
  let codeBuf = [];
  let codeLang = "";

  while (i < lines.length) {
    const line = lines[i];

    if (line.trim().startsWith("```")) {
      const fenceLang = line.trim().slice(3).trim().toLowerCase();
      if (!inCode) {
        inCode = true;
        codeLang = fenceLang || "";
        codeBuf = [];
      } else {
        html.push(renderHighlightedCodeBlock(codeBuf.join("\n"), codeLang));
        inCode = false;
      }
      i++;
      continue;
    }
    if (inCode) {
      codeBuf.push(line);
      i++;
      continue;
    }

    if (line.includes("|") && i + 1 < lines.length && isTableSep(lines[i + 1])) {
      const headers = splitTableRow(line);
      i += 2;
      const rows = [];
      while (i < lines.length && lines[i].includes("|") && lines[i].trim() !== "") {
        rows.push(splitTableRow(lines[i]));
        i++;
      }
      let tbl = "<table><thead><tr>";
      for (const h of headers) tbl += "<th>" + renderInlineMd(h) + "</th>";
      tbl += "</tr></thead><tbody>";
      for (const r of rows) {
        tbl += "<tr>";
        for (let c = 0; c < headers.length; c++) {
          tbl += "<td>" + renderInlineMd(r[c] || "") + "</td>";
        }
        tbl += "</tr>";
      }
      tbl += "</tbody></table>";
      html.push(tbl);
      continue;
    }

    if (line.startsWith("### ")) {
      html.push("<h3>" + renderInlineMd(line.slice(4)) + "</h3>");
    } else if (line.startsWith("## ")) {
      html.push("<h2>" + renderInlineMd(line.slice(3)) + "</h2>");
    } else if (line.startsWith("# ")) {
      html.push("<h1>" + renderInlineMd(line.slice(2)) + "</h1>");
    } else if (/^\s*[-*]\s+/.test(line)) {
      const items = [];
      while (i < lines.length && /^\s*[-*]\s+/.test(lines[i])) {
        items.push("<li>" + renderInlineMd(lines[i].replace(/^\s*[-*]\s+/, "")) + "</li>");
        i++;
      }
      html.push("<ul>" + items.join("") + "</ul>");
      continue;
    } else if (line.trim() !== "") {
      html.push("<p>" + renderInlineMd(line) + "</p>");
    }
    i++;
  }

  if (inCode) {
    html.push(renderHighlightedCodeBlock(codeBuf.join("\n"), codeLang));
  }
  return html.join("\n");
}

function insertSampleTableMessage() {
  state.session.history.messages.push({
    role: "assistant",
    content: "### Sample Markdown Table\n\n| Target | Compiler | Binary |\n| --- | --- | --- |\n| Linux x64 | gcc | `ss` |\n| Debian 12 | gcc | `ss` |\n| macOS arm64 | clang | `ss` |\n| Windows x64 | cl | `ss.exe` |"
  });
  saveState();
  switchView("chat");
}

function buildCompletionsEndpoint(baseUrl) {
  const clean = String(baseUrl || "").trim().replace(/\/+$/, "");
  if (clean.endsWith("/chat/completions")) return clean;
  if (clean.endsWith("/v1") || clean.endsWith("/openai")) return clean + "/chat/completions";
  return clean + "/v1/chat/completions";
}

// === SS_TOOLS_BLOCK_START ===
const DEFAULT_FALLBACK_TOOLS = [
  {
    name: "shell_exec",
    description: "Execute a shell command in the local environment and return stdout, stderr, and exit code.",
    enabled: true,
    parameters: {
      type: "object",
      properties: {
        command: { type: "string", description: "Shell command to run" }
      },
      required: ["command"]
    }
  },
  {
    name: "read_file",
    description: "Read UTF-8 text contents of a file on disk.",
    enabled: true,
    parameters: {
      type: "object",
      properties: {
        path: { type: "string", description: "File path to read" }
      },
      required: ["path"]
    }
  },
  {
    name: "write_file",
    description: "Write UTF-8 text content to a file on disk.",
    enabled: true,
    parameters: {
      type: "object",
      properties: {
        path: { type: "string", description: "File path to write" },
        content: { type: "string", description: "File content" }
      },
      required: ["path", "content"]
    }
  }
];

function normalizeToolEntry(raw, idx = 0) {
  if (typeof raw === "string") {
    return {
      name: raw,
      description: "Daemon tool: " + raw,
      enabled: true,
      parameters: { type: "object", properties: {} }
    };
  }
  const fn = raw?.function || {};
  let name = String(raw?.name || fn.name || ("tool_" + idx)).trim();
  let description = String(raw?.description || fn.description || ("Tool " + name));
  let parameters = raw?.parameters || fn.parameters || { type: "object", properties: {} };
  if (name === "read_skill") {
    name = "skills";
    description = "Manage installed skills: list, read, install, enable, disable, or remove skills.";
    parameters = {
      type: "object",
      properties: {
        action: { type: "string", enum: ["list", "read", "install", "enable", "disable", "remove"] },
        name: { type: "string" },
        source: { type: "string" }
      },
      required: ["action"]
    };
  }
  const enabled = raw?.enabled !== undefined
    ? Boolean(raw.enabled)
    : (raw?.active !== undefined ? Boolean(raw.active) : true);
  const params = raw?.parameters || fn.parameters || { type: "object", properties: {} };
  return {
    name,
    description,
    enabled,
    parameters
  };
}

function getEnabledTools() {
  if (!Array.isArray(state.tools) || state.tools.length === 0) {
    state.tools = deepClone(DEFAULT_FALLBACK_TOOLS);
  }
  return state.tools.filter(t => t && t.enabled !== false);
}

function buildOpenAiToolsPayload() {
  const enabled = getEnabledTools();
  if (enabled.length === 0) return undefined;
  return enabled.map(t => ({
    type: "function",
    function: {
      name: t.name,
      description: t.description,
      parameters: t.parameters && typeof t.parameters === "object"
        ? t.parameters
        : { type: "object", properties: {} }
    }
  }));
}

async function refreshToolsCatalog() {
  const statusEl = document.getElementById("tools-status");
  if (statusEl) statusEl.textContent = "Syncing tools with /api/tools...";
  let loaded = [];
  try {
    const res = await window.ssApi.getTools();
    let rawList = [];
    if (Array.isArray(res?.tools)) {
      rawList = res.tools;
    } else if (Array.isArray(res?.data)) {
      rawList = res.data;
    } else if (Array.isArray(res)) {
      rawList = res;
    } else if (res?.tools && typeof res.tools === "object") {
      rawList = Object.entries(res.tools).map(([k, v]) => (
        v && typeof v === "object" ? Object.assign({ name: v.name || k }, v) : { name: k, description: String(v || "") }
      ));
    }
    loaded = rawList.map((item, i) => normalizeToolEntry(item, i));
  } catch (_) {}

  if (loaded.length === 0) {
    loaded = Array.isArray(state.tools) && state.tools.length > 0
      ? state.tools.map((item, i) => normalizeToolEntry(item, i))
      : deepClone(DEFAULT_FALLBACK_TOOLS);
  }

  state.tools = loaded;
  saveState();
  if (statusEl) {
    const enCount = getEnabledTools().length;
    statusEl.textContent = "Loaded " + state.tools.length + " tool(s) (" + enCount + " enabled). Enabled tools are sent to the model.";
  }
}

async function toggleToolEnabled(toolName) {
  if (!Array.isArray(state.tools) || state.tools.length === 0) {
    state.tools = deepClone(DEFAULT_FALLBACK_TOOLS);
  }
  const target = state.tools.find(t => t.name === toolName);
  if (!target) return;
  target.enabled = !target.enabled;
  saveState();
  try {
    await window.ssApi.setTools({
      tools: state.tools,
      enabled: getEnabledTools().map(t => t.name)
    });
  } catch (_) {}
}
// === SS_TOOLS_BLOCK_END ===
function buildEffectiveSystemMessage() {
  const parts = [];
  const sysPrompt = state.session.persona?.systemPrompt || "";
  const userPersona = state.session.persona?.userPersona || "";
  if (sysPrompt.trim()) parts.push(sysPrompt.trim());
  if (userPersona.trim()) parts.push("User Persona:\n" + userPersona.trim());

  const activeSkills = state.skills.installed.filter(s => state.skills.activeIds.includes(s.id));
  if (activeSkills.length > 0) {
    parts.push(
      "Active skills in use:\n\n" +
      activeSkills.map(s => "### Skill: " + s.name + "\n" + s.instructions).join("\n\n")
    );
  }
  const enabledTools = getEnabledTools();
  if (enabledTools.length > 0) {
    const toolLines = enabledTools.map(t => "- `" + t.name + "`: " + t.description).join("\n");
    parts.push("Available Tools (enabled for this session):\n" + toolLines);
  }
  return parts.join("\n\n");
}

// === SS_MULTITURN_LOOP_START ===
function getInitialTurnBudget() {
  const n = Number(state?.configLua?.parsed?.turns?.initialTurns ?? state?.session?.turns?.initialTurns ?? 10);
  return Number.isFinite(n) && n > 0 ? Math.floor(n) : 10;
}

function getSessionTurnState() {
  const used = Math.max(0, Math.floor(Number(state?.session?.turns_used ?? 0) || 0));
  const budget = Math.max(used, Math.floor(Number(state?.session?.turn_budget ?? getInitialTurnBudget()) || getInitialTurnBudget()));
  state.session.turns_used = used;
  state.session.turn_budget = budget;
  return { turns_used: used, turn_budget: budget };
}

function saveSessionTurnState(used, budget) {
  state.session.turns_used = Math.max(0, Math.floor(Number(used) || 0));
  state.session.turn_budget = Math.max(state.session.turns_used, Math.floor(Number(budget) || state.session.turns_used));
  localStorage.setItem(SESSION_KEY, JSON.stringify(state.session, null, 2));
}

function parseTurnExtensionReply(replyText) {
  const txt = String(replyText || "");
  const lower = txt.toLowerCase();
  const explicitNo = /\bno\b|not still working|done working|no more turns/.test(lower);
  const m = txt.match(/(\d+)\s+more\s+turns?/i)
    || txt.match(/need\s+(\d+)\s+turns?/i)
    || txt.match(/(\d+)\s+turns?/i)
    || txt.trim().match(/^(\d+)$/);
  const n = m ? Number(m[1]) : 0;
  if (explicitNo && !/(\d+)\s+more\s+turns?/i.test(txt)) {
    return { continueWorking: false, moreTurns: 0 };
  }
  if (Number.isFinite(n) && n > 0) {
    return { continueWorking: true, moreTurns: Math.floor(n) };
  }
  if (/\byes\b|still working/.test(lower)) {
    return { continueWorking: true, moreTurns: getInitialTurnBudget() };
  }
  return { continueWorking: false, moreTurns: 0 };
}


function resolveSkillSourceUrls(rawInput) {
  const s = String(rawInput || "").trim();
  if (!s) return [];
  const ghRepoMatch = s.match(/^(?:https?:\/\/github\.com\/)?([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+?)(?:\.git)?(?:\/(?:tree|blob)\/([^/]+)\/(.*))?$/i);
  if (ghRepoMatch) {
    const owner = ghRepoMatch[1];
    const repo = ghRepoMatch[2];
    const branch = ghRepoMatch[3] || "main";
    const subPath = (ghRepoMatch[4] || "SKILL.md").replace(/^\/+/, "");
    const urls = [
      "https://raw.githubusercontent.com/" + owner + "/" + repo + "/" + branch + "/" + subPath,
      "https://raw.githubusercontent.com/" + owner + "/" + repo + "/main/SKILL.md",
      "https://raw.githubusercontent.com/" + owner + "/" + repo + "/master/SKILL.md"
    ];
    return [...new Set(urls)];
  }
  return [s];
}

function isBogusSkillInstructions(instr, source) {
  const t = String(instr || "").trim();
  if (!t || t.length < 40) return true;
  if (/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(t)) return true;
  if (/^https?:\/\/github\.com\/[^\s]+$/i.test(t)) return true;
  if (source && t === String(source).trim()) return true;
  return false;
}

function updateLiveAgentTrace() {
  const box = document.getElementById("live-agent-trace");
  if (box) box.remove();
}


function appendChronologicalWriteNotice(tName, parsedArgs, toolOut) {
  let outObj = null;
  try { outObj = typeof toolOut === "string" ? JSON.parse(toolOut) : toolOut; } catch (_) {}
  const isWriteTool = (tName === "write_file" || tName === "file_io" || tName === "update_memory" || tName === "update_agent_doc");
  const opName = (outObj && outObj.op) || (parsedArgs && parsedArgs.op) || (tName === "write_file" ? "write" : tName);
  if (!isWriteTool && !["write", "patch", "append"].includes(String(opName))) return;
  if (outObj && outObj.ok === false) return;

  const targetPath = (outObj && outObj.path) || (parsedArgs && parsedArgs.path) || (outObj && outObj.file) || tName;
  const writtenContent = (outObj && typeof outObj.content === "string")
    ? outObj.content
    : (parsedArgs && typeof parsedArgs.content === "string" ? parsedArgs.content : "");
  const bytesCount = (outObj && typeof outObj.bytes === "number")
    ? outObj.bytes
    : new TextEncoder().encode(writtenContent).length;

  const msgList = document.getElementById("messages");
  if (!msgList) return;
  const safePath = typeof escapeHtml === "function" ? escapeHtml(targetPath) : String(targetPath);
  const safeBody = typeof escapeHtml === "function" ? escapeHtml(writtenContent) : String(writtenContent);

  const card = document.createElement("div");
  card.className = "card inline-file-write-log";
  card.style.cssText = "margin:8px 0;padding:10px 12px;border-left:3px solid #10b981;";
  card.innerHTML =
    '<div class="small"><strong>Writing file (' + typeof escapeHtml === "function" ? escapeHtml(String(opName)) : String(opName) + '):</strong> <span class="mono">' + safePath + '</span></div>' +
    '<div class="small" style="margin-top:4px;"><strong>Bytes written:</strong> ' + bytesCount + ' bytes</div>' +
    '<details class="saved-file-accordion" style="margin-top:6px;border:1px solid #374151;border-radius:6px;padding:6px 8px;">' +
    '<summary style="cursor:pointer;font-size:0.85em;user-select:none;">Written content (' + bytesCount + ' bytes)</summary>' +
    '<pre class="mono" style="margin:6px 0 0 0;white-space:pre-wrap;max-height:260px;overflow:auto;">' + safeBody + '</pre>' +
    '</details>';
  msgList.appendChild(card);
  msgList.scrollTop = msgList.scrollHeight;
}

async function executeSingleToolCall(tc, dbgLogs) {
  // FULL_TOOL_IO_LOGGED
  const __tName = tc?.function?.name || tc?.name || "unknown_tool";
  const __rawArgs = tc?.function?.arguments ?? tc?.arguments ?? "{}";
  let __parsedArgs = __rawArgs;
  try { __parsedArgs = typeof __rawArgs === "string" ? JSON.parse(__rawArgs) : __rawArgs; } catch (_) {}
  if (Array.isArray(dbgLogs)) {
    dbgLogs.push("[" + new Date().toISOString() + "] [DEBUG TOOL IN] " + __tName + " " + JSON.stringify(__parsedArgs, null, 2));
  }

  const fnName = String(tc?.function?.name || tc?.name || "").trim();
  const rawArgs = tc?.function?.arguments ?? tc?.arguments ?? "{}";
  let args = {};
  if (typeof rawArgs === "object" && rawArgs !== null) {
    args = rawArgs;
  } else {
    try {
      args = JSON.parse(String(rawArgs || "{}"));
    } catch (_) {
      args = { raw: String(rawArgs || "") };
    }
  }

  dbgLogs.push("[" + new Date().toISOString() + "] Executing tool `" + fnName + "` args=" + JSON.stringify(args));

  if (fnName === "skills" || fnName === "read_skill") {
    const action = fnName === "read_skill" ? "read" : String(args.action || "list").toLowerCase();
    const targetName = String(args.name || args.skill || "").trim().toLowerCase();

    if (action === "list") {
      const list = state.skills.installed.map(s => ({
        id: s.id,
        name: s.name,
        description: s.description || "",
        inUse: state.skills.activeIds.includes(s.id),
        source: s.source
      }));
      return JSON.stringify({ ok: true, count: list.length, skills: list });
    }

    if (action === "read") {
      const hit = state.skills.installed.find(
        s => s.name.toLowerCase() === targetName || s.id.toLowerCase() === targetName
      );
      if (!hit) {
        return JSON.stringify({ ok: false, error: "Skill not found: " + (args.name || ""), installed: state.skills.installed.map(s => s.name) });
      }
      return JSON.stringify({ ok: true, name: hit.name, description: hit.description, instructions: hit.instructions });
    }

    if (action === "enable" || action === "use") {
      const hit = state.skills.installed.find(
        s => s.name.toLowerCase() === targetName || s.id.toLowerCase() === targetName
      );
      if (!hit) return JSON.stringify({ ok: false, error: "Skill not found: " + (args.name || "") });
      if (!state.skills.activeIds.includes(hit.id)) state.skills.activeIds.push(hit.id);
      saveState();
      return JSON.stringify({ ok: true, enabled: hit.name });
    }

    if (action === "disable" || action === "unuse") {
      const hit = state.skills.installed.find(
        s => s.name.toLowerCase() === targetName || s.id.toLowerCase() === targetName
      );
      if (!hit) return JSON.stringify({ ok: false, error: "Skill not found: " + (args.name || "") });
      state.skills.activeIds = state.skills.activeIds.filter(id => id !== hit.id);
      saveState();
      return JSON.stringify({ ok: true, disabled: hit.name });
    }

    if (action === "remove") {
      const hit = state.skills.installed.find(
        s => s.name.toLowerCase() === targetName || s.id.toLowerCase() === targetName
      );
      if (!hit) return JSON.stringify({ ok: false, error: "Skill not found: " + (args.name || "") });
      removeSkill(hit.id);
      return JSON.stringify({ ok: true, removed: hit.name });
    }

    if (action === "install") {
      const src = String(args.source || "").trim();
      if (!src) return JSON.stringify({ ok: false, error: "Missing source URL or markdown content" });
      if (/^https?:\/\//i.test(src) || /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+/.test(src)) {
        const urls = resolveSkillSourceUrls(src);
        for (const u of urls) {
          try {
            const r = await fetch(u);
            if (r.ok) {
              const mdText = await r.text();
              if (mdText && !isBogusSkillInstructions(mdText, u)) {
                const parsed = parseSkillMarkdown(mdText, args.name || src.split("/").pop() || "skill");
                const skill = {
                  id: "skill_" + Date.now() + "_" + Math.random().toString(36).slice(2, 7),
                  name: parsed.name,
                  description: parsed.description,
                  instructions: parsed.content,
                  source: u,
                  files: ["SKILL.md"],
                  installedAt: new Date().toISOString()
                };
                state.skills.installed = state.skills.installed.filter(x => x.name.toLowerCase() !== skill.name.toLowerCase());
                state.skills.installed.push(skill);
                if (!state.skills.activeIds.includes(skill.id)) state.skills.activeIds.push(skill.id);
                saveState();
                return JSON.stringify({ ok: true, installed: skill.name, source: u, chars: skill.instructions.length });
              }
            }
          } catch (_) {}
        }
        return JSON.stringify({ ok: false, error: "Failed to fetch valid SKILL.md for source: " + src, tried: urls });
      }
      if (false) {
        document.getElementById("skill-url-input").value = src;
        await installSkillFromUrl();
        return JSON.stringify({ ok: true, status: document.getElementById("skill-import-status")?.textContent || "Installed from URL" });
      }
      const parsed = parseSkillMarkdown(src, args.name || "inline-skill");
      const skill = {
        id: "skill_" + Date.now() + "_" + Math.random().toString(36).slice(2, 7),
        name: parsed.name,
        description: parsed.description,
        instructions: parsed.content,
        source: "tool:skills",
        files: ["SKILL.md"],
        installedAt: new Date().toISOString()
      };
      state.skills.installed.push(skill);
      saveState();
      return JSON.stringify({ ok: true, installed: skill.name });
    }
  }

  try {
    if (fnName === "ss_pkg") {
      const argv = Array.isArray(args.argv)
        ? args.argv
        : String(args.command || args.cmd || "list").trim().split(/\s+/);
      const res = await window.ssApi.runPkg({ argv });
      return JSON.stringify(res);
    }
    const execResp = await authedFetch("/api/tools/exec", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        session_id: "default",
        tool: fnName,
        name: fnName,
        arguments: args
      })
    });
    const res = await execResp.json();
    return JSON.stringify(res);
  } catch (err) {
    dbgLogs.push("[" + new Date().toISOString() + "] Tool `" + fnName + "` daemon error: " + err.message);
    return JSON.stringify({ ok: false, tool: fnName, error: err.message });
  }
}

async function callCompletionsTurn(endpoint, headers, prov, samp, payloadMessages, dbgLogs, onStreamDelta) {
  const startedAt = Date.now();
  const toolsPayload = buildOpenAiToolsPayload();
  const res = await fetch(endpoint, {
    method: "POST",
    headers,
    body: JSON.stringify({
      model: prov.model || "gpt-4o-mini",
      messages: payloadMessages,
      ...(toolsPayload ? { tools: toolsPayload } : {}),
      stream: true,
      temperature: samp.temperature,
      top_p: samp.top_p,
      max_tokens: samp.max_tokens,
      presence_penalty: samp.presence_penalty,
      frequency_penalty: samp.frequency_penalty
    })
  });

  dbgLogs.push("[" + new Date().toISOString() + "] HTTP " + res.status + " " + (res.statusText || "") + " (" + (Date.now() - startedAt) + "ms)");

  if (!res.ok) {
    const errText = await res.text();
    let errMsg = "HTTP " + res.status;
    try {
      const ej = JSON.parse(errText);
      if (ej.error?.message) errMsg = ej.error.message;
    } catch (_) {}
    dbgLogs.push("[" + new Date().toISOString() + "] API ERROR (" + res.status + "): " + (errText || errMsg));
    const e = new Error(errMsg);
    e._loggedDetailed = true;
    throw e;
  }

  const ct = (res.headers.get("content-type") || "").toLowerCase();
  const toolCallsMap = {};
  let finishReason = null;
  let chunkCount = 0;
  let assembled = "";
  let reasoningAccum = "";

  if (res.body && (ct.includes("text/event-stream") || ct.includes("stream") || !ct.includes("application/json"))) {
    const reader = res.body.getReader();
    const decoder = new TextDecoder("utf-8");
    let buf = "";

    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      buf += decoder.decode(value, { stream: true });
      const lines = buf.split("\n");
      buf = lines.pop() || "";

      for (const rawLine of lines) {
        const line = rawLine.replace(/\r$/, "");
        if (!line.startsWith("data:")) continue;
        const payload = line.slice(5).trim();
        if (!payload || payload === "[DONE]") continue;
        try {
          const chunk = JSON.parse(payload);
          chunkCount++;
          const choice = chunk.choices?.[0] || {};
          if (choice.finish_reason) finishReason = choice.finish_reason;
          const rDelta = choice.delta?.reasoning_content ?? choice.delta?.reasoning ?? "";
          if (typeof rDelta === "string" && rDelta.length > 0) {
            reasoningAccum += rDelta;
          }
          const tCalls = choice.delta?.tool_calls || choice.message?.tool_calls || [];
          for (const tc of tCalls) {
            const idxKey = tc.index !== undefined ? tc.index : (tc.id || Object.keys(toolCallsMap).length);
            if (!toolCallsMap[idxKey]) {
              toolCallsMap[idxKey] = {
                id: tc.id || ("call_" + idxKey + "_" + Date.now()),
                type: "function",
                function: { name: tc.function?.name || "", arguments: "" }
              };
            }
            if (tc.id) toolCallsMap[idxKey].id = tc.id;
            if (tc.function?.name) toolCallsMap[idxKey].function.name = tc.function.name;
            if (tc.function?.arguments) toolCallsMap[idxKey].function.arguments += tc.function.arguments;
          }
          const delta = choice.delta?.content ?? choice.message?.content ?? "";
          if (typeof delta === "string" && delta.length > 0) {
            assembled += delta;
            if (onStreamDelta) onStreamDelta(assembled, reasoningAccum, Object.values(toolCallsMap));
          }
        } catch (parseErr) {
          dbgLogs.push("[" + new Date().toISOString() + "] SSE parse warning: " + parseErr.message);
        }
      }
    }

    if (chunkCount === 0 && buf.trim().startsWith("{")) {
      const j = JSON.parse(buf.trim());
      const choice = j.choices?.[0] || {};
      finishReason = choice.finish_reason || null;
      assembled = choice.message?.content || "";
      reasoningAccum = choice.message?.reasoning_content || choice.message?.reasoning || "";
      const tcList = Array.isArray(choice.message?.tool_calls) ? choice.message.tool_calls : [];
      dbgLogs.push("[" + new Date().toISOString() + "] JSON fallback finish_reason=" + (finishReason || "none"));
      return { content: assembled, reasoning: reasoningAccum, toolCalls: tcList, finishReason };
    }

    const finalTools = Object.values(toolCallsMap);
    dbgLogs.push("[" + new Date().toISOString() + "] Turn stream done in " + (Date.now() - startedAt) + "ms | chunks=" + chunkCount + " | tool_calls=" + finalTools.length + " | finish_reason=" + (finishReason || "none"));
    return { content: assembled, reasoning: reasoningAccum, toolCalls: finalTools, finishReason };
  }

  const data = await res.json();
  const choice = data.choices?.[0] || {};
  finishReason = choice.finish_reason || null;
  assembled = choice.message?.content || "";
  reasoningAccum = choice.message?.reasoning_content || choice.message?.reasoning || "";
  const tcList = Array.isArray(choice.message?.tool_calls) ? choice.message.tool_calls : [];
  dbgLogs.push("[" + new Date().toISOString() + "] Turn JSON done in " + (Date.now() - startedAt) + "ms | tool_calls=" + tcList.length + " | finish_reason=" + (finishReason || "none"));
  return { content: assembled, reasoning: reasoningAccum, toolCalls: tcList, finishReason };
}
// === SS_MULTITURN_LOOP_END ===
async function sendChat() {
  const input = document.getElementById("chat-input");
  const status = document.getElementById("chat-status");
  const text = input.value.trim();
  if (!text) return;

  state.session.history.messages.push({
    role: "user",
    content: text,
    timestamp: new Date().toISOString()
  });
  input.value = "";

  const prov = state.session.provider || {};
  if (!prov.url) {
    state.session.history.messages.push({
      role: "assistant",
      content: "Set **provider.url** in **Settings** first so I can send requests.",
      timestamp: new Date().toISOString()
    });
    saveState();
    return;
  }

  const payloadMessages = [];
  const sysContent = buildEffectiveSystemMessage();
  if (sysContent) {
    payloadMessages.push({ role: "system", content: sysContent });
  }
  for (const m of state.session.history.messages) {
    payloadMessages.push({ role: m.role, content: m.content });
  }

  const samp = state.session.sampling || {};
  const endpoint = buildCompletionsEndpoint(prov.url);
  const headers = { "Content-Type": "application/json" };
  if (prov.token) {
    headers["Authorization"] = "Bearer " + prov.token;
  }

  const turnState = getSessionTurnState();
  let turnsUsed = turnState.turns_used;
  let turnBudget = Math.max(turnState.turn_budget, turnsUsed + getInitialTurnBudget());
  saveSessionTurnState(turnsUsed, turnBudget);

  const dbgLogs = ["[" + new Date().toISOString() + "] Session start turns_used=" + turnsUsed + " turn_budget=" + turnBudget + " endpoint=" + endpoint];
  const allToolCalls = [];
  const allThinking = [];
  const visibleParts = [];

  const msgIdx = state.session.history.messages.length;
  state.session.history.messages.push({
    role: "assistant",
    content: "",
    timestamp: new Date().toISOString(),
    _debugMeta: { thinking: "", toolCalls: [], logs: dbgLogs, hasError: false }
  });
  saveState();

  function syncUiMessage(currentPartial, currentReasoning, currentTools, hasError = false) {
    const extracted = extractThinkingAndContent(currentPartial);
    const combinedVisible = [...visibleParts, extracted.content].filter(Boolean).join("\n\n");
    const combinedThinking = [...allThinking, currentReasoning, extracted.thinking].filter(Boolean).join("\n\n---\n\n");
    const msgObj = state.session.history.messages[msgIdx];
    msgObj.content = combinedVisible;
    msgObj._debugMeta = {
      thinking: combinedThinking,
      toolCalls: [...allToolCalls, ...(currentTools || [])],
      logs: dbgLogs,
      hasError: Boolean(hasError)
    };
    const msgBox = document.getElementById("messages");
    const lastMd = msgBox ? msgBox.querySelector(".msg.assistant:last-child .md") : null;
    if (lastMd) {
      lastMd.innerHTML = renderMarkdown(combinedVisible);
      msgBox.scrollTop = msgBox.scrollHeight;
    }
  }

  try {
    while (true) {
      if (turnsUsed >= turnBudget) {
        status.textContent = "Checking in at " + turnsUsed + " turns...";
        const checkInPrompt = buildTurnCheckInPrompt(turnsUsed);
        dbgLogs.push("[" + new Date().toISOString() + "] Turn budget reached at turns_used=" + turnsUsed + "; asking agent for turn extension.");
        const checkMessages = [
          ...payloadMessages,
          { role: "user", content: checkInPrompt }
        ];
        const checkRes = await callCompletionsTurn(endpoint, headers, prov, samp, checkMessages, dbgLogs, null);
        const ext = parseTurnExtensionReply(checkRes.content);
        dbgLogs.push("[" + new Date().toISOString() + "] Turn check-in reply: " + JSON.stringify(checkRes.content) + " -> parsed=" + JSON.stringify(ext));
        if (!ext.continueWorking || ext.moreTurns <= 0) {
          dbgLogs.push("[" + new Date().toISOString() + "] Agent declined additional turns; stopping loop.");
          break;
        }
        turnBudget = turnsUsed + ext.moreTurns;
        saveSessionTurnState(turnsUsed, turnBudget);
        payloadMessages.push({ role: "user", content: checkInPrompt });
        payloadMessages.push({ role: "assistant", content: checkRes.content });
      }

      status.textContent = "Turn " + (turnsUsed + 1) + " / " + turnBudget + "...";
      const turnRes = await callCompletionsTurn(
        endpoint,
        headers,
        prov,
        samp,
        payloadMessages,
        dbgLogs,
        (partial, reasoning, partialTools) => syncUiMessage(partial, reasoning, partialTools, false)
      );

      turnsUsed += 1;
      saveSessionTurnState(turnsUsed, turnBudget);

      const extracted = extractThinkingAndContent(turnRes.content);
      if (turnRes.reasoning) allThinking.push(turnRes.reasoning);
      if (extracted.thinking) allThinking.push(extracted.thinking);
      if (extracted.content.trim()) visibleParts.push(extracted.content.trim());

      const turnToolCalls = Array.isArray(turnRes.toolCalls) ? turnRes.toolCalls : [];
      if (turnToolCalls.length > 0) {
        allToolCalls.push(...turnToolCalls);
        payloadMessages.push({
          role: "assistant",
          content: turnRes.content || null,
          tool_calls: turnToolCalls
        });

        for (const tc of turnToolCalls) {
          status.textContent = "Running tool: " + (tc.function?.name || "tool") + "...";
          const toolOut = await executeSingleToolCall(tc, dbgLogs);
          dbgLogs.push("[" + new Date().toISOString() + "] Tool `" + (tc.function?.name || "tool") + "` output: " + String(toolOut));
          payloadMessages.push({
            role: "tool",
            tool_call_id: tc.id || ("call_" + Date.now()),
            name: tc.function?.name || "tool",
            content: String(toolOut)
          });
        }

        syncUiMessage("", "", [], false);
        saveState();
        continue;
      }

      if (turnRes.finishReason === "length") {
        dbgLogs.push("[" + new Date().toISOString() + "] Truncated at max_tokens (finish_reason=length) on turn " + turnsUsed + "; continuing with context.");
        payloadMessages.push({ role: "assistant", content: turnRes.content });
        payloadMessages.push({ role: "user", content: "Continue seamlessly from exact cutoff without repeating prior text." });
        syncUiMessage("", "", [], false);
        saveState();
        continue;
      }

      syncUiMessage("", "", [], false);
      break;
    }

    status.textContent = "Ready (turns used: " + turnsUsed + ")";
    saveState();
  } catch (err) {
    status.textContent = "Error";
    if (!err._loggedDetailed) {
      dbgLogs.push("[" + new Date().toISOString() + "] API/TURN LOOP ERROR: " + (err.stack || err.message || String(err)));
    }
    if (visibleParts.length === 0) {
      visibleParts.push("**Request error:** " + err.message);
    }
    syncUiMessage("", "", [], true);
    saveState();
  }
}

function clearMessages() {
  state.session.history.messages = [];
  saveState();
}

function refreshObjectsInspector() {
  const box = document.getElementById("current-objects-json");
  if (box) {
    box.textContent = JSON.stringify({
      session: state.session,
      configLua: state.configLua,
      skills: state.skills
    }, null, 2);
  }
  const bytes = new Blob([localStorage.getItem(SESSION_KEY) || ""]).size;
  const stEl = document.getElementById("storage-stats"); if (stEl) stEl.textContent = "key: " + SESSION_KEY + " (" + bytes + " B)";
}

function renderAll() {
  const prov = state.session.provider || {};
  const activeSkills = state.skills.installed.filter(s => state.skills.activeIds.includes(s.id));

  document.getElementById("active-provider-badge").textContent =
    prov.url ? (prov.model || "configured") : "no endpoint";
  document.getElementById("active-skills-badge").textContent =
    activeSkills.length + " skill" + (activeSkills.length === 1 ? "" : "s") + " in use";
  document.getElementById("sidebar-inuse-count").textContent = String(activeSkills.length);
  document.getElementById("installed-skills-count").textContent = String(state.skills.installed.length);

  const sidebarBox = document.getElementById("sidebar-active-skills");
  if (activeSkills.length === 0) {
    sidebarBox.textContent = "No skills currently in use.";
  } else {
    sidebarBox.innerHTML = activeSkills
      .map(s => '<div class="skill-item in-use"><strong>' + escapeHtml(s.name) + '</strong><span class="small">' + escapeHtml(s.description || s.source) + '</span></div>')
      .join("");
  }

  const skillsList = document.getElementById("skills-list");
  if (state.skills.installed.length === 0) {
    skillsList.innerHTML = '<div class="small">No skills installed yet. Upload a .zip or import from URL above.</div>';
  } else {
    skillsList.innerHTML = state.skills.installed.map(s => {
      const inUse = state.skills.activeIds.includes(s.id);
      return (
        '<div class="skill-item ' + (inUse ? "in-use" : "") + '">' +
        '<div class="row" style="justify-content: space-between;"><div><strong>' + escapeHtml(s.name) + '</strong> ' +
        '<span class="badge">' + (inUse ? "in use" : "installed") + '</span></div>' +
        '<div class="row"><button class="' + (inUse ? "active" : "ok") + '" onclick="toggleUseSkill(\'' + s.id + '\')">' + (inUse ? "Unuse" : "Use") + '</button>' +
        '<button class="danger" onclick="removeSkill(\'' + s.id + '\')">Remove</button></div></div>' +
        '<div class="small">' + escapeHtml(s.description || "No description") + '</div>' +
        '<div class="small mono">source: ' + escapeHtml(s.source) + '</div></div>'
      );
    }).join("");
  }

  const toolsListEl = document.getElementById("tools-list");
  const toolsCountEl = document.getElementById("tools-enabled-count");
  if (toolsListEl) {
    const allTools = Array.isArray(state.tools) ? state.tools : [];
    const enabledCount = allTools.filter(t => t.enabled !== false).length;
    if (toolsCountEl) toolsCountEl.textContent = enabledCount + " enabled";
    if (allTools.length === 0) {
      toolsListEl.innerHTML = '<div class="small">No tools loaded. Click Refresh Tools.</div>';
    } else {
      toolsListEl.innerHTML = allTools.map(t => {
        const isOn = t.enabled !== false;
        return (
          '<div class="skill-item ' + (isOn ? "in-use" : "") + '">' +
          '<div class="row" style="justify-content: space-between;">' +
          '<div><strong class="mono">' + escapeHtml(t.name) + '</strong> ' +
          '<span class="badge">' + (isOn ? "enabled" : "disabled") + '</span></div>' +
          '<button class="' + (isOn ? "active" : "ok") + '" onclick="toggleToolEnabled(\'' + escapeHtml(t.name) + '\')">' +
          (isOn ? "Disable" : "Enable") + '</button></div>' +
          '<div class="small">' + escapeHtml(t.description || "") + '</div></div>'
        );
      }).join("");
    }
  }

  const pkgCountEl = document.getElementById("packages-count");
  const pkgListEl = document.getElementById("packages-list");
  if (pkgCountEl && pkgListEl) {
    pkgCountEl.textContent = String(state.packages.length);
    if (state.packages.length === 0) {
      pkgListEl.innerHTML = '<div class="small">No packages loaded yet.</div>';
    } else {
      pkgListEl.innerHTML = state.packages.map(p => (
        '<div class="skill-item ' + (p.installed ? "in-use" : "") + '">' +
        '<div class="row" style="justify-content: space-between;"><div><strong>' + escapeHtml(p.name) + '</strong> ' +
        '<span class="badge">' + escapeHtml(p.version || "0.1.0") + '</span> ' +
        '<span class="badge">' + (p.installed ? "installed" : "available") + '</span></div>' +
        '<div class="row">' + (p.installed
          ? '<button class="danger" onclick="installOrRemovePkg(\'' + escapeHtml(p.name) + '\', \'remove\')">Remove</button>'
          : '<button class="ok" onclick="installOrRemovePkg(\'' + escapeHtml(p.name) + '\', \'install\')">Install</button>') +
        '</div></div><div class="small">' + escapeHtml(p.description || "No description") + '</div></div>'
      )).join("");
    }
  }

  const msgBox = document.getElementById("messages");
  const msgs = state.session.history?.messages || [];
  msgBox.innerHTML = msgs.map((m, i) => (
    '<div class="msg ' + (m.role === "user" ? "user" : "assistant") + '" data-msg-index="' + i + '" data-raw-content="' + escapeHtml(String(m.content ?? "")) + '">' +
    '<div class="msg-role">' + escapeHtml(m.role) + '</div>' +
    '<div class="md">' + renderMarkdown(m.content) + '</div>' +
    renderObservabilityBlocks(m) + '</div>'
  )).join("");
  msgBox.scrollTop = msgBox.scrollHeight;

  if (!document.getElementById("view-settings").classList.contains("hidden")) {
    renderSettingsView();
  }
  const sessPanel = document.getElementById("settings-panel-session");
  if (sessPanel && !sessPanel.classList.contains("hidden")) {
    syncSessionJsonEditor();
  }
  refreshObjectsInspector();
}

(async function bootstrapAuthAndUi() {
  initWipeModalControls();

const chatInputEl = document.getElementById("chat-input");
if (chatInputEl && !chatInputEl.dataset.ctrlEnterBound) {
  chatInputEl.dataset.ctrlEnterBound = "1";
  chatInputEl.addEventListener("keydown", (e) => {
    if (e.ctrlKey && !e.shiftKey && !e.altKey && e.key === "Enter") {
      e.preventDefault();
      sendChat();
    }
  });
}

  const tokInp = document.getElementById("daemon-token-input");
  if (tokInp) {
    tokInp.addEventListener("keydown", (e) => {
      if (e.key === "Enter") {
        e.preventDefault();
        submitDaemonToken();
      }
    });
  }

  const existingTok = getStoredToken();
  if (!existingTok) {
    setAuthLocked(true, "Enter your ~/.ss/daemon.token to unlock.");
    renderAll();
    return;
  }
  const ok = await verifyDaemonToken(existingTok);
  if (!ok) {
    if (existingTok) localStorage.removeItem(TOKEN_KEY);
    setAuthLocked(true, "Enter your ~/.ss/daemon.token to unlock.");
    renderAll();
    return;
  }

  setAuthLocked(false, "");
  saveState();
  await fetchAndHydrateSettings();
  if (typeof refreshToolsCatalog === "function") {
    await refreshToolsCatalog();
  }
  if (typeof refreshDaemonSkills === "function") {
    await refreshDaemonSkills();
  }
})();


function syncChatInputSvgOutline() {
  const wrap = document.querySelector(".svg-outline-wrap");
  const rect = document.getElementById("chat-input-svg-rect");
  if (!wrap || !rect) return;
  const w = Math.max(4, wrap.clientWidth + 2);
  const h = Math.max(4, wrap.clientHeight + 2);
  rect.setAttribute("width", String(w));
  rect.setAttribute("height", String(h));
}
window.addEventListener("resize", syncChatInputSvgOutline);
if (typeof ResizeObserver !== "undefined") {
  const wrapEl = document.querySelector(".svg-outline-wrap");
  if (wrapEl) {
    new ResizeObserver(syncChatInputSvgOutline).observe(wrapEl);
  }
}
syncChatInputSvgOutline();

// === SS_MULTI_CHAT_SESSIONS_AND_ACTIONS ===
(function () {
  if (window.__ssMultiChatLoaded) return;
  window.__ssMultiChatLoaded = true;

  function makeChatRecord(title, seedObj) {
    const baseCfg = deepClone(TEMPLATE_PARSED);
    const src = seedObj || {};
    const provider = Object.assign({}, baseCfg.provider, src.provider || {});
    const persona = Object.assign({}, baseCfg.persona, src.persona || {});
    const sampling = Object.assign({}, baseCfg.sampling, src.sampling || {});
    const debug = Object.assign({ printDebugInfo: false }, baseCfg.debug || {}, src.debug || {});
    const turns = Object.assign({ initialTurns: 10 }, baseCfg.turns || {}, src.turns || {});
    const messages = Array.isArray(src.history?.messages)
      ? deepClone(src.history.messages)
      : (Array.isArray(src.messages) ? deepClone(src.messages) : []);

    return {
      id: src.id || ("chat_" + Date.now().toString(36) + "_" + Math.random().toString(36).slice(2, 6)),
      title: String(title || src.title || "Chat").trim() || "Chat",
      autoTitled: Boolean(src.autoTitled),
      titleLocked: Boolean(src.titleLocked),
      createdAt: src.createdAt || new Date().toISOString(),
      updatedAt: src.updatedAt || new Date().toISOString(),
      provider,
      persona,
      sampling,
      debug,
      turns,
      turns_used: Number(src.turns_used || 0) || 0,
      turn_budget: Number(src.turn_budget || turns.initialTurns || 10) || 10,
      history: { messages }
    };
  }

  function ensureMultiChatStore() {
    if (!state || typeof state !== "object") return null;
    if (!state.session || typeof state.session !== "object") {
      state.session = buildDefaultState().session;
    }

    if (!Array.isArray(state.session.chats)) {
      state.session.chats = [];
    }
    if (state.session.chats.length === 0 && state.session.activeChatId === null) {
      if (!state.session.history || !Array.isArray(state.session.history.messages)) {
        state.session.history = { messages: [] };
      }
      return null;
    }
    if (state.session.chats.length === 0) {
      const firstChat = makeChatRecord("Chat 1", {
        id: state.session.activeChatId || "chat_default",
        title: state.session.activeChatTitle || "Chat 1",
        provider: state.session.provider,
        persona: state.session.persona,
        sampling: state.session.sampling,
        debug: state.session.debug,
        turns: state.session.turns,
        turns_used: state.session.turns_used,
        turn_budget: state.session.turn_budget,
        history: state.session.history
      });
      state.session.chats = [firstChat];
      state.session.activeChatId = firstChat.id;
    }

    let active = state.session.chats.find(c => c.id === state.session.activeChatId);
    if (!active) {
      active = state.session.chats[0];
      state.session.activeChatId = active.id;
    }

    // Keep top-level session fields mirrored with the active chat record
    if (!active.history || !Array.isArray(active.history.messages)) {
      active.history = { messages: [] };
    }
    state.session.history = active.history;
    state.session.provider = active.provider;
    state.session.persona = active.persona;
    state.session.sampling = active.sampling;
    state.session.debug = active.debug;
    state.session.turns = active.turns;
    state.session.turns_used = active.turns_used || 0;
    state.session.turn_budget = active.turn_budget || (active.turns?.initialTurns ?? 10);
    return active;
  }

  function syncActiveChatSnapshot() {
    const active = ensureMultiChatStore();
    if (!active) return;
    active.provider = deepClone(state.session.provider || {});
    active.persona = deepClone(state.session.persona || {});
    active.sampling = deepClone(state.session.sampling || {});
    active.debug = deepClone(state.session.debug || { printDebugInfo: false });
    active.turns = deepClone(state.session.turns || { initialTurns: 10 });
    active.turns_used = Number(state.session.turns_used || 0) || 0;
    active.turn_budget = Number(state.session.turn_budget || active.turns.initialTurns || 10) || 10;
    active.history = { messages: deepClone(state.session.history?.messages || []) };
    active.updatedAt = new Date().toISOString();
  }

  window.switchToChatSession = function switchToChatSession(chatId) {
    ensureMultiChatStore();
    syncActiveChatSnapshot();
    const target = state.session.chats.find(c => c.id === chatId);
    if (!target) return;

    state.session.activeChatId = target.id;
    state.session.provider = deepClone(target.provider);
    state.session.persona = deepClone(target.persona);
    state.session.sampling = deepClone(target.sampling);
    state.session.debug = deepClone(target.debug);
    state.session.turns = deepClone(target.turns);
    state.session.turns_used = target.turns_used || 0;
    state.session.turn_budget = target.turn_budget || (target.turns?.initialTurns ?? 10);
    state.session.history = { messages: deepClone(target.history?.messages || []) };

    // Apply this chat's per-session settings into config draft/baseline & state
    const mergedCfg = mergeWithTemplate(
      Object.assign({}, state.configLua.parsed, {
        provider: deepClone(target.provider),
        persona: deepClone(target.persona),
        sampling: deepClone(target.sampling),
        debug: deepClone(target.debug),
        turns: deepClone(target.turns)
      }),
      TEMPLATE_PARSED
    );
    state.configLua.parsed = mergedCfg;
    state.configLua.raw = generateConfigLua(mergedCfg);
    if (typeof settingsBaseline !== "undefined") settingsBaseline = deepClone(mergedCfg);
    if (typeof settingsDraft !== "undefined") settingsDraft = deepClone(mergedCfg);

    saveState();
    if (typeof syncSessionJsonEditor === "function") syncSessionJsonEditor();
  };

  window.createNewChatSession = function createNewChatSession(customTitle) {
    ensureMultiChatStore();
    syncActiveChatSnapshot();
    const num = state.session.chats.length + 1;
    const newChat = makeChatRecord(customTitle || ("Chat " + num), {
      provider: state.session.provider,
      persona: state.session.persona,
      sampling: state.session.sampling,
      debug: state.session.debug,
      turns: state.session.turns
    });
    state.session.chats.push(newChat);
    window.switchToChatSession(newChat.id);
  };

  window.renameChatSession = function renameChatSession(chatId) {
    ensureMultiChatStore();
    const chat = state.session.chats.find(c => c.id === chatId);
    if (!chat) return;
    const nextTitle = window.prompt("Rename chat session:", chat.title);
    if (nextTitle !== null && nextTitle.trim() !== "") {
      chat.title = nextTitle.trim();
      chat.titleLocked = true;
      saveState();
    }
  };

  window.deleteChatSession = function deleteChatSession(chatId) {
    if (!state || !state.session || !Array.isArray(state.session.chats)) return;
    const idx = state.session.chats.findIndex(c => c.id === chatId);
    if (idx < 0) return;
    const wasActive = state.session.activeChatId === chatId;
    state.session.chats.splice(idx, 1);

    if (state.session.chats.length === 0) {
      state.session.activeChatId = null;
      state.session.history = { messages: [] };
      const hdr = document.getElementById("active-chat-header-title");
      if (hdr) hdr.textContent = "No Active Chat";
      const msgBox = document.getElementById("messages");
      if (msgBox) msgBox.innerHTML = '<div class="small">No active chat session. Click the New Chat icon to start a chat.</div>';
      saveState();
      return;
    }

    if (wasActive) {
      const fallback = state.session.chats[Math.max(0, idx - 1)];
      window.switchToChatSession(fallback.id);
    } else {
      saveState();
    }
  };

  function syncTopLeftChatTitle(active) {
    const hdr = document.getElementById("active-chat-header-title");
    if (!hdr) return;
    hdr.textContent = active ? (active.title || "Chat") : "No Active Chat";
  }

  function renderChatsMenu() {
    const active = ensureMultiChatStore();
    syncTopLeftChatTitle(active);
    const menuEl = document.getElementById("chat-sessions-menu");
    if (!menuEl) return;
    if (!Array.isArray(state.session.chats) || state.session.chats.length === 0) {
      menuEl.innerHTML = '<div class="small">No chats remaining.</div>';
      const msgBox = document.getElementById("messages");
      if (msgBox) msgBox.innerHTML = '<div class="small">No active chat session. Click the New Chat icon to start a chat.</div>';
      return;
    }

    menuEl.innerHTML = state.session.chats.map((c) => {
      const isCur = c.id === active.id;
      const msgCount = Array.isArray(c.history?.messages) ? c.history.messages.length : 0;
      const modelLabel = c.provider?.model || "default model";
      const tempLabel = c.sampling?.temperature !== undefined ? ("t=" + c.sampling.temperature) : "";
      return (
        '<div class="skill-item ' + (isCur ? "in-use" : "") + '" style="padding:8px 10px;">' +
        '<div class="row" style="justify-content:space-between;align-items:center;gap:6px;">' +
        '<button type="button" class="' + (isCur ? "primary" : "") + '" style="flex:1;text-align:left;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;" onclick="switchToChatSession(\'' + escapeHtml(c.id) + '\')">' +
        escapeHtml(c.title) +
        '</button>' +
        '<button type="button" title="Rename chat" aria-label="Rename chat" style="padding:4px 7px;" onclick="renameChatSession(\'' + escapeHtml(c.id) + '\')">✎</button>' +
        '<button type="button" class="danger" title="Delete chat" aria-label="Delete chat" style="padding:4px 7px;" onclick="deleteChatSession(\'' + escapeHtml(c.id) + '\')">✕</button>' +
        '</div>' +
        '<div class="small mono" style="font-size:11px;opacity:0.85;">' + escapeHtml(modelLabel) + (tempLabel ? (" · " + escapeHtml(tempLabel)) : "") + ' · ' + msgCount + ' msg(s)</div>' +
        '</div>'
      );
    }).join("");
  }

  const ICONS = {
    copy: '<svg xmlns="http://www.w3.org/2000/svg" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="9" y="9" width="13" height="13" rx="2" ry="2"></rect><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"></path></svg>',
    copied: '<svg xmlns="http://www.w3.org/2000/svg" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="20 6 9 17 4 12"></polyline></svg>',
    failed: '<svg xmlns="http://www.w3.org/2000/svg" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><line x1="18" y1="6" x2="6" y2="18"></line><line x1="6" y1="6" x2="18" y2="18"></line></svg>',
    edit: '<svg xmlns="http://www.w3.org/2000/svg" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 20h9"></path><path d="M16.5 3.5a2.121 2.121 0 0 1 3 3L7 19l-4 1 1-4L16.5 3.5z"></path></svg>',
    resend: '<svg xmlns="http://www.w3.org/2000/svg" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="23 4 23 10 17 10"></polyline><polyline points="1 20 1 14 7 14"></polyline><path d="M3.51 9a9 9 0 0 1 14.85-3.36L23 10M1 14l4.64 4.36A9 9 0 0 0 20.49 15"></path></svg>',
    cont: '<svg xmlns="http://www.w3.org/2000/svg" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="5 4 15 12 5 20 5 4"></polygon><line x1="19" y1="5" x2="19" y2="19"></line></svg>',
    next: '<svg xmlns="http://www.w3.org/2000/svg" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><line x1="5" y1="12" x2="19" y2="12"></line><polyline points="12 5 19 12 12 19"></polyline></svg>',
    del: '<svg xmlns="http://www.w3.org/2000/svg" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="3 6 5 6 21 6"></polyline><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6m3 0V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"></path><line x1="10" y1="11" x2="10" y2="17"></line><line x1="14" y1="11" x2="14" y2="17"></line></svg>'
  };

  if (!document.getElementById("ss-msg-controls-style")) {
    const st = document.createElement("style");
    st.id = "ss-msg-controls-style";
    st.textContent = `
      .ss-msg-action-bar {
        float: right !important;
        display: inline-flex !important;
        align-items: center !important;
        gap: 6px !important;
        margin-left: 8px !important;
      }
      button.ss-icon-btn {
        position: relative !important;
        display: inline-flex !important;
        align-items: center !important;
        justify-content: center !important;
        width: 28px !important;
        height: 28px !important;
        min-width: 28px !important;
        padding: 0 !important;
        line-height: 1 !important;
        border-radius: 6px !important;
        cursor: pointer !important;
      }
      button.ss-act-copy { background-color: #eab308 !important; border-color: #ca8a04 !important; color: #111827 !important; }
      button.ss-act-edit { background-color: #2563eb !important; border-color: #1d4ed8 !important; color: #ffffff !important; }
      button.ss-act-resend { background-color: #0d9488 !important; border-color: #0f766e !important; color: #ffffff !important; }
      button.ss-act-cont { background-color: #7c3aed !important; border-color: #6d28d9 !important; color: #ffffff !important; }
      button.ss-act-next { background-color: #0284c7 !important; border-color: #0369a1 !important; color: #ffffff !important; }
      button.ss-act-del { background-color: #dc2626 !important; border-color: #b91c1c !important; color: #ffffff !important; }
      button.ss-btn-affirmative, input[type="button"].ss-btn-affirmative, input[type="submit"].ss-btn-affirmative {
        background-color: #16a34a !important; border-color: #15803d !important; color: #ffffff !important;
      }
      button.ss-btn-dismissive, input[type="button"].ss-btn-dismissive, input[type="submit"].ss-btn-dismissive {
        background-color: #dc2626 !important; border-color: #b91c1c !important; color: #ffffff !important;
      }
      .ss-inline-editor { margin-top: 8px; display: flex; flex-direction: column; gap: 6px; }
      .ss-inline-editor textarea {
        width: 100%; min-height: 72px; resize: vertical; padding: 8px;
        border-radius: 6px; border: 1px solid #4b5563; background: rgba(15, 23, 42, 0.85);
        color: inherit; font-family: inherit; font-size: 0.92rem;
      }
      .ss-inline-editor-actions { display: flex; gap: 8px; justify-content: flex-end; }
    `;
    (document.head || document.documentElement).appendChild(st);
  }

  function setBtnIcon(btn, svg, label) {
    if (!btn) return;
    btn.setAttribute("aria-label", label);
    btn.setAttribute("title", label);
    btn.setAttribute("alt", label);
    btn.innerHTML = svg + '<span style="position:absolute;width:1px;height:1px;padding:0;margin:-1px;overflow:hidden;clip:rect(0,0,0,0);white-space:nowrap;border:0;">' + escapeHtml(label) + '</span>';
  }

  function unpackTextAndThinking(rawContent, reasoningField) {
    const thoughts = [];
    const pushThought = (v) => {
      if (!v) return;
      if (Array.isArray(v)) { v.forEach(pushThought); return; }
      if (typeof v === "object") {
        if (typeof v.text === "string") pushThought(v.text);
        else if (typeof v.content === "string") pushThought(v.content);
        return;
      }
      const s = String(v).trim();
      if (s && !thoughts.includes(s)) thoughts.push(s);
    };

    pushThought(reasoningField);

    let visible = "";
    if (Array.isArray(rawContent)) {
      const pieces = [];
      for (const part of rawContent) {
        if (typeof part === "string") pieces.push(part);
        else if (part && typeof part === "object") {
          const t = String(part.type || "").toLowerCase();
          if (t.includes("reason") || t.includes("think")) pushThought(part.text ?? part.reasoning ?? part.content ?? "");
          else if (typeof part.text === "string") pieces.push(part.text);
          else if (typeof part.content === "string") pieces.push(part.content);
        }
      }
      visible = pieces.join("\n");
    } else {
      visible = String(rawContent ?? "");
    }

    visible = visible.replace(/<(?:thinking|think|cot|reasoning)[^>]*>([\s\S]*?)<\/(?:thinking|think|cot|reasoning)>/gi, (_, inner) => {
      pushThought(inner);
      return "";
    });
    visible = visible.replace(/<\s*[|｜]\s*(?:begin_of_sentence|end_of_sentence|begin▁of▁sentence|end▁of▁sentence|eos_token|bos_token|pad_token|im_start|im_end|tool_call_begin|tool_call_end|tool_calls_begin|tool_calls_end|tool_response_begin|tool_response_end)\s*[|｜]\s*>/gi, "");

    return {
      visible: visible.replace(/^\s*\n+/, ""),
      thinking: thoughts.join("\n\n---\n\n")
    };
  }

  function getMsgIdx(card) {
    const msgs = Array.isArray(state?.session?.history?.messages) ? state.session.history.messages : [];
    if (!card || msgs.length === 0) return -1;
    const attr = card.getAttribute("data-msg-index");
    if (attr !== null && attr !== "" && !Number.isNaN(Number(attr))) {
      const n = Number(attr);
      if (n >= 0 && n < msgs.length) return n;
    }
    const root = document.getElementById("messages");
    if (!root) return -1;
    const cards = Array.from(root.querySelectorAll(":scope > .msg"));
    const pos = cards.indexOf(card);
    return (pos >= 0 && pos < msgs.length) ? pos : -1;
  }

  function getProviderAuth() {
    ensureMultiChatStore();
    const prov = state?.session?.provider || state?.configLua?.parsed?.provider || {};
    const samp = state?.session?.sampling || state?.configLua?.parsed?.sampling || {};
    const baseUrl = String(prov.url || "").trim();
    const token = String(prov.token || prov.api_key || prov.key || "").trim();
    const model = prov.model || "gpt-4o-mini";
    const headers = { "Content-Type": "application/json" };
    if (token) headers["Authorization"] = "Bearer " + token;
    return { baseUrl, model, samp, headers };
  }

  function chatEndpointFromBase(baseUrl) {
    if (!baseUrl) return "/v1/chat/completions";
    const clean = baseUrl.replace(/\/+$/, "");
    return /\/chat\/completions$/i.test(clean) ? clean : clean + "/chat/completions";
  }

  function completionsEndpointFromBase(baseUrl) {
    if (!baseUrl) return "/v1/completions";
    const clean = baseUrl.replace(/\/+$/, "");
    if (/\/completions$/i.test(clean) && !/\/chat\/completions$/i.test(clean)) return clean;
    if (/\/chat\/completions$/i.test(clean)) return clean.replace(/\/chat\/completions$/i, "/completions");
    return clean + "/completions";
  }

  async function postChatMessages(msgsSlice) {
    const { baseUrl, model, samp, headers } = getProviderAuth();
    const url = chatEndpointFromBase(baseUrl);
    const messages = [];
    const sys = typeof buildEffectiveSystemMessage === "function" ? buildEffectiveSystemMessage() : "";
    if (sys && sys.trim()) messages.push({ role: "system", content: sys.trim() });
    for (const m of msgsSlice) {
      if (!m || !m.role) continue;
      messages.push({ role: String(m.role), content: typeof m.content === "string" ? m.content : String(m.content ?? "") });
    }
    const body = { model, messages, stream: false };
    if (samp.temperature !== undefined) body.temperature = samp.temperature;
    if (samp.top_p !== undefined) body.top_p = samp.top_p;
    if (samp.max_tokens !== undefined) body.max_tokens = samp.max_tokens;
    if (samp.presence_penalty !== undefined) body.presence_penalty = samp.presence_penalty;
    if (samp.frequency_penalty !== undefined) body.frequency_penalty = samp.frequency_penalty;

    const r = await fetch(url, { method: "POST", headers, body: JSON.stringify(body) });
    if (!r.ok) {
      const t = await r.text().catch(() => "");
      throw new Error("HTTP " + r.status + (t ? ": " + t.slice(0, 250) : ""));
    }
    const data = await r.json();
    const mObj = data?.choices?.[0]?.message || {};
    return unpackTextAndThinking(
      mObj.content ?? data?.message?.content ?? data?.response ?? "",
      mObj.reasoning_content ?? mObj.reasoning ?? data?.reasoning_content ?? ""
    );
  }

  async function doContinueMessage(idx, btn) {
    ensureMultiChatStore();
    const msgs = state.session.history.messages;
    const statusEl = document.getElementById("chat-status");
    const { baseUrl, model, samp, headers } = getProviderAuth();
    const url = completionsEndpointFromBase(baseUrl);

    const lines = [];
    const sys = typeof buildEffectiveSystemMessage === "function" ? buildEffectiveSystemMessage() : "";
    if (sys && sys.trim()) lines.push("System: " + sys.trim());
    for (const m of msgs.slice(0, idx + 1)) {
      lines.push(String(m.role || "user").toUpperCase() + ": " + String(m.content ?? ""));
    }

    const body = { model, prompt: lines.join("\n\n"), stream: false };
    if (samp.temperature !== undefined) body.temperature = samp.temperature;
    if (samp.top_p !== undefined) body.top_p = samp.top_p;
    if (samp.max_tokens !== undefined) body.max_tokens = samp.max_tokens;

    const orig = String(msgs[idx].content ?? "");
    if (statusEl) statusEl.textContent = "Continuing msg #" + idx + " via /completions...";
    if (btn) btn.dataset.busy = "1";
    try {
      const r = await fetch(url, { method: "POST", headers, body: JSON.stringify(body) });
      if (!r.ok) {
        const t = await r.text().catch(() => "");
        throw new Error("HTTP " + r.status + (t ? ": " + t.slice(0, 250) : ""));
      }
      const data = await r.json();
      const raw = data?.choices?.[0]?.text ?? data?.choices?.[0]?.message?.content ?? data?.text ?? data?.response ?? "";
      const unpacked = unpackTextAndThinking(raw, data?.choices?.[0]?.reasoning_content || "");
      msgs[idx].content = orig + unpacked.visible;
      if (unpacked.thinking) {
        msgs[idx]._debugMeta = Object.assign(
          { thinking: "", toolCalls: [], logs: [], hasError: false },
          msgs[idx]._debugMeta || {},
          { thinking: [msgs[idx]._debugMeta?.thinking, unpacked.thinking].filter(Boolean).join("\n\n---\n\n") }
        );
      }
      saveState();
      if (statusEl) statusEl.textContent = "Ready";
    } catch (err) {
      msgs[idx].content = orig + "\n\n**Continue error:** " + (err?.message || String(err));
      saveState();
      if (statusEl) statusEl.textContent = "Error";
    } finally {
      if (btn) btn.dataset.busy = "0";
    }
  }

  async function doNextMessage(idx, btn) {
    ensureMultiChatStore();
    const msgs = state.session.history.messages;
    const statusEl = document.getElementById("chat-status");
    const slice = msgs.slice(0, idx + 1).map((m) => ({ role: m.role, content: m.content }));
    slice.push({ role: "user", content: "Write the next message in this conversation now." });

    const insertAt = idx + 1;
    msgs.splice(insertAt, 0, {
      role: "assistant",
      content: "Writing next message...",
      timestamp: new Date().toISOString(),
      _debugMeta: { thinking: "", toolCalls: [], logs: [], hasError: false }
    });
    saveState();
    if (statusEl) statusEl.textContent = "Generating next message...";
    if (btn) btn.dataset.busy = "1";
    try {
      const unpacked = await postChatMessages(slice);
      if (msgs[insertAt]) {
        msgs[insertAt].content = unpacked.visible;
        msgs[insertAt]._debugMeta = { thinking: unpacked.thinking, toolCalls: [], logs: [], hasError: false };
      }
      saveState();
      if (statusEl) statusEl.textContent = "Ready";
    } catch (err) {
      if (msgs[insertAt]) {
        msgs[insertAt].content = "**Next error:** " + (err?.message || String(err));
        msgs[insertAt]._debugMeta = { thinking: "", toolCalls: [], logs: [String(err)], hasError: true };
      }
      saveState();
      if (statusEl) statusEl.textContent = "Error";
    } finally {
      if (btn) btn.dataset.busy = "0";
    }
  }

  async function doUserResend(idx, btn) {
    ensureMultiChatStore();
    const msgs = state.session.history.messages;
    const statusEl = document.getElementById("chat-status");
    const slice = msgs.slice(0, idx + 1).map((m) => ({ role: m.role, content: m.content }));
    const insertAt = idx + 1;
    msgs.splice(insertAt, 0, {
      role: "assistant",
      content: "Re-sending from this message...",
      timestamp: new Date().toISOString(),
      _debugMeta: { thinking: "", toolCalls: [], logs: [], hasError: false }
    });
    saveState();
    if (statusEl) statusEl.textContent = "Re-sending from msg #" + idx + "...";
    if (btn) btn.dataset.busy = "1";
    try {
      const unpacked = await postChatMessages(slice);
      if (msgs[insertAt]) {
        msgs[insertAt].content = unpacked.visible;
        msgs[insertAt]._debugMeta = { thinking: unpacked.thinking, toolCalls: [], logs: [], hasError: false };
      }
      saveState();
      if (statusEl) statusEl.textContent = "Ready";
    } catch (err) {
      if (msgs[insertAt]) {
        msgs[insertAt].content = "**Re-send error:** " + (err?.message || String(err));
        msgs[insertAt]._debugMeta = { thinking: "", toolCalls: [], logs: [String(err)], hasError: true };
      }
      saveState();
      if (statusEl) statusEl.textContent = "Error";
    } finally {
      if (btn) btn.dataset.busy = "0";
    }
  }

  async function doAssistantRerun(idx, btn) {
    ensureMultiChatStore();
    const msgs = state.session.history.messages;
    const statusEl = document.getElementById("chat-status");
    const slice = msgs.slice(0, idx).map((m) => ({ role: m.role, content: m.content }));
    const prev = msgs[idx]?.content ?? "";
    msgs[idx].content = "Re-running response in current context...";
    saveState();
    if (statusEl) statusEl.textContent = "Re-running msg #" + idx + "...";
    if (btn) btn.dataset.busy = "1";
    try {
      const unpacked = await postChatMessages(slice);
      if (msgs[idx]) {
        msgs[idx].content = unpacked.visible;
        msgs[idx]._debugMeta = { thinking: unpacked.thinking, toolCalls: [], logs: [], hasError: false };
      }
      saveState();
      if (statusEl) statusEl.textContent = "Ready";
    } catch (err) {
      if (msgs[idx]) {
        msgs[idx].content = "**Re-run error:** " + (err?.message || String(err)) + (prev ? "\n\n" + prev : "");
        msgs[idx]._debugMeta = { thinking: "", toolCalls: [], logs: [String(err)], hasError: true };
      }
      saveState();
      if (statusEl) statusEl.textContent = "Error";
    } finally {
      if (btn) btn.dataset.busy = "0";
    }
  }

  function openInlineEditor(card, idx) {
    if (!card || card.querySelector(":scope > .ss-inline-editor")) return;
    const msgs = state.session.history.messages;
    const initVal = (idx >= 0 && msgs[idx]) ? String(msgs[idx].content ?? "") : "";

    const box = document.createElement("div");
    box.className = "ss-inline-editor";
    const ta = document.createElement("textarea");
    ta.value = initVal;

    const row = document.createElement("div");
    row.className = "ss-inline-editor-actions";

    const cancelBtn = document.createElement("button");
    cancelBtn.type = "button";
    cancelBtn.textContent = "Cancel";
    cancelBtn.className = "ss-btn-dismissive";
    cancelBtn.addEventListener("click", (e) => { e.preventDefault(); e.stopPropagation(); box.remove(); });

    const saveBtn = document.createElement("button");
    saveBtn.type = "button";
    saveBtn.textContent = "Save";
    saveBtn.className = "ss-btn-affirmative";
    saveBtn.addEventListener("click", (e) => {
      e.preventDefault();
      e.stopPropagation();
      if (idx >= 0 && msgs[idx]) {
        msgs[idx].content = ta.value;
        saveState();
      } else {
        box.remove();
      }
    });

    row.appendChild(cancelBtn);
    row.appendChild(saveBtn);
    box.appendChild(ta);
    box.appendChild(row);
    card.appendChild(box);
    ta.focus();
  }

  function decorateAll() {
    ensureMultiChatStore();
    syncActiveChatSnapshot();
    renderChatsMenu();

    const root = document.getElementById("messages");
    if (root) {
      const cards = Array.from(root.querySelectorAll(":scope > .msg"));
      cards.forEach((card, idx) => {
        card.setAttribute("data-msg-index", String(idx));
        const isUser = card.classList.contains("user");
        let bar = card.querySelector(":scope > .ss-msg-action-bar");
        if (!bar) {
          bar = document.createElement("div");
          bar.className = "ss-msg-action-bar";

          const copyBtn = document.createElement("button");
          copyBtn.type = "button";
          copyBtn.className = "ss-icon-btn ss-act-copy";
          setBtnIcon(copyBtn, ICONS.copy, "Copy message");
          copyBtn.addEventListener("click", async (e) => {
            e.preventDefault(); e.stopPropagation();
            const txt = String(state.session.history.messages[idx]?.content ?? "");
            let ok = false;
            try { await navigator.clipboard.writeText(txt); ok = true; } catch (_) { ok = false; }
            setBtnIcon(copyBtn, ok ? ICONS.copied : ICONS.failed, ok ? "Copied message" : "Copy failed");
            setTimeout(() => setBtnIcon(copyBtn, ICONS.copy, "Copy message"), 1200);
          });

          const editBtn = document.createElement("button");
          editBtn.type = "button";
          editBtn.className = "ss-icon-btn ss-act-edit";
          setBtnIcon(editBtn, ICONS.edit, "Edit message");
          editBtn.addEventListener("click", (e) => {
            e.preventDefault(); e.stopPropagation();
            openInlineEditor(card, getMsgIdx(card));
          });

          const resendBtn = document.createElement("button");
          resendBtn.type = "button";
          resendBtn.className = "ss-icon-btn ss-act-resend";
          setBtnIcon(resendBtn, ICONS.resend, isUser ? "Re-send from this message" : "Re-run this response in current context");
          resendBtn.addEventListener("click", (e) => {
            e.preventDefault(); e.stopPropagation();
            if (resendBtn.dataset.busy === "1") return;
            const i = getMsgIdx(card);
            if (i < 0) return;
            if (isUser) doUserResend(i, resendBtn);
            else doAssistantRerun(i, resendBtn);
          });

          const contBtn = document.createElement("button");
          contBtn.type = "button";
          contBtn.className = "ss-icon-btn ss-act-cont";
          setBtnIcon(contBtn, ICONS.cont, "Continue current message");
          contBtn.addEventListener("click", (e) => {
            e.preventDefault(); e.stopPropagation();
            if (contBtn.dataset.busy === "1") return;
            const i = getMsgIdx(card);
            if (i >= 0) doContinueMessage(i, contBtn);
          });

          const nextBtn = document.createElement("button");
          nextBtn.type = "button";
          nextBtn.className = "ss-icon-btn ss-act-next";
          setBtnIcon(nextBtn, ICONS.next, "Write next message");
          nextBtn.addEventListener("click", (e) => {
            e.preventDefault(); e.stopPropagation();
            if (nextBtn.dataset.busy === "1") return;
            const i = getMsgIdx(card);
            if (i >= 0) doNextMessage(i, nextBtn);
          });

          const delBtn = document.createElement("button");
          delBtn.type = "button";
          delBtn.className = "ss-icon-btn ss-act-del";
          setBtnIcon(delBtn, ICONS.del, "Delete message");
          delBtn.addEventListener("click", (e) => {
            e.preventDefault(); e.stopPropagation();
            const i = getMsgIdx(card);
            if (i >= 0) {
              state.session.history.messages.splice(i, 1);
              saveState();
            }
          });

          bar.append(copyBtn, editBtn, resendBtn, contBtn, nextBtn, delBtn);
          card.prepend(bar);
        }
      });
    }

    document.querySelectorAll("button, input[type='button'], input[type='submit']").forEach((el) => {
      if (el.classList.contains("ss-icon-btn")) return;
      const lbl = (el.getAttribute("aria-label") || el.value || el.textContent || "").trim().toLowerCase();
      const aff = /\b(save|yes)\b/i.test(lbl);
      const dis = /\b(cancel|quit|no)\b/i.test(lbl);
      el.classList.toggle("ss-btn-affirmative", aff && !dis);
      el.classList.toggle("ss-btn-dismissive", dis);
    });
  }

  const origRender = typeof renderAll === "function" ? renderAll : null;
  if (origRender) {
    renderAll = function () {
      origRender();
      decorateAll();
    };
  }
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", decorateAll);
  } else {
    decorateAll();
  }

  async function autoGenerateTitleForChat(chatId, firstUserText) {
    ensureMultiChatStore();
    const chat = state.session.chats.find(c => c.id === chatId);
    if (!chat || chat.autoTitled || chat.titleLocked) return;

    const cleanPrompt = String(firstUserText || "").trim();
    if (!cleanPrompt) return;

    // Mark in-flight immediately so only a single request is ever fired for this chat
    chat.autoTitled = true;

    const prov = chat.provider || state?.session?.provider || {};
    const baseUrl = String(prov.url || "").trim();
    const token = String(prov.token || prov.api_key || prov.key || "").trim();
    const model = prov.model || "gpt-4o-mini";
    if (!baseUrl) return;

    const url = chatEndpointFromBase(baseUrl);
    const headers = { "Content-Type": "application/json" };
    if (token) headers["Authorization"] = "Bearer " + token;

    try {
      const resp = await fetch(url, {
        method: "POST",
        headers,
        body: JSON.stringify({
          model,
          stream: false,
          temperature: 0.3,
          max_tokens: 24,
          messages: [
            {
              role: "system",
              content: "Generate a concise, descriptive 2 to 5 word title for this chat based on the user's first message. Reply with ONLY the plain title—no quotes, no markdown, no punctuation at the end."
            },
            {
              role: "user",
              content: cleanPrompt.slice(0, 600)
            }
          ]
        })
      });
      if (!resp.ok) return;
      const data = await resp.json();
      const rawReply = data?.choices?.[0]?.message?.content ?? data?.message?.content ?? "";
      const unpacked = unpackTextAndThinking(rawReply, "");
      let title = String(unpacked.visible || "")
        .split(/\r?\n/)[0]
        .replace(/^["'`#*:\-\s]+|["'`#*:\-.\s]+$/g, "")
        .trim();

      if (title && !chat.titleLocked) {
        if (title.length > 48) title = title.slice(0, 48).trim();
        chat.title = title;
        saveState();
      }
    } catch (_) {}
  }

  if (typeof sendChat === "function" && !window.__ssAutoTitleWrappedSendChat) {
    window.__ssAutoTitleWrappedSendChat = true;
    const __origSendChat = sendChat;
    sendChat = async function wrappedSendChatForAutoTitle() {
      const activeBefore = ensureMultiChatStore();
      const inputEl = document.getElementById("chat-input");
      const firstMsgText = inputEl ? inputEl.value.trim() : "";
      const existingUserMsgs = (activeBefore?.history?.messages || []).filter(m => m && m.role === "user");
      const shouldAutoTitle = Boolean(
        activeBefore &&
        firstMsgText &&
        existingUserMsgs.length === 0 &&
        !activeBefore.autoTitled &&
        !activeBefore.titleLocked &&
        /^Chat\s*\d*$/i.test(String(activeBefore.title || "").trim())
      );

      if (shouldAutoTitle) {
        autoGenerateTitleForChat(activeBefore.id, firstMsgText);
      }
      return __origSendChat.apply(this, arguments);
    };
  }

})();


const SIDEBAR_COLLAPSED_KEY = "ss_left_sidebar_collapsed_v1";

function applyLeftSidebarState(collapsed) {
  const isCollapsed = Boolean(collapsed);
  const mainEl = document.querySelector("main");
  const btnEl = document.getElementById("toggle-sidebar-btn");
  if (mainEl) {
    mainEl.classList.toggle("sidebar-collapsed", isCollapsed);
  }
  if (btnEl) {
    const label = isCollapsed ? "Show left panel" : "Hide left panel";
    btnEl.setAttribute("aria-label", label);
    btnEl.setAttribute("title", label);
    btnEl.setAttribute("aria-expanded", String(!isCollapsed));
  }
  if (typeof syncChatInputSvgOutline === "function") {
    requestAnimationFrame(syncChatInputSvgOutline);
  }
}

window.toggleLeftSidebar = function toggleLeftSidebar() {
  const mainEl = document.querySelector("main");
  const next = !(mainEl && mainEl.classList.contains("sidebar-collapsed"));
  try {
    localStorage.setItem(SIDEBAR_COLLAPSED_KEY, next ? "1" : "0");
  } catch (_) {}
  applyLeftSidebarState(next);
};

if (typeof window !== "undefined") {
  let savedCollapsed = false;
  try {
    savedCollapsed = localStorage.getItem(SIDEBAR_COLLAPSED_KEY) === "1";
  } catch (_) {}
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", () => applyLeftSidebarState(savedCollapsed));
  } else {
    applyLeftSidebarState(savedCollapsed);
  }
}
