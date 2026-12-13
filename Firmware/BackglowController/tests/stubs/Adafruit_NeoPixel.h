#pragma once
#include <cstdint>

// Records what the firmware hands to the strip driver.
class Adafruit_NeoPixel {
 public:
  void begin() { begun = true; }
  void setPin(int16_t value) { pin = value; }
  void show() { ++shown; }
  int shown = 0;

 protected:
  bool begun = false;
  uint16_t numLEDs = 0;
  uint16_t numBytes = 0;
  int16_t pin = -1;
  uint8_t *pixels = nullptr;

 public:
  int16_t attachedPin() const { return pin; }
  uint16_t attachedLEDs() const { return numLEDs; }
  const uint8_t *attachedPixels() const { return pixels; }
};
