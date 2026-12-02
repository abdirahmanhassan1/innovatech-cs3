// Innovatech HR portal: sign-in with Cognito (authorization code + PKCE) and calls to the HR API.
// The ID token is kept in sessionStorage only, so it is gone when the browser tab is closed.
"use strict";

const cfg = window.APP_CONFIG;
const $ = (id) => document.getElementById(id);

// ---------- Sign-in (OAuth 2.0 authorization code flow with PKCE) ----------

function base64url(bytes) {
  return btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function login() {
  const verifier = base64url(crypto.getRandomValues(new Uint8Array(32)));
  const challenge = base64url(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier)));
  const state = base64url(crypto.getRandomValues(new Uint8Array(16)));
  sessionStorage.setItem("pkce_verifier", verifier);
  sessionStorage.setItem("oauth_state", state);
  const params = new URLSearchParams({
    response_type: "code", client_id: cfg.clientId, redirect_uri: cfg.redirectUri,
    scope: "openid email profile", code_challenge_method: "S256", code_challenge: challenge, state,
  });
  location.assign(`${cfg.cognitoDomain}/oauth2/authorize?${params}`);
}

async function finishLogin(code, state) {
  if (state !== sessionStorage.getItem("oauth_state")) throw new Error("sign-in state does not match");
  const resp = await fetch(`${cfg.cognitoDomain}/oauth2/token`, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "authorization_code", client_id: cfg.clientId, code, redirect_uri: cfg.redirectUri,
      code_verifier: sessionStorage.getItem("pkce_verifier"),
    }),
  });
  if (!resp.ok) throw new Error("sign-in failed");
  sessionStorage.setItem("id_token", (await resp.json()).id_token);
  sessionStorage.removeItem("pkce_verifier");
  sessionStorage.removeItem("oauth_state");
  history.replaceState(null, "", "/");
}

function token() {
  const t = sessionStorage.getItem("id_token");
  if (!t) return null;
  const claims = JSON.parse(atob(t.split(".")[1].replace(/-/g, "+").replace(/_/g, "/")));
  return claims.exp * 1000 > Date.now() + 30000 ? t : null;
}

function logout() {
  sessionStorage.clear();
  const params = new URLSearchParams({ client_id: cfg.clientId, logout_uri: cfg.redirectUri });
  location.assign(`${cfg.cognitoDomain}/logout?${params}`);
}

// ---------- API ----------

async function api(path, options = {}) {
  // The ID token is valid for 60 minutes. When it has expired, send the user to the sign-in page again
  // instead of calling the HR API without a token.
  const t = token();
  if (!t) { await login(); throw new Error("Your session has expired. Redirecting to the sign-in page."); }
  const resp = await fetch(path, {
    ...options,
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${t}`, ...(options.headers || {}) },
  });
  if (resp.status === 401) { sessionStorage.removeItem("id_token"); await login(); throw new Error("Your session has expired. Redirecting to the sign-in page."); }
  const body = resp.status === 204 ? null : await resp.json();
  if (!resp.ok) throw new Error(body && body.detail ? JSON.stringify(body.detail) : `HTTP ${resp.status}`);
  return body;
}

function show(msg, isError = false) {
  $("message").textContent = msg;
  $("message").className = isError ? "error" : "";
}

// Builds table rows with textContent only, so data from the database is never interpreted as HTML.
function row(cells) {
  const tr = document.createElement("tr");
  for (const c of cells) {
    const td = document.createElement("td");
    if (c instanceof Node) td.appendChild(c); else td.textContent = c ?? "";
    tr.appendChild(td);
  }
  return tr;
}

// Employees whose workflow was started from this page, so the message can be updated when it has finished.
const watching = new Map();
let pollTimer = null;
const PENDING = ["onboarding", "offboarding"];

async function loadEmployees(canManage) {
  const list = await api("/api/employees");
  const body = $("employee-rows");
  body.replaceChildren();
  for (const e of list) {
    let action = "";
    if (canManage && (e.status === "active" || e.status === "failed")) {
      action = document.createElement("button");
      action.textContent = "Offboard";
      action.onclick = async () => {
        if (!confirm(`Offboard ${e.name}? The account is disabled and the workplace is deleted.`)) return;
        try {
          await api(`/api/employees/${e.id}/offboard`, { method: "POST" });
          watching.set(e.id, e.name);
          show(`Offboarding started for ${e.name}.`);
        }
        catch (err) { show(err.message, true); }
        refresh(canManage);
      };
    }
    body.appendChild(row([e.id, e.name, e.email, e.department, e.role, e.status, e.workplace_instance_id, action]));
  }
  return list;
}

// Replaces the "started" message with the result once the workflow of a watched employee has finished.
function reportFinished(list) {
  const done = {
    active: (n) => [`Onboarding of ${n} finished: the account and the workplace are ready.`, false],
    offboarded: (n) => [`Offboarding of ${n} finished: the account is disabled and the workplace is removed.`, false],
    failed: (n) => [`The workflow for ${n} failed. See the audit log.`, true],
  };
  for (const [id, name] of watching) {
    const e = list.find((x) => x.id === id);
    if (e && done[e.status]) {
      show(...done[e.status](name));
      watching.delete(id);
    }
  }
}

async function loadAudit() {
  const entries = await api("/api/audit");
  const body = $("audit-rows");
  body.replaceChildren();
  for (const a of entries) body.appendChild(row([new Date(a.at).toLocaleString(), a.actor, a.action, a.employee_id]));
}

async function refresh(canManage) {
  // Employees first: loading them updates finished workflows, which adds audit entries.
  try {
    const list = await loadEmployees(canManage);
    await loadAudit();
    reportFinished(list);
    // While a workflow is still running, check again every 5 seconds.
    clearTimeout(pollTimer);
    if (list.some((e) => PENDING.includes(e.status))) pollTimer = setTimeout(() => refresh(canManage), 5000);
  } catch (err) { show(err.message, true); }
}

// ---------- Start ----------

async function start() {
  $("login").onclick = login;
  $("logout").onclick = logout;

  const params = new URLSearchParams(location.search);
  if (params.get("code")) {
    try { await finishLogin(params.get("code"), params.get("state")); }
    catch (err) { show(err.message, true); }
  }
  if (!token()) return;

  $("signed-out").hidden = true;
  $("account").hidden = false;
  const me = await api("/api/me");
  $("who").textContent = `${me.email} (${me.groups.join(", ") || "no role"})`;

  const details = $("profile-details");
  const facts = me.employee
    ? [["Name", me.employee.name], ["Department", me.employee.department], ["Role", me.employee.role], ["Status", me.employee.status]]
    : [["Email", me.email], ["Roles", me.groups.join(", ")]];
  for (const [k, v] of facts) {
    const dt = document.createElement("dt"); dt.textContent = k;
    const dd = document.createElement("dd"); dd.textContent = v;
    details.append(dt, dd);
  }
  $("profile").hidden = false;

  const isHr = me.groups.includes("hr-staff");
  const canRead = isHr || me.groups.includes("it-admin");
  if (canRead) {
    $("employees").hidden = false;
    $("audit").hidden = false;
    $("refresh").onclick = () => refresh(isHr);
    refresh(isHr);
  }
  if (isHr) {
    $("onboard").hidden = false;
    $("onboard-form").onsubmit = async (ev) => {
      ev.preventDefault();
      const data = Object.fromEntries(new FormData(ev.target));
      try {
        const e = await api("/api/employees", { method: "POST", body: JSON.stringify(data) });
        watching.set(e.id, e.name);
        show(`Onboarding started for ${e.name}. The status changes to active when the workflow has finished.`);
        ev.target.reset();
      } catch (err) { show(err.message, true); }
      refresh(isHr);
    };
  }
}

start();
