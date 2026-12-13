#pragma once
#include <cstdint>

struct FakeEEPROM {
  uint8_t bytes[1024];
  int writes = 0;
  FakeEEPROM() { for (uint8_t &byte : bytes) byte = 0xff; }
  uint8_t read(int address) const { return bytes[address]; }
  void update(int address, uint8_t value) {
    if (bytes[address] != value) { bytes[address] = value; ++writes; }
  }
};
inline FakeEEPROM EEPROM;
