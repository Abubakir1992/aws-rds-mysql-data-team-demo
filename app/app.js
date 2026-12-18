"use strict";
const statusLine = document.getElementById("status");
const intake = document.getElementById("intake");
async function api(path, options) {
  const result = await fetch(path, { cache: "no-store", ...options });
  const data = await result.json();
  if (!result.ok) throw new Error(data.error || data.message || "The request could not be completed.");
  return data;
}
if (intake) {
  intake.addEventListener("submit", async event => {
    event.preventDefault();
    const button = intake.querySelector("button");
    button.disabled = true;
    try {
      await api("/api/leads", { method:"POST", headers:{"Content-Type":"application/json"}, body:JSON.stringify(Object.fromEntries(new FormData(intake))) });
      intake.reset(); statusLine.textContent = "Submission saved.";
    } catch (e) { statusLine.textContent = e.message; }
    finally { button.disabled = false; }
  });
} else {
  const login = document.getElementById("login");
  const logout = document.getElementById("logout");
  const results = document.getElementById("results");
  const more = document.getElementById("more");
  const redirectUri = location.origin + "/data";
  const randomHex = () => [...crypto.getRandomValues(new Uint8Array(32))].map(n=>n.toString(16).padStart(2,"0")).join("");
  const url = (base, path, params) => base + path + "?" + new URLSearchParams(params);
  function append(table, values) {
    const row = table.insertRow();
    for (const v of values) row.insertCell().textContent = v == null ? "" : String(v);
  }
  async function start() {
    const config = await api("/config");
    login.hidden = false;
    login.onclick = async () => {
      const verifier = randomHex(), state = randomHex();
      const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier)));
      const challenge = btoa(String.fromCharCode(...digest)).replace(/=/g,"").replace(/\+/g,"-").replace(/\//g,"_");
      sessionStorage.setItem("pkce", JSON.stringify({verifier,state}));
      location.assign(url(config.login,"/oauth2/authorize",{client_id:config.clientId,response_type:"code",scope:"openid",redirect_uri:redirectUri,state,code_challenge_method:"S256",code_challenge:challenge}));
    };
    logout.onclick = () => {
      results.hidden = true;
      document.getElementById("leads").replaceChildren();
      sessionStorage.removeItem("pkce");
      location.assign(url(config.login,"/logout",{client_id:config.clientId,logout_uri:redirectUri}));
    };
    const qs = new URLSearchParams(location.search);
    if (!qs.has("code") && !qs.has("error")) return;
    const saved = JSON.parse(sessionStorage.getItem("pkce") || "null");
    sessionStorage.removeItem("pkce");
    history.replaceState(null, "", "/data");
    if (!qs.has("code") || !saved || saved.state !== qs.get("state")) throw new Error("Sign-in expired. Please try again.");
    const tokenResponse = await fetch(config.login + "/oauth2/token", {method:"POST",body:new URLSearchParams({grant_type:"authorization_code",client_id:config.clientId,code:qs.get("code"),redirect_uri:redirectUri,code_verifier:saved.verifier})});
    if (!tokenResponse.ok) throw new Error("Sign-in could not be completed.");
    const token = (await tokenResponse.json()).access_token;
    if (!token) throw new Error("Sign-in did not return an access token.");
    const options = {headers:{Authorization:"Bearer " + token}};
    let next = null;
    async function page() {
      more.disabled = true;
      try {
        const data = await api("/api/leads" + (next ? "?before=" + encodeURIComponent(next) : ""), options);
        for (const lead of data.leads) append(document.getElementById("leads"), [lead.created_at,lead.name,lead.phone]);
        next = data.next; more.hidden = !next;
      } finally { more.disabled = false; }
    }
    more.onclick = () => page().catch(e => statusLine.textContent = e.message);
    logout.hidden = false;
    const stats = await api("/api/analytics", options);
    document.getElementById("total").textContent = "Total submissions: " + stats.total;
    for (const day of stats.days) append(document.getElementById("daily"), [day.day,day.count]);
    await page();
    login.hidden = true;
    results.hidden = false;
  }
  start().catch(e => statusLine.textContent = e.message);
}
