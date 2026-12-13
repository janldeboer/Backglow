import Foundation

public enum STK500Error: Error, Equatable, Sendable {
    /// No bootloader answered after the reset.
    case noResponse
    /// The chip is not an ATmega328P; nothing was written.
    case wrongSignature([UInt8])
    case protocolError(command: UInt8)
    case verificationFailed(address: Int)
    case imageTooLarge

    /// A garbled or missing answer, worth a resync and another try.
    var isTransient: Bool {
        switch self {
        case .noResponse, .protocolError: true
        default: false
        }
    }
}

/// Writes an application into an Arduino Uno or Nano through its bootloader, which speaks
/// STK500 version 1: Optiboot on the Uno and newer Nanos, the older ATmegaBOOT on many Nanos.
/// The bootloader itself and the EEPROM (where the controller keeps its settings) stay
/// untouched. Uses the same serial line abstraction as `ESPLoader`.
public final class STK500Loader {
    public enum Step: Equatable, Sendable {
        case connecting
        case connected(bootloaderVersion: String)
        case writing(fraction: Double)
        case verifying(fraction: Double)
        case restarting
    }

    public static let atmega328pSignature: [UInt8] = [0x1e, 0x95, 0x0f]
    public static let pageSize = 128
    /// Flash below the larger of the two bootloaders (2 KB ATmegaBOOT on older Nanos).
    public static let applicationLimit = 30 * 1024
    /// Optiboot (Uno, newer Nanos) answers at 115200, ATmegaBOOT (older Nanos) at 57600.
    public static let bootloaderBaudRates = [115_200, 57_600]

    enum Command: UInt8 {
        case getSync = 0x30
        case getParameter = 0x41
        case enterProgrammingMode = 0x50
        case leaveProgrammingMode = 0x51
        case loadAddress = 0x55
        case programPage = 0x64
        case readPage = 0x74
        case readSignature = 0x75
    }

    static let endOfPacket: UInt8 = 0x20
    static let inSync: UInt8 = 0x14
    static let ok: UInt8 = 0x10

    private let link: ESPSerialLink
    private let responseTimeout: TimeInterval
    private let syncAttempts: Int
    public private(set) var signature: [UInt8]?
    public private(set) var bootloaderVersion: String?

    /// `syncAttempts` × `responseTimeout` is how long the bootloader gets to start after reset.
    public init(link: ESPSerialLink, responseTimeout: TimeInterval = 0.2, syncAttempts: Int = 10) {
        self.link = link
        self.responseTimeout = responseTimeout
        self.syncAttempts = syncAttempts
    }

    /// Resets the board through DTR, waits for the bootloader and reads the chip signature.
    @discardableResult
    public func connect() throws -> [UInt8] {
        try reset()
        var synced = false
        for _ in 0..<syncAttempts {
            link.discardInput()
            try link.write(Data([Command.getSync.rawValue, Self.endOfPacket]))
            if (try? expect(payload: 0, command: .getSync)) != nil { synced = true; break }
        }
        guard synced else { throw STK500Error.noResponse }
        // Earlier sync requests may still be answered; start from a quiet line.
        link.pause(0.05)
        link.discardInput()
        try send(.getSync)
        var version: [UInt8] = []
        try? withRetries(Self.readRetries) {
            version = [try send(.getParameter, [0x81], payload: 1)[0], try send(.getParameter, [0x82], payload: 1)[0]]
        }
        if version.count == 2 { bootloaderVersion = "\(version[0]).\(version[1])" }
        // A garbled byte must not pass for another chip: take a signature only once two
        // reads agree.
        var previous: [UInt8]?
        for _ in 0..<Self.readRetries {
            var found: [UInt8] = []
            try withRetries(Self.readRetries) { found = [UInt8](try send(.readSignature, payload: 3)) }
            if found == previous {
                signature = found
                return found
            }
            previous = found
        }
        throw STK500Error.protocolError(command: Command.readSignature.rawValue)
    }

    /// Writes `image` from address 0 page by page, reads every page back and leaves the
    /// bootloader. Throws before writing anything if the chip is not an ATmega328P.
    public func flash(_ image: Data, progress: (Step) -> Void = { _ in }) throws {
        guard let signature else { throw STK500Error.noResponse }
        guard signature == Self.atmega328pSignature else { throw STK500Error.wrongSignature(signature) }
        guard !image.isEmpty, image.count <= Self.applicationLimit else { throw STK500Error.imageTooLarge }
        progress(.connected(bootloaderVersion: bootloaderVersion ?? "?"))
        let pages = Self.pages(of: image)
        try send(.enterProgrammingMode)
        for (index, page) in pages.enumerated() {
            try withRetries(Self.writeRetries) {
                try loadAddress(index * Self.pageSize)
                var arguments = Data([UInt8(Self.pageSize >> 8), UInt8(Self.pageSize & 0xff), UInt8(ascii: "F")])
                arguments.append(page)
                try send(.programPage, arguments)
            }
            progress(.writing(fraction: Double(index + 1) / Double(pages.count)))
        }
        var readSize = Self.pageSize
        var index = 0
        while index < pages.count {
            do {
                try verify(pages[index], at: index * Self.pageSize, readSize: readSize)
            } catch STK500Error.protocolError(let command) where command == Command.readPage.rawValue
                        && readSize > Self.smallReadSize {
                // A long read from ATmegaBOOT rarely arrives whole (see `readRetries`);
                // short reads do most of the time and can be repeated cheaply.
                readSize = Self.smallReadSize
                try resynchronize()
                continue
            }
            index += 1
            progress(.verifying(fraction: Double(index) / Double(pages.count)))
        }
        try send(.leaveProgrammingMode)
    }

    /// How often one page write or read is repeated after a garbled answer. ATmegaBOOT on
    /// older Nanos runs 2.1 % fast at 57600 baud, and their CH340 then drops or garbles
    /// about one byte in a hundred. Writing a page again is harmless.
    static let writeRetries = 4
    static let readRetries = 12

    private func withRetries(_ retries: Int, _ body: () throws -> Void) throws {
        var attempt = 0
        while true {
            do {
                try body()
                return
            } catch let error as STK500Error where attempt < retries && error.isTransient {
                attempt += 1
                try resynchronize()
            }
        }
    }

    /// Waits for the line to settle and syncs again; leftover bytes of a page the bootloader
    /// still expects are filled up by the sync requests.
    private func resynchronize() throws {
        for _ in 0..<syncAttempts {
            link.pause(0.05)
            link.discardInput()
            try link.write(Data([Command.getSync.rawValue, Self.endOfPacket]))
            if (try? expect(payload: 0, command: .getSync)) != nil {
                link.pause(0.02)
                link.discardInput()
                return
            }
        }
        throw STK500Error.noResponse
    }

    static let smallReadSize = 16

    private func verify(_ page: Data, at address: Int, readSize: Int) throws {
        for offset in stride(from: 0, to: page.count, by: readSize) {
            let read = try readFlash(at: address + offset, count: readSize, retrying: readSize <= Self.smallReadSize)
            guard read == page.subdata(in: offset..<(offset + readSize)) else {
                throw STK500Error.verificationFailed(address: address + offset)
            }
        }
    }

    private func readFlash(at address: Int, count: Int, retrying: Bool) throws -> Data {
        var data = Data()
        let read = {
            try self.loadAddress(address)
            data = try self.send(.readPage, [UInt8(count >> 8), UInt8(count & 0xff), UInt8(ascii: "F")], payload: count)
        }
        if retrying { try withRetries(Self.readRetries, read) } else { try read() }
        return data
    }

    /// Resets the board again so the new application starts after the bootloader.
    public func restart() throws {
        try reset()
        try link.setLines(dtr: false, rts: false)
    }

    /// The image cut into full pages; the last page is padded with erased flash (0xFF).
    static func pages(of image: Data) -> [Data] {
        stride(from: 0, to: image.count, by: pageSize).map { start in
            var page = image.subdata(in: start..<min(start + pageSize, image.count))
            page.append(Data(repeating: 0xff, count: pageSize - page.count))
            return page
        }
    }

    /// An Arduino resets when DTR is asserted: the capacitor to RESET passes the edge.
    private func reset() throws {
        try link.setLines(dtr: false, rts: false)
        link.pause(0.25)
        try link.setLines(dtr: true, rts: true)
        link.pause(0.05)
    }

    private func loadAddress(_ byteAddress: Int) throws {
        let word = byteAddress / 2 // The bootloader counts flash in 16-bit words.
        try send(.loadAddress, [UInt8(word & 0xff), UInt8(word >> 8)])
    }

    @discardableResult
    private func send(_ command: Command, _ arguments: Data = Data(), payload: Int = 0) throws -> Data {
        var packet = Data([command.rawValue])
        packet.append(arguments)
        packet.append(Self.endOfPacket)
        try link.write(packet)
        return try expect(payload: payload, command: command)
    }

    private func send(_ command: Command, _ arguments: [UInt8], payload: Int = 0) throws -> Data {
        try send(command, Data(arguments), payload: payload)
    }

    /// Reads `INSYNC`, `payload` bytes and `OK`.
    private func expect(payload: Int, command: Command) throws -> Data {
        let response = try receive(count: payload + 2)
        guard response.count == payload + 2 else {
            throw response.isEmpty ? STK500Error.noResponse : STK500Error.protocolError(command: command.rawValue)
        }
        guard response.first == Self.inSync, response.last == Self.ok else {
            throw STK500Error.protocolError(command: command.rawValue)
        }
        return response.subdata(in: 1..<(payload + 1))
    }

    private func receive(count: Int) throws -> Data {
        var data = Data()
        let deadline = Date().addingTimeInterval(responseTimeout)
        while data.count < count {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            let chunk = try link.read(timeout: remaining)
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        return data.count > count ? data.prefix(count) : data
    }
}
