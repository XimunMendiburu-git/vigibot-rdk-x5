document.documentElement.classList.add("cockpit-root");

const KBD_KEY = "vigi-kbd";
const state = {
  drive: 0,
  turn: 0,
  pan: 0,
  tilt: 0,
  claw: 0,
  grip: 0,
  buzzer: false,
  lookMode: "turret",
  irLeft: false, // Vigibot switch0 / left IR illuminator
  kbd: "azerty",
};
const keys = new Set();
const stickDrag = { drive: false, look: false };
/** Look stick / arrows = rate toward a held setpoint (not absolute pose). */
const lookRate = { x: 0, y: 0 };
const LOOK_GAIN = 10; // turret pan/tilt rate (was 4.5 — too slow on AP)
const LOOK_GRIP_GAIN = 16; // claw / grip tilt rate
const LOOK_LIMIT = 92; // wide travel; portal still soft-clamps pulse µs
const $ = (id) => document.getElementById(id);

function clamp(v, lo, hi) {
  return v < lo ? lo : v > hi ? hi : v;
}

function driveKeys() {
  // Physical key codes (layout-independent).
  return state.kbd === "qwerty"
    ? { fwd: "KeyW", left: "KeyA", back: "KeyS", right: "KeyD", label: "WASD" }
    : { fwd: "KeyZ", left: "KeyQ", back: "KeyS", right: "KeyD", label: "ZQSD" };
}

function setKeyboardLayout(layout) {
  state.kbd = layout === "qwerty" ? "qwerty" : "azerty";
  try {
    localStorage.setItem(KBD_KEY, state.kbd);
  } catch (_) {}
  document.body.dataset.kbd = state.kbd;
  const dk = driveKeys();
  const az = $("kbd-azerty");
  const qw = $("kbd-qwerty");
  if (az) az.classList.toggle("active", state.kbd === "azerty");
  if (qw) qw.classList.toggle("active", state.kbd === "qwerty");
  const status = $("pc-status");
  if (status) status.textContent = `${dk.label} · flèches`;
  const driveCap = $("drive-caption");
  if (driveCap) driveCap.innerHTML = `Conduite <kbd>${dk.label}</kbd>`;
  const help = $("help-drive");
  if (help) {
    help.innerHTML =
      state.kbd === "qwerty"
        ? "<kbd>W A S D</kbd> conduite"
        : "<kbd>Z Q S D</kbd> conduite";
  }
}

function isPcUi() {
  return window.matchMedia("(pointer: fine)").matches;
}

function isTouchUi() {
  return !isPcUi();
}

function isLandscape() {
  return window.matchMedia("(orientation: landscape)").matches;
}

async function requestWakeLock() {
  try {
    if (navigator.wakeLock) await navigator.wakeLock.request("screen");
  } catch (_) {}
}

async function enterImmersion() {
  const root = document.documentElement;
  try {
    if (!document.fullscreenElement && root.requestFullscreen) {
      await root.requestFullscreen({ navigationUI: "hide" });
    } else if (!document.fullscreenElement && root.webkitRequestFullscreen) {
      root.webkitRequestFullscreen();
    }
  } catch (_) {}
  await requestWakeLock();
  document.body.classList.add("immersed");
}

async function exitImmersion() {
  try {
    if (document.fullscreenElement && document.exitFullscreen) {
      await document.exitFullscreen();
    }
  } catch (_) {}
  document.body.classList.remove("immersed");
}

function syncLayoutMode() {
  const landscape = isLandscape();
  const prev = document.body.classList.contains("layout-landscape");
  document.body.classList.toggle("layout-landscape", landscape);
  document.body.classList.toggle("layout-portrait", !landscape);
  // Orientation change: stop immediately (avoids drive/turn bleed).
  if (prev !== landscape) {
    fullStop();
  }
  if (!isTouchUi()) return;
  // Landscape → immersive HUD; portrait → stacked video + controls.
  if (landscape) {
    if (!document.body.classList.contains("immersed")) {
      enterImmersion();
    }
  } else {
    if (document.fullscreenElement) {
      exitImmersion();
    } else {
      document.body.classList.remove("immersed");
    }
  }
}

function setLookMode(mode) {
  state.lookMode = mode === "grip" ? "grip" : "turret";
  $("mode-turret").classList.toggle("active", state.lookMode === "turret");
  $("mode-grip").classList.toggle("active", state.lookMode === "grip");
  const orbit = $("look-orbit");
  if (orbit) orbit.dataset.mode = state.lookMode;
  const cap = $("look-caption");
  if (cap) {
    cap.innerHTML =
      state.lookMode === "turret"
        ? 'Caméra <kbd>↑↓←→</kbd>'
        : 'Pince <kbd>↑↓←→</kbd>';
  }
  if (!stickDrag.look) placeKnob($("look"), 0, 0);
}

function setIrLeft(on) {
  state.irLeft = !!on;
  const btn = $("servo-pwr");
  if (btn) {
    btn.classList.toggle("on", state.irLeft);
    btn.classList.toggle("off", !state.irLeft);
    btn.setAttribute("aria-pressed", state.irLeft ? "true" : "false");
    btn.title = state.irLeft ? "IR gauche ON (V) — switch0" : "IR gauche OFF (V)";
    const lab = btn.querySelector(".orbit-lab");
    if (lab) lab.textContent = state.irLeft ? "IR" : "IR off";
  }
}

function stickRadius(el) {
  const r = el.getBoundingClientRect();
  const cx = r.width / 2;
  const cy = r.height / 2;
  // Keep a positive radius even on small sticks (avoids inverted axes).
  return { r, cx, cy, max: Math.max(12, Math.min(cx, cy) * 0.72) };
}

function placeKnob(el, nx, ny) {
  const knob = el.querySelector(".knob");
  const { cx, cy, max } = stickRadius(el);
  knob.style.left = `${cx + nx * max}px`;
  knob.style.top = `${cy + ny * max}px`;
  el.classList.toggle("active", Math.hypot(nx, ny) > 0.02);
}

/**
 * Map stick screen axes → robot.
 * Screen: +x right, +y down. Stick "up" (toward the video) = forward.
 * Landscape & portrait both use UI-relative axes (layout reflows with rotation).
 * Device angle only flips turn when the screen is upside-down / reversed landscape.
 */
function mapDriveAxes(nx, ny) {
  // Stick UI: up = forward, right = turn right (screen +x right, +y down).
  let drive = -ny;
  let turn = nx;
  const angle =
    (typeof screen !== "undefined" && screen.orientation && screen.orientation.angle) ||
    window.orientation ||
    0;
  if (angle === 180) {
    drive = -drive;
    turn = -turn;
  } else if (angle === 270 || angle === -90) {
    turn = -turn;
  }
  return { drive, turn };
}

function mapLookAxes(nx, ny) {
  // Stick up = positive tilt/grip (was inverted).
  let a = nx;
  let b = ny;
  const angle =
    (typeof screen !== "undefined" && screen.orientation && screen.orientation.angle) ||
    window.orientation ||
    0;
  if (angle === 180) {
    a = -a;
    b = -b;
  } else if (angle === 270 || angle === -90) {
    a = -a;
  }
  return { a, b };
}

function bindStick(el, name, onMove) {
  const setFromPointer = (x, y) => {
    const { r, cx, cy, max } = stickRadius(el);
    let dx = x - r.left - cx;
    let dy = y - r.top - cy;
    const n = Math.hypot(dx, dy) || 1;
    if (n > max) {
      dx = (dx / n) * max;
      dy = (dy / n) * max;
    }
    const nx = dx / max;
    const ny = dy / max;
    placeKnob(el, nx, ny);
    onMove(nx, ny);
  };
  const end = () => {
    if (!stickDrag[name]) return;
    stickDrag[name] = false;
    placeKnob(el, 0, 0);
    onMove(0, 0);
  };
  el.addEventListener("pointerdown", (e) => {
    stickDrag[name] = true;
    try {
      el.setPointerCapture(e.pointerId);
    } catch (_) {}
    setFromPointer(e.clientX, e.clientY);
  });
  el.addEventListener("pointermove", (e) => {
    if (!stickDrag[name]) return;
    setFromPointer(e.clientX, e.clientY);
  });
  el.addEventListener("pointerup", end);
  el.addEventListener("pointercancel", end);
  el.addEventListener("lostpointercapture", end);
}

function applyDriveStick(nx, ny) {
  // Always apply — including (0,0) on release — so the robot stops.
  const { drive, turn } = mapDriveAxes(nx, ny);
  state.drive = Math.round(drive * 100);
  state.turn = Math.round(turn * 100);
}

function applyLookStick(nx, ny) {
  // Rate only: release → rate 0, setpoints (pan/tilt/claw/grip) stay.
  const { a, b } = mapLookAxes(nx, ny);
  lookRate.x = a;
  lookRate.y = b;
}

function tickLookSetpoints() {
  if (Math.abs(lookRate.x) < 0.02 && Math.abs(lookRate.y) < 0.02) return;
  const gain = state.lookMode === "grip" ? LOOK_GRIP_GAIN : LOOK_GAIN;
  const dx = lookRate.x * gain;
  const dy = lookRate.y * gain;
  const lim = LOOK_LIMIT;
  if (state.lookMode === "turret") {
    // Pan sense (AP stick only — cloud direction is Vigibot GAINS16).
    state.pan = clamp(state.pan - dx, -lim, lim);
    state.tilt = clamp(state.tilt + dy, -lim, lim);
  } else {
    state.claw = clamp(state.claw + dx, -lim, lim);
    state.grip = clamp(state.grip + dy, -lim, lim);
  }
}

bindStick($("drive"), "drive", applyDriveStick);
bindStick($("look"), "look", applyLookStick);

$("mode-turret").onclick = () => setLookMode("turret");
$("mode-grip").onclick = () => setLookMode("grip");

$("buzz").onpointerdown = () => {
  state.buzzer = true;
  $("buzz").classList.add("on");
};
$("buzz").onpointerup = () => {
  state.buzzer = false;
  $("buzz").classList.remove("on");
};
$("buzz").onpointercancel = () => {
  state.buzzer = false;
  $("buzz").classList.remove("on");
};

$("servo-pwr").onclick = () => setIrLeft(!state.irLeft);

function fullStop() {
  // Motors / buzzer only — head & gripper setpoints are held.
  state.drive = state.turn = 0;
  state.buzzer = false;
  lookRate.x = lookRate.y = 0;
  keys.clear();
  stickDrag.drive = stickDrag.look = false;
  placeKnob($("drive"), 0, 0);
  placeKnob($("look"), 0, 0);
  $("buzz").classList.remove("on");
}
function openPowerModal() {
  fullStop();
  const modal = $("power-modal");
  const msg = $("power-msg");
  if (msg) msg.textContent = "";
  if (modal) modal.hidden = false;
}

function closePowerModal() {
  const modal = $("power-modal");
  if (modal) modal.hidden = true;
}

async function robotPower(action) {
  const msg = $("power-msg");
  if (msg) {
    msg.textContent =
      action === "halt" ? "Arrêt en cours…" : "Redémarrage en cours…";
  }
  fullStop();
  try {
    const r = await fetch("/api/power", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ action }),
    });
    const data = await r.json().catch(() => ({}));
    if (!data.ok && msg) {
      msg.textContent = data.error || "Échec de la commande";
    }
  } catch (_) {
    if (msg) msg.textContent = "Robot hors ligne (commande envoyée).";
  }
}

$("stop").onclick = openPowerModal;
const powerCancel = $("power-cancel");
const powerHalt = $("power-halt");
const powerReboot = $("power-reboot");
const powerModal = $("power-modal");
if (powerCancel) powerCancel.onclick = closePowerModal;
if (powerHalt) powerHalt.onclick = () => robotPower("halt");
if (powerReboot) powerReboot.onclick = () => robotPower("reboot");
if (powerModal) {
  powerModal.addEventListener("pointerdown", (e) => {
    if (e.target === powerModal) closePowerModal();
  });
}

function syncFromKeys() {
  if (!stickDrag.drive) {
    const dk = driveKeys();
    let drive = 0;
    let turn = 0;
    if (keys.has(dk.fwd)) drive += 1;
    if (keys.has(dk.back)) drive -= 1;
    if (keys.has(dk.left)) turn -= 1;
    if (keys.has(dk.right)) turn += 1;
    state.drive = Math.round(drive * 100);
    state.turn = Math.round(turn * 100);
    placeKnob($("drive"), turn, -drive);
  }
  if (!stickDrag.look) {
    let x = 0;
    let y = 0;
    if (keys.has("ArrowLeft")) x -= 1;
    if (keys.has("ArrowRight")) x += 1;
    if (keys.has("ArrowUp")) y -= 1; // screen-up → stick ny negative
    if (keys.has("ArrowDown")) y += 1;
    const { a, b } = mapLookAxes(x, y);
    lookRate.x = a;
    lookRate.y = b;
    placeKnob($("look"), x, y);
  }
  state.buzzer = keys.has("KeyB");
  $("buzz").classList.toggle("on", state.buzzer);
}

document.addEventListener("keydown", (e) => {
  if (e.target && ["INPUT", "TEXTAREA"].includes(e.target.tagName)) return;
  const code = e.code;
  if (["Space", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight"].includes(code)) {
    e.preventDefault();
  }
  if (code === "Space") {
    fullStop();
    return;
  }
  if (code === "KeyF") {
    e.preventDefault();
    if (document.fullscreenElement) exitImmersion();
    else enterImmersion();
    return;
  }
  if (code === "KeyV") {
    e.preventDefault();
    setIrLeft(!state.irLeft);
    return;
  }
  if (code === "KeyT") {
    setLookMode("turret");
    return;
  }
  if (code === "KeyP") {
    setLookMode("grip");
    return;
  }
  if (code === "Escape") {
    const modal = $("power-modal");
    if (modal && !modal.hidden) {
      closePowerModal();
      return;
    }
    if (document.fullscreenElement) exitImmersion();
    return;
  }
  keys.add(code);
  syncFromKeys();
});

document.addEventListener("keyup", (e) => {
  keys.delete(e.code);
  syncFromKeys();
});

window.addEventListener("blur", () => {
  keys.clear();
  syncFromKeys();
});

let driveTimer = null;
let lockTimer = null;
let driveInFlight = false;

async function postDrive() {
  if (driveInFlight) return;
  tickLookSetpoints();
  driveInFlight = true;
  try {
    await fetch("/api/drive", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        // Robot wiring: API drive/turn were swapped vs stick (avancer ↔ tourner).
        drive: state.turn,
        turn: state.drive,
        pan: state.pan,
        tilt: state.tilt,
        claw: state.claw,
        grip: state.grip,
        buzzer: state.buzzer,
        look_mode: state.lookMode,
        ir_left: state.irLeft,
      }),
    });
  } catch (_) {
  } finally {
    driveInFlight = false;
  }
}

async function touchPilotLock() {
  try {
    await fetch("/api/pilot-lock", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: "{}",
    });
  } catch (_) {}
}

function startPilotLoops() {
  // 80ms: portal pigs batch is ~50–120ms/cmd on Pi; 40ms flooded the HTTP queue.
  if (!driveTimer) driveTimer = setInterval(postDrive, 80);
  if (!lockTimer) lockTimer = setInterval(touchPilotLock, 800);
  touchPilotLock();
}

function stopPilotLoops() {
  if (driveTimer) {
    clearInterval(driveTimer);
    driveTimer = null;
  }
  if (lockTimer) {
    clearInterval(lockTimer);
    lockTimer = null;
  }
  fullStop();
  // One last motors-off frame; servos keep last pose in the helper.
  postDrive();
}

document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "hidden") stopPilotLoops();
  else startPilotLoops();
});

startPilotLoops();

$("btn-immerse").onclick = async () => {
  if (document.fullscreenElement) await exitImmersion();
  else await enterImmersion();
};

document.addEventListener("gesturestart", (e) => e.preventDefault());
document.addEventListener("gesturechange", (e) => e.preventDefault());
document.addEventListener("contextmenu", (e) => {
  if (isTouchUi()) e.preventDefault();
});
document.addEventListener(
  "touchmove",
  (e) => {
    if (e.touches.length > 1) e.preventDefault();
  },
  { passive: false }
);

document.addEventListener("fullscreenchange", () => {
  document.body.classList.toggle("immersed", !!document.fullscreenElement);
});
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible" && document.body.classList.contains("immersed")) {
    requestWakeLock();
  }
});

window.addEventListener("orientationchange", () => {
  setTimeout(syncLayoutMode, 120);
});
window.matchMedia("(orientation: landscape)").addEventListener("change", syncLayoutMode);

if (isPcUi()) {
  document.body.classList.add("pc-ui");
} else {
  document.body.classList.add("touch-ui");
}

let savedKbd = "azerty";
try {
  savedKbd = localStorage.getItem(KBD_KEY) || "azerty";
} catch (_) {}
setKeyboardLayout(savedKbd);
const kbdAz = $("kbd-azerty");
const kbdQw = $("kbd-qwerty");
if (kbdAz) kbdAz.onclick = () => setKeyboardLayout("azerty");
if (kbdQw) kbdQw.onclick = () => setKeyboardLayout("qwerty");

setLookMode("turret");
setIrLeft(false);
syncLayoutMode();
