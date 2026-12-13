import BackglowCore
import Foundation

/// Command-line interface built into Backglow for controller discovery, hardware probing,
/// firmware installation (via `FirmwareInstaller.write`), storage initialization, and
/// live protocol verification (AL3, Adalight, legacy `led`/`les`).
enum BackglowCLI {
    private static let commands: Set<String> = [
        "ports", "images", "probe", "connect", "flash", "storage-init", "config", "verify", "--help", "-h", "help"
    ]

    /// Runs the CLI and returns a process exit code if the first argument is a CLI command.
    /// Returns `nil` for GUI launches (no arguments, macOS `-psn_*`, `--screenshot`, etc.).
    static func runIfRequested(arguments: [String]) -> Int32? {
        guard let command = arguments.first, commands.contains(command) else { return nil }
        let rest = Array(arguments.dropFirst())
        do {
            switch command {
            case "--help", "-h", "help":
                printUsage()
                return 0
            case "ports":
                runPorts()
            case "images":
                try runImages(rest)
            case "probe":
                try runProbe(rest)
            case "connect":
                try runConnect(rest)
            case "flash":
                try runFlash(rest)
            case "storage-init":
                try runStorageInit(rest)
            case "config":
                try runConfig(rest)
            case "verify":
                try runVerify(rest)
            default:
                printUsage()
                return 2
            }
            return 0
        } catch let error as CLIFailure {
            writeErr("error: \(error.message)")
            return error.exitCode
        } catch {
            writeErr("error: \(describeError(error))")
            return 1
        }
    }

    // MARK: - Subcommands

    private static func runPorts() {
        let ports = USBSerialPortDiscovery.availableDetailed()
        if ports.isEmpty {
            writeOut("No USB serial ports found.")
            return
        }
        for detail in ports {
            let p = detail.choice
            let bcd = detail.bcdDevice.map { String(format: "0x%04X", $0) } ?? "-"
            let loc = detail.locationID.map { String(format: "0x%08X", $0) } ?? "-"
            let speed = detail.deviceSpeed.map(speedName) ?? "-"
            writeOut(p.id)
            writeOut("  name: \(p.name)")
            writeOut("  vendor: \(detail.vendorName ?? "-")")
            writeOut("  vid:pid: \(p.detail)  bcdDevice: \(bcd)  serial: \(p.serialNumber ?? "-")")
            writeOut("  location: \(loc)  speed: \(speed)")
        }
    }

    private static func runImages(_ args: [String]) throws {
        let (folder, manifest) = try loadManifest(dir: option("--firmware-dir", in: args))
        writeOut("firmware-dir: \(folder.path)")
        writeOut("version: \(manifest.version)")
        for image in manifest.images {
            let totalBytes = image.parts.reduce(0) { sum, part in
                let size = (try? Data(contentsOf: folder.appendingPathComponent(part.file)).count) ?? 0
                return sum + size
            }
            writeOut("  \(image.id): chip=\(image.chip.rawValue) board=\"\(image.board)\" pin=\(image.dataPinLabel) parts=\(image.parts.count) bytes=\(totalBytes)")
        }
    }

    private static func runProbe(_ args: [String]) throws {
        let portPath = try requireOption("--port", in: args)
        let baud = Int(option("--baud", in: args) ?? "230400") ?? 230_400
        let romOnly = args.contains("--rom-only")
        let probeROM = romOnly || args.contains("--rom")

        if let detail = USBSerialPortDiscovery.availableDetailed().first(where: { $0.choice.id == portPath }) {
            let p = detail.choice
            let bcd = detail.bcdDevice.map { String(format: "0x%04X", $0) } ?? "-"
            let loc = detail.locationID.map { String(format: "0x%08X", $0) } ?? "-"
            let speed = detail.deviceSpeed.map(speedName) ?? "-"
            writeOut("usb:")
            writeOut("  port: \(p.id)")
            writeOut("  name: \(p.name)")
            writeOut("  vendor: \(detail.vendorName ?? "-")")
            writeOut("  vid:pid: \(p.detail)  bcdDevice: \(bcd)  serial: \(p.serialNumber ?? "-")")
            writeOut("  location: \(loc)  speed: \(speed)")
        } else {
            writeOut("usb: port \(portPath) not listed by USBSerialPortDiscovery")
        }

        if !romOnly {
            writeOut("al3 (@ \(baud) baud):")
            do {
                let session = try AL3Session(path: portPath, baudRate: baud)
                defer { session.close() }
                if let hello = try session.handshake(timeout: 2.0) {
                    printHello(hello)
                    if hello.features.contains(.configProtocol),
                       let caps = try session.getCapabilities(timeout: 1.5) {
                        printCapabilities(caps)
                    }
                    if hello.storageState == 1 {
                        printProfileResult(try session.getProfile(timeout: 1.5))
                        if hello.features.contains(.configProtocol) {
                            printHardwareResult(try session.getHardwareConfig(timeout: 1.5))
                        }
                    }
                } else {
                    writeOut("  response: none (no Backglow AL3 firmware detected)")
                }
            } catch {
                writeOut("  error: \(describeError(error))")
            }
        }

        if probeROM {
            writeOut("esp-rom (@ 115200 baud):")
            let link = try POSIXSerialLink(path: portPath, baudRate: 115_200)
            defer { link.close() }
            let loader = ESPLoader(link: link)
            let start = Date()
            do {
                _ = try loader.connect()
                let elapsed = Date().timeIntervalSince(start)
                defer { try? loader.hardReset() }
                let info = try loader.readHardwareInfo()
                writeOut(String(format: "  detected: %@ (magic 0x%08X) in %.2fs",
                                info.chip.displayName, info.magic, elapsed))
                printHardwareInfo(info)
            } catch {
                writeOut("  error: \(describeError(error))")
                if case ESPLoaderError.noResponse = error {
                    // Check raw response to one SYNC packet (without resetting)
                    link.discardInput()
                    let syncPayload = Data([0x07, 0x07, 0x12, 0x20] + [UInt8](repeating: 0x55, count: 32))
                    try? link.write(SLIP.encode(ESPCommand.packet(.sync, payload: syncPayload)))
                    var syncRaw = Data()
                    let syncUntil = Date().addingTimeInterval(0.3)
                    while Date() < syncUntil, syncRaw.count < 256 {
                        if let chunk = try? link.read(timeout: 0.05), !chunk.isEmpty { syncRaw += chunk }
                    }
                    if !syncRaw.isEmpty {
                        let hex = syncRaw.prefix(64).map { String(format: "%02x", $0) }.joined(separator: " ")
                        writeOut("  raw-sync-rx (\(syncRaw.count) B): \(hex)")
                    }
                    try? link.setLines(dtr: false, rts: true)
                    link.pause(0.1)
                    link.discardInput()
                    try? link.setLines(dtr: false, rts: false)
                    var raw = Data()
                    let until = Date().addingTimeInterval(0.6)
                    while Date() < until, raw.count < 512 {
                        if let chunk = try? link.read(timeout: 0.05), !chunk.isEmpty { raw += chunk }
                    }
                    if !raw.isEmpty {
                        let text = String(decoding: raw, as: UTF8.self)
                            .replacingOccurrences(of: "\r", with: "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        writeOut("  boot-log (@ 115200, \(raw.count) B):")
                        for line in text.split(separator: "\n").prefix(12) {
                            writeOut("    \(line)")
                        }
                    } else {
                        writeOut("  boot-log (@ 115200): (silent)")
                    }
                }
            }
        }
    }

    private static func runFlash(_ args: [String]) throws {
        let portPath = try requireOption("--port", in: args)
        let imageID = try requireOption("--image", in: args)
        let verifyAL3 = !args.contains("--no-verify")

        guard let port = USBSerialPortDiscovery.available().first(where: { $0.id == portPath }) else {
            throw CLIFailure("USB serial port not found: \(portPath)")
        }
        let (folder, manifest) = try loadManifest(dir: option("--firmware-dir", in: args))
        guard let image = manifest.images.first(where: { $0.id == imageID }) else {
            let known = manifest.images.map(\.id).joined(separator: ", ")
            throw CLIFailure("Unknown image '\(imageID)'. Available: \(known)")
        }

        // The controller firmware talks at 250000 baud on an ATmega328P, 230400 on ESP boards.
        let defaultBaud = image.chip == .atmega328p ? 250_000 : 230_400
        let baud = Int(option("--baud", in: args) ?? "") ?? defaultBaud
        writeOut("Installing firmware \(manifest.version) (\(image.id): \(image.board), \(image.dataPinLabel)) on \(port.id) (\(port.name) \(port.detail))…")
        let started = Date()
        var lastPercent = -1
        let chip = try FirmwareInstaller.write(image, from: folder, to: port, onHardwareInfo: printHardwareInfo,
                                               onBootloader: { version, rate in
            writeOut("  [connect] STK500 bootloader \(version) at \(rate) baud")
        }) { step in
            switch step {
            case .connecting:
                writeOut("  [connect] entering bootloader…")
            case .connected(let found):
                writeOut("  [connect] detected \(found)")
            case .erasing(let region):
                lastPercent = -1
                writeOut("  [region \(region + 1)/\(image.parts.count)] erasing…")
            case .writing(let region, let fraction):
                let pct = Int((fraction * 100).rounded())
                if pct >= lastPercent + 25 || pct == 100 {
                    lastPercent = pct
                    writeOut("  [region \(region + 1)/\(image.parts.count)] writing \(pct)%")
                }
            case .verifying(let region, let fraction):
                if fraction == nil {
                    writeOut("  [region \(region + 1)/\(image.parts.count)] verifying MD5…")
                } else if fraction == 1 {
                    writeOut("  [region \(region + 1)/\(image.parts.count)] read back and verified")
                }
            case .restarting:
                writeOut("  [reset] restarting controller…")
            }
        }
        let elapsed = Date().timeIntervalSince(started)
        writeOut(String(format: "Flash succeeded on %@ in %.2fs.", chip.displayName, elapsed))

        guard verifyAL3 else { return }
        writeOut("Waiting for firmware \(manifest.version) handshake on \(port.id) @ \(baud) baud…")
        Thread.sleep(forTimeInterval: 0.6)
        let session = try AL3Session(path: port.id, baudRate: baud)
        defer { session.close() }
        guard let hello = try session.handshake(timeout: 5.0) else {
            throw CLIFailure("Flashed, but controller did not answer AL3? within 5s.")
        }
        printHello(hello)
        guard hello.version == manifest.version else {
            let found = hello.version?.description ?? "none"
            throw CLIFailure("Expected firmware version \(manifest.version), got \(found).")
        }
        writeOut("Verified firmware \(manifest.version) running on controller \(hello.chipID).")
    }

    private static func runStorageInit(_ args: [String]) throws {
        let portPath = try requireOption("--port", in: args)
        let baud = Int(option("--baud", in: args) ?? "230400") ?? 230_400
        let session = try AL3Session(path: portPath, baudRate: baud)
        defer { session.close() }
        guard let hello = try session.handshake(timeout: 3.0) else {
            throw CLIFailure("No AL3 controller responded on \(portPath).")
        }
        printHello(hello)
        if hello.storageState == 1 {
            writeOut("Storage is already initialized (storageState=1).")
            return
        }
        guard hello.storageState == 0 else {
            throw CLIFailure("Storage cannot be initialized in state \(hello.storageState).")
        }
        writeOut("Sending AL3 initializeStorage (formatting LittleFS)…")
        guard let frame = ControllerFrame(.initializeStorage).encoded() else {
            throw CLIFailure("Failed to encode initializeStorage frame.")
        }
        try session.write(frame)
        let frames = try session.readFrames(timeout: 6.0) { collected in
            collected.contains { $0.message == .noProfile || $0.message == .error }
        }
        if let err = frames.first(where: { $0.message == .error }) {
            throw CLIFailure("Controller rejected storage initialization (code \(err.payload.first ?? 0)).")
        }
        guard let newHello = frames.first(where: { $0.message == .hello }),
              newHello.payload.count == 8, newHello.payload[3] == 1 else {
            throw CLIFailure("Did not receive ready hello after initializeStorage.")
        }
        writeOut("Storage initialized successfully (storageState=1).")
    }

    private static func runConfig(_ args: [String]) throws {
        let portPath = try requireOption("--port", in: args)
        let baud = Int(option("--baud", in: args) ?? "230400") ?? 230_400
        let pinOpt = option("--pin", in: args).flatMap(Int.init)
        let orderOpt = option("--order", in: args)
        let brightnessOpt = option("--brightness", in: args).flatMap(Int.init)
        let session = try AL3Session(path: portPath, baudRate: baud)
        defer { session.close() }
        guard let hello = try session.handshake(timeout: 3.0) else { throw CLIFailure("No AL3 controller responded on \(portPath).") }
        printHello(hello)
        guard hello.features.contains(.configProtocol), let caps = try session.getCapabilities(timeout: 2.0) else {
            throw CLIFailure("Controller firmware does not support the versioned config protocol.")
        }
        printCapabilities(caps)
        let currentReply = hello.storageState == 1 ? try session.getHardwareConfig(timeout: 2.0) : .noConfig
        printHardwareResult(currentReply)
        guard pinOpt != nil || orderOpt != nil || brightnessOpt != nil else { return }
        guard hello.storageState == 1 else {
            throw CLIFailure("Storage is not initialized (storageState=\(hello.storageState)); run storage-init first.")
        }
        let (baseRev, current): (UInt32, ControllerHardwareConfig) = switch currentReply {
        case .config(let r, let cfg): (r, cfg)
        default: (0, ControllerHardwareConfig(dataPin: caps.activeDataPin))
        }
        var updated = current
        if let pinOpt { updated.dataPin = pinOpt }
        if let orderOpt {
            guard let parsed = LEDColorOrder.allCases.first(where: { $0.displayName.caseInsensitiveCompare(orderOpt) == .orderedSame }) else {
                throw CLIFailure("Unknown color order '\(orderOpt)'. Use GRB, RGB, BRG, RBG, GBR, or BGR.")
            }
            updated.colorOrder = parsed
        }
        if let brightnessOpt { updated.maxBrightness = brightnessOpt }
        let newRev = try session.saveHardwareConfig(updated, expectedBaseRevision: baseRev)
        writeOut("Saved hardware config (rev \(newRev)); waiting for controller restart…")
        _ = try session.waitForUnsolicitedHello(timeout: 4.0)
        if let afterCaps = try session.getCapabilities(timeout: 2.0) { printCapabilities(afterCaps) }
    }

    private static func runVerify(_ args: [String]) throws {
        let portPath = try requireOption("--port", in: args)
        let baud = Int(option("--baud", in: args) ?? "230400") ?? 230_400
        let writeProfile = args.contains("--write-profile")

        let session = try AL3Session(path: portPath, baudRate: baud)
        defer { session.close() }

        writeOut("=== 1. AL3 Handshake & Features ===")
        guard let hello = try session.handshake(timeout: 3.0) else {
            throw CLIFailure("No AL3 response on \(portPath) @ \(baud) baud.")
        }
        printHello(hello)
        guard hello.features.contains(.adalight) else {
            throw CLIFailure("Expected Adalight feature flag to be set.")
        }

        writeOut("=== 2. Profile Read ===")
        let initialProfile: (UInt32, ControllerProfile)?
        if hello.storageState == 1 {
            let reply = try session.getProfile(timeout: 2.0)
            printProfileResult(reply)
            if case .profile(let rev, let prof) = reply { initialProfile = (rev, prof) } else { initialProfile = nil }
        } else {
            writeOut("  skipped (storageState=\(hello.storageState))")
            initialProfile = nil
        }

        if writeProfile {
            guard hello.storageState == 1 else {
                throw CLIFailure("Cannot run --write-profile while storageState=\(hello.storageState); run storage-init first.")
            }
            try ControllerVerifier.runProfilePersistenceChecks(session: session, initial: initialProfile, log: writeOut)
            if hello.features.contains(.configProtocol) {
                try ControllerVerifier.runConfigProtocolChecks(session: session, storageReady: hello.storageState == 1, log: writeOut)
            }
        } else if hello.features.contains(.configProtocol) {
            try ControllerVerifier.runConfigProtocolChecks(session: session, storageReady: false, log: writeOut)
        }

        writeOut("=== 3. Adalight & Legacy Color Stream Checks ===")
        try ControllerVerifier.runColorStreamChecks(session: session, baud: baud, log: writeOut)
        writeOut("ALL VERIFICATION CHECKS PASSED.")
    }

    // MARK: - Helpers

    private static func loadManifest(dir: String?) throws -> (URL, FirmwareManifest) {
        let folder: URL
        if let dir {
            folder = URL(fileURLWithPath: dir, isDirectory: true)
        } else if let defaultFolder = FirmwareInstaller.defaultFirmwareFolder() {
            folder = defaultFolder
        } else {
            throw CLIFailure("No firmware folder found. Pass --firmware-dir <dir>.")
        }
        let manifestURL = folder.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw CLIFailure("manifest.json not found in \(folder.path)")
        }
        let data = try Data(contentsOf: manifestURL)
        return (folder, try JSONDecoder().decode(FirmwareManifest.self, from: data))
    }

    static func option(_ flag: String, in args: [String]) -> String? {
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    static func requireOption(_ flag: String, in args: [String]) throws -> String {
        guard let value = option(flag, in: args) else {
            throw CLIFailure("Missing required option \(flag).")
        }
        return value
    }
}
