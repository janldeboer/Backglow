#include <Arduino.h>
#include <FastLED.h>
#include <string.h>

#include "version.h"

#if defined(ESP32)
#include <Preferences.h>
#elif defined(ESP8266)
#include <LittleFS.h>
#else
#error This firmware supports ESP32 and ESP8266 only.
#endif

// AL3 / BG Config control protocol: magic, message, one-byte length, payload, CRC16-CCITT.
// Colors arrive as Adalight frames ("Ada", count - 1 as two bytes, their XOR with
// 0x55, then RGB per LED) or in the historical led/index/RGB and les stream.
static constexpr uint8_t kMaximumLEDs = 255;
static constexpr uint8_t kDefaultLEDs = 70;
static constexpr uint8_t kDefaultMaxBrightness = 50;
static constexpr uint8_t kProfileBytes = 24;
static constexpr uint8_t kHardwareBytes = 8;
static constexpr uint8_t kMaximumPayload = 64;
static constexpr uint8_t kRecordBytes = 4 + 4 + kProfileBytes + 2;
static constexpr uint8_t kHardwareRecordBytes = 4 + 4 + kHardwareBytes + 2;
static constexpr uint8_t kMagic[] = {'A', 'L', '3', '!'};

enum Message : uint8_t {
  kHello = 1, kGetProfile = 2, kProfile = 3, kSetProfile = 4,
  kSaved = 5, kError = 6, kNoProfile = 7, kInitializeStorage = 8,
  kFeatures = 9,
  kGetConfig = 10, kConfig = 11, kSetConfig = 12, kNoConfig = 13,
  kConfigSaved = 14, kGetCapabilities = 15, kCapabilities = 16
};

enum ConfigSection : uint8_t {
  kSectionLayout = 1,
  kSectionHardware = 2
};

// Flags in the features frame that follows every hello.
static constexpr uint8_t kFeatureAdalight = 1;
static constexpr uint8_t kFeatureConfigProtocol = 2;

enum ErrorCode : uint8_t {
  kMalformed = 1, kStorageUnavailable = 2, kRevisionConflict = 3,
  kInvalidProfile = 4, kWriteFailed = 5, kUnsupportedSchema = 6
};

#if defined(ESP32)
static constexpr uint8_t kChipFamily = 2;
static constexpr uint8_t kSafePins[] = {
    2, 4, 5, 13, 14, 16, 17, 18, 19, 21, 22, 23, 25, 26, 27, 32, 33};
#else
static constexpr uint8_t kChipFamily = 1;
static constexpr uint8_t kSafePins[] = {2, 4, 5, 12, 13, 14};
#endif

static constexpr uint8_t kDefaultDataPin = LED_DATA_PIN;
static constexpr uint8_t kSupportedSectionMask = 0x03; // Layout (1) + Hardware (2)

CRGB leds[kMaximumLEDs];
uint8_t profile[kProfileBytes] = {};
uint32_t revision = 0;
bool hasProfile = false;
bool storageReady = false;
bool unsupportedProfile = false;
int8_t activeSlot = -1;
uint8_t outputLEDs = kDefaultLEDs;

uint8_t hwConfig[kHardwareBytes] = {};
uint32_t hwRevision = 0;
bool hasHardware = false;
bool unsupportedHardware = false;
int8_t activeHwSlot = -1;
uint8_t activeDataPin = kDefaultDataPin;
uint8_t activeColorOrder = 0; // 0=GRB, 1=RGB, 2=BRG, 3=RBG, 4=GBR, 5=BGR
uint8_t activeMaxBrightness = kDefaultMaxBrightness;

uint32_t restartAt = 0;

uint16_t read16(const uint8_t *data) {
  return uint16_t(data[0]) | (uint16_t(data[1]) << 8);
}

uint32_t read32(const uint8_t *data) {
  return uint32_t(read16(data)) | (uint32_t(read16(data + 2)) << 16);
}

void write16(uint8_t *data, uint16_t value) {
  data[0] = uint8_t(value);
  data[1] = uint8_t(value >> 8);
}

void write32(uint8_t *data, uint32_t value) {
  write16(data, uint16_t(value));
  write16(data + 2, uint16_t(value >> 16));
}

uint16_t crc16(const uint8_t *data, size_t length) {
  uint16_t crc = 0xffff;
  for (size_t i = 0; i < length; ++i) {
    crc ^= uint16_t(data[i]) << 8;
    for (uint8_t bit = 0; bit < 8; ++bit) {
      crc = (crc & 0x8000) ? uint16_t((crc << 1) ^ 0x1021) : uint16_t(crc << 1);
    }
  }
  return crc;
}

bool isSafePin(uint8_t pin) {
  for (uint8_t candidate : kSafePins) {
    if (candidate == pin) return true;
  }
  return false;
}

bool validProfile(const uint8_t *data) {
  const uint16_t physical = read16(data + 1);
  const uint16_t active = read16(data + 3);
  const uint8_t rows = data[5];
  const uint8_t columns = data[6];
  const uint16_t zones = 2 * (uint16_t(rows) + columns) - 4;
  if (data[0] != 1 || physical == 0 || physical > kMaximumLEDs ||
      rows < 2 || rows > 50 || columns < 2 || columns > 50 ||
      active == 0 || active > physical || active > zones ||
      read16(data + 7) >= zones || (data[9] & ~uint8_t(3))) return false;
  const uint16_t values[7] = {
      read16(data + 10), read16(data + 12), read16(data + 14),
      read16(data + 16), read16(data + 18), read16(data + 20),
      read16(data + 22)};
  return values[0] <= 20000 && values[1] >= 2500 && values[1] <= 30000 &&
         values[2] <= 20000 && values[3] <= 20000 && values[4] <= 20000 &&
         values[5] <= 10000 && values[6] <= 9500;
}

bool validHardwareConfig(const uint8_t *data) {
  return data[0] == 1 && isSafePin(data[1]) && data[2] == 0 &&
         data[3] <= 5 && data[4] >= 1 &&
         data[5] == 0 && data[6] == 0 && data[7] == 0;
}

bool readRawSlot(const char *esp32Key, const char *esp8266Path, uint8_t *record, size_t size) {
#if defined(ESP32)
  (void)esp8266Path;
  Preferences preferences;
  if (!preferences.begin("ambient-v3", true)) return false;
  const bool ok = preferences.getBytesLength(esp32Key) == size &&
                  preferences.getBytes(esp32Key, record, size) == size;
  preferences.end();
  return ok;
#else
  (void)esp32Key;
  File file = LittleFS.open(esp8266Path, "r");
  if (!file) return false;
  const bool ok = file.size() == size && file.read(record, size) == size;
  file.close();
  return ok;
#endif
}

bool writeRawSlot(const char *esp32Key, const char *esp8266Path, const uint8_t *record, size_t size) {
#if defined(ESP32)
  (void)esp8266Path;
  Preferences preferences;
  if (!preferences.begin("ambient-v3", false)) return false;
  const bool ok = preferences.putBytes(esp32Key, record, size) == size;
  preferences.end();
  return ok;
#else
  (void)esp32Key;
  File file = LittleFS.open(esp8266Path, "w");
  if (!file) return false;
  const bool ok = file.write(record, size) == size;
  file.close();
  return ok;
#endif
}

bool readProfileSlot(uint8_t slot, uint8_t *record) {
  return readRawSlot(slot == 0 ? "profileA" : "profileB",
                     slot == 0 ? "/al3-a.bin" : "/al3-b.bin", record, kRecordBytes);
}

bool writeProfileSlot(uint8_t slot, const uint8_t *record) {
  return writeRawSlot(slot == 0 ? "profileA" : "profileB",
                      slot == 0 ? "/al3-a.bin" : "/al3-b.bin", record, kRecordBytes);
}

bool readHardwareSlot(uint8_t slot, uint8_t *record) {
  return readRawSlot(slot == 0 ? "hwA" : "hwB",
                     slot == 0 ? "/cfg-hw-a.bin" : "/cfg-hw-b.bin", record, kHardwareRecordBytes);
}

bool writeHardwareSlot(uint8_t slot, const uint8_t *record) {
  return writeRawSlot(slot == 0 ? "hwA" : "hwB",
                      slot == 0 ? "/cfg-hw-a.bin" : "/cfg-hw-b.bin", record, kHardwareRecordBytes);
}

bool validEnvelope(const uint8_t *record, const char *magic, size_t size) {
  return memcmp(record, magic, 4) == 0 &&
         read16(record + size - 2) == crc16(record, size - 2);
}

void loadProfile() {
#if defined(ESP8266)
  LittleFSConfig config;
  config.setAutoFormat(false);
  LittleFS.setConfig(config);
  storageReady = LittleFS.begin();
#else
  Preferences preferences;
  storageReady = preferences.begin("ambient-v3", false);
  if (storageReady) preferences.end();
#endif
  if (!storageReady) return;
  uint8_t record[kRecordBytes];
  for (uint8_t slot = 0; slot < 2; ++slot) {
    if (!readProfileSlot(slot, record) || !validEnvelope(record, "AL3P", kRecordBytes)) continue;
    const uint32_t foundRevision = read32(record + 4);
    if (activeSlot < 0 || foundRevision > revision) {
      revision = foundRevision;
      activeSlot = slot;
      hasProfile = validProfile(record + 8);
      unsupportedProfile = !hasProfile;
      if (hasProfile) memcpy(profile, record + 8, kProfileBytes);
    }
  }
  if (hasProfile) outputLEDs = uint8_t(read16(profile + 1));

  uint8_t hwRec[kHardwareRecordBytes];
  for (uint8_t slot = 0; slot < 2; ++slot) {
    if (!readHardwareSlot(slot, hwRec) || !validEnvelope(hwRec, "BGC2", kHardwareRecordBytes)) continue;
    const uint32_t foundRevision = read32(hwRec + 4);
    if (activeHwSlot < 0 || foundRevision > hwRevision) {
      hwRevision = foundRevision;
      activeHwSlot = slot;
      hasHardware = validHardwareConfig(hwRec + 8);
      unsupportedHardware = !hasHardware;
      if (hasHardware) memcpy(hwConfig, hwRec + 8, kHardwareBytes);
    }
  }
  if (hasHardware) {
    activeDataPin = hwConfig[1];
    activeColorOrder = hwConfig[3];
    activeMaxBrightness = hwConfig[4];
  }
}

bool persistProfile(const uint8_t *newProfile) {
  const uint8_t target = activeSlot == 0 ? 1 : 0;
  uint8_t record[kRecordBytes];
  memcpy(record, "AL3P", 4);
  write32(record + 4, revision + 1);
  memcpy(record + 8, newProfile, kProfileBytes);
  write16(record + kRecordBytes - 2, crc16(record, kRecordBytes - 2));
  if (!writeProfileSlot(target, record)) return false;
  uint8_t check[kRecordBytes];
  if (!readProfileSlot(target, check) || memcmp(check, record, kRecordBytes) != 0 ||
      !validEnvelope(check, "AL3P", kRecordBytes) || !validProfile(check + 8)) return false;
  revision += 1;
  activeSlot = target;
  hasProfile = true;
  memcpy(profile, newProfile, kProfileBytes);
  return true;
}

bool persistHardware(const uint8_t *newHw) {
  const uint8_t target = activeHwSlot == 0 ? 1 : 0;
  uint8_t record[kHardwareRecordBytes];
  memcpy(record, "BGC2", 4);
  write32(record + 4, hwRevision + 1);
  memcpy(record + 8, newHw, kHardwareBytes);
  write16(record + kHardwareRecordBytes - 2, crc16(record, kHardwareRecordBytes - 2));
  if (!writeHardwareSlot(target, record)) return false;
  uint8_t check[kHardwareRecordBytes];
  if (!readHardwareSlot(target, check) || memcmp(check, record, kHardwareRecordBytes) != 0 ||
      !validEnvelope(check, "BGC2", kHardwareRecordBytes) || !validHardwareConfig(check + 8)) return false;
  hwRevision += 1;
  activeHwSlot = target;
  hasHardware = true;
  memcpy(hwConfig, newHw, kHardwareBytes);
  return true;
}

// FastLED runs in GRB order; remapping channels here supports all six orders without
// multiplying template instantiations.
CRGB makeColor(uint8_t r, uint8_t g, uint8_t b) {
  switch (activeColorOrder) {
    case 1: return CRGB(g, r, b); // RGB
    case 2: return CRGB(r, b, g); // BRG
    case 3: return CRGB(b, r, g); // RBG
    case 4: return CRGB(b, g, r); // GBR
    case 5: return CRGB(g, b, r); // BGR
    default: return CRGB(r, g, b); // GRB
  }
}

void initFastLED() {
  switch (activeDataPin) {
#if defined(ESP32)
    case 2:  FastLED.addLeds<WS2812B, 2, GRB>(leds, outputLEDs); break;
    case 4:  FastLED.addLeds<WS2812B, 4, GRB>(leds, outputLEDs); break;
    case 5:  FastLED.addLeds<WS2812B, 5, GRB>(leds, outputLEDs); break;
    case 13: FastLED.addLeds<WS2812B, 13, GRB>(leds, outputLEDs); break;
    case 14: FastLED.addLeds<WS2812B, 14, GRB>(leds, outputLEDs); break;
    case 16: FastLED.addLeds<WS2812B, 16, GRB>(leds, outputLEDs); break;
    case 17: FastLED.addLeds<WS2812B, 17, GRB>(leds, outputLEDs); break;
    case 18: FastLED.addLeds<WS2812B, 18, GRB>(leds, outputLEDs); break;
    case 19: FastLED.addLeds<WS2812B, 19, GRB>(leds, outputLEDs); break;
    case 21: FastLED.addLeds<WS2812B, 21, GRB>(leds, outputLEDs); break;
    case 22: FastLED.addLeds<WS2812B, 22, GRB>(leds, outputLEDs); break;
    case 23: FastLED.addLeds<WS2812B, 23, GRB>(leds, outputLEDs); break;
    case 25: FastLED.addLeds<WS2812B, 25, GRB>(leds, outputLEDs); break;
    case 26: FastLED.addLeds<WS2812B, 26, GRB>(leds, outputLEDs); break;
    case 27: FastLED.addLeds<WS2812B, 27, GRB>(leds, outputLEDs); break;
    case 32: FastLED.addLeds<WS2812B, 32, GRB>(leds, outputLEDs); break;
    case 33: FastLED.addLeds<WS2812B, 33, GRB>(leds, outputLEDs); break;
#else
    case 2:  FastLED.addLeds<WS2812B, 2, GRB>(leds, outputLEDs); break;
    case 4:  FastLED.addLeds<WS2812B, 4, GRB>(leds, outputLEDs); break;
    case 5:  FastLED.addLeds<WS2812B, 5, GRB>(leds, outputLEDs); break;
    case 12: FastLED.addLeds<WS2812B, 12, GRB>(leds, outputLEDs); break;
    case 13: FastLED.addLeds<WS2812B, 13, GRB>(leds, outputLEDs); break;
    case 14: FastLED.addLeds<WS2812B, 14, GRB>(leds, outputLEDs); break;
#endif
    default: FastLED.addLeds<WS2812B, LED_DATA_PIN, GRB>(leds, outputLEDs); break;
  }
  FastLED.setBrightness(activeMaxBrightness);
}

void sendFrame(Message message, const uint8_t *payload = nullptr, uint8_t length = 0) {
  uint8_t body[2 + kMaximumPayload];
  body[0] = message;
  body[1] = length;
  if (length) memcpy(body + 2, payload, length);
  const uint16_t checksum = crc16(body, size_t(length) + 2);
  Serial.write(kMagic, 4);
  Serial.write(body, size_t(length) + 2);
  Serial.write(uint8_t(checksum));
  Serial.write(uint8_t(checksum >> 8));
}

void sendError(ErrorCode code) {
  uint8_t value = code;
  sendFrame(kError, &value, 1);
}

void sendHello() {
  uint8_t storageState = storageReady ? 1 : 3;
#if defined(ESP8266)
  if (!storageReady) storageState = 0;
#endif
  if (unsupportedProfile) storageState = 2;
  uint8_t payload[8] = {1, uint8_t(kMaximumLEDs), 0, storageState, 0, 0, 0, 0};
#if defined(ESP32)
  write32(payload + 4, uint32_t(ESP.getEfuseMac()));
#else
  write32(payload + 4, ESP.getChipId());
#endif
  sendFrame(kHello, payload, sizeof(payload));
  const uint8_t features[] = {
      uint8_t(kFeatureAdalight | kFeatureConfigProtocol),
      BACKGLOW_FIRMWARE_VERSION_MAJOR,
      BACKGLOW_FIRMWARE_VERSION_MINOR,
      BACKGLOW_FIRMWARE_VERSION_PATCH};
  sendFrame(kFeatures, features, sizeof(features));
}

void sendCapabilities() {
  const uint8_t pinCount = uint8_t(sizeof(kSafePins));
  uint8_t payload[5 + sizeof(kSafePins)];
  payload[0] = kChipFamily;
  payload[1] = kDefaultDataPin;
  payload[2] = activeDataPin;
  payload[3] = kSupportedSectionMask;
  payload[4] = pinCount;
  memcpy(payload + 5, kSafePins, pinCount);
  sendFrame(kCapabilities, payload, uint8_t(sizeof(payload)));
}

void handleSetLayout(const uint8_t *payload, uint8_t length, bool asConfigSection) {
  if (unsupportedProfile) { sendError(kUnsupportedSchema); return; }
  if (length != 4 + kProfileBytes) { sendError(kMalformed); return; }
  if (!storageReady) { sendError(kStorageUnavailable); return; }
  if (read32(payload) != revision) { sendError(kRevisionConflict); return; }
  if (!validProfile(payload + 4)) { sendError(kInvalidProfile); return; }
  const uint8_t oldCount = outputLEDs;
  if (!hasProfile || memcmp(profile, payload + 4, kProfileBytes) != 0) {
    if (!persistProfile(payload + 4)) { sendError(kWriteFailed); return; }
  }
  if (asConfigSection) {
    uint8_t answer[5] = {kSectionLayout};
    write32(answer + 1, revision);
    sendFrame(kConfigSaved, answer, sizeof(answer));
  } else {
    uint8_t answer[4];
    write32(answer, revision);
    sendFrame(kSaved, answer, sizeof(answer));
  }
  if (oldCount != read16(profile + 1)) restartAt = millis() + 1800;
}

void handleSetHardware(const uint8_t *payload, uint8_t length) {
  if (unsupportedHardware) { sendError(kUnsupportedSchema); return; }
  if (length != 4 + kHardwareBytes) { sendError(kMalformed); return; }
  if (!storageReady) { sendError(kStorageUnavailable); return; }
  if (read32(payload) != hwRevision) { sendError(kRevisionConflict); return; }
  if (!validHardwareConfig(payload + 4)) { sendError(kInvalidProfile); return; }
  const bool pinChanged = payload[5] != activeDataPin;
  const bool orderChanged = payload[7] != activeColorOrder;
  const bool brightnessChanged = payload[8] != activeMaxBrightness;
  if (!hasHardware || memcmp(hwConfig, payload + 4, kHardwareBytes) != 0) {
    if (!persistHardware(payload + 4)) { sendError(kWriteFailed); return; }
  }
  uint8_t answer[5] = {kSectionHardware};
  write32(answer + 1, hwRevision);
  sendFrame(kConfigSaved, answer, sizeof(answer));
  if (pinChanged || orderChanged || brightnessChanged) restartAt = millis() + 1800;
}

void handleCommand(uint8_t message, const uint8_t *payload, uint8_t length) {
  if (message == kGetCapabilities) {
    if (length) { sendError(kMalformed); return; }
    sendCapabilities();
    return;
  }
  if (message == kInitializeStorage) {
    if (length) { sendError(kMalformed); return; }
#if defined(ESP8266)
    if (!storageReady && !unsupportedProfile) {
      storageReady = LittleFS.format() && LittleFS.begin();
    }
#endif
    if (!storageReady || unsupportedProfile) {
      sendError(unsupportedProfile ? kUnsupportedSchema : kStorageUnavailable);
    } else {
      sendHello();
      if (!hasProfile) sendFrame(kNoProfile);
    }
    return;
  }
  if (message == kGetConfig) {
    if (length != 1) { sendError(kMalformed); return; }
    const uint8_t section = payload[0];
    if (section == kSectionLayout) {
      if (unsupportedProfile) { sendError(kUnsupportedSchema); return; }
      if (!hasProfile) { sendFrame(kNoConfig, &section, 1); return; }
      uint8_t answer[1 + 4 + kProfileBytes] = {section};
      write32(answer + 1, revision);
      memcpy(answer + 5, profile, kProfileBytes);
      sendFrame(kConfig, answer, sizeof(answer));
      return;
    }
    if (section == kSectionHardware) {
      if (unsupportedHardware) { sendError(kUnsupportedSchema); return; }
      if (!hasHardware) { sendFrame(kNoConfig, &section, 1); return; }
      uint8_t answer[1 + 4 + kHardwareBytes] = {section};
      write32(answer + 1, hwRevision);
      memcpy(answer + 5, hwConfig, kHardwareBytes);
      sendFrame(kConfig, answer, sizeof(answer));
      return;
    }
    sendError(kUnsupportedSchema);
    return;
  }
  if (message == kSetConfig) {
    if (length < 5) { sendError(kMalformed); return; }
    const uint8_t section = payload[0];
    if (section == kSectionLayout) { handleSetLayout(payload + 1, uint8_t(length - 1), true); return; }
    if (section == kSectionHardware) { handleSetHardware(payload + 1, uint8_t(length - 1)); return; }
    sendError(kUnsupportedSchema);
    return;
  }
  if (unsupportedProfile) { sendError(kUnsupportedSchema); return; }
  if (message == kGetProfile) {
    if (length) { sendError(kMalformed); return; }
    if (!hasProfile) { sendFrame(kNoProfile); return; }
    uint8_t answer[4 + kProfileBytes];
    write32(answer, revision);
    memcpy(answer + 4, profile, kProfileBytes);
    sendFrame(kProfile, answer, sizeof(answer));
    return;
  }
  if (message == kSetProfile) { handleSetLayout(payload, length, false); }
}

// The parsers only recognize a new command at a boundary between complete
// LED records or Adalight frames. Arbitrary RGB bytes cannot become control commands.
uint8_t legacyState = 0;
uint8_t adalightState = 0;
uint8_t adalightHigh = 0, adalightLow = 0;
uint32_t adalightBytes = 0, adalightReceived = 0;
uint8_t ledIndex = 0, red = 0, green = 0;
uint8_t frameLEDs = 0;
uint8_t prefixLength = 0; // Bytes of "AL3" or "Ada" seen at a boundary.
uint8_t prefixKind = 0;   // 'L' for AL3, 'd' for Ada.
uint8_t controlState = 0;
uint8_t controlMessage = 0, controlLength = 0, controlUsed = 0;
uint8_t controlPayload[kMaximumPayload];
uint8_t controlBody[2 + kMaximumPayload];
uint8_t checksumLow = 0;

void finishAdalightFrame() {
  const uint32_t received = adalightBytes / 3;
  for (uint32_t index = received; index < outputLEDs; ++index) leds[index] = CRGB::Black;
  FastLED.show();
  adalightState = 0;
}

void consumeAdalight(uint8_t byte) {
  switch (adalightState) {
    case 1: adalightHigh = byte; adalightState = 2; return;
    case 2: adalightLow = byte; adalightState = 3; return;
    case 3:
      if (byte != uint8_t(adalightHigh ^ adalightLow ^ 0x55)) { adalightState = 0; return; }
      adalightBytes = (((uint32_t(adalightHigh) << 8) | adalightLow) + 1) * 3;
      adalightReceived = 0;
      adalightState = 4;
      return;
    default: {
      // LEDs beyond the strip are read and dropped so the stream stays in step.
      const uint32_t index = adalightReceived / 3;
      if (index < outputLEDs) {
        const uint8_t channel = adalightReceived % 3;
        if (channel == 0) red = byte;
        else if (channel == 1) green = byte;
        else leds[index] = makeColor(red, green, byte);
      }
      if (++adalightReceived == adalightBytes) finishAdalightFrame();
    }
  }
}

void consume(uint8_t byte) {
  if (adalightState != 0) { consumeAdalight(byte); return; }
  if (controlState != 0) {
    if (controlState == 1) { controlMessage = byte; controlBody[0] = byte; controlState = 2; return; }
    if (controlState == 2) {
      controlLength = byte;
      controlBody[1] = byte;
      controlUsed = 0;
      controlState = byte > kMaximumPayload ? 0 : (byte == 0 ? 4 : 3);
      return;
    }
    if (controlState == 3) {
      controlPayload[controlUsed] = byte;
      controlBody[2 + controlUsed] = byte;
      if (++controlUsed == controlLength) controlState = 4;
      return;
    }
    if (controlState == 4) { checksumLow = byte; controlState = 5; return; }
    controlState = 0;
    if (uint16_t(checksumLow) + (uint16_t(byte) << 8) ==
        crc16(controlBody, size_t(controlLength) + 2)) {
      handleCommand(controlMessage, controlPayload, controlLength);
    }
    return;
  }
  if (legacyState != 0) {
    switch (legacyState) {
      case 1: legacyState = byte == 'e' ? 2 : 0; break;
      case 2:
        if (byte == 's') {
          for (uint16_t index = frameLEDs; index < outputLEDs; ++index) leds[index] = CRGB::Black;
          FastLED.show();
          frameLEDs = 0;
          legacyState = 0;
        }
        else legacyState = byte == 'd' ? 3 : 0;
        break;
      case 3: ledIndex = byte; legacyState = byte < outputLEDs ? 4 : 0; break;
      case 4: red = byte; legacyState = 5; break;
      case 5: green = byte; legacyState = 6; break;
      case 6:
        leds[ledIndex] = makeColor(red, green, byte);
        if (ledIndex >= frameLEDs) frameLEDs = ledIndex + 1;
        legacyState = 0;
        break;
    }
    return;
  }
  if (prefixLength == 1 && (byte == 'L' || byte == 'd')) {
    prefixKind = byte;
    prefixLength = 2;
    return;
  }
  if (prefixLength == 2 && prefixKind == 'L' && byte == '3') { prefixLength = 3; return; }
  if (prefixLength == 2 && prefixKind == 'd' && byte == 'a') {
    prefixLength = 0;
    adalightState = 1;
    return;
  }
  if (prefixLength == 3 && byte == '?') { prefixLength = 0; sendHello(); return; }
  if (prefixLength == 3 && byte == '!') { prefixLength = 0; controlState = 1; return; }
  prefixLength = byte == 'A' ? 1 : 0;
  if (prefixLength) return;
  if (byte == 'l') legacyState = 1;
}

void setup() {
  Serial.begin(230400);
  loadProfile();
  initFastLED();
  fill_solid(leds, outputLEDs, CRGB::Black);
  FastLED.show();
  sendHello();
}

void loop() {
  while (Serial.available() > 0) consume(uint8_t(Serial.read()));
  if (restartAt && int32_t(millis() - restartAt) >= 0) ESP.restart();
}
