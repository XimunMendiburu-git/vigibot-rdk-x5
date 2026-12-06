"use strict";
/** No-op SerialPort stub for RDK (no UART robot bus required for Airbot gRPC). */
class SerialPort {
  constructor() {
    this.isOpen = false;
  }
  open(cb) {
    if (typeof cb === "function") setImmediate(() => cb(new Error("rdk-serialport: disabled")));
  }
  close(cb) {
    this.isOpen = false;
    if (typeof cb === "function") setImmediate(cb);
  }
  write(_data, cb) {
    if (typeof cb === "function") setImmediate(cb);
  }
  drain(cb) {
    if (typeof cb === "function") setImmediate(cb);
  }
  flush(cb) {
    if (typeof cb === "function") setImmediate(cb);
  }
  on() {
    return this;
  }
  once() {
    return this;
  }
  removeListener() {
    return this;
  }
  removeAllListeners() {
    return this;
  }
}
module.exports = SerialPort;
module.exports.SerialPort = SerialPort;
