const LOCAL_ORIGIN = "http://127.0.0.1:8766";
const AWS_ORIGIN = "http://localhost:8766";
const LOCAL_API = "http://127.0.0.1:8765";
const SESSION_KEY = "moto-viewer-pkce";
const ROUTE = "/api/test-contacts";
const EXECUTE_API = /^https:\/\/[a-z0-9]+\.execute-api\.[a-z0-9-]+\.amazonaws\.com$/;
const COGNITO = /^https:\/\/[a-z0-9-]+\.auth\.[a-z0-9-]+\.amazoncognito\.com$/;

export function validateConfig(config, origin) {
  if (!config || typeof config !== "object") throw Error("Invalid viewer origin.");
  if (config.mode === "local" && origin === LOCAL_ORIGIN && config.api === LOCAL_API) return config;
  if (config.mode === "aws" && origin === AWS_ORIGIN && EXECUTE_API.test(config.api) && COGNITO.test(config.cognito) &&
      typeof config.clientId === "string" && /^[a-z0-9]{10,64}$/.test(config.clientId)) return config;
  throw Error("Invalid viewer configuration.");
}

export function drawRows(tbody, doc, contacts) {
  tbody.replaceChildren();
  if (!Array.isArray(contacts) || contacts.length > 100) throw Error("Unexpected records.");
  for (const item of contacts) {
    if (!item || typeof item !== "object") throw Error("Unexpected record.");
    const columns = ["name", "phone", "email", "createdAt"].map(field => item[field]);
    if (columns.some(value => typeof value !== "string" || value.length > 256)) throw Error("Unexpected record.");
    const tr = doc.createElement("tr");
    for (const value of columns) {
      const td = doc.createElement("td");
      td.textContent = value;
      tr.append(td);
    }
    tbody.append(tr);
  }
}

export async function loadContacts(config, accessToken, fetchFn = globalThis.fetch) {
  if (typeof accessToken !== "string" || !accessToken || accessToken.length > 8192) throw Error("Sign in first.");
  const response = await fetchFn(config.api + ROUTE, {
    method: "GET", headers: {Authorization: "Bearer " + accessToken}, credentials: "omit",
    cache: "no-store", redirect: "error", signal: AbortSignal.timeout(12000),
  });
  if (response.status === 401 || response.status === 403) return {denied: true};
  if (!response.ok) throw Error("Fetch failed.");
  const data = await response.json();
  if (!Array.isArray(data.contacts)) throw Error("Unexpected data.");
  return {contacts: data.contacts};
}

function base64url(bytes) {
  return btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export async function pkce(cryptoApi = crypto) {
  const verifier = base64url(cryptoApi.getRandomValues(new Uint8Array(32)));
  const state = base64url(cryptoApi.getRandomValues(new Uint8Array(32)));
  const challenge = base64url(await cryptoApi.subtle.digest("SHA-256", new TextEncoder().encode(verifier)));
  return {state, verifier, challenge};
}

function hostedURL(origin, path, query) {
  const url = new URL(path, origin);
  url.search = new URLSearchParams(query);
  return url.toString();
}

async function start(doc, win) {
  const login = doc.getElementById("login"), logout = doc.getElementById("logout");
  const reload = doc.getElementById("reload"), table = doc.getElementById("table");
  const status = doc.getElementById("status"), rows = doc.getElementById("rows");
  function clear(message) {
    rows.replaceChildren();
    table.hidden = true;
    status.textContent = message;
  }
  let config;
  let token;
  let refreshGeneration = 0;
  await (async () => {
    const response = await fetch("/config.json", {credentials: "omit", cache: "no-store", redirect: "error"});
    if (!response.ok) throw Error("Config not available.");
    config = validateConfig(await response.json(), win.location.origin);
  })().catch(() => clear("Viewer configuration is unavailable."));
  if (!config) return;
  const callback = AWS_ORIGIN + "/";
  const params = new URL(win.location.href).searchParams;
  if (params.has("code") || params.has("error") || params.has("state")) {
    // Never retain the authorization code in history; the server doesn't log request paths.
    win.history.replaceState(null, "", "/");
    const pending = win.sessionStorage.getItem(SESSION_KEY);
    win.sessionStorage.removeItem(SESSION_KEY);
    try {
      const entry = pending ? JSON.parse(pending) : {};
      if (config.mode !== "aws" || params.has("error") || params.getAll("code").length !== 1 ||
          !entry.state || params.getAll("state").length !== 1 || params.get("state") !== entry.state ||
          !Number.isFinite(entry.created) || Date.now() - entry.created > 300000 || Date.now() < entry.created ||
          typeof entry.verifier !== "string" || !/^[A-Za-z0-9_-]{43}$/.test(entry.verifier)) throw Error("Callback rejected.");
      const res = await fetch(config.cognito + "/oauth2/token", {
        method: "POST", credentials: "omit", cache: "no-store", redirect: "error", signal: AbortSignal.timeout(12000),
        headers: {"Content-Type": "application/x-www-form-urlencoded"},
        body: new URLSearchParams({grant_type: "authorization_code", client_id: config.clientId,
          code: params.get("code"), redirect_uri: callback, code_verifier: entry.verifier})
      });
      if (!res.ok) throw Error("Exchange failed.");
      const result = await res.json();
      if (typeof result.access_token !== "string" || !result.access_token || result.access_token.length > 8192 ||
          String(result.token_type).toLowerCase() !== "bearer") throw Error("Invalid token.");
      token = result.access_token; // In memory only. No refresh token is retained.
    } catch {
      clear("Sign-in did not complete. Start a new sign-in to try again.");
    }
  }
  if (config.mode === "local") {
    login.textContent = "Load local fictional records";
    logout.textContent = "Clear records";
  }
  async function refresh() {
    if (!token) return;
    const generation = ++refreshGeneration;
    clear("Loading fictional test contacts…");
    reload.disabled = true;
    try {
      const result = await loadContacts(config, token);
      if (generation !== refreshGeneration) return;
      if (result.denied) {
        token = undefined;
        login.hidden = false;
        reload.hidden = true;
        logout.hidden = true;
        clear("Access denied. Sign in as a test-contact reader.");
        return;
      }
      drawRows(rows, doc, result.contacts);
      table.hidden = result.contacts.length === 0;
      status.textContent = result.contacts.length ? `${result.contacts.length} fictional record(s) loaded.` : "No fictional test contacts yet.";
    } catch {
      if (generation === refreshGeneration) clear("Contacts could not be loaded. Try refreshing.");
    } finally {
      if (generation === refreshGeneration) reload.disabled = false;
    }
  }
  login.addEventListener("click", async () => {
    try {
      if (config.mode === "local") {
        if (typeof config.fixtureToken !== "string" || !config.fixtureToken) throw Error("Missing local token.");
        token = config.fixtureToken; login.hidden = true; reload.hidden = false; logout.hidden = false;
        await refresh();
        return;
      }
      const pair = await pkce();
      win.sessionStorage.setItem(SESSION_KEY, JSON.stringify({state: pair.state, verifier: pair.verifier, created: Date.now()}));
      win.location.assign(hostedURL(config.cognito, "/oauth2/authorize", {
        client_id: config.clientId, response_type: "code", scope: "openid", redirect_uri: callback,
        state: pair.state, code_challenge: pair.challenge, code_challenge_method: "S256", prompt: "login"
      }));
    } catch {
      clear("Could not start sign-in.");
    }
  });
  reload.addEventListener("click", refresh);
  logout.addEventListener("click", () => {
    refreshGeneration++;
    token = undefined;
    win.sessionStorage.removeItem(SESSION_KEY);
    login.hidden = false; reload.hidden = true; logout.hidden = true;
    clear("Signed out. No records loaded.");
    if (config.mode === "aws") win.location.assign(hostedURL(config.cognito, "/logout", {client_id: config.clientId, logout_uri: callback}));
  });
  login.hidden = Boolean(token);
  logout.hidden = !token;
  reload.hidden = !token;
  if (token) await refresh();
}
if (typeof document !== "undefined") start(document, window).catch(() => {
  const status = document.getElementById("status");
  if (status) status.textContent = "Viewer could not start.";
});
