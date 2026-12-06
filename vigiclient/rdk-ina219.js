"use strict";
/** No-op INA219 stub — Airbot power is not read via I2C on RDK. */
class INA219 {
  constructor() {}
  async configure() {
    return this;
  }
  async calibrate32V_1A() {
    return this;
  }
  async getBusVoltage_V() {
    return 0;
  }
  async getShuntVoltage_mV() {
    return 0;
  }
  async getCurrent_mA() {
    return 0;
  }
  async getPower_mW() {
    return 0;
  }
}
module.exports = INA219;
