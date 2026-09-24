const state = { drive: 0, turn: 0, pan: 0, tilt: 0, buzzer: false };
const $ = (id) => document.getElementById(id);

function renderTel() {
  $("t-drv").textContent = state.drive;
  $("t-trn").textContent = state.turn;
  $("t-pan").textContent = state.pan;
  $("t-tlt").textContent = state.tilt;
}

function bindStick(el, onMove) {
  const knob = el.querySelector(".knob");
  const set = (x, y, active) => {
    const r = el.getBoundingClientRect();
    const cx = r.width / 2;
    const cy = r.height / 2;
    let dx = x - r.left - cx;
    let dy = y - r.top - cy;
    const max = Math.min(cx, cy) - 30;
    const n = Math.hypot(dx, dy) || 1;
    if (n > max) {
      dx = (dx / n) * max;
      dy = (dy / n) * max;
    }
    knob.style.left = `${cx + dx}px`;
    knob.style.top = `${cy + dy}px`;
    el.style.boxShadow = active ? "0 0 22px rgba(77,226,255,.35)" : "";
    onMove(dx / max, dy / max);
    renderTel();
  };
  const end = () => {
    knob.style.left = "50%";
    knob.style.top = "50%";
    el.style.boxShadow = "";
    onMove(0, 0);
    renderTel();
  };
  el.addEventListener("pointerdown", (e) => {
    el.setPointerCapture(e.pointerId);
    set(e.clientX, e.clientY, true);
  });
  el.addEventListener("pointermove", (e) => {
    if (e.buttons) set(e.clientX, e.clientY, true);
  });
  el.addEventListener("pointerup", end);
  el.addEventListener("pointercancel", end);
}

bindStick($("drive"), (x, y) => {
  state.turn = Math.round(x * 100);
  state.drive = Math.round(-y * 100);
});
bindStick($("look"), (x, y) => {
  state.pan = Math.round(x * 100);
  state.tilt = Math.round(-y * 100);
});
$("buzz").onpointerdown = () => { state.buzzer = true; $("buzz").textContent = "Buzzer ●"; };
$("buzz").onpointerup = () => { state.buzzer = false; $("buzz").textContent = "Buzzer"; };
$("stop").onclick = () => {
  state.drive = state.turn = state.pan = state.tilt = 0;
  state.buzzer = false;
  document.querySelectorAll(".knob").forEach((k) => {
    k.style.left = "50%";
    k.style.top = "50%";
  });
  renderTel();
};

async function tick() {
  try {
    await fetch("/api/drive", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(state),
    });
  } catch (_) {}
}
setInterval(tick, 80);

async function videoHint() {
  try {
    const s = await (await fetch("/api/status")).json();
    const ok = s.encoder || (s.video_bytes || 0) > 0;
    $("vid-dot").className = `dot ${ok ? "on" : "spin"}`;
    $("vmsg").textContent = ok ? (s.video_source === "local" ? "caméra locale" : "flux vigibot") : "attente caméra";
  } catch (_) {
    $("vmsg").textContent = "lien coupé";
  }
}
videoHint();
setInterval(videoHint, 3000);
$("view").onerror = () => { $("vmsg").textContent = "flux coupé"; };
renderTel();
