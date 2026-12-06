"use strict";
/**
 * Map Vigibot remote → AIRBOT EE teleop (:8015).
 *
 * Remote layout (user config):
 *   COMMANDS16[0] Turret X   → vy (lateral)
 *   COMMANDS16[1] Turret Y   → vz (up/down)
 *   COMMANDS16[2] Gripper X  → (unused for XYZ; reserved)
 *   COMMANDS16[3] Gripper Y  → vx (reach)
 *   COMMANDS1[4]/[5] Minus/Plus → gripper close/open edges
 *
 * Turret/Gripper mixings use REINITX/Y=false (integrator / hold). Absolute
 * stick→velocity made the arm creep to full extension. We therefore use
 * **delta** of COMMANDS16: move only while the user is changing the tool.
 */

const HTTP = require("http");

const ENABLED = process.env.AIRBOT_VIGI_MAP !== "0";
const HOST = process.env.AIRBOT_TELEOP_HOST || "127.0.0.1";
const PORT = parseInt(process.env.AIRBOT_TELEOP_PORT || "8015", 10);
/** m/s per command-unit/s (cmd° change rate → EE speed). */
const SCALE = parseFloat(process.env.AIRBOT_VIGI_XY_SCALE || "0.004");
const HOLD_S = parseFloat(process.env.AIRBOT_VIGI_HOLD_S || "0.18");
const MAX_V = parseFloat(process.env.AIRBOT_VIGI_MAX_V || "0.06");
/** Ignore one-shot jumps (ResetTools / tool switch). */
const MAX_DELTA = parseFloat(process.env.AIRBOT_VIGI_MAX_DELTA || "12");
const DEAD_D = parseFloat(process.env.AIRBOT_VIGI_DEAD_DELTA || "0.15");

const IDX_TX = 0; // Turret X → Y
const IDX_TY = 1; // Turret Y → Z
const IDX_GY = 3; // Gripper Y → X
const X_SIGN = process.env.AIRBOT_VIGI_X_INV === "0" ? 1 : -1;
const Y_SIGN = process.env.AIRBOT_VIGI_Y_INV === "1" ? -1 : 1;
const Z_SIGN = process.env.AIRBOT_VIGI_Z_INV === "1" ? -1 : 1;

let lastPost = 0;
let modeManual = false;
let lastTs = 0;
let prev16 = null;
let lastGripBtn = { minus: 0, plus: 0 };

function post(path, body) {
  const data = JSON.stringify(body);
  const req = HTTP.request(
    {
      host: HOST,
      port: PORT,
      path,
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "Content-Length": Buffer.byteLength(data),
      },
      timeout: 400,
    },
    (res) => {
      res.resume();
    }
  );
  req.on("error", () => {});
  req.on("timeout", () => {
    req.destroy();
  });
  req.write(data);
  req.end();
}

function ensureManual() {
  if (modeManual) return;
  post("/api/mode", { mode: "manual" });
  modeManual = true;
}

function clampV(v) {
  if (v > MAX_V) return MAX_V;
  if (v < -MAX_V) return -MAX_V;
  return v;
}

function rateFromDelta(d, dt) {
  if (!isFinite(d) || !isFinite(dt) || dt <= 0) return 0;
  if (Math.abs(d) < DEAD_D) return 0;
  // Reject ResetTools / tool jumps
  if (Math.abs(d) > MAX_DELTA) return 0;
  return clampV((d / dt) * SCALE);
}

/**
 * Called once per writeOutputs frame with live TX command arrays.
 * @param {number[]} cmds16 floatCommands16
 * @param {number[]} [cmds1] floatCommands1
 */
function onCommands(cmds16, cmds1) {
  if (!ENABLED || !cmds16 || !cmds16.length) return;

  const now = Date.now();
  const dt = lastTs ? Math.max(0.02, Math.min(0.25, (now - lastTs) / 1000)) : 0.05;
  lastTs = now;

  if (!prev16 || prev16.length !== cmds16.length) {
    prev16 = cmds16.slice();
    return; // prime — no motion on first sample
  }

  const dTx = Number(cmds16[IDX_TX]) - Number(prev16[IDX_TX]);
  const dTy = Number(cmds16[IDX_TY]) - Number(prev16[IDX_TY]);
  const dGy = Number(cmds16[IDX_GY]) - Number(prev16[IDX_GY]);
  for (let i = 0; i < cmds16.length; i++) prev16[i] = Number(cmds16[i]);

  const vy = Y_SIGN * rateFromDelta(dTx, dt);
  const vz = Z_SIGN * rateFromDelta(dTy, dt);
  const vx = X_SIGN * rateFromDelta(dGy, dt);

  // Plus/Minus buttons (COMMANDS1 Switch5 / Switch4)
  if (cmds1 && cmds1.length > 5) {
    const minus = Number(cmds1[4]) ? 1 : 0;
    const plus = Number(cmds1[5]) ? 1 : 0;
    if (plus && !lastGripBtn.plus) {
      ensureManual();
      post("/api/gripper", { action: "open" });
    } else if (minus && !lastGripBtn.minus) {
      ensureManual();
      post("/api/gripper", { action: "close" });
    }
    lastGripBtn.minus = minus;
    lastGripBtn.plus = plus;
  }

  if (now - lastPost < 40) return;
  lastPost = now;

  if (vx === 0 && vy === 0 && vz === 0) {
    post("/api/twist", {
      vx: 0,
      vy: 0,
      vz: 0,
      wx: 0,
      wy: 0,
      wz: 0,
      hold_s: 0.05,
    });
    return;
  }

  ensureManual();
  post("/api/twist", {
    vx,
    vy,
    vz,
    wx: 0,
    wy: 0,
    wz: 0,
    hold_s: HOLD_S,
  });
}

/** Legacy servo hook — disabled (absolute PWM caused extension creep). */
function onServoOutput() {}

function resetCalibration() {
  prev16 = null;
  lastTs = 0;
  modeManual = false;
  post("/api/twist", {
    vx: 0,
    vy: 0,
    vz: 0,
    wx: 0,
    wy: 0,
    wz: 0,
    hold_s: 0.05,
  });
}

function tick() {}

module.exports = {
  ENABLED,
  onCommands,
  onServoOutput,
  tick,
  resetCalibration,
};
