import BackglowCore
import Foundation

/// Installs the firmware that ships in the app on the selected controller: releases the
/// port, resets the board into the ESP ROM loader or the Arduino bootloader, refuses a chip
/// that does not match the image before writing anything, writes and verifies, restarts the
/// board and reconnects.
@MainActor
final class FirmwareInstaller: ObservableObject {
    enum Phase: Equatable {
        case idle, working, succeeded, failed
    }

    /// Progress of either loader. ESP images have several regions, an Arduino image one.
    enum Step: Equatable, Sendable {
        case connecting
        case connected(String)
        case erasing(region: Int)
        case writing(region: Int, fraction: Double)
        case verifying(region: Int, fraction: Double?)
        case restarting

        init(_ step: ESPLoader.Step) {
            switch step {
            case .connecting: self = .connecting
            case .connected(let chip): self = .connected(chip.displayName)
            case .erasing(let region): self = .erasing(region: region)
            case .writing(let region, let fraction): self = .writing(region: region, fraction: fraction)
            case .verifying(let region): self = .verifying(region: region, fraction: nil)
            case .restarting: self = .restarting
            }
        }

        init(_ step: STK500Loader.Step) {
            switch step {
            case .connecting: self = .connecting
            case .connected: self = .connected(FirmwareChip.atmega328p.displayName)
            case .writing(let fraction): self = .writing(region: 0, fraction: fraction)
            case .verifying(let fraction): self = .verifying(region: 0, fraction: fraction)
            case .restarting: self = .restarting
            }
        }
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var message: String?
    /// 0…1 while writing, nil while waiting.
    @Published private(set) var progress: Double?

    let manifest: FirmwareManifest?
    private let folder: URL?
    private let queue = DispatchQueue(label: "lighting.firmware.install", qos: .userInitiated)

    init(bundle: Bundle = .main) {
        let folder = Self.defaultFirmwareFolder(bundle: bundle)
        self.folder = folder
        manifest = folder.flatMap { try? Data(contentsOf: $0.appendingPathComponent("manifest.json")) }
            .flatMap { try? JSONDecoder().decode(FirmwareManifest.self, from: $0) }
    }

    nonisolated static func defaultFirmwareFolder(bundle: Bundle = .main) -> URL? {
        let fileManager = FileManager.default
        if let bundled = bundle.resourceURL?.appendingPathComponent("Firmware", isDirectory: true),
           fileManager.fileExists(atPath: bundled.appendingPathComponent("manifest.json").path) {
            return bundled
        }
        let local = URL(fileURLWithPath: fileManager.currentDirectoryPath)
            .appendingPathComponent("AppBundle/Firmware", isDirectory: true)
        if fileManager.fileExists(atPath: local.appendingPathComponent("manifest.json").path) {
            return local
        }
        return bundle.resourceURL?.appendingPathComponent("Firmware", isDirectory: true)
    }

    var isWorking: Bool { phase == .working }

    func image(id: String?) -> FirmwareManifest.Image? {
        manifest?.images.first { $0.id == id }
    }

    func install(_ image: FirmwareManifest.Image, on port: SerialPortChoice, model: LightingModel) {
        guard !isWorking, let folder, let manifest else { return }
        let serial = model.serial
        let backup = serial.storedProfile
        phase = .working
        progress = nil
        message = String(localized: "Trenne die Verbindung zum Controller…")
        let resume = model.prepareForFirmwareInstall()
        serial.flush() // The black frame and the close are on the serial queue; wait for both.

        queue.async {
            let result = Result { try Self.write(image, from: folder, to: port) { step in
                DispatchQueue.main.async { self.show(step, image: image) }
            } }
            DispatchQueue.main.async {
                switch result {
                case .success(let chip):
                    self.progress = nil
                    self.message = String(localized: "\(chip.displayName) beschrieben und neu gestartet. Warte auf die neue Firmware…")
                    model.finishFirmwareInstall(path: port.id, resume: resume)
                    self.confirm(manifest.version, model: model, backup: backup, deadline: Date().addingTimeInterval(10))
                case .failure(let error):
                    self.phase = .failed
                    self.progress = nil
                    self.message = Self.describe(error, image: image)
                    model.finishFirmwareInstall(path: port.id, resume: resume)
                }
            }
        }
    }

    /// Runs on the install queue or from the CLI.
    nonisolated static func write(_ image: FirmwareManifest.Image, from folder: URL, to port: SerialPortChoice,
                                  onHardwareInfo: ((ESPHardwareInfo) -> Void)? = nil,
                                  onBootloader: ((String, Int) -> Void)? = nil,
                                  progress: @escaping (Step) -> Void) throws -> FirmwareChip {
        let regions = try FirmwareManifest.regions(for: image, in: folder)
        // The same adapter must still be at this path, as when connecting.
        guard USBSerialPortDiscovery.available().contains(where: {
            $0.id == port.id && $0.vendorID == port.vendorID && $0.productID == port.productID &&
                $0.serialNumber == port.serialNumber
        }) else { throw InstallError.portChanged }
        guard let expected = image.chip.espChip else {
            guard regions.count == 1, regions[0].offset == 0 else { throw STK500Error.imageTooLarge }
            try writeArduino(regions[0].data, to: port, onBootloader: onBootloader, progress: progress)
            return image.chip
        }
        let link = try POSIXSerialLink(path: port.id)
        defer { link.close() }
        let loader = ESPLoader(link: link)
        progress(.connecting)
        try loader.connect()
        // Whatever happens next, start the code in flash again: old or new firmware.
        defer { try? loader.hardReset() }
        if let onHardwareInfo, let info = try? loader.readHardwareInfo() { onHardwareInfo(info) }
        try loader.flash(regions, expected: expected) { progress(Step($0)) }
        progress(.restarting)
        return image.chip
    }

    /// Tries the bootloader rates in turn; every attempt resets the board.
    private nonisolated static func writeArduino(_ image: Data, to port: SerialPortChoice,
                                                 onBootloader: ((String, Int) -> Void)?,
                                                 progress: @escaping (Step) -> Void) throws {
        progress(.connecting)
        for baudRate in STK500Loader.bootloaderBaudRates {
            let link = try POSIXSerialLink(path: port.id, baudRate: baudRate)
            defer { link.close() }
            let loader = STK500Loader(link: link)
            do {
                try loader.connect()
            } catch STK500Error.noResponse {
                continue
            }
            onBootloader?(loader.bootloaderVersion ?? "?", baudRate)
            // Once the bootloader answered, restart into whatever is in flash afterwards.
            defer { try? loader.restart() }
            try loader.flash(image) { progress(Step($0)) }
            progress(.restarting)
            return
        }
        throw STK500Error.noResponse
    }

    private func show(_ step: Step, image: FirmwareManifest.Image) {
        let parts = image.parts.count
        switch step {
        case .connecting:
            message = String(localized: "Starte den Bootloader…")
        case .connected(let chip):
            message = String(localized: "\(chip) erkannt")
        case .erasing(let region):
            progress = Double(region) / Double(parts)
            message = String(localized: "Lösche Bereich \(region + 1) von \(parts)…")
        case .writing(let region, let fraction):
            progress = (Double(region) + fraction) / Double(parts)
            message = String(localized: "Schreibe Bereich \(region + 1) von \(parts)…")
        case .verifying(let region, let fraction):
            if let fraction { progress = (Double(region) + fraction) / Double(parts) }
            message = String(localized: "Prüfe Bereich \(region + 1) von \(parts)…")
        case .restarting:
            progress = 1
            message = String(localized: "Starte den Controller neu…")
        }
    }

    /// Waits for the new firmware to report its version. A profile that was on the
    /// controller before and is missing now is written back.
    private func confirm(_ version: FirmwareVersion, model: LightingModel, backup: ControllerProfile?,
                         deadline: Date, restored: Bool = false) {
        let serial = model.serial
        if serial.controllerFirmwareVersion == version, serial.profileReady || !serial.supportsProfiles {
            if let backup, serial.supportsProfiles, serial.storedProfile == nil, !restored {
                serial.saveProfile(backup)
                message = String(localized: "Firmware \(version.description) läuft. Stelle das vorherige Profil wieder her…")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.confirm(version, model: model, backup: backup, deadline: deadline.addingTimeInterval(5),
                                 restored: true)
                }
                return
            }
            guard !serial.isSavingProfile else { return retry(version, model, backup, deadline, restored) }
            phase = .succeeded
            message = restored && serial.storedProfile == backup
                ? String(localized: "Firmware \(version.description) installiert. Das vorherige Profil ist wiederhergestellt.")
                : String(localized: "Firmware \(version.description) installiert und vom Controller gemeldet.")
            return
        }
        guard Date() < deadline else {
            phase = .failed
            message = String(localized: "Geschrieben, aber der Controller meldet keine Firmware \(version.description). Stimmen Board und Anschluss? Verbinde ihn erneut oder setze ihn zurück.")
            return
        }
        retry(version, model, backup, deadline, restored)
    }

    private func retry(_ version: FirmwareVersion, _ model: LightingModel, _ backup: ControllerProfile?,
                       _ deadline: Date, _ restored: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            self.confirm(version, model: model, backup: backup, deadline: deadline, restored: restored)
        }
    }

    enum InstallError: Error {
        case portChanged
    }

    private static func describe(_ error: Error, image: FirmwareManifest.Image) -> String {
        switch error {
        case InstallError.portChanged:
            return String(localized: "Der Anschluss hat sich verändert. Wähle ihn erneut aus.")
        case FirmwareManifestError.hashMismatch(let file):
            return String(localized: "Die Firmware-Datei \(file) in der App ist beschädigt. Nichts wurde geschrieben.")
        case STK500Error.noResponse:
            return String(localized: "Der Arduino-Bootloader antwortet weder mit 115200 noch mit 57600 Baud. Stimmt der Anschluss? Bei einem Board ohne automatischen Reset drücke die Reset-Taste, sobald „Starte den Bootloader…“ erscheint.")
        case STK500Error.wrongSignature(let signature):
            return String(localized: "Am Anschluss hängt kein ATmega328P (Signatur \(signature.map { String(format: "%02X", $0) }.joined(separator: " "))). Nichts wurde geschrieben.")
        case STK500Error.verificationFailed:
            return String(localized: "Die Prüfung nach dem Schreiben ist fehlgeschlagen. Installiere die Firmware erneut; der Bootloader des Arduino ist davon nicht betroffen.")
        case STK500Error.protocolError, STK500Error.imageTooLarge:
            return String(localized: "Der Arduino-Bootloader hat das Schreiben abgebrochen. Installiere die Firmware erneut; der Bootloader selbst ist davon nicht betroffen.")
        case ESPLoaderError.noResponse:
            return String(localized: "Der Bootloader antwortet nicht. Halte die BOOT-Taste am Board gedrückt, starte die Installation erneut und lass die Taste los, sobald „Bereich 1“ erscheint.")
        case ESPLoaderError.unsupportedChip(let magic):
            return String(localized: "Unbekannter Chip (Kennung \(String(format: "%08X", magic))). Nur ESP32 und ESP8266 werden unterstützt. Nichts wurde geschrieben.")
        case ESPLoaderError.wrongChip(let expected, let found):
            return String(localized: "Am Anschluss hängt ein \(found.displayName), die gewählte Firmware ist für \(expected.displayName). Nichts wurde geschrieben.")
        case ESPLoaderError.verificationFailed:
            return String(localized: "Die Prüfung nach dem Schreiben ist fehlgeschlagen. Installiere die Firmware erneut; der Download-Modus im ROM des Chips ist davon nicht betroffen.")
        case ESPLoaderError.commandFailed, ESPLoaderError.invalidResponse, ESPLoaderError.imageTooLarge:
            return String(localized: "Der Bootloader hat das Schreiben abgebrochen. Installiere die Firmware erneut; der Download-Modus im ROM des Chips ist davon nicht betroffen.")
        default:
            return String(localized: "Installation fehlgeschlagen: \(error.localizedDescription)")
        }
    }
}
