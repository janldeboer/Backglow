import XCTest
@testable import BackglowCore

final class LightingCoreTests: XCTestCase {
    func testPerimeterMappingKeepsLEDOrderAndEdgePixels() {
        var configuration = LightingConfiguration()
        configuration.rows = 3
        configuration.columns = 4
        configuration.ledCount = 10
        configuration.startOffset = 0
        configuration.reversed = false
        let zones = PerimeterLayout.zones(width: 401, height: 301, configuration: configuration)
        XCTAssertEqual(zones.count, 10)
        XCTAssertEqual(zones.map { [$0.row, $0.column] }, [
            [0,0], [0,1], [0,2], [0,3], [1,3],
            [2,3], [2,2], [2,1], [2,0], [1,0]
        ])
        XCTAssertEqual(zones[3].rect.x + zones[3].rect.width, 401)
        XCTAssertEqual(zones[5].rect.y + zones[5].rect.height, 301)
        XCTAssertEqual(Set(zones.map(\.id)).count, zones.count)
    }

    func testOffsetReverseAndContentBounds() {
        var configuration = LightingConfiguration()
        configuration.rows = 2
        configuration.columns = 3
        configuration.ledCount = 3
        configuration.startOffset = -1
        configuration.reversed = true
        let zones = PerimeterLayout.zones(
            width: 300, height: 200, configuration: configuration,
            contentRect: PixelRect(x: 30, y: 20, width: 240, height: 160)
        )
        XCTAssertEqual(zones.map { [$0.row, $0.column] }, [[0,1], [0,0], [1,0]])
        XCTAssertEqual(zones[0].rect, PixelRect(x: 110, y: 20, width: 80, height: 80))
    }

    func testAverageUsesAllPixelsAndRespectsRowStride() {
        let bytes: [UInt8] = [
            0, 0, 255, 255, 255, 0, 0, 255, 99, 99, 99, 99,
            0, 255, 0, 255, 255, 255, 255, 255, 99, 99, 99, 99
        ]
        let result = bytes.withUnsafeBytes {
            PixelAnalysis.average(
                bytes: $0, bytesPerRow: 12, imageWidth: 2, imageHeight: 2,
                rect: PixelRect(x: 0, y: 0, width: 2, height: 2)
            )
        }
        XCTAssertEqual(result.red, 0.5, accuracy: 0.001)
        XCTAssertEqual(result.green, 0.5, accuracy: 0.001)
        XCTAssertEqual(result.blue, 0.5, accuracy: 0.001)
    }

    func testAverageMixesLightNotCodeValues() {
        let bytes: [UInt8] = [0, 0, 0, 255, 255, 255, 255, 255]
        let result = bytes.withUnsafeBytes {
            PixelAnalysis.average(
                bytes: $0, bytesPerRow: 8, imageWidth: 2, imageHeight: 1,
                rect: PixelRect(x: 0, y: 0, width: 2, height: 1)
            )
        }
        XCTAssertEqual(result.red, 0.5, accuracy: 0.001)
        XCTAssertEqual(result.srgbEncoded.red, 0.735, accuracy: 0.001)
        XCTAssertEqual(SRGB.toNonlinear(SRGB.toLinear(0.3)), 0.3, accuracy: 0.0001)
    }

    func testCalibrationAndSmoothing() {
        var calibration = ColorCalibration()
        calibration.saturation = 0
        let gray = ColorProcessing.corrected(LightingRGB(red: 1, green: 0, blue: 0), with: calibration)
        XCTAssertEqual(gray.red, gray.green, accuracy: 0.001)
        XCTAssertEqual(gray.green, gray.blue, accuracy: 0.001)
        calibration.saturation = 1
        calibration.redGain = 0.5
        let red = ColorProcessing.corrected(LightingRGB(red: 1, green: 0, blue: 0), with: calibration)
        XCTAssertEqual(red.red, 0.5, accuracy: 0.001)
    }

    func testSpringSmoothingIsTimeBasedAndLimitsLumaRate() {
        var smoother = SpringColorSmoother()
        smoother.configure(smoothing: 0.25)
        smoother.setTarget([.black])
        smoother.setTarget([LightingRGB(red: 1, green: 1, blue: 1)])
        // Same elapsed time at two tick rates must give nearly the same color.
        var fast = smoother
        var slow = smoother
        var fastColor = LightingRGB.black
        var slowColor = LightingRGB.black
        for _ in 0..<12 { fastColor = fast.advance(by: 1.0 / 60)[0] }
        for _ in 0..<6 { slowColor = slow.advance(by: 1.0 / 30)[0] }
        XCTAssertEqual(fastColor.red, slowColor.red, accuracy: 0.05)
        // 0.2 s at 1.5 luma per second allows at most 0.3.
        XCTAssertLessThanOrEqual(fastColor.green, 0.3 + 0.001)
        XCTAssertGreaterThan(fastColor.green, 0.1)
        var settled = LightingRGB.black
        for _ in 0..<240 { settled = fast.advance(by: 1.0 / 60)[0] }
        XCTAssertTrue(fast.isSettled)
        XCTAssertEqual(settled, LightingRGB(red: 1, green: 1, blue: 1))

        var off = SpringColorSmoother()
        off.configure(smoothing: 0)
        off.setTarget([.black])
        off.setTarget([LightingRGB(red: 1, green: 0, blue: 0)])
        XCTAssertEqual(off.advance(by: 0.016)[0].red, 1)
    }

    func testSpringStaysStableWhenTicksComeLate() {
        // Late ticks (main thread busy) once made the spring oscillate: damping × dt > 2.
        for smoothing in [0.05, 0.25, 0.6] {
            var smoother = SpringColorSmoother()
            smoother.configure(smoothing: smoothing)
            smoother.setTarget([.black])
            smoother.setTarget([LightingRGB(red: 0.2, green: 0.8, blue: 0.4)])
            var previous = 0.0
            for step in 0..<60 {
                let color = smoother.advance(by: step.isMultiple(of: 3) ? 0.1 : 0.016)[0]
                XCTAssertLessThanOrEqual(color.green, 0.8 + 0.001, "overshoot at smoothing \(smoothing)")
                XCTAssertGreaterThanOrEqual(color.green, previous - 0.001, "reversal at smoothing \(smoothing)")
                previous = color.green
            }
            XCTAssertEqual(previous, 0.8, accuracy: 0.01)
        }
    }

    func testGovernorThrottlesWhenTicksComeLateAndRecovers() {
        var governor = PerformanceGovernor()
        var now = 0.0
        let interval = 1.0 / 60
        for _ in 0..<120 {
            now += interval
            governor.recordTick(at: now, expectedInterval: interval)
        }
        XCTAssertEqual(governor.state, .normal)
        // Every third tick arrives two intervals late.
        for tick in 0..<240 {
            now += tick % 3 == 0 ? interval * 3 : interval
            governor.recordTick(at: now, expectedInterval: interval)
        }
        XCTAssertEqual(governor.state, .throttled)
        XCTAssertLessThan(governor.rateFactor, 1)
        XCTAssertGreaterThanOrEqual(governor.rateFactor, PerformanceGovernor.minimumRateFactor)
        // Steady again: back to full rate after the recovery holds.
        for _ in 0..<(60 * 40) {
            now += interval
            governor.recordTick(at: now, expectedInterval: interval)
        }
        XCTAssertEqual(governor.state, .normal)
        XCTAssertEqual(governor.rateFactor, 1)
    }

    func testGovernorFreezesAfterHangUntilSteady() {
        var governor = PerformanceGovernor()
        var now = 0.0
        let interval = 1.0 / 60
        for _ in 0..<30 {
            now += interval
            governor.recordTick(at: now, expectedInterval: interval)
        }
        now += 0.4 // The main thread hung.
        governor.recordTick(at: now, expectedInterval: interval)
        XCTAssertEqual(governor.state, .frozen)
        XCTAssertEqual(governor.rateFactor, 0.5)
        for _ in 0..<30 {
            now += interval
            governor.recordTick(at: now, expectedInterval: interval)
        }
        XCTAssertEqual(governor.state, .frozen, "half a second of steady ticks is not enough")
        for _ in 0..<40 {
            now += interval
            governor.recordTick(at: now, expectedInterval: interval)
        }
        XCTAssertEqual(governor.state, .throttled)
    }

    func testGovernorThrottlesWhenAnalysisCannotKeepUp() {
        var governor = PerformanceGovernor()
        var now = 0.0
        let interval = 1.0 / 60
        for _ in 0..<60 {
            governor.recordAnalysis(seconds: 0.04, frameInterval: 1.0 / 30)
            now += interval
            governor.recordTick(at: now, expectedInterval: interval)
        }
        XCTAssertEqual(governor.state, .throttled)
        XCTAssertEqual(governor.rateFactor, 0.5)
    }

    func testAntiFlickerHoldsSubStepNoise() {
        var filter = AntiFlickerFilter()
        let base = LightingRGB(red: 0.1, green: 0.1, blue: 0.1)
        _ = filter.apply([base])
        let noisy = LightingRGB(red: 0.1 + 0.4 / 255, green: 0.1, blue: 0.1)
        XCTAssertEqual(filter.apply([noisy]), [base])
        let moved = LightingRGB(red: 0.1 + 0.6 / 255, green: 0.1, blue: 0.1)
        XCTAssertEqual(filter.apply([moved]), [moved])
    }

    func testOutputFrequencyFollowsSerialBandwidth() {
        XCTAssertEqual(SerialPacket.outputFrequency(ledCount: 70, baudRate: 230_400), 42.06, accuracy: 0.01)
        XCTAssertEqual(SerialPacket.outputFrequency(ledCount: 20, baudRate: 2_000_000), 60)
        XCTAssertEqual(SerialPacket.outputFrequency(ledCount: 255, baudRate: 9_600), 15)
    }

    func testAdalightFrameHasHeaderChecksumAndCoversTheStrip() {
        let red = LightingRGB(red: 1, green: 0, blue: 0)
        let bytes = Array(SerialPacket.frame(colors: [red, .black, red], maximumLEDs: 4, protocol: .adalight))
        // 4 LEDs: count - 1 = 3, checksum 0x00 ^ 0x03 ^ 0x55 = 0x56; the fourth LED is sent black.
        XCTAssertEqual(bytes, [65, 100, 97, 0, 3, 0x56, 255, 0, 0, 0, 0, 0, 255, 0, 0, 0, 0, 0])
        let truncated = Array(SerialPacket.adalightFrame(colors: [red, red, red], ledCount: 1))
        XCTAssertEqual(truncated, [65, 100, 97, 0, 0, 0x55, 255, 0, 0])
        let long = Array(SerialPacket.adalightFrame(colors: [], ledCount: 300))
        XCTAssertEqual(Array(long.prefix(6)), [65, 100, 97, 1, 43, 1 ^ 43 ^ 0x55])
        XCTAssertEqual(long.count, 6 + 900)
        XCTAssertTrue(SerialPacket.adalightFrame(colors: [red], ledCount: 0).isEmpty)
    }

    func testFrameSizeAndRateDependOnProtocol() {
        XCTAssertEqual(SerialPacket.frameByteCount(colorCount: 120, maximumLEDs: 120, protocol: .legacy), 843)
        XCTAssertEqual(SerialPacket.frameByteCount(colorCount: 120, maximumLEDs: 120, protocol: .adalight), 366)
        // Adalight pads to the physical strip, led/les sends only the active LEDs.
        XCTAssertEqual(SerialPacket.frameByteCount(colorCount: 59, maximumLEDs: 70, protocol: .adalight), 216)
        XCTAssertEqual(SerialPacket.frameByteCount(colorCount: 59, maximumLEDs: 70, protocol: .legacy), 416)
        XCTAssertEqual(SerialPacket.outputFrequency(frameBytes: 843, baudRate: 230_400), 24.6, accuracy: 0.01)
        XCTAssertEqual(SerialPacket.outputFrequency(frameBytes: 366, baudRate: 230_400), 56.66, accuracy: 0.01)
        // 255 LEDs as Adalight at 250000 baud: 30.84 ms on the wire plus 7.95 ms to drive the
        // strip, during which an ATmega328P receives nothing.
        XCTAssertEqual(SerialPacket.outputFrequency(frameBytes: 771, baudRate: 250_000), 29.18, accuracy: 0.01)
        XCTAssertEqual(SerialPacket.outputFrequency(frameBytes: 771, baudRate: 250_000, showLEDs: 255),
                       23.20, accuracy: 0.01)
    }

    func testAutomaticProtocolFollowsTheFirmware() {
        XCTAssertEqual(SerialProtocol.automatic.resolved(controllerSupportsAdalight: false), .legacy)
        XCTAssertEqual(SerialProtocol.automatic.resolved(controllerSupportsAdalight: true), .adalight)
        XCTAssertEqual(SerialProtocol.legacy.resolved(controllerSupportsAdalight: true), .legacy)
        XCTAssertEqual(SerialProtocol.adalight.resolved(controllerSupportsAdalight: false), .adalight)
    }

    func testProtocolSettingDefaultsToAutomaticForOlderAndUnknownSettings() throws {
        let older = try JSONDecoder().decode(LightingConfiguration.self, from: Data(#"{"baudRate":115200}"#.utf8))
        XCTAssertEqual(older.serialProtocol, .automatic)
        XCTAssertEqual(older.baudRate, 115_200)
        let future = try JSONDecoder().decode(LightingConfiguration.self, from: Data(#"{"serialProtocol":"awa"}"#.utf8))
        XCTAssertEqual(future.serialProtocol, .automatic)
        var config = LightingConfiguration()
        config.serialProtocol = .adalight
        let roundTrip = try JSONDecoder().decode(LightingConfiguration.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(roundTrip.serialProtocol, .adalight)
    }

    func testParserReadsFeaturesFrame() {
        var parser = ControllerFrameParser()
        let frame = ControllerFrame(.features, payload: [1]).encoded()!
        let frames = parser.append(frame)
        XCTAssertEqual(frames, [ControllerFrame(.features, payload: [1])])
        XCTAssertTrue(ControllerFeatures(rawValue: frames[0].payload[0]).contains(.adalight))
    }

    func testPacketMatchesExistingFirmware() {
        let bytes = Array(SerialPacket.frame(colors: [LightingRGB(red: 1, green: 0, blue: 0)]))
        XCTAssertEqual(bytes, [108, 101, 100, 0, 255, 0, 0, 108, 101, 115])
    }

    func testBlackBarDetectorRetainsDarkFullFrame() {
        let bytes = [UInt8](repeating: 0, count: 100 * 80 * 4)
        let rect = bytes.withUnsafeBytes {
            PixelAnalysis.contentBounds(bytes: $0, bytesPerRow: 400, width: 100, height: 80)
        }
        XCTAssertEqual(rect, PixelRect(x: 0, y: 0, width: 100, height: 80))
    }

    func testBlackBarDetectorFindsLetterboxAndReportsDarkFramesAsUnknown() {
        var bytes = [UInt8](repeating: 0, count: 100 * 80 * 4)
        for y in 10..<70 {
            for x in 0..<100 { bytes[(y * 100 + x) * 4] = 200 }
        }
        let detected = bytes.withUnsafeBytes {
            PixelAnalysis.detectContent(bytes: $0, bytesPerRow: 400, width: 100, height: 80)
        }
        XCTAssertEqual(detected, PixelRect(x: 0, y: 10, width: 100, height: 60))
        let dark = [UInt8](repeating: 0, count: 100 * 80 * 4)
        XCTAssertNil(dark.withUnsafeBytes {
            PixelAnalysis.detectContent(bytes: $0, bytesPerRow: 400, width: 100, height: 80)
        })
    }

    func testBlackBorderStabilizerIgnoresGlitchesAndHoldsThroughDarkScenes() {
        let letterbox = PixelRect(x: 0, y: 100, width: 1000, height: 400)
        let subtitle = PixelRect(x: 0, y: 100, width: 1000, height: 460)
        var stabilizer = BlackBorderStabilizer()
        XCTAssertEqual(stabilizer.update(letterbox, at: 0), letterbox)
        // A brief subtitle in the bar is ignored.
        XCTAssertEqual(stabilizer.update(subtitle, at: 0.1), letterbox)
        XCTAssertEqual(stabilizer.update(letterbox, at: 0.2), letterbox)
        // A steady new border needs the confirmation time after the glitch window.
        var time = 0.3
        while time < 1.4 {
            XCTAssertEqual(stabilizer.update(subtitle, at: time), letterbox)
            time += 0.1
        }
        XCTAssertEqual(stabilizer.update(subtitle, at: 1.6), subtitle)
        // Dark frames keep the border until they last for the unknown duration.
        time = 2
        while time < 12 {
            XCTAssertEqual(stabilizer.update(nil, at: time), subtitle)
            time += 0.1
        }
        XCTAssertNil(stabilizer.update(nil, at: 12.4))
        // From the full image, a detected border applies once it outlasts a glitch.
        XCTAssertNil(stabilizer.update(letterbox, at: 12.5))
        XCTAssertEqual(stabilizer.update(letterbox, at: 12.8), letterbox)
    }

    func testLEDCalibrationInterpolatesCornerTargets() {
        var calibration = LEDCalibration()
        let neutralGray = LightingRGB(red: 0.2, green: 0.3, blue: 0.4)
        XCTAssertEqual(ColorProcessing.calibrated(neutralGray, with: calibration), neutralGray)
        calibration.setTarget(LightingRGB(red: 1, green: 0.8, blue: 0.7), for: .white)
        let white = ColorProcessing.calibrated(LightingRGB(red: 1, green: 1, blue: 1), with: calibration)
        XCTAssertEqual(white.srgbEncoded.green, 0.8, accuracy: 0.0001)
        XCTAssertEqual(white.srgbEncoded.blue, 0.7, accuracy: 0.0001)
        // Pure red is untouched by the white target.
        XCTAssertEqual(ColorProcessing.calibrated(LightingRGB(red: 1, green: 0, blue: 0), with: calibration),
                       LightingRGB(red: 1, green: 0, blue: 0))
        // Mid-gray weighs all eight corners equally, so the white target counts one eighth.
        let half = ColorProcessing.calibrated(LightingRGB(red: 0.5, green: 0.5, blue: 0.5), with: calibration)
        XCTAssertEqual(half.green, (3 + SRGB.toLinear(0.8)) / 8, accuracy: 0.0001)

        calibration = LEDCalibration()
        calibration.temperature = .warm
        let warm = ColorProcessing.calibrated(LightingRGB(red: 1, green: 1, blue: 1), with: calibration)
        XCTAssertEqual(warm, LightingRGB(red: 1, green: 0.93, blue: 0.85))
    }

    func testMinimumBacklightAndPowerLimit() {
        var calibration = LEDCalibration()
        calibration.minimumBacklight = 0.05
        let dim = LightingRGB(red: 0.08, green: 0.01, blue: 0)
        XCTAssertEqual(ColorProcessing.withMinimumBacklight(dim, calibration: calibration),
                       LightingRGB(red: 0.05, green: 0.05, blue: 0.05))
        calibration.coloredBacklight = true
        XCTAssertEqual(ColorProcessing.withMinimumBacklight(dim, calibration: calibration),
                       LightingRGB(red: 0.08, green: 0.05, blue: 0.05))

        let white = LightingRGB(red: 1, green: 1, blue: 1)
        let limited = ColorProcessing.limitingPower([white, .black], to: 0.25)
        XCTAssertEqual(limited[0].red, 0.5, accuracy: 0.0001)
        XCTAssertEqual(ColorProcessing.limitingPower([white, .black], to: 0.5), [white, .black])
        XCTAssertEqual(ColorProcessing.limitingPower([white], to: 1), [white])
    }

    func testSettingsFromOlderBuildsStillLoad() throws {
        let legacy = #"{"rows":10,"columns":18,"ledCount":50,"deviceLEDCount":70,"startOffset":3,"reversed":false,"ignoreBlackBars":true,"framesPerSecond":40,"captureScale":0.5,"baudRate":230400,"calibration":{"saturation":1.2,"gamma":1,"redGain":1,"greenGain":1,"blueGain":1,"brightness":0.8,"smoothing":0.3}}"#
        let decoded = try JSONDecoder().decode(LightingConfiguration.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.rows, 10)
        XCTAssertEqual(decoded.calibration.saturation, 1.2)
        XCTAssertEqual(decoded.ledCalibration, LEDCalibration())
        XCTAssertEqual(decoded.outputMode, .screen)
        XCTAssertEqual(decoded.pairings, [])
        var current = LightingConfiguration()
        current.ledCalibration.powerLimit = 0.6
        current.outputMode = .solidColor
        current.solidColor = LightingRGB(red: 0.2, green: 0.4, blue: 1)
        current.pairings = [AutoConnectPairing(
            name: "Desk", display: DisplayIdentity(vendor: 1, model: 2, serial: 3, displayID: 4),
            device: USBDeviceIdentity(vendorID: 0x10C4, productID: 0xEA60, serialNumber: "A1", path: "/dev/cu.a"),
            controllerID: "0000BEEF"
        )]
        let roundTrip = try JSONDecoder().decode(LightingConfiguration.self,
                                                 from: JSONEncoder().encode(current))
        XCTAssertEqual(roundTrip, current)
    }

    func testHueAndSaturationRoundTrip() {
        XCTAssertEqual(LightingRGB(hue: 0, saturation: 1), LightingRGB(red: 1, green: 0, blue: 0))
        XCTAssertEqual(LightingRGB(hue: 1.0 / 3, saturation: 1), LightingRGB(red: 0, green: 1, blue: 0))
        XCTAssertEqual(LightingRGB(hue: 0.7, saturation: 0), LightingRGB(red: 1, green: 1, blue: 1))
        for (hue, saturation) in [(0.05, 1.0), (0.3, 0.5), (0.62, 0.8), (0.97, 0.2)] {
            let result = LightingRGB(hue: hue, saturation: saturation).hueSaturation
            XCTAssertEqual(result.hue, hue, accuracy: 1e-9)
            XCTAssertEqual(result.saturation, saturation, accuracy: 1e-9)
        }
    }

    func testWhiteSliderRunsFromColdToWarm() {
        let cold = LightingRGB.white(warmth: 0)
        let warm = LightingRGB.white(warmth: 1)
        XCTAssertEqual(LightingRGB.whiteKelvin(warmth: 0), 9000, accuracy: 1e-6)
        XCTAssertEqual(LightingRGB.whiteKelvin(warmth: 1), 2000, accuracy: 1e-6)
        XCTAssertEqual(cold.blue, 1)
        XCTAssertLessThan(cold.red, 0.9)
        XCTAssertEqual(warm.red, 1)
        XCTAssertLessThan(warm.blue, 0.1)
        XCTAssertGreaterThan(warm.green, 0.4)
        for warmth in [0.0, 0.1, 0.5, 0.8, 1.0] {
            XCTAssertEqual(LightingRGB.white(warmth: warmth).whiteWarmth, warmth, accuracy: 0.01)
        }
        // A dimmed white sits at the same position as the full one.
        let white = LightingRGB.white(warmth: 0.7)
        let dimmed = LightingRGB(red: white.red / 2, green: white.green / 2, blue: white.blue / 2)
        XCTAssertEqual(dimmed.whiteWarmth, 0.7, accuracy: 0.01)
    }

    func testControllerProfileRoundTripKeepsComputerSettingsLocal() {
        var local = LightingConfiguration()
        local.displayID = 1234
        local.portPath = "/dev/cu.usbserial-test"
        local.framesPerSecond = 45
        local.captureScale = 0.75
        local.calibration.redGain = 1.42
        let profile = ControllerProfile(configuration: local)
        let bytes = try! XCTUnwrap(profile.encoded())
        XCTAssertEqual(bytes.count, 24)
        XCTAssertEqual(Array(bytes.prefix(10)), [1, 70, 0, 59, 0, 12, 21, 43, 0, 1])
        let decoded = try! XCTUnwrap(ControllerProfile.decode(bytes))
        var otherComputer = LightingConfiguration()
        otherComputer.displayID = 5678
        otherComputer.portPath = "/dev/cu.usbmodem-other"
        otherComputer.framesPerSecond = 20
        let applied = decoded.applying(to: otherComputer)
        XCTAssertEqual(applied.displayID, 5678)
        XCTAssertEqual(applied.portPath, "/dev/cu.usbmodem-other")
        XCTAssertEqual(applied.framesPerSecond, 20)
        XCTAssertEqual(applied.calibration.redGain, 1.42)
        XCTAssertEqual(applied.rows, 12)
    }

    func testControllerFrameFragmentationAndCorruptionRecovery() {
        XCTAssertEqual(Array(ControllerFrame(.hello).encoded() ?? Data()),
                       [65, 76, 51, 33, 1, 0, 62, 46])
        let profile = ControllerProfile(configuration: LightingConfiguration())
        let payload = try! XCTUnwrap(ControllerFrame.profilePayload(revision: 42, profile: profile))
        let frame = try! XCTUnwrap(ControllerFrame(.profile, payload: payload).encoded())
        var parser = ControllerFrameParser()
        XCTAssertTrue(parser.append(Data([0x99, 0x41, 0x4c])).isEmpty)
        XCTAssertTrue(parser.append(frame.prefix(3)).isEmpty)
        XCTAssertTrue(parser.append(frame.dropFirst(3).prefix(7)).isEmpty)
        let received = parser.append(frame.dropFirst(10))
        XCTAssertEqual(received.count, 1)
        let parsed = try! XCTUnwrap(ControllerFrame.parseProfilePayload(received[0].payload))
        XCTAssertEqual(parsed.0, 42)
        XCTAssertEqual(parsed.1, profile)

        var damaged = Array(frame)
        damaged[10] ^= 0x80
        XCTAssertEqual(parser.append(Data(damaged) + frame), [ControllerFrame(.profile, payload: payload)])
    }

    func testControllerRejectsInvalidProfiles() {
        var bytes = try! XCTUnwrap(ControllerProfile(configuration: LightingConfiguration()).encoded())
        bytes[0] = 2
        XCTAssertNil(ControllerProfile.decode(bytes))
        bytes[0] = 1
        bytes[1] = 0
        bytes[2] = 0
        XCTAssertNil(ControllerProfile.decode(bytes))
        bytes[1] = 70
        bytes[9] = 4
        XCTAssertNil(ControllerProfile.decode(bytes))
    }

    func testDisplayMatchUsesSerialOrFallsBackToDisplayID() {
        let paired = DisplayIdentity(vendor: 0x10AC, model: 0xA0C4, serial: 42, displayID: 3)
        XCTAssertTrue(paired.matches(DisplayIdentity(vendor: 0x10AC, model: 0xA0C4, serial: 42, displayID: 9)))
        XCTAssertFalse(paired.matches(DisplayIdentity(vendor: 0x10AC, model: 0xA0C4, serial: 43, displayID: 3)))
        XCTAssertFalse(paired.matches(DisplayIdentity(vendor: 0x10AC, model: 0xA0C5, serial: 42, displayID: 3)))
        let withoutSerial = DisplayIdentity(vendor: 0x10AC, model: 0xA0C4, serial: 0, displayID: 3)
        XCTAssertTrue(withoutSerial.matches(DisplayIdentity(vendor: 0x10AC, model: 0xA0C4, serial: 0, displayID: 3)))
        XCTAssertFalse(withoutSerial.matches(DisplayIdentity(vendor: 0x10AC, model: 0xA0C4, serial: 0, displayID: 4)))
    }

    func testDeviceMatchNeedsSerialNumberOrSamePort() {
        let paired = USBDeviceIdentity(vendorID: 0x10C4, productID: 0xEA60, serialNumber: "0001", path: "/dev/cu.a")
        XCTAssertTrue(paired.matches(USBDeviceIdentity(vendorID: 0x10C4, productID: 0xEA60, serialNumber: "0001",
                                                       path: "/dev/cu.b")))
        XCTAssertFalse(paired.matches(USBDeviceIdentity(vendorID: 0x10C4, productID: 0xEA60, serialNumber: "0002",
                                                        path: "/dev/cu.a")))
        // A CH340 without serial number: another adapter of the same kind in another socket is not it.
        let generic = USBDeviceIdentity(vendorID: 0x1A86, productID: 0x7523, serialNumber: nil,
                                        path: "/dev/cu.usbserial-110")
        XCTAssertTrue(generic.matches(USBDeviceIdentity(vendorID: 0x1A86, productID: 0x7523, serialNumber: nil,
                                                        path: "/dev/cu.usbserial-110")))
        XCTAssertFalse(generic.matches(USBDeviceIdentity(vendorID: 0x1A86, productID: 0x7523, serialNumber: nil,
                                                         path: "/dev/cu.usbserial-120")))
    }

    func testFirstAvailablePairingNeedsDisplayAndDevice() {
        let office = AutoConnectPairing(
            name: "Office", display: DisplayIdentity(vendor: 1, model: 1, serial: 1, displayID: 5),
            device: USBDeviceIdentity(vendorID: 1, productID: 1, serialNumber: "office", path: "/dev/cu.o"),
            controllerID: nil
        )
        let home = AutoConnectPairing(
            name: "Home", display: DisplayIdentity(vendor: 2, model: 2, serial: 2, displayID: 6),
            device: USBDeviceIdentity(vendorID: 2, productID: 2, serialNumber: "home", path: "/dev/cu.h"),
            controllerID: nil
        )
        let homeDisplay = DisplayIdentity(vendor: 2, model: 2, serial: 2, displayID: 8)
        let homeDevice = USBDeviceIdentity(vendorID: 2, productID: 2, serialNumber: "home", path: "/dev/cu.h2")
        XCTAssertNil(AutoConnectPairing.firstAvailable([office, home], displays: [homeDisplay], devices: []))
        XCTAssertNil(AutoConnectPairing.firstAvailable([office, home], displays: [office.display],
                                                       devices: [homeDevice]))
        let match = AutoConnectPairing.firstAvailable([office, home], displays: [office.display, homeDisplay],
                                                      devices: [homeDevice])
        XCTAssertEqual(match?.pairing.name, "Home")
        XCTAssertEqual(match?.displayID, 8)
        XCTAssertEqual(match?.portPath, "/dev/cu.h2")
    }

    func testHardwareConfigRoundTripsAndRejectsInvalidBytes() {
        let config = ControllerHardwareConfig(dataPin: 4, ledType: .ws2812b, colorOrder: .rgb, maxBrightness: 80)
        let bytes = config.encoded()
        XCTAssertEqual(bytes?.count, ControllerHardwareConfig.byteCount)
        XCTAssertEqual(bytes.flatMap(ControllerHardwareConfig.decode), config)

        // Reserved bytes non-zero, unsupported schema, brightness 0, invalid enum must fail.
        XCTAssertNil(ControllerHardwareConfig.decode([2, 4, 0, 0, 50, 0, 0, 0]))
        XCTAssertNil(ControllerHardwareConfig.decode([1, 4, 0, 0, 0, 0, 0, 0]))
        XCTAssertNil(ControllerHardwareConfig.decode([1, 4, 0, 9, 50, 0, 0, 0]))
        XCTAssertNil(ControllerHardwareConfig.decode([1, 4, 0, 0, 50, 1, 0, 0]))
        XCTAssertNil(ControllerHardwareConfig(dataPin: 99).encoded())
    }

    func testCapabilitiesAndConfigEnvelopeRoundTrip() {
        let caps = ControllerCapabilities(
            chipFamily: .esp8266,
            defaultDataPin: 5,
            activeDataPin: 4,
            supportedSectionMask: 0x03,
            availablePins: [2, 4, 5, 12, 13, 14]
        )
        let encoded = caps.encoded()
        let decoded = ControllerCapabilities.decode(encoded)
        XCTAssertEqual(decoded, caps)
        XCTAssertTrue(caps.supports(.layout))
        XCTAssertTrue(caps.supports(.hardware))
        XCTAssertEqual(caps.chipFamily.pinLabel(4), "GPIO4 (D2)")
        XCTAssertEqual(ControllerChipFamily.esp32.pinLabel(18), "GPIO18")

        // Capabilities as an Arduino Uno with the default data pin D6 reports them.
        let arduino = ControllerCapabilities.decode([3, 6, 6, 3, 12, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13])
        XCTAssertEqual(arduino?.chipFamily, .atmega328p)
        XCTAssertEqual(arduino?.availablePins, Array(2...13))
        XCTAssertEqual(arduino.map { $0.chipFamily.pinLabel($0.activeDataPin) }, "D6")

        let hw = ControllerHardwareConfig(dataPin: 4, colorOrder: .bgr, maxBrightness: 120)
        let setPayload = ControllerConfigCodec.setPayload(section: .hardware, revision: 7, data: hw.encoded()!)
        let frameData = ControllerFrame(.setConfig, payload: setPayload).encoded()!
        var parser = ControllerFrameParser()
        let frames = parser.append(frameData)
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].message, .setConfig)
        let parsed = ControllerConfigCodec.parseConfigPayload(frames[0].payload)
        XCTAssertEqual(parsed?.0, .hardware)
        XCTAssertEqual(parsed?.1, 7)
        XCTAssertEqual(parsed.flatMap { ControllerHardwareConfig.decode($0.2) }, hw)

        let savedFrame = ControllerFrame(.configSaved, payload: [ConfigSectionID.hardware.rawValue, 8, 0, 0, 0]).encoded()!
        let savedParsed = parser.append(savedFrame).first.flatMap { ControllerConfigCodec.parseSavedPayload($0.payload) }
        XCTAssertEqual(savedParsed?.0, .hardware)
        XCTAssertEqual(savedParsed?.1, 8)
    }

    func testOlderFeaturesFrameWithoutConfigProtocolStaysCompatible() {
        // Firmware 3.4.0 reported only Adalight (flags = 1), without configProtocol (bit 1).
        let legacyFeatures = ControllerFeatures(rawValue: 1)
        XCTAssertTrue(legacyFeatures.contains(.adalight))
        XCTAssertFalse(legacyFeatures.contains(.configProtocol))
        let newFeatures = ControllerFeatures(rawValue: 3)
        XCTAssertTrue(newFeatures.contains(.adalight))
        XCTAssertTrue(newFeatures.contains(.configProtocol))
    }
}
