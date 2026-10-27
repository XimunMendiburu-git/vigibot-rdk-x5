const $ = (id) => document.getElementById(id);

function isTouchUi() {
  return (
    window.matchMedia("(pointer: coarse)").matches ||
    window.matchMedia("(hover: none)").matches ||
    "ontouchstart" in window
  );
}

function signalBars(pct) {
  const wrap = document.createElement("span");
  wrap.className = "bars";
  for (let i = 1; i <= 4; i++) {
    const b = document.createElement("i");
    b.style.height = `${4 + i * 3}px`;
    if (pct >= i * 22) b.className = "on";
    wrap.appendChild(b);
  }
  return wrap;
}

function fact(k, v, cls) {
  return `<div class="row"><span class="k">${k}</span><span class="v ${cls || ""}">${v}</span></div>`;
}

function applySyncUi() {
  const sync = $("sync-id").checked;
  const robotBox = $("robot-fields");
  ["robot-name", "robot-pass"].forEach((id) => {
    $(id).disabled = sync;
  });
  if (robotBox) robotBox.style.opacity = sync ? "0.55" : "1";
  if (sync) {
    $("robot-name").value = $("ap-ssid").value;
    $("robot-pass").value = $("ap-pass").value;
  }
}

function fillIdentity(s) {
  const id = s.identity || {};
  const ap = s.ap || {};
  const sync = id.sync !== false;
  $("sync-id").checked = sync;
  $("ap-ssid").value = ap.ssid || "";
  $("ap-pass").value = ap.password || "";
  $("robot-name").value = id.robot_name || "";
  $("robot-pass").value = id.robot_password || "";
  applySyncUi();
}

async function loadStatus() {
  try {
    const s = await (await fetch("/api/status")).json();
    const wifi = s.wifi || {};
    $("cpu-val").textContent = `${s.cpu_pct} %`;
    $("temp-val").textContent = `${s.temp_c} °C`;
    $("sig-val").textContent = `${wifi.signal || 0} %`;
    if (typeof drawGauge === "function") {
      drawGauge($("g-cpu"), s.cpu_pct || 0, 100, "#4de2ff");
      drawGauge($("g-temp"), s.temp_c || 0, 95, s.temp_c > 80 ? "#ff5d6c" : "#3d8bfd");
      drawGauge($("g-sig"), wifi.signal || 0, 100, "#3ee0a2");
    }
    const live = s.vigiclient === "active";
    $("link-dot").className = `dot ${live ? "on" : "spin"}`;
    $("link-lab").textContent = live ? "vigiclient" : "local seul";
    const id = s.identity || {};
    $("facts").innerHTML = [
      fact("Robot", id.robot_name || s.hostname || "—"),
      fact("Wi‑Fi", `${wifi.ssid || "—"} · ${wifi.ip || "pas d'IP"}`),
      fact("Vigiclient", s.vigiclient, live ? "ok" : "bad"),
      fact("Vidéo", s.video_source || "—"),
      fact("Hotspot", `${s.ap.ssid}`),
      fact("USB SSH", s.usb_ip),
    ].join("");
    if (s.ap && s.ap.url) window.__vigiApUrl = s.ap.url;
    if (!$("ap-ssid").dataset.filled) {
      fillIdentity(s);
      $("ap-ssid").dataset.filled = "1";
    }
  } catch (_) {
    $("link-lab").textContent = "hors ligne";
  }
}

async function scan() {
  $("wifi-msg").textContent = "Balayage des fréquences…";
  const r = await fetch("/api/wifi/scan");
  const data = await r.json();
  const box = $("nets");
  box.innerHTML = "";
  (data.networks || []).forEach((n, i) => {
    const b = document.createElement("button");
    b.className = "btn ghost net";
    b.style.animationDelay = `${i * 40}ms`;
    const name = document.createElement("span");
    name.textContent = `${n.ssid} ${n.in_use ? "· lié" : ""}`;
    b.appendChild(name);
    b.appendChild(signalBars(n.signal || 0));
    b.onclick = () => { $("ssid").value = n.ssid; };
    box.appendChild(b);
  });
  $("wifi-msg").textContent = `${(data.networks || []).length} réseaux`;
}

async function connectWifi() {
  const ssid = $("ssid").value.trim();
  const password = $("pass").value;
  $("wifi-msg").textContent = "Association…";
  const r = await fetch("/api/wifi/connect", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ ssid, password }),
  });
  const data = await r.json();
  $("wifi-msg").textContent = data.ok ? "Robot en ligne." : (data.error || "échec");
  loadStatus();
}

async function saveIdentity() {
  const sync = $("sync-id").checked;
  const apSsid = $("ap-ssid").value.trim();
  const apPass = $("ap-pass").value;
  const body = {
    sync,
    ap_ssid: apSsid,
    ap_password: apPass,
    robot_name: sync ? apSsid : $("robot-name").value.trim(),
    robot_password: sync ? apPass : $("robot-pass").value,
  };
  $("id-msg").textContent = "Enregistrement…";
  try {
    const r = await fetch("/api/identity", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
    const data = await r.json();
    if (!data.ok) {
      $("id-msg").textContent = data.error || "échec";
      return;
    }
    let msg = "Identité enregistrée.";
    if (data.ap_restarted) {
      msg += " Hotspot redémarré — reconnectez-vous au nouveau SSID.";
    }
    if (data.vigiclient_restarted) {
      msg += " Vigiclient relancé.";
    }
    $("id-msg").textContent = msg;
    delete $("ap-ssid").dataset.filled;
    loadStatus();
  } catch (_) {
    $("id-msg").textContent = "Erreur réseau (si le SSID a changé, reconnectez-vous).";
  }
}

function detectOs() {
  const ua = navigator.userAgent || "";
  if (/Android/i.test(ua)) return "android";
  if (/iPhone|iPad|iPod/i.test(ua)) return "ios";
  return "other";
}

function portalTargetUrl() {
  // Always land on pilotage — never the portal home (avoids double-click).
  const base = (window.__vigiApUrl || `${location.origin}/`).replace(/\/?$/, "/");
  return `${base}control`;
}

function isCaptiveWebView() {
  const ua = navigator.userAgent || "";
  // Android captive portal / in-app WebViews.
  if (/; wv\)/i.test(ua)) return true;
  if (/CaptiveNetworkSupport|CaptivePortal/i.test(ua)) return true;
  return false;
}

function isSystemBrowser() {
  if (isCaptiveWebView()) return false;
  const ua = navigator.userAgent || "";
  // Already Chrome / Safari / Firefox / Edge → just navigate to /control.
  if (/Chrome|CriOS|Firefox|FxiOS|Edg|Safari/i.test(ua)) return true;
  return detectOs() === "other";
}

function openInSystemBrowser(url) {
  const os = detectOs();
  const msg = $("browser-msg");
  const u = new URL(url, location.href);
  const hostPath = `${u.host}${u.pathname}${u.search}${u.hash}`;
  const httpUrl = u.href;

  // Already in Chrome (or another real browser): go straight to pilotage.
  if (isSystemBrowser()) {
    location.href = httpUrl;
    return;
  }

  if (os === "android") {
    const chromeIntent =
      `intent://${hostPath}#Intent;scheme=http;package=com.android.chrome;` +
      `S.browser_fallback_url=${encodeURIComponent(httpUrl)};end`;
    const defaultIntent =
      `intent://${hostPath}#Intent;scheme=http;action=android.intent.action.VIEW;` +
      `category=android.intent.category.BROWSABLE;` +
      `S.browser_fallback_url=${encodeURIComponent(httpUrl)};end`;
    if (msg) {
      msg.textContent =
        "Ouverture du pilotage dans Chrome… Si rien ne se passe : " + httpUrl;
    }
    location.href = chromeIntent;
    setTimeout(() => {
      location.href = defaultIntent;
    }, 700);
    return;
  }

  if (os === "ios") {
    const chrome = `googlechrome://${hostPath}`;
    if (msg) {
      msg.textContent =
        "Si Chrome ne s’ouvre pas : dans Safari, tapez " + httpUrl;
    }
    location.href = chrome;
    setTimeout(() => {
      location.href = httpUrl;
    }, 600);
    return;
  }

  location.href = httpUrl;
  if (msg) msg.textContent = "";
}

$("scan").onclick = scan;
$("connect").onclick = connectWifi;
$("save-id").onclick = saveIdentity;
$("sync-id").onchange = applySyncUi;
$("ap-ssid").oninput = () => { if ($("sync-id").checked) applySyncUi(); };
$("ap-pass").oninput = () => { if ($("sync-id").checked) applySyncUi(); };

const openBtn = $("btn-open-browser");
if (openBtn) {
  openBtn.onclick = (e) => {
    e.preventDefault();
    openInSystemBrowser(portalTargetUrl());
  };
}

if (isTouchUi()) {
  document.body.classList.add("touch-ui");
}

loadStatus();
setInterval(loadStatus, 2500);
