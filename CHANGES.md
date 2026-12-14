# Changes

What changed in each Backglow version, newest first. The release notes for each version on GitHub are in [`docs/releases`](docs/releases).

## Unreleased

### Fixed

- In taller laptop windows, the website now shows the introduction below the monitor from the start. Both stay in place until the camera tour ends.
- On phones, the soft fade at the top of the monitor scene stays through the whole camera tour instead of ending in a hard edge below the navigation bar.

## 3.5.0 – 2026-12-13

Released with everything from 3.4.0, which was never published. App and firmware now share the version number.

### New

- Arduino Uno and Nano (ATmega328P) work as controllers next to the ESP32 and ESP8266. They run the Backglow firmware with Adalight, the LED profile and the hardware settings, stored in EEPROM, at 250000 baud; the data pin can be D2 to D13.
- Firmware installation in the app: **Gerät → Firmware** writes the firmware that ships with Backglow over USB to an ESP32, ESP8266, Arduino Uno or Nano. The chip is checked before anything is written, ESP32 and Arduino images are read back afterwards, and saved controller settings are kept. No Python, PlatformIO, esptool or Arduino IDE needed. On the Arduino the board's own bootloader (Optiboot or the older ATmegaBOOT of many Nanos) stays untouched.
- Hardware settings on the controller (firmware 3.5.0): change the LED data pin (from the chip's safe pins), the color order (`GRB`, `RGB`, `BRG`, `RBG`, `GBR`, `BGR`) and the brightness cap under **Gerät → Hardware-Konfiguration** without reflashing. One firmware image per board covers every pin. Saved layout profiles and older apps stay compatible.
- Adalight: Backglow can send colors in the Adalight format, which WLED, HyperHDR's HyperSerial and many Arduino sketches understand. Choose it under **Gerät → Protokoll**. The default, **Automatisch**, uses Adalight with Backglow's firmware from this version and the older `led`/`les` stream otherwise. Adalight needs less than half the bytes per LED, so the output rate can roughly double at the same baud rate.
- The app finds the baud rate of Backglow's firmware by itself: if the controller does not answer at the set rate, it tries 230400 and 250000 and keeps the one that answers. 250000 is now offered under **Gerät → Baudrate**.
- The firmware reports its version, shown next to the version in the app.
- Built-in command line tool: `Backglow ports|images|probe|flash|storage-init|config|verify|connect` uses the app's own USB discovery, firmware installer and protocol. `Backglow connect` connects the way the app does, including the baud rate search.
- Website: one continuous 3D view from the first frame through the camera move, with the movie on the display and the synchronized LED strip behind it. You can pause the movie or switch the lights off separately. A short clip from Blender Studio's *Singularity* plays on the display; the preview simulates 108 WS2812B LEDs using Backglow's color processing. A still image is available for reduced motion.
- The website opens in your browser's language, German or English, when you arrive from outside. The language link is in the footer, and the header stays on screen on phones.

### Fixed

- The app leaves the controller time to write the LEDs between frames, so long strips stay in step on boards that cannot receive meanwhile.
- The firmware drops a frame cut short by lost bytes after a 40 ms pause instead of waiting inside it.
- The app and the command line tool could not open a port at rates above 230400 baud, such as 250000.
- USB serial discovery no longer reads descriptors from a parent USB hub when a device lacks a product or vendor name.
- On iPhones in Low Power Mode, the website showed a black display until the movie played. It now shows the lit display, and the first tap starts the movie.

## 3.3.0 – 2026-11-21

Released with everything from 3.2.0 and 3.2.1, which were never published.

### New

- Single-color mode: a color field for hue and saturation and a white slider from cool (9000 K) to warm (2000 K), in the window and in the menu bar. The presets and the system color picker stay.

### Fixed

- The menu bar panel shrinks again when its content gets shorter, instead of floating in a taller, transparent window.

## 3.2.1 – 2026-11-05 (not published)

Carries everything from 3.2.0, which was tagged but never published.

### Fixed

- No more flickering when the Mac is busy. After a late output tick the color smoothing could swing back and forth; it now stays stable for any time step.
- Backglow throttles itself. When output ticks come late or frame analysis cannot keep up, it lowers the capture and output rate in steps down to a quarter, and raises it again once the Mac has caught up. After a hang it holds the current colors and fades back in once ticks are steady. The Diagnostics page shows the current **Output rate**.
- macOS no longer slows Backglow down with App Nap while the lights are on.
- With the window open, the live preview no longer redraws at the LED rate. CPU load drops from about 90 % to about 20 %.

## 3.2.0 – 2026-10-13 (tagged, not published)

### New

- Menu bar control: switch the lights on and off, choose screen or single color, pick a color and set the brightness. With the window closed, Backglow keeps running in the menu bar without a Dock icon.
- Open at login (Automation page). Started at login, Backglow opens no window.
- Automatic connection: remember a display and controller as a pair. Whenever both are plugged in, Backglow connects and switches on; when either is unplugged, the lights go off. Only the remembered controller is opened. With the v3 firmware its chip ID has to match before any data is sent.
- Single-color mode: every LED shows one color, with presets and a free color picker, without screen capture.
- The LEDs go dark while the displays sleep and when Backglow quits.
- The display picker shows the monitor's name.

## 3.1.0 – 2026-10-13

- Runs on macOS 14 Sonoma and later, not only on macOS 26. Liquid Glass on macOS 26, standard materials on 14 and 15.

## 3.0.2 – 2026-10-12

- Signed with Developer ID and notarized by Apple, so it opens without a Gatekeeper warning. The Screen Recording permission now stays across updates.

## 3.0.1 – 2026-10-12

- Fixed a crash at launch: the downloaded app could not find its GPU shader.

## 3.0.0 – 2026-10-12

First release under the name Backglow, a native rewrite of the earlier macOS Ambient Lighting app.

- Native SwiftUI app with sidebar and Liquid Glass, in English and German.
- ScreenCaptureKit capture and GPU zone averaging with Metal, with a CPU fallback.
- Live preview with numbered zones and the calculated LED colors.
- Letterbox detection that ignores black bars only once they are stable.
- Spring smoothing on its own output clock and an anti-flicker filter, following HyperHDR.
- Color calibration with eight reference colors, color temperature, minimum backlight and a power limit.
- New ESP32/ESP8266 firmware that keeps the LED layout and colors in a profile on the controller; the original `led`/`les` sketch still works.
- Settings from builds named *AmbientLightingV3* are imported on first launch.
