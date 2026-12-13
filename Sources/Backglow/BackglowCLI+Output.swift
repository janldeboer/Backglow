import BackglowCore
import Foundation

/// Output formatting for the command-line interface.
extension BackglowCLI {
    static func speedName(_ speed: Int) -> String {
        switch speed {
        case 0: "Low (1.5 Mbps)"
        case 1: "Full (12 Mbps)"
        case 2: "High (480 Mbps)"
        case 3: "Super (5 Gbps)"
        default: "\(speed)"
        }
    }

    static func printHardwareInfo(_ info: ESPHardwareInfo) {
        if let mac = info.macAddress { writeOut("  mac: \(mac)") }
        if let chipID = info.chipID { writeOut("  chip-id: \(chipID)") }
        if let pkg = info.package { writeOut("  package: \(pkg)") }
        if let rev = info.revision { writeOut("  revision: \(rev)") }
        if let cores = info.cores { writeOut("  cores: \(cores)") }
        if let bt = info.bluetooth { writeOut("  bluetooth: \(bt ? "yes" : "no")") }
        if let jedec = info.flashJEDECID {
            let sizeText = info.flashSizeBytes.map { "\($0 / 1024 / 1024) MB (\($0) bytes)" } ?? "unknown"
            writeOut(String(format: "  flash: 0x%06X (%@, %@)", jedec, info.flashManufacturer ?? "unknown", sizeText))
        }
    }

    static func printHello(_ hello: AL3Hello) {
        let storageText: String = switch hello.storageState {
        case 0: "0 (uninitialized / needs format)"
        case 1: "1 (ready)"
        case 2: "2 (unsupported schema)"
        default: "\(hello.storageState) (unavailable)"
        }
        writeOut("  protocol: v\(hello.protocolVersion)  maxLEDs: \(hello.capacity)  chipID: \(hello.chipID)")
        writeOut("  storage: \(storageText)")
        writeOut("  adalight: \(hello.features.contains(.adalight) ? "yes" : "no")  config-protocol: \(hello.features.contains(.configProtocol) ? "yes" : "no")  firmware: \(hello.version?.description ?? "pre-3.4")")
    }

    static func printCapabilities(_ caps: ControllerCapabilities) {
        let pins = caps.availablePins.map { caps.chipFamily.pinLabel($0) }.joined(separator: ", ")
        writeOut("  chip: \(caps.chipFamily.displayName)  active-pin: \(caps.chipFamily.pinLabel(caps.activeDataPin))  default-pin: \(caps.chipFamily.pinLabel(caps.defaultDataPin))")
        writeOut("  safe-pins: \(pins)")
    }

    static func printHardwareResult(_ result: AL3HardwareReply) {
        switch result {
        case .noConfig: writeOut("  hardware: default (not stored)")
        case .config(let rev, let c):
            writeOut("  hardware: rev=\(rev) pin=GPIO\(c.dataPin) strip=\(c.ledType.displayName) order=\(c.colorOrder.displayName) maxBrightness=\(c.maxBrightness)")
        case .error(let code): writeOut("  hardware: error code \(code)")
        case .timeout: writeOut("  hardware: timeout")
        }
    }

    static func printProfileResult(_ result: AL3ProfileReply) {
        switch result {
        case .noProfile:
            writeOut("  profile: none (empty)")
        case .profile(let rev, let p):
            writeOut("  profile: rev=\(rev) physical=\(p.physicalLEDs) active=\(p.activeLEDs) grid=\(p.rows)x\(p.columns) offset=\(p.startOffset) reversed=\(p.reversed) blackBars=\(p.ignoreBlackBars)")
        case .error(let code):
            writeOut("  profile: error code \(code)")
        case .timeout:
            writeOut("  profile: timeout")
        }
    }

    static func describeError(_ error: Error) -> String {
        switch error {
        case FirmwareInstaller.InstallError.portChanged:
            "Port identity changed before opening."
        case FirmwareManifestError.hashMismatch(let file):
            "SHA-256 mismatch for \(file)."
        case STK500Error.noResponse:
            "Arduino bootloader did not respond at 115200 or 57600 baud."
        case STK500Error.wrongSignature(let signature):
            "Not an ATmega328P (signature \(signature.map { String(format: "%02X", $0) }.joined(separator: " "))). Nothing written."
        case STK500Error.verificationFailed(let address):
            String(format: "Read-back verification failed at 0x%04X.", address)
        case STK500Error.protocolError(let command):
            String(format: "Bootloader protocol error after command 0x%02X.", command)
        case ESPLoaderError.noResponse:
            "ESP ROM bootloader did not respond (not an ESP board or BOOT button required)."
        case ESPLoaderError.unsupportedChip(let magic):
            String(format: "Unsupported chip magic 0x%08X (only ESP32 and ESP8266 supported).", magic)
        case ESPLoaderError.wrongChip(let expected, let found):
            "Wrong chip: found \(found.displayName), image expects \(expected.displayName). Nothing written."
        case ESPLoaderError.verificationFailed(let offset):
            String(format: "MD5 verification failed at offset 0x%X.", offset)
        case ESPLoaderError.commandFailed(let cmd, let status, let err):
            String(format: "ROM command 0x%02X failed (status=%u error=%u).", cmd, status, err)
        case ESPLoaderError.invalidResponse:
            "Invalid ROM loader response."
        case ESPLoaderError.imageTooLarge:
            "Firmware image exceeds 16 MB."
        default:
            error.localizedDescription
        }
    }

    static func printUsage() {
        writeOut("""
        Backglow CLI

        Usage:
          Backglow ports
          Backglow images [--firmware-dir <dir>]
          Backglow probe --port <path> [--baud <rate>] [--rom]
          Backglow connect --port <path> [--baud <rate>]   (as the app does, with baud rate search)
          Backglow flash --port <path> --image <id> [--firmware-dir <dir>] [--baud <rate>] [--no-verify]
          Backglow storage-init --port <path> [--baud <rate>]
          Backglow config --port <path> [--baud <rate>] [--pin <gpio>] [--order <grb|rgb|...>] [--brightness <1..255>]
          Backglow verify --port <path> [--baud <rate>] [--write-profile]
        """)
    }

    static func writeOut(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    static func writeErr(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
}
