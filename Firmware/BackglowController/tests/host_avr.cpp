// Arduino Uno/Nano build of the firmware on the host: EEPROM storage, chip ID, runtime
// pin and the wire bytes the strip driver receives.
#include <cassert>
#include <cstring>
#include "../src/main.cpp"

void command(uint8_t type, const uint8_t *payload = nullptr, uint8_t length = 0) {
  uint8_t body[2 + kMaximumPayload] = {type, length};
  if (length) memcpy(body + 2, payload, length);
  for (uint8_t byte : kMagic) consume(byte);
  for (size_t i = 0; i < size_t(length) + 2; ++i) consume(body[i]);
  const uint16_t checksum = crc16(body, size_t(length) + 2);
  consume(uint8_t(checksum));
  consume(uint8_t(checksum >> 8));
}

int main() {
  setup();
  assert(storageReady && !hasProfile && outputLEDs == kDefaultLEDs);
  assert(strip.attachedPin() == 6 && strip.attachedLEDs() == kDefaultLEDs);
  assert(strip.attachedPixels() == ledBytes && strip.shown == 1);

  // The chip ID is drawn once, kept in EEPROM and reported in the hello.
  assert(Serial.output[4] == kHello && Serial.output[9] == 1);
  const uint32_t chipID = read32(Serial.output.data() + 10);
  assert(chipID == avrChipID && memcmp(EEPROM.bytes, "BGID", 4) == 0);
  avrChipID = 0;
  loadChipID();
  assert(avrChipID == chipID);
  Serial.output.clear();

  command(kGetCapabilities);
  assert(Serial.output[4] == kCapabilities && Serial.output[6] == 3);
  assert(Serial.output[7] == 6 && Serial.output[10] == 12);
  assert(Serial.output[11] == 2 && Serial.output[22] == 13);
  Serial.output.clear();

  // The layout profile lands in EEPROM slot A at byte 16.
  uint8_t request[4 + kProfileBytes] = {};
  uint8_t *p = request + 4;
  p[0] = 1;
  write16(p + 1, 70);
  write16(p + 3, 59);
  p[5] = 12; p[6] = 21;
  write16(p + 7, 43);
  for (int index = 0; index < 6; ++index) write16(p + 10 + index * 2, 10000);
  write16(p + 22, 2500);
  command(kSetProfile, request, sizeof(request));
  assert(Serial.output[4] == kSaved && revision == 1 && activeSlot == 0);
  assert(memcmp(EEPROM.bytes + 16, "AL3P", 4) == 0);
  Serial.output.clear();
  const int writesBefore = EEPROM.writes;
  write32(request, 1);
  command(kSetProfile, request, sizeof(request));
  assert(Serial.output[4] == kSaved && EEPROM.writes == writesBefore);
  Serial.output.clear();

  // Pins 0 and 1 carry the serial link and are refused.
  uint8_t serialPin[1 + 4 + kHardwareBytes] = {kSectionHardware, 0, 0, 0, 0, 1, 1, 0, 0, 50, 0, 0, 0};
  command(kSetConfig, serialPin, sizeof(serialPin));
  assert(Serial.output[4] == kError && Serial.output[6] == kInvalidProfile);
  Serial.output.clear();

  // D9, BGR, brightness cap 127: stored, and active after the restart.
  uint8_t hardware[1 + 4 + kHardwareBytes] = {kSectionHardware, 0, 0, 0, 0, 1, 9, 0, 5, 127, 0, 0, 0};
  command(kSetConfig, hardware, sizeof(hardware));
  assert(Serial.output[4] == kConfigSaved && restartAt != 0);
  assert(memcmp(EEPROM.bytes + 112, "BGC2", 4) == 0);
  Serial.output.clear();
  hasProfile = false; revision = 0; activeSlot = -1;
  hasHardware = false; hwRevision = 0; activeHwSlot = -1;
  activeDataPin = kDefaultDataPin; activeColorOrder = 0; activeMaxBrightness = kDefaultMaxBrightness;
  loadProfile();
  initLEDs();
  assert(hasProfile && revision == 1 && hwRevision == 1);
  assert(activeDataPin == 9 && activeColorOrder == 5 && activeMaxBrightness == 127);
  assert(strip.attachedPin() == 9);

  // Adalight bytes reach the driver in BGR order, scaled by (cap + 1) / 256.
  const uint8_t frame[] = {'A', 'd', 'a', 0, 1, 0x54, 200, 100, 50, 255, 0, 0};
  const int shown = strip.shown;
  for (uint8_t byte : frame) consume(byte);
  assert(strip.shown == shown + 1);
  assert(ledBytes[0] == 25 && ledBytes[1] == 50 && ledBytes[2] == 100);
  assert(ledBytes[3] == 0 && ledBytes[4] == 0 && ledBytes[5] == 127);
  assert(ledBytes[6] == 0 && ledBytes[3 * kDefaultLEDs - 1] == 0);

  // A frame cut short by lost bytes is dropped after a pause, so the next probe is heard.
  const uint8_t partial[] = {'A', 'd', 'a', 0, 9, 0x5c, 1, 2};
  for (uint8_t byte : partial) consume(byte);
  assert(adalightState == 4);
  lastByteAt = 100;
  resetParserIfIdle(120);
  assert(adalightState == 4);
  resetParserIfIdle(140);
  assert(adalightState == 0);
  for (uint8_t byte : {'A', 'L', '3', '?'}) consume(byte);
  assert(Serial.output.size() == 28 && Serial.output[4] == kHello);
  return 0;
}
