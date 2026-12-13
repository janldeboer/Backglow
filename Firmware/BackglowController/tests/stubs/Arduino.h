#pragma once
#include <cstddef>
#include <cstdint>
#include <deque>
#include <vector>

struct FakeSerial {
  std::deque<uint8_t> input;
  std::vector<uint8_t> output;
  void begin(unsigned long) {}
  int available() const { return int(input.size()); }
  int read() { uint8_t byte = input.front(); input.pop_front(); return byte; }
  size_t write(uint8_t byte) { output.push_back(byte); return 1; }
  size_t write(const uint8_t *bytes, size_t count) {
    output.insert(output.end(), bytes, bytes + count);
    return count;
  }
  void flush() {}
};
inline FakeSerial Serial;

struct FakeESP {
  uint64_t getEfuseMac() const { return 0x0123456789abcdefULL; }
  void restart() {}
};
inline FakeESP ESP;
inline uint32_t fakeMillis = 0;
inline uint32_t millis() { return fakeMillis; }
inline uint32_t micros() { return fakeMillis * 1000; }

// ATmega328P builds: the few AVR registers and core calls the firmware touches.
inline constexpr uint8_t A0 = 14;
inline int analogRead(uint8_t pin) { return pin * 7; }
inline uint32_t fakeRandomState = 1;
inline void randomSeed(uint32_t seed) { fakeRandomState = seed | 1; }
inline long random(long limit) {
  fakeRandomState = fakeRandomState * 1103515245u + 12345u;
  return long((fakeRandomState >> 8) % uint32_t(limit));
}
inline void noInterrupts() {}
inline uint8_t UCSR0B = 0;
