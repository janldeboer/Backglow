import Foundation

/// Logical configuration sections stored on a Backglow controller.
/// Each section carries its own schema version and revision so future additions
/// (e.g. wireless transport or extended calibration) never break older sections.
public enum ConfigSectionID: UInt8, Codable, CaseIterable, Sendable {
    /// Physical/active LED count, grid layout and basic color calibration (24 bytes, schema 1).
    /// Wire-compatible with the legacy AL3 profile.
    case layout = 1
    /// LED hardware wiring: data GPIO pin, strip type, color order and output cap (8 bytes, schema 1).
    case hardware = 2
}

public enum LEDStripType: UInt8, Codable, CaseIterable, Sendable {
    case ws2812b = 0

    public var displayName: String {
        switch self {
        case .ws2812b: "WS2812B"
        }
    }
}

public enum LEDColorOrder: UInt8, Codable, CaseIterable, Sendable {
    case grb = 0
    case rgb = 1
    case brg = 2
    case rbg = 3
    case gbr = 4
    case bgr = 5

    public var displayName: String {
        switch self {
        case .grb: "GRB"
        case .rgb: "RGB"
        case .brg: "BRG"
        case .rbg: "RBG"
        case .gbr: "GBR"
        case .bgr: "BGR"
        }
    }
}

/// Hardware configuration stored in section 2 (`ConfigSectionID.hardware`, schema 1).
/// Independent of the color stream protocol (Adalight, `led`/`les`) and transport (serial, wireless).
public struct ControllerHardwareConfig: Codable, Equatable, Sendable {
    public static let schemaVersion: UInt8 = 1
    public static let byteCount = 8

    public var dataPin: Int
    public var ledType: LEDStripType
    public var colorOrder: LEDColorOrder
    /// FastLED global output cap (1…255). Legacy default is 50.
    public var maxBrightness: Int

    public init(dataPin: Int = 4,
                ledType: LEDStripType = .ws2812b,
                colorOrder: LEDColorOrder = .grb,
                maxBrightness: Int = 50) {
        self.dataPin = dataPin
        self.ledType = ledType
        self.colorOrder = colorOrder
        self.maxBrightness = maxBrightness
    }

    public var isValid: Bool {
        (0...63).contains(dataPin) && (1...255).contains(maxBrightness)
    }

    public func encoded() -> [UInt8]? {
        guard isValid else { return nil }
        return [
            Self.schemaVersion,
            UInt8(dataPin),
            ledType.rawValue,
            colorOrder.rawValue,
            UInt8(maxBrightness),
            0, 0, 0,
        ]
    }

    public static func decode(_ bytes: [UInt8]) -> ControllerHardwareConfig? {
        guard bytes.count == byteCount,
              bytes[0] == schemaVersion,
              bytes[5] == 0, bytes[6] == 0, bytes[7] == 0,
              let ledType = LEDStripType(rawValue: bytes[2]),
              let colorOrder = LEDColorOrder(rawValue: bytes[3]) else {
            return nil
        }
        let config = ControllerHardwareConfig(
            dataPin: Int(bytes[1]),
            ledType: ledType,
            colorOrder: colorOrder,
            maxBrightness: Int(bytes[4])
        )
        return config.isValid ? config : nil
    }
}

public enum ControllerChipFamily: UInt8, Codable, Equatable, Sendable {
    case esp8266 = 1
    case esp32 = 2
    /// Arduino Uno and Nano.
    case atmega328p = 3

    public var displayName: String {
        switch self {
        case .esp8266: "ESP8266"
        case .esp32: "ESP32"
        case .atmega328p: "ATmega328P"
        }
    }

    /// Human-readable label for a GPIO pin, including NodeMCU silkscreen pin names on ESP8266
    /// and the D pin names printed on Arduino boards.
    public func pinLabel(_ gpio: Int) -> String {
        if self == .atmega328p { return "D\(gpio)" }
        if self == .esp8266 {
            let nodemcu: [Int: String] = [
                2: "D4", 4: "D2", 5: "D1", 12: "D6", 13: "D7", 14: "D5",
            ]
            if let silk = nodemcu[gpio] { return "GPIO\(gpio) (\(silk))" }
        }
        return "GPIO\(gpio)"
    }
}

/// Capabilities reported by a controller that supports the versioned configuration protocol:
/// chip family, currently active and default LED data pin, supported sections, and safe GPIOs.
public struct ControllerCapabilities: Equatable, Sendable {
    public let chipFamily: ControllerChipFamily
    public let defaultDataPin: Int
    public let activeDataPin: Int
    public let supportedSectionMask: UInt8
    public let availablePins: [Int]

    public init(chipFamily: ControllerChipFamily,
                defaultDataPin: Int,
                activeDataPin: Int,
                supportedSectionMask: UInt8,
                availablePins: [Int]) {
        self.chipFamily = chipFamily
        self.defaultDataPin = defaultDataPin
        self.activeDataPin = activeDataPin
        self.supportedSectionMask = supportedSectionMask
        self.availablePins = availablePins
    }

    public func supports(_ section: ConfigSectionID) -> Bool {
        let bit = UInt8(1) << (section.rawValue - 1)
        return supportedSectionMask & bit != 0
    }

    public func encoded() -> [UInt8] {
        [
            chipFamily.rawValue,
            UInt8(defaultDataPin),
            UInt8(activeDataPin),
            supportedSectionMask,
            UInt8(availablePins.count),
        ] + availablePins.map(UInt8.init)
    }

    public static func decode(_ bytes: [UInt8]) -> ControllerCapabilities? {
        guard bytes.count >= 5,
              let family = ControllerChipFamily(rawValue: bytes[0]) else {
            return nil
        }
        let pinCount = Int(bytes[4])
        guard bytes.count == 5 + pinCount, pinCount <= 32 else { return nil }
        let pins = bytes[5..<(5 + pinCount)].map(Int.init)
        return ControllerCapabilities(
            chipFamily: family,
            defaultDataPin: Int(bytes[1]),
            activeDataPin: Int(bytes[2]),
            supportedSectionMask: bytes[3],
            availablePins: pins
        )
    }
}

/// Transport-agnostic payload codecs for the versioned configuration protocol.
/// Can ride inside AL3 serial frames today or UDP/BLE packets in the future without changes.
public enum ControllerConfigCodec {
    public static func getPayload(section: ConfigSectionID) -> [UInt8] {
        [section.rawValue]
    }

    public static func setPayload(section: ConfigSectionID, revision: UInt32, data: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = [section.rawValue]
        bytes.appendLE(revision)
        return bytes + data
    }

    public static func parseConfigPayload(_ bytes: [UInt8]) -> (ConfigSectionID, UInt32, [UInt8])? {
        guard bytes.count >= 6, let section = ConfigSectionID(rawValue: bytes[0]) else { return nil }
        let revision = bytes.readLE32(at: 1)
        return (section, revision, Array(bytes[5...]))
    }

    public static func parseSavedPayload(_ bytes: [UInt8]) -> (ConfigSectionID, UInt32)? {
        guard bytes.count == 5, let section = ConfigSectionID(rawValue: bytes[0]) else { return nil }
        return (section, bytes.readLE32(at: 1))
    }

    public static func parseNoConfigPayload(_ bytes: [UInt8]) -> ConfigSectionID? {
        guard bytes.count == 1 else { return nil }
        return ConfigSectionID(rawValue: bytes[0])
    }
}
