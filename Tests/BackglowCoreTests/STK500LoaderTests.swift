import XCTest
@testable import BackglowCore

/// Plays an STK500v1 bootloader (Optiboot or ATmegaBOOT) closely enough to run a whole flash.
private final class SimulatedBootloader: ESPSerialLink {
    var signature: [UInt8] = [0x1e, 0x95, 0x0f]
    var flash = [Int: UInt8]()
    var respondsAtAll = true
    /// Drops the last byte of the next n answers to reads of this many bytes or more,
    /// like the CH340 of an older Nano at 57600 baud.
    var truncatedLongReads = 0
    var longReadThreshold = 64
    var truncatedWrites = 0
    var corruptAfterWrite = false
    private(set) var resets = 0
    private(set) var readSizes: [Int] = []
    private(set) var pagesWritten = 0

    private var dtr = false
    private var inBootloader = false
    private var input = Data()
    private var output = Data()
    private var wordAddress = 0

    func setLines(dtr: Bool, rts: Bool) throws {
        // The edge of DTR through the capacitor resets the board into the bootloader.
        if dtr, !self.dtr {
            resets += 1
            inBootloader = respondsAtAll
            input.removeAll()
        }
        self.dtr = dtr
    }

    func discardInput() { output.removeAll() }
    func pause(_ seconds: TimeInterval) {}

    func read(timeout: TimeInterval) throws -> Data {
        defer { output.removeAll() }
        return output
    }

    func write(_ data: Data) throws {
        guard inBootloader else { return }
        input.append(data)
        while let length = packetLength(), input.count >= length {
            let packet = input.prefix(length)
            input.removeFirst(length)
            handle(Data(packet))
        }
    }

    private func packetLength() -> Int? {
        guard let command = input.first else { return nil }
        switch command {
        case 0x41: return 3
        case 0x55: return 4
        case 0x64, 0x74:
            guard input.count >= 3 else { return nil }
            let size = Int(input[input.startIndex + 1]) << 8 | Int(input[input.startIndex + 2])
            return command == 0x64 ? 5 + size : 5
        default: return 2
        }
    }

    private func handle(_ packet: Data) {
        let bytes = [UInt8](packet)
        guard bytes.last == 0x20 else { output.append(0x15); return }
        var answer: [UInt8] = []
        switch bytes[0] {
        case 0x41: answer = [4] // Version 4.4, as Optiboot on the Uno
        case 0x55: wordAddress = Int(bytes[1]) | Int(bytes[2]) << 8
        case 0x64:
            let size = Int(bytes[1]) << 8 | Int(bytes[2])
            pagesWritten += 1
            if truncatedWrites > 0 {
                truncatedWrites -= 1
                output.append(0x14)
                return
            }
            for offset in 0..<size {
                let byte = bytes[4 + offset]
                flash[wordAddress * 2 + offset] = corruptAfterWrite && offset == 7 ? byte ^ 0x01 : byte
            }
        case 0x74:
            let size = Int(bytes[1]) << 8 | Int(bytes[2])
            readSizes.append(size)
            answer = (0..<size).map { flash[wordAddress * 2 + $0] ?? 0xff }
            if size >= longReadThreshold, truncatedLongReads > 0 {
                truncatedLongReads -= 1
                answer.removeLast()
            }
        case 0x75: answer = signature
        case 0x30, 0x50, 0x51: break
        default: output.append(0x15); return
        }
        output.append(contentsOf: [0x14] + answer + [0x10])
    }
}

final class STK500LoaderTests: XCTestCase {
    private func image(_ count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) })
    }

    func testFlashWritesPaddedPagesAtWordAddressesAndVerifies() throws {
        let board = SimulatedBootloader()
        let loader = STK500Loader(link: board)
        XCTAssertEqual(try loader.connect(), STK500Loader.atmega328pSignature)
        XCTAssertEqual(loader.bootloaderVersion, "4.4")
        var steps: [STK500Loader.Step] = []
        let firmware = image(300)
        try loader.flash(firmware) { steps.append($0) }

        XCTAssertEqual(board.pagesWritten, 3)
        for (address, byte) in firmware.enumerated() { XCTAssertEqual(board.flash[address], byte) }
        XCTAssertEqual(board.flash[300], 0xff, "The last page is padded with erased flash")
        XCTAssertEqual(board.flash.count, 384)
        XCTAssertEqual(steps.first, .connected(bootloaderVersion: "4.4"))
        XCTAssertEqual(steps.last, .verifying(fraction: 1))
        XCTAssertEqual(board.readSizes, [128, 128, 128])
    }

    func testWrongSignatureStopsBeforeWriting() throws {
        let board = SimulatedBootloader()
        board.signature = [0x1e, 0x95, 0x14] // ATmega328 without P
        let loader = STK500Loader(link: board)
        try loader.connect()
        XCTAssertThrowsError(try loader.flash(image(200))) { error in
            XCTAssertEqual(error as? STK500Error, .wrongSignature([0x1e, 0x95, 0x14]))
        }
        XCTAssertEqual(board.pagesWritten, 0)
        XCTAssertTrue(board.flash.isEmpty)
    }

    func testSilentBoardReportsNoResponse() {
        let board = SimulatedBootloader()
        board.respondsAtAll = false
        XCTAssertThrowsError(try STK500Loader(link: board, syncAttempts: 3).connect()) { error in
            XCTAssertEqual(error as? STK500Error, .noResponse)
        }
    }

    func testGarbledLongReadsFallBackToShortReads() throws {
        let board = SimulatedBootloader()
        board.truncatedLongReads = 1
        let loader = STK500Loader(link: board)
        try loader.connect()
        try loader.flash(image(256))
        XCTAssertEqual(board.readSizes.first, 128)
        XCTAssertEqual(Set(board.readSizes.dropFirst()), [STK500Loader.smallReadSize])
        XCTAssertEqual(board.readSizes.count, 1 + 256 / STK500Loader.smallReadSize)
    }

    func testGarbledPageWriteIsRepeated() throws {
        let board = SimulatedBootloader()
        board.truncatedWrites = 2
        let loader = STK500Loader(link: board)
        try loader.connect()
        let firmware = image(130)
        try loader.flash(firmware)
        XCTAssertEqual(board.pagesWritten, 4)
        for (address, byte) in firmware.enumerated() { XCTAssertEqual(board.flash[address], byte) }
    }

    func testMismatchAfterWriteFailsVerification() throws {
        let board = SimulatedBootloader()
        board.corruptAfterWrite = true
        let loader = STK500Loader(link: board)
        try loader.connect()
        XCTAssertThrowsError(try loader.flash(image(200))) { error in
            XCTAssertEqual(error as? STK500Error, .verificationFailed(address: 0))
        }
    }

    func testImageThatWouldReachTheBootloaderIsRefused() throws {
        let loader = STK500Loader(link: SimulatedBootloader())
        try loader.connect()
        XCTAssertThrowsError(try loader.flash(image(STK500Loader.applicationLimit + 1))) { error in
            XCTAssertEqual(error as? STK500Error, .imageTooLarge)
        }
    }

    func testRestartResetsTheBoard() throws {
        let board = SimulatedBootloader()
        let loader = STK500Loader(link: board)
        try loader.connect()
        try loader.restart()
        XCTAssertEqual(board.resets, 2)
    }

    func testManifestDecodesArduinoImage() throws {
        let json = """
        {"version":"3.5.0","images":[{"id":"uno","chip":"atmega328p","board":"Arduino Uno / Nano","dataPin":6,
        "parts":[{"offset":0,"file":"uno/firmware.bin","sha256":"00"}]}]}
        """
        let manifest = try JSONDecoder().decode(FirmwareManifest.self, from: Data(json.utf8))
        let image = try XCTUnwrap(manifest.images.first)
        XCTAssertEqual(image.chip, .atmega328p)
        XCTAssertNil(image.chip.espChip)
        XCTAssertEqual(image.dataPinLabel, "D6")
        XCTAssertEqual(FirmwareChip.esp32.espChip, .esp32)
    }
}
