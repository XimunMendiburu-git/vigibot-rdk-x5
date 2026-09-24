const $ = (id) => document.getElementById(id);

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

async function loadStatus() {
  try {
    const s = await (await fetch("/api/status")).json();
    const wifi = s.wifi || {};
    $("cpu-val").textContent = `${s.cpu_pct} %`;
    $("temp-val").textContent = `${s.temp_c} °C`;
    $("sig-val").textContent = `${wifi.signal || 0} %`;
    drawGauge($("g-cpu"), s.cpu_pct || 0, 100, "#4de2ff");
    drawGauge($("g-temp"), s.temp_c || 0, 95, s.temp_c > 80 ? "#ff5d6c" : "#3d8bfd");
    drawGauge($("g-sig"), wifi.signal || 0, 100, "#3ee0a2");
    const live = s.vigiclient === "active";
    $("link-dot").className = `dot ${live ? "on" : "spin"}`;
    $("link-lab").textContent = live ? "vigiclient" : "local seul";
    $("facts").innerHTML = [
      fact("Hôte", s.hostname),
      fact("Wi‑Fi", `${wifi.ssid || "—"} · ${wifi.ip || "pas d'IP"}`),
      fact("Vigiclient", s.vigiclient, live ? "ok" : "bad"),
      fact("Vidéo", s.video_source || "—"),
      fact("Hotspot", `${s.ap.ssid} · ${s.ap.password}`),
      fact("USB SSH", s.usb_ip),
    ].join("");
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

$("scan").onclick = scan;
$("connect").onclick = connectWifi;
loadStatus();
setInterval(loadStatus, 2500);
