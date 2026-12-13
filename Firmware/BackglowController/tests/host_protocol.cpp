#include <algorithm>
#include <cassert>
#include <cstring>
#include <vector>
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
  assert(!hasProfile && storageReady && outputLEDs == 70);
  // Hello (16 bytes) is followed by the features frame (12 bytes): Adalight and version.
  assert(Serial.output.size() == 28);
  assert(std::equal(kMagic, kMagic + 4, Serial.output.begin()));
  assert(Serial.output[4] == kHello && Serial.output[5] == 8);
  assert(std::equal(kMagic, kMagic + 4, Serial.output.begin() + 16));
  assert(Serial.output[20] == kFeatures && Serial.output[21] == 4);
  assert(Serial.output[22] == (kFeatureAdalight | kFeatureConfigProtocol));
  assert(Serial.output[23] == BACKGLOW_FIRMWARE_VERSION_MAJOR &&
         Serial.output[24] == BACKGLOW_FIRMWARE_VERSION_MINOR &&
         Serial.output[25] == BACKGLOW_FIRMWARE_VERSION_PATCH);
  assert(read16(Serial.output.data() + 26) == crc16(Serial.output.data() + 20, 6));
  Serial.output.clear();

  command(kGetProfile);
  assert(Serial.output.size() == 8 && Serial.output[4] == kNoProfile);
  Serial.output.clear();

  uint8_t request[4 + kProfileBytes] = {};
  uint8_t *p = request + 4;
  p[0] = 1;
  write16(p + 1, 70);
  write16(p + 3, 59);
  p[5] = 12; p[6] = 21;
  write16(p + 7, 43);
  p[9] = 1;
  for (int index = 0; index < 6; ++index) write16(p + 10 + index * 2, 10000);
  write16(p + 22, 2500);
  command(kSetProfile, request, sizeof(request));
  assert(hasProfile && revision == 1 && Serial.output[4] == kSaved);
  assert(Preferences::slots.size() == 1);
  Serial.output.clear();

  command(kGetProfile);
  assert(Serial.output[4] == kProfile && Serial.output[5] == 28);
  assert(read32(Serial.output.data() + 6) == 1);
  assert(memcmp(Serial.output.data() + 10, p, kProfileBytes) == 0);
  Serial.output.clear();

  // A stale write is rejected, and repeating an identical write does not touch flash.
  command(kSetProfile, request, sizeof(request));
  assert(Serial.output[4] == kError && Serial.output[6] == kRevisionConflict);
  Serial.output.clear();
  write32(request, 1);
  command(kSetProfile, request, sizeof(request));
  assert(Serial.output[4] == kSaved && Preferences::slots.size() == 1);
  Serial.output.clear();

  const uint8_t oldPacket[] = {'l', 'e', 'd', 0, 255, 7, 9, 'l', 'e', 's'};
  const int before = FastLED.shown;
  for (uint8_t byte : oldPacket) consume(byte);
  assert(leds[0].r == 255 && leds[0].g == 7 && leds[0].b == 9);
  assert(FastLED.shown == before + 1);
  const uint8_t twoLEDs[] = {'l', 'e', 'd', 0, 1, 2, 3,
                             'l', 'e', 'd', 1, 4, 5, 6, 'l', 'e', 's'};
  for (uint8_t byte : twoLEDs) consume(byte);
  for (uint8_t byte : oldPacket) consume(byte);
  assert(leds[1].r == 0 && leds[1].g == 0 && leds[1].b == 0);
  Serial.output.clear();
  for (uint8_t byte : {'A', 'L', '3', '?'}) consume(byte);
  assert(Serial.output.size() == 28 && Serial.output[4] == kHello);
  Serial.output.clear();

  // Adalight: two LEDs set, the rest of the strip switched off, one show per frame.
  for (uint8_t index = 0; index < outputLEDs; ++index) leds[index] = CRGB(9, 9, 9);
  const uint8_t ada[] = {'A', 'd', 'a', 0, 1, 0x54, 10, 20, 30, 40, 50, 60};
  int shown = FastLED.shown;
  for (uint8_t byte : ada) consume(byte);
  assert(FastLED.shown == shown + 1);
  assert(leds[0].r == 10 && leds[0].g == 20 && leds[0].b == 30);
  assert(leds[1].r == 40 && leds[1].g == 50 && leds[1].b == 60);
  assert(leds[2].r == 0 && leds[outputLEDs - 1].b == 0);

  // Color bytes that spell a probe or a legacy record are only colors.
  const uint8_t tricky[] = {'A', 'd', 'a', 0, 2, 0x57, 'A', 'L', '3', '?', 'l', 'e', 'd', 'l', 'e'};
  shown = FastLED.shown;
  for (uint8_t byte : tricky) consume(byte);
  assert(Serial.output.empty() && FastLED.shown == shown + 1);
  assert(leds[1].r == '?' && leds[2].r == 'd' && leds[2].b == 'e');

  // A probe right after a frame is answered; a bad checksum drops the header.
  for (uint8_t byte : {'A', 'L', '3', '?'}) consume(byte);
  assert(Serial.output.size() == 28);
  Serial.output.clear();
  const uint8_t broken[] = {'A', 'd', 'a', 0, 1, 0x00, 1, 2, 3};
  shown = FastLED.shown;
  for (uint8_t byte : broken) consume(byte);
  assert(FastLED.shown == shown && adalightState == 0);

  // A frame longer than the strip is read to its end and still shown once.
  std::vector<uint8_t> longFrame = {'A', 'd', 'a', 1, 43, uint8_t(1 ^ 43 ^ 0x55)};
  for (int index = 0; index < 300 * 3; ++index) longFrame.push_back(uint8_t(index));
  shown = FastLED.shown;
  for (uint8_t byte : longFrame) consume(byte);
  assert(FastLED.shown == shown + 1 && adalightState == 0);
  assert(leds[0].r == 0 && leds[0].g == 1 && leds[0].b == 2);
  for (uint8_t byte : oldPacket) consume(byte);
  assert(leds[0].r == 255 && leds[1].r == 0);

  hasProfile = false; revision = 0; activeSlot = -1; outputLEDs = kDefaultLEDs;
  loadProfile();
  assert(hasProfile && revision == 1 && memcmp(profile, p, kProfileBytes) == 0);

  // Versioned config protocol: capabilities, section 1 (layout) and section 2 (hardware).
  Serial.output.clear();
  command(kGetCapabilities);
  assert(Serial.output[4] == kCapabilities);
  assert(Serial.output[6] == kChipFamily && Serial.output[7] == 18 && Serial.output[8] == 18);
  assert(Serial.output[9] == kSupportedSectionMask && Serial.output[10] == sizeof(kSafePins));
  Serial.output.clear();

  // Section 1 through kGetConfig returns the same profile saved via legacy kSetProfile.
  uint8_t sec1 = kSectionLayout;
  command(kGetConfig, &sec1, 1);
  assert(Serial.output[4] == kConfig && Serial.output[5] == 1 + 4 + kProfileBytes);
  assert(Serial.output[6] == kSectionLayout && read32(Serial.output.data() + 7) == 1);
  assert(memcmp(Serial.output.data() + 11, p, kProfileBytes) == 0);
  Serial.output.clear();

  // Section 2 (hardware) starts empty, rejects unsafe pins, saves a valid pin & color order.
  uint8_t sec2 = kSectionHardware;
  command(kGetConfig, &sec2, 1);
  assert(Serial.output[4] == kNoConfig && Serial.output[6] == kSectionHardware);
  Serial.output.clear();

  uint8_t badHw[1 + 4 + kHardwareBytes] = {kSectionHardware, 0, 0, 0, 0, 1, 99, 0, 0, 50, 0, 0, 0};
  command(kSetConfig, badHw, sizeof(badHw));
  assert(Serial.output[4] == kError && Serial.output[6] == kInvalidProfile);
  Serial.output.clear();

  uint8_t goodHw[1 + 4 + kHardwareBytes] = {kSectionHardware, 0, 0, 0, 0, 1, 4, 0, 1, 80, 0, 0, 0};
  restartAt = 0;
  command(kSetConfig, goodHw, sizeof(goodHw));
  assert(Serial.output[4] == kConfigSaved && Serial.output[6] == kSectionHardware);
  assert(read32(Serial.output.data() + 7) == 1 && restartAt != 0);
  Serial.output.clear();

  // Identical hardware write skips flash bump.
  goodHw[1] = 1;
  command(kSetConfig, goodHw, sizeof(goodHw));
  assert(Serial.output[4] == kConfigSaved && read32(Serial.output.data() + 7) == 1);
  Serial.output.clear();

  // Reboot loads the saved pin (GPIO4), RGB color order (1), and max brightness (80).
  hasHardware = false; hwRevision = 0; activeHwSlot = -1;
  activeDataPin = kDefaultDataPin; activeColorOrder = 0; activeMaxBrightness = kDefaultMaxBrightness;
  loadProfile();
  initFastLED();
  assert(hasHardware && hwRevision == 1 && activeDataPin == 4 && activeColorOrder == 1 && activeMaxBrightness == 80);
  assert(FastLED.pin == 4 && FastLED.brightness == 80);
  CRGB mapped = makeColor(10, 20, 30); // RGB order through GRB FastLED swaps R & G
  assert(mapped.r == 20 && mapped.g == 10 && mapped.b == 30);
}
