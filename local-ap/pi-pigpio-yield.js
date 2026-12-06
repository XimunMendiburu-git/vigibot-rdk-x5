"use strict";
/**
 * pigpio wrapper for Raspberry Pi Vigibot: when the local AP portal holds
 * /run/vigi-local-drive (fresh mtime), cloud/vigiclient actuator writes are
 * skipped so pigs from vigi-portal can drive motors/servos.
 *
 * Official clientrobotpi does: const GPIO = require("pigpio").Gpio
 * then uses GPIO.OUTPUT / GPIO.INPUT on the constructor.
 */
const fs = require("fs");
const real = require("pigpio");
const RealGpio = real.Gpio;

const LOCAL_DRIVE_LOCK = process.env.VIGI_LOCAL_DRIVE_LOCK || "/run/vigi-local-drive";
const LOCAL_DRIVE_MS = parseInt(process.env.VIGI_LOCAL_DRIVE_MS || "5000", 10);

function localDriveActive() {
  try {
    return Date.now() - fs.statSync(LOCAL_DRIVE_LOCK).mtimeMs < LOCAL_DRIVE_MS;
  } catch (_) {
    return false;
  }
}

function Gpio(pin, options) {
  this._gpio = new RealGpio(pin, options);
  this.pin = pin;
}

Gpio.OUTPUT = RealGpio.OUTPUT;
Gpio.INPUT = RealGpio.INPUT;
if (RealGpio.PUD_OFF !== undefined) Gpio.PUD_OFF = RealGpio.PUD_OFF;
if (RealGpio.PUD_DOWN !== undefined) Gpio.PUD_DOWN = RealGpio.PUD_DOWN;
if (RealGpio.PUD_UP !== undefined) Gpio.PUD_UP = RealGpio.PUD_UP;

Gpio.prototype.mode = function (value) {
  return this._gpio.mode(value);
};

Gpio.prototype.digitalWrite = function (value) {
  if (localDriveActive()) return;
  return this._gpio.digitalWrite(value);
};

Gpio.prototype.digitalRead = function () {
  return this._gpio.digitalRead();
};

Gpio.prototype.pwmWrite = function (value) {
  if (localDriveActive()) return;
  return this._gpio.pwmWrite(value);
};

Gpio.prototype.pwmFrequency = function (hz) {
  if (localDriveActive()) return;
  return this._gpio.pwmFrequency(hz);
};

Gpio.prototype.servoWrite = function (pulseWidth) {
  if (localDriveActive()) return;
  return this._gpio.servoWrite(pulseWidth);
};

Gpio.prototype.pwmRange = function (range) {
  return this._gpio.pwmRange(range);
};

Gpio.prototype.getPwmDutyCycle = function () {
  return this._gpio.getPwmDutyCycle();
};

Gpio.prototype.getServoPulseWidth = function () {
  return this._gpio.getServoPulseWidth();
};

module.exports = {
  Gpio,
  // Also expose on module for any code that reads require("pigpio").OUTPUT
  OUTPUT: RealGpio.OUTPUT,
  INPUT: RealGpio.INPUT,
};
