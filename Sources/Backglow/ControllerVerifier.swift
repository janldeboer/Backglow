import BackglowCore
import Foundation

struct AL3Hello {
    let protocolVersion: UInt8
    let capacity: Int
    let storageState: UInt8
    let chipID: String
    let features: ControllerFeatures
    let version: FirmwareVersion?
}

enum AL3ProfileReply {
    case noProfile
    case profile(UInt32, ControllerProfile)
    case error(UInt8)
    case timeout
}

enum AL3HardwareReply {
    case noConfig
    case config(UInt32, ControllerHardwareConfig)
    case error(UInt8)
    case timeout
}

struct CLIFailure: Error {
    let message: String
    let exitCode: Int32
    init(_ message: String, exitCode: Int32 = 1) {
        self.message = message
        self.exitCode = exitCode
    }
}

/// Blocking AL3 serial client over `POSIXSerialLink` used by the CLI for probing,
/// storage initialization, and hardware protocol verification.
final class AL3Session {
    private let link: POSIXSerialLink
    private var parser = ControllerFrameParser()

    init(path: String, baudRate: Int) throws {
        link = try POSIXSerialLink(path: path, baudRate: baudRate)
        try? link.setLines(dtr: false, rts: false)
        link.pause(0.25)
        link.discardInput()
    }

    func close() { link.close() }
    func discardInput() { link.discardInput(); parser = ControllerFrameParser() }
    func write(_ data: Data) throws { try link.write(data) }

    /// Resets ESP boards through RTS (EN) and Arduino boards through DTR. The DTR pulse
    /// comes after the ESP has left reset, so its GPIO0 strap is not sampled low.
    func hardReset() throws {
        try link.setLines(dtr: false, rts: true)
        link.pause(0.1)
        try link.setLines(dtr: false, rts: false)
        link.pause(0.05)
        try link.setLines(dtr: true, rts: false)
        link.pause(0.05)
        try link.setLines(dtr: false, rts: false)
        parser = ControllerFrameParser()
    }

    /// Sends the probe again every half second: an Arduino ignores it while its bootloader
    /// runs, and an ATmega328P drops bytes while it drives the strip.
    func handshake(timeout: TimeInterval) throws -> AL3Hello? {
        discardInput()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try link.write(ControllerFrame.probe)
            if let hello = try collectHello(timeout: min(0.5, max(deadline.timeIntervalSinceNow, 0.05))) {
                return hello
            }
        }
        return nil
    }

    func waitForUnsolicitedHello(timeout: TimeInterval) throws -> AL3Hello? {
        try collectHello(timeout: timeout)
    }

    private func collectHello(timeout: TimeInterval) throws -> AL3Hello? {
        let frames = try readFrames(timeout: timeout) { list in
            list.contains { $0.message == .hello } && list.contains { $0.message == .features }
        }
        guard let hello = frames.last(where: { $0.message == .hello }), hello.payload.count == 8 else {
            return nil
        }
        let featuresFrame = frames.last(where: { $0.message == .features })
        let flags = featuresFrame?.payload.first.map(ControllerFeatures.init(rawValue:)) ?? []
        let version: FirmwareVersion? = if let p = featuresFrame?.payload, p.count >= 4 {
            FirmwareVersion(major: Int(p[1]), minor: Int(p[2]), patch: Int(p[3]))
        } else { nil }
        return AL3Hello(
            protocolVersion: hello.payload[0],
            capacity: Int(hello.payload.readLE16(at: 1)),
            storageState: hello.payload[3],
            chipID: String(format: "%08X", hello.payload.readLE32(at: 4)),
            features: flags,
            version: version
        )
    }

    func getCapabilities(timeout: TimeInterval) throws -> ControllerCapabilities? {
        guard let req = ControllerFrame(.getCapabilities).encoded() else { return nil }
        discardInput()
        try link.write(req)
        let frames = try readFrames(timeout: timeout) { list in
            list.contains { $0.message == .capabilities || $0.message == .error }
        }
        guard let cap = frames.first(where: { $0.message == .capabilities }) else { return nil }
        return ControllerCapabilities.decode(cap.payload)
    }

    func getHardwareConfig(timeout: TimeInterval) throws -> AL3HardwareReply {
        guard let req = ControllerFrame(.getConfig,
                                        payload: ControllerConfigCodec.getPayload(section: .hardware)).encoded() else {
            return .timeout
        }
        discardInput()
        try link.write(req)
        let frames = try readFrames(timeout: timeout) { list in
            list.contains { $0.message == .config || $0.message == .noConfig || $0.message == .error }
        }
        if let f = frames.first(where: { $0.message == .config }),
           let (section, rev, data) = ControllerConfigCodec.parseConfigPayload(f.payload),
           section == .hardware,
           let parsed = ControllerHardwareConfig.decode(data) {
            return .config(rev, parsed)
        }
        if frames.contains(where: { $0.message == .noConfig }) { return .noConfig }
        if let err = frames.first(where: { $0.message == .error }) { return .error(err.payload.first ?? 0) }
        return .timeout
    }

    func saveHardwareConfig(_ config: ControllerHardwareConfig, expectedBaseRevision: UInt32) throws -> UInt32 {
        guard let bytes = config.encoded(),
              let req = ControllerFrame(.setConfig,
                                        payload: ControllerConfigCodec.setPayload(section: .hardware,
                                                                                  revision: expectedBaseRevision,
                                                                                  data: bytes)).encoded() else {
            throw CLIFailure("Failed to encode setConfig(hardware).")
        }
        discardInput()
        try link.write(req)
        let frames = try readFrames(timeout: 3.0) { list in
            list.contains { $0.message == .configSaved || $0.message == .error }
        }
        if let err = frames.first(where: { $0.message == .error }) {
            throw CLIFailure("setConfig(hardware) failed with controller error code \(err.payload.first ?? 0).")
        }
        guard let saved = frames.first(where: { $0.message == .configSaved }),
              let (section, rev) = ControllerConfigCodec.parseSavedPayload(saved.payload),
              section == .hardware else {
            throw CLIFailure("No configSaved acknowledgement received for hardware section.")
        }
        return rev
    }

    func getProfile(timeout: TimeInterval) throws -> AL3ProfileReply {
        guard let req = ControllerFrame(.getProfile).encoded() else { return .timeout }
        discardInput()
        try link.write(req)
        let frames = try readFrames(timeout: timeout) { list in
            list.contains { $0.message == .profile || $0.message == .noProfile || $0.message == .error }
        }
        if let f = frames.first(where: { $0.message == .profile }),
           let parsed = ControllerFrame.parseProfilePayload(f.payload) {
            return .profile(parsed.0, parsed.1)
        }
        if frames.contains(where: { $0.message == .noProfile }) { return .noProfile }
        if let err = frames.first(where: { $0.message == .error }) { return .error(err.payload.first ?? 0) }
        return .timeout
    }

    func saveProfile(_ profile: ControllerProfile, expectedBaseRevision: UInt32) throws -> UInt32 {
        guard let payload = ControllerFrame.profilePayload(revision: expectedBaseRevision, profile: profile),
              let req = ControllerFrame(.setProfile, payload: payload).encoded() else {
            throw CLIFailure("Failed to encode setProfile.")
        }
        discardInput()
        try link.write(req)
        let frames = try readFrames(timeout: 3.0) { list in
            list.contains { $0.message == .saved || $0.message == .error }
        }
        if let err = frames.first(where: { $0.message == .error }) {
            throw CLIFailure("setProfile failed with controller error code \(err.payload.first ?? 0).")
        }
        guard let saved = frames.first(where: { $0.message == .saved }), saved.payload.count == 4 else {
            throw CLIFailure("No saved acknowledgement received.")
        }
        return saved.payload.readLE32(at: 0)
    }

    func expectError(sending frame: Data, expectedCode: UInt8) throws -> UInt8 {
        discardInput()
        try link.write(frame)
        let frames = try readFrames(timeout: 2.0) { list in
            list.contains { $0.message == .error || $0.message == .saved }
        }
        guard let err = frames.first(where: { $0.message == .error }),
              let code = err.payload.first, code == expectedCode else {
            throw CLIFailure("Expected error code \(expectedCode), got \(frames).")
        }
        return code
    }

    func readFrames(timeout: TimeInterval, until done: ([ControllerFrame]) -> Bool) throws -> [ControllerFrame] {
        var collected: [ControllerFrame] = []
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let rem = deadline.timeIntervalSinceNow
            if rem <= 0 { break }
            let chunk = try link.read(timeout: min(rem, 0.05))
            if !chunk.isEmpty {
                collected += parser.append(chunk)
                if done(collected) { break }
            }
        }
        return collected
    }
}

/// Hardware protocol test suite exercised via `Backglow verify`.
enum ControllerVerifier {
    static func runProfilePersistenceChecks(session: AL3Session,
                                            initial: (UInt32, ControllerProfile)?,
                                            log: (String) -> Void) throws {
        log("=== 2b. Profile Write, Errors, Two-Slot Rotation & Reboot Persistence ===")
        let baseRev = initial?.0 ?? 0
        var configA = LightingConfiguration()
        configA.deviceLEDCount = initial?.1.physicalLEDs ?? 70
        configA.ledCount = min(64, configA.deviceLEDCount)
        configA.rows = 12
        configA.columns = 24
        configA.startOffset = 5
        configA.reversed = true
        configA.ignoreBlackBars = true
        configA.calibration.saturation = 1.2
        configA.calibration.gamma = 2.2
        configA.calibration.redGain = 1.0
        configA.calibration.greenGain = 0.92
        configA.calibration.blueGain = 0.85
        configA.calibration.brightness = 0.75
        configA.calibration.smoothing = 0.4
        let profileA = ControllerProfile(configuration: configA)

        if let payload = ControllerFrame.profilePayload(revision: baseRev + 99, profile: profileA),
           let frame = ControllerFrame(.setProfile, payload: payload).encoded() {
            let err = try session.expectError(sending: frame, expectedCode: 3)
            log("  [ok] wrong revision rejected (error code \(err))")
        }
        var badBytes = profileA.encoded() ?? []
        if badBytes.count == ControllerProfile.byteCount {
            badBytes[1] = 0
            badBytes[2] = 0
            var badPayload: [UInt8] = []
            badPayload.appendLE(baseRev)
            badPayload += badBytes
            if let frame = ControllerFrame(.setProfile, payload: badPayload).encoded() {
                let err = try session.expectError(sending: frame, expectedCode: 4)
                log("  [ok] invalid profile rejected (error code \(err))")
            }
        }
        if let frame = ControllerFrame(.setProfile, payload: [1, 2, 3]).encoded() {
            let err = try session.expectError(sending: frame, expectedCode: 1)
            log("  [ok] malformed setProfile rejected (error code \(err))")
        }

        let revA = try session.saveProfile(profileA, expectedBaseRevision: baseRev)
        let readA = try session.getProfile(timeout: 2.0)
        guard case .profile(let gotRevA, let gotProfA) = readA, gotRevA == revA, gotProfA == profileA else {
            throw CLIFailure("Readback mismatch for profile A.")
        }
        log("  [ok] saved & read back profile A (rev \(revA))")

        let revDedup = try session.saveProfile(profileA, expectedBaseRevision: revA)
        guard revDedup == revA else {
            throw CLIFailure("Identical profile write unexpectedly bumped revision \(revA) -> \(revDedup).")
        }
        log("  [ok] identical profile write skipped flash bump (still rev \(revDedup))")

        var configB = configA
        configB.ledCount = min(60, configB.deviceLEDCount)
        configB.reversed = false
        configB.calibration.brightness = 0.85
        let profileB = ControllerProfile(configuration: configB)
        let revB = try session.saveProfile(profileB, expectedBaseRevision: revA)
        guard revB == revA + 1 else {
            throw CLIFailure("Expected revision \(revA + 1), got \(revB).")
        }
        log("  [ok] rotated to second slot with profile B (rev \(revB))")

        try session.hardReset()
        Thread.sleep(forTimeInterval: 0.7)
        guard let afterReset = try session.handshake(timeout: 4.0) else {
            throw CLIFailure("No AL3 handshake after hard reset.")
        }
        guard afterReset.storageState == 1 else {
            throw CLIFailure("Storage lost after reset (storageState=\(afterReset.storageState)).")
        }
        let readAfterReset = try session.getProfile(timeout: 2.0)
        guard case .profile(let resetRev, let resetProf) = readAfterReset,
              resetRev == revB, resetProf == profileB else {
            throw CLIFailure("Profile B did not survive hard reset.")
        }
        log("  [ok] profile B (rev \(resetRev)) survived hard reset")

        var configC = configB
        configC.deviceLEDCount = configB.deviceLEDCount == 70 ? 60 : 70
        configC.ledCount = min(configC.ledCount, configC.deviceLEDCount)
        let profileC = ControllerProfile(configuration: configC)
        let revC = try session.saveProfile(profileC, expectedBaseRevision: revB)
        let restartHello = try session.waitForUnsolicitedHello(timeout: 3.5)
        guard restartHello != nil else {
            throw CLIFailure("Controller did not auto-restart after physicalLEDs change.")
        }
        log("  [ok] physicalLEDs change (\(configB.deviceLEDCount) -> \(configC.deviceLEDCount)) triggered auto-restart & new hello (rev \(revC))")

        let finalProfile = initial?.1 ?? profileB
        let finalRev = try session.saveProfile(finalProfile, expectedBaseRevision: revC)
        if finalProfile.physicalLEDs != configC.deviceLEDCount {
            _ = try session.waitForUnsolicitedHello(timeout: 3.5)
        }
        let checkFinal = try session.getProfile(timeout: 2.0)
        guard case .profile(let fRev, let fProf) = checkFinal, fRev == finalRev, fProf == finalProfile else {
            throw CLIFailure("Final profile verification failed.")
        }
        log("  [ok] clean profile in place (rev \(fRev), physicalLEDs=\(fProf.physicalLEDs))")
    }

    static func runConfigProtocolChecks(session: AL3Session,
                                        storageReady: Bool,
                                        log: (String) -> Void) throws {
        log("=== 2c. Versioned Config Protocol & Runtime GPIO Pin ===")
        guard let caps = try session.getCapabilities(timeout: 2.0) else {
            throw CLIFailure("Controller reported configProtocol feature but did not answer getCapabilities.")
        }
        let pinsText = caps.availablePins.map { caps.chipFamily.pinLabel($0) }.joined(separator: ", ")
        log("  [ok] capabilities: \(caps.chipFamily.displayName) active=\(caps.chipFamily.pinLabel(caps.activeDataPin)) default=\(caps.chipFamily.pinLabel(caps.defaultDataPin)) pins=[\(pinsText)]")
        guard storageReady else { return }

        let initialReply = try session.getHardwareConfig(timeout: 2.0)
        let initialHw: (UInt32, ControllerHardwareConfig)? = if case .config(let r, let h) = initialReply { (r, h) } else { nil }
        let baseRev = initialHw?.0 ?? 0

        // Reject unsafe GPIO pin (99)
        let badBytes: [UInt8] = [1, 99, 0, 0, 50, 0, 0, 0]
        if let frame = ControllerFrame(.setConfig,
                                       payload: ControllerConfigCodec.setPayload(section: .hardware,
                                                                                 revision: baseRev,
                                                                                 data: badBytes)).encoded() {
            let err = try session.expectError(sending: frame, expectedCode: 4)
            log("  [ok] unsafe GPIO pin 99 rejected (error code \(err))")
        }
        // Reject unknown section (99)
        if let frame = ControllerFrame(.getConfig, payload: [99]).encoded() {
            let err = try session.expectError(sending: frame, expectedCode: 6)
            log("  [ok] unknown config section 99 rejected (error code \(err))")
        }

        // Switch runtime data pin to another safe pin and verify reboot + new activeDataPin
        let originalPin = initialHw?.1.dataPin ?? caps.activeDataPin
        let altPin = caps.availablePins.first { $0 != originalPin } ?? originalPin
        let altConfig = ControllerHardwareConfig(dataPin: altPin, ledType: .ws2812b, colorOrder: .rgb, maxBrightness: 65)
        let revAlt = try session.saveHardwareConfig(altConfig, expectedBaseRevision: baseRev)
        guard try session.waitForUnsolicitedHello(timeout: 4.0) != nil else {
            throw CLIFailure("Controller did not auto-restart after hardware config change.")
        }
        guard let capsAfter = try session.getCapabilities(timeout: 2.0),
              capsAfter.activeDataPin == altPin else {
            throw CLIFailure("Controller did not activate new GPIO pin \(altPin) after restart.")
        }
        let readAlt = try session.getHardwareConfig(timeout: 2.0)
        guard case .config(let gotRev, let gotCfg) = readAlt, gotRev == revAlt, gotCfg == altConfig else {
            throw CLIFailure("Hardware config readback mismatch after restart.")
        }
        log("  [ok] runtime pin switch \(caps.chipFamily.pinLabel(originalPin)) -> \(caps.chipFamily.pinLabel(altPin)) + RGB + cap 65 verified across restart (rev \(gotRev))")

        // Dedup: identical write keeps same revision
        let revDedup = try session.saveHardwareConfig(altConfig, expectedBaseRevision: revAlt)
        guard revDedup == revAlt else {
            throw CLIFailure("Identical hardware config write bumped revision \(revAlt) -> \(revDedup).")
        }
        log("  [ok] identical hardware config write skipped flash bump (still rev \(revDedup))")

        // Restore original (or default) pin cleanly
        let restore = initialHw?.1 ?? ControllerHardwareConfig(dataPin: originalPin, ledType: .ws2812b, colorOrder: .grb, maxBrightness: 50)
        let revRestored = try session.saveHardwareConfig(restore, expectedBaseRevision: revAlt)
        _ = try session.waitForUnsolicitedHello(timeout: 4.0)
        guard let capsFinal = try session.getCapabilities(timeout: 2.0),
              capsFinal.activeDataPin == restore.dataPin else {
            throw CLIFailure("Failed to restore GPIO pin \(restore.dataPin).")
        }
        log("  [ok] restored hardware config (pin \(caps.chipFamily.pinLabel(restore.dataPin)), rev \(revRestored))")
    }

    static func runColorStreamChecks(session: AL3Session, baud: Int, log: (String) -> Void) throws {
        let red = [LightingRGB](repeating: LightingRGB(red: 0.4, green: 0, blue: 0), count: 70)
        let green = [LightingRGB](repeating: LightingRGB(red: 0, green: 0.4, blue: 0), count: 35)
        let black = [LightingRGB](repeating: .black, count: 70)

        try session.write(SerialPacket.adalightFrame(colors: red, ledCount: 70))
        guard try session.handshake(timeout: 1.5) != nil else {
            throw CLIFailure("Lost sync after 70-LED Adalight frame.")
        }
        log("  [ok] Adalight frame (70 LEDs) + AL3? boundary check")

        try session.write(SerialPacket.adalightFrame(colors: green, ledCount: 35))
        guard try session.handshake(timeout: 1.5) != nil else {
            throw CLIFailure("Lost sync after 35-LED Adalight frame.")
        }
        log("  [ok] Adalight frame (35 LEDs, partial strip) + AL3? check")

        let over = [LightingRGB](repeating: LightingRGB(red: 0, green: 0, blue: 0.3), count: 120)
        try session.write(SerialPacket.adalightFrame(colors: over, ledCount: 120))
        guard try session.handshake(timeout: 1.5) != nil else {
            throw CLIFailure("Lost sync after 120-LED over-length Adalight frame.")
        }
        log("  [ok] Adalight frame (120 LEDs, over-length drop) + AL3? check")

        try session.write(Data([65, 100, 97, 0x00, 0x45, 0x00]))
        guard try session.handshake(timeout: 1.5) != nil else {
            throw CLIFailure("Lost sync after bad-checksum Adalight header.")
        }
        log("  [ok] Adalight bad-checksum frame ignored + AL3? check")

        var trick = Data([65, 100, 97, 0x00, 0x03, 0x00 ^ 0x03 ^ 0x55])
        trick.append(contentsOf: Array("AL3?Ada!AL3?".utf8))
        session.discardInput()
        try session.write(trick)
        let spurious = try session.readFrames(timeout: 0.25) { !$0.isEmpty }
        guard spurious.isEmpty else {
            throw CLIFailure("Firmware triggered AL3 command from RGB bytes inside Adalight payload!")
        }
        guard try session.handshake(timeout: 1.5) != nil else {
            throw CLIFailure("Lost sync after embedded-magic Adalight frame.")
        }
        log("  [ok] embedded 'AL3?' / 'Ada' inside RGB payload ignored; post-frame AL3? ok")

        let burstFrame = SerialPacket.adalightFrame(colors: black, ledCount: 70)
        let burstStart = Date()
        for _ in 0..<60 { try session.write(burstFrame) }
        let burstElapsed = Date().timeIntervalSince(burstStart)
        guard try session.handshake(timeout: 2.0) != nil else {
            throw CLIFailure("Lost sync after 60-frame Adalight burst.")
        }
        let fps = 60.0 / max(burstElapsed, 0.001)
        let theoretical = SerialPacket.outputFrequency(frameBytes: burstFrame.count, baudRate: baud)
        log(String(format: "  [ok] 60-frame Adalight burst (70 LEDs, %d B/frame) in %.3fs (%.1f fps, app cap %.1f Hz)",
                   burstFrame.count, burstElapsed, fps, theoretical))

        let legacyColors = [
            LightingRGB(red: Double(65) / 255, green: Double(76) / 255, blue: Double(51) / 255),
            LightingRGB(red: Double(63) / 255, green: 0, blue: 0),
        ]
        try session.write(SerialPacket.legacyFrame(colors: legacyColors, maximumLEDs: 70))
        guard try session.handshake(timeout: 1.5) != nil else {
            throw CLIFailure("Lost sync after legacy led/les frame.")
        }
        try session.write(SerialPacket.adalightFrame(colors: black, ledCount: 70))
        guard try session.handshake(timeout: 1.5) != nil else {
            throw CLIFailure("Lost sync switching legacy -> Adalight.")
        }
        log("  [ok] legacy led/les <-> Adalight frame-by-frame switch + black frame")
    }
}
