# Backglow Controller v3

This firmware adds a persistent controller profile and Adalight frames to the
historical `led`/`les` color stream. It targets generic **ESP32 Dev Module** (`esp32dev`, data pin GPIO18),
**NodeMCU ESP8266** (`nodemcuv2`, data pin GPIO5) and **Arduino Uno and Nano**
(`uno`, `nanoatmega328`, ATmega328P at 16 MHz, data pin D6). The pin and board must be
checked against the actual wiring before flashing. No environment is an
automatic board detector. Serial speed is 230400 baud on ESP boards and 250000 baud
on the ATmega328P (see below); the strip type is WS2812B with GRB order. The output
limit remains 50/255, matching the old sketch.
The separate legacy Arduino sketch is preserved unchanged.

Build with PlatformIO from this directory:

```sh
pio run -e esp32dev -e nodemcuv2 -e uno
```

The host-side firmware checks run without a board; `scripts/check.sh` runs both:

```sh
clang++ -std=c++17 -DESP32 -DLED_DATA_PIN=18 -I tests/stubs \
  tests/host_protocol.cpp -o /tmp/backglow-protocol && /tmp/backglow-protocol
clang++ -std=c++17 -D__AVR_ATmega328P__ -DBACKGLOW_HOST_TEST -DLED_DATA_PIN=6 -I tests/stubs \
  tests/host_avr.cpp -o /tmp/backglow-avr && /tmp/backglow-avr
```

## Arduino Uno and Nano

Uno and Nano share one image. The app installs it under **Gerät → Firmware** (choose
**Arduino Uno / Nano**) through the board's own bootloader, which speaks STK500 version 1:
Optiboot at 115200 baud on the Uno and newer Nanos, the older ATmegaBOOT at 57600 baud on
many Nanos. The app tries both, checks the chip signature before writing, reads every page
back afterwards and leaves bootloader and EEPROM alone. The CLI does the same:

```sh
Backglow flash --port /dev/cu.usbserial-… --image uno
```

ATmegaBOOT runs 2.1 % fast at 57600 baud, and the CH340 on most Nanos then garbles about
one byte in a hundred. The app repeats a page or a read when an answer is garbled and reads
back in 16-byte steps there, so a Nano takes about 25 seconds instead of 4 on the Uno.

PlatformIO or the Arduino IDE work as well:

```sh
pio run -e uno -t upload --upload-port /dev/cu.usbmodem…            # Uno
pio run -e nanoatmega328 -t upload --upload-port /dev/cu.usbserial-… # Nano, old bootloader (57600)
```

Nanos with the newer Optiboot bootloader upload with `-e nanoatmega328new` after adding
that environment, or with **Processor → ATmega328P** in the Arduino IDE.

- **Baud rate 250000.** A 16 MHz ATmega328P can only approximate 230400 (it runs at
  222222, −3.5 %). The Uno's ATmega16U2 shares that error, but the CH340 on most Nanos
  does not, and commands from the Mac get lost. 250000 divides 16 MHz exactly. When the
  firmware does not answer at the configured rate, the app tries 230400 and 250000 on
  the open port and keeps the one that answers.
- **Data pin.** D2 to D13 can be chosen at runtime; D0 and D1 carry the serial link.
  FastLED needs one compiled driver per pin, which does not fit into 2 KB of RAM, so
  the ATmega328P drives the strip with Adafruit NeoPixel, which takes the pin at runtime.
- **Storage.** Profile and hardware sections use the same two-slot scheme in EEPROM
  (bytes 16–159). `EEPROM.update` only writes changed bytes.
- **Chip ID.** The ATmega328P has no serial number. A random ID is drawn on the first
  start and kept in EEPROM bytes 0–9.
- **Restart.** A changed LED count or hardware section restarts the sketch with a jump to
  address 0 instead of the watchdog, which hangs Nanos with the old bootloader.
- **Receiving while the strip updates.** Interrupts are off while the ATmega328P writes
  the LEDs (about 30 µs per LED), so bytes arriving then are lost. The app leaves that
  time between frames, and a pause of 40 ms in the stream ends any partial frame on
  every board.

The app installs these images itself under **Gerät → Firmware**. To build the images
it ships, run `./scripts/build-firmware.sh` from the repository root; it writes one
image per board (`esp32dev` and `nodemcuv2`) with `manifest.json` to
`AppBundle/Firmware`. The LED data pin, color order and brightness cap can be changed
at runtime through the versioned configuration protocol without reflashing.
The version in `src/version.h` is reported to the app in the features frame.

PlatformIO's ESP8266 toolchain is built for Intel Macs only and needs Rosetta on
Apple silicon. Without Rosetta, build on a Linux host over SSH: PlatformIO is set up
there under `/opt/backglow-firmware` on first use and the images are copied back.

```sh
BACKGLOW_BUILD_HOST=my-linux-host ./scripts/build-firmware.sh
```

## Profile behavior

- When the app connects, it sends `AL3?`. The new firmware replies with protocol
  version, capacity, storage support and a chip identifier. Old firmware ignores
  the probe and continues receiving colors.
- A saved profile is loaded automatically into the app. A fresh controller has no
  saved profile, so the app keeps its local configuration until **Aktuelle
  Einrichtung speichern** is pressed.
- A write requires the revision read from the controller. The controller checks
  the profile, writes the other of two CRC-protected storage slots and verifies
  the bytes. The app then reads the profile back and compares it to the requested
  values. Identical profiles are not written again.
- ESP32 uses Preferences/NVS. ESP8266 uses LittleFS. The ATmega328P uses EEPROM. The two-slot scheme retains
  the previously valid profile if a write is interrupted. This still needs power
  interruption testing on real hardware. A changed physical LED
  count triggers a controller restart after the save acknowledgement, so FastLED
  starts with the new strip length. The app receives a new hello after restart.
- On ESP8266, a filesystem that cannot be mounted is **not** formatted at boot.
  The app offers an explicit storage setup action for this case. It formats that
  filesystem area, including any files already there. An unknown profile schema
  blocks writes rather than silently replacing the profile.

The controller stores physical and active LED counts, tile rows and columns,
start offset, reverse order, black bar handling, and color calibration. Display
selection, capture settings, serial path and baud rate remain local to each Mac.
The profile is for one LED setup per controller. Associating multiple monitors
with one controller is not part of this protocol version.

## AL3 wire format

All multibyte integers are little endian. A control frame is `AL3!`, message
type (1 byte), payload length (1 byte, maximum 64), payload and CRC16 CCITT
FALSE (polynomial 0x1021, initial 0xFFFF) over message type, length and payload.
The probe `AL3?` is the only unframed command. Message types are: hello 1,
get profile 2, profile 3, set profile 4, saved 5, error 6, no profile 7,
initialize storage 8, features 9, get config 10, config 11, set config 12,
no config 13, config saved 14, get capabilities 15, capabilities 16. The firmware
sends a features frame right after every hello. Its payload holds one byte of flags
(bit 0: Adalight color frames, bit 1: versioned configuration protocol) and the
firmware version as major, minor and patch bytes. Apps up to 3.3 ignore unknown
message types and feature bits. Initialization is only available after a valid
hello from the selected controller.

### Versioned configuration sections

Messages 10–16 expose typed, versioned configuration sections independent of the
color stream (`Adalight` or `led`/`les`) and transport:

- **Section 1 (layout & calibration, schema 1, 24 bytes):** Identical to the legacy
  AL3 profile and backed by the same two-slot storage (`profileA`/`profileB` in ESP32
  NVS, `/al3-a.bin`/`/al3-b.bin` in ESP8266 LittleFS). Legacy messages 2–5 continue
  to read and write this section.
- **Section 2 (hardware, schema 1, 8 bytes):** `schema (1)`, `dataPin (u8)`,
  `ledType (u8: 0 = WS2812B)`, `colorOrder (u8: 0=GRB, 1=RGB, 2=BRG, 3=RBG, 4=GBR, 5=BGR)`,
  `maxBrightness (u8: 1..255)`, and three reserved zero bytes. Stored in its own
  CRC-protected A/B slots (`hwA`/`hwB` or `/cfg-hw-a.bin`/`/cfg-hw-b.bin`). Only
  pins from the board's safe whitelist reported by `capabilities` (16) are
  accepted. Changing pin, color order or brightness triggers a clean restart after
  saving so the LED driver initializes with the new hardware settings.
- **Capabilities (16):** chip family (1 ESP8266, 2 ESP32, 3 ATmega328P), default
  pin, active pin, bit mask of supported sections, number of pins, then the pins.

The 24-byte profile is: schema version (1), physical LED count (u16), active LED
count (u16), rows (u8), columns (u8), start offset (u16), flags (u8: reverse bit
0, black bars bit 1), then seven u16 color values in the order saturation,
gamma, red, green, blue, brightness, smoothing. Color values are multiplied by
10,000. Profile reads and writes prepend the u32 revision. No-profile and get
messages have empty payloads. Successful saves return the u32 revision. Errors
return a code: 1 malformed, 2 storage unavailable, 3 revision conflict,
4 invalid profile, 5 write failed, 6 unsupported schema.

## Color frames

The firmware accepts two color streams and switches between them frame by frame:

- **Adalight**: `Ada`, the high and low byte of (LED count − 1), the XOR of those
  two bytes with `0x55`, then R, G, B for each LED. LEDs beyond the strip are read
  and dropped, LEDs the frame does not cover are switched off. A frame with a wrong
  checksum is ignored. The app sends Adalight once the features frame reports it.
- **led/les**: `led`, a one-byte index and R, G, B per LED, then `les` to show the
  frame. Kept for apps up to 3.3.

Commands (`AL3?`, `AL3!`) and new color frames are only recognized between complete
frames, so color bytes can never be read as a command.
