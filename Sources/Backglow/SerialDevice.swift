import BackglowCore
import Foundation
import ORSSerial

final class SerialDevice: NSObject, ObservableObject, ORSSerialPortDelegate {
    @Published private(set) var ports: [SerialPortChoice] = []
    @Published private(set) var isConnected = false
    @Published private(set) var status = String(localized: "Kein Gerät verbunden")
    @Published private(set) var profileStatus = String(localized: "Kein Controller-Profil erkannt")
    @Published private(set) var supportsProfiles = false
    @Published private(set) var profileReady = false
    @Published private(set) var canInitializeStorage = false
    @Published private(set) var storedProfile: ControllerProfile?
    @Published private(set) var controllerID: String?
    /// What Backglow's firmware reported after its hello; empty for other firmware.
    @Published private(set) var controllerFeatures: ControllerFeatures = []
    /// Reported by Backglow's firmware from 3.4 on; nil for older or other firmware.
    @Published private(set) var controllerFirmwareVersion: FirmwareVersion?
    @Published private(set) var isSavingProfile = false
    /// Capabilities and hardware config reported by firmware supporting the versioned config protocol.
    @Published private(set) var capabilities: ControllerCapabilities?
    @Published private(set) var storedHardwareConfig: ControllerHardwareConfig?
    @Published private(set) var hardwareConfigReady = false
    @Published private(set) var isSavingHardwareConfig = false
    @Published private(set) var hardwareConfigStatus: String?
    /// The listed port that is open right now.
    @Published private(set) var connectedPort: SerialPortChoice?
    var onProfileLoaded: ((ControllerProfile) -> Void)?
    var onHardwareConfigLoaded: ((ControllerHardwareConfig) -> Void)?
    var onCapabilitiesLoaded: ((ControllerCapabilities) -> Void)?
    var onControllerIdentified: ((String) -> Void)?
    /// The controller answered at another rate than the configured one.
    var onBaudRateDetected: ((Int) -> Void)?
    /// After USB serial ports appeared or disappeared and the list was refreshed.
    var onPortsChanged: (() -> Void)?

    private let queue = DispatchQueue(label: "lighting.serial.output", qos: .userInitiated)
    private let pendingLock = NSLock()
    private var pendingFrame: Data?
    private var drainScheduled = false
    private var port: ORSSerialPort? // Access only from queue, except delegate identity checks.
    private var parser = ControllerFrameParser() // Delegate callbacks run on the main queue.
    private var generation = 0
    private var currentRevision: UInt32 = 0
    private var recognizedProtocol = false
    private var controllerCapacity = 0
    private var expectedSave: [UInt8]?
    private var expectedRevision: UInt32?
    private var currentHardwareRevision: UInt32 = 0
    private var expectedHardwareSave: [UInt8]?
    private var expectedHardwareRevision: UInt32?
    private var initializingStorage = false
    private var connectingPort: SerialPortChoice?
    private var configuredBaudRate = 0
    private var currentBaudRate = 0
    private var portObservers: [NSObjectProtocol] = []

    override init() {
        super.init()
        refreshPorts()
        // Only the list is refreshed here; nothing is opened because a port appeared.
        portObservers = [Notification.Name.ORSSerialPortsWereConnected, .ORSSerialPortsWereDisconnected].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
                self?.refreshPorts()
                self?.onPortsChanged?()
            }
        }
    }

    func refreshPorts() {
        ports = USBSerialPortDiscovery.available()
    }

    func connect(path: String?, baudRate: Int) {
        guard let path, let listed = ports.first(where: { $0.id == path }) else {
            status = String(localized: "USB-Controller auswählen oder Anschlüsse aktualisieren")
            return
        }
        status = String(localized: "Verbinde…")
        resetProfileState()
        connectingPort = listed
        configuredBaudRate = baudRate
        currentBaudRate = baudRate
        queue.async {
            guard USBSerialPortDiscovery.available().contains(where: {
                $0.id == listed.id && $0.vendorID == listed.vendorID &&
                $0.productID == listed.productID && $0.serialNumber == listed.serialNumber
            }), let selected = ORSSerialPortManager.shared().availablePorts.first(where: {
                $0.path == path
            }) else {
                DispatchQueue.main.async {
                    self.status = String(localized: "Anschluss verändert – bitte erneut auswählen")
                }
                return
            }
            self.port?.close()
            self.port?.delegate = nil
            self.port = selected
            selected.delegate = self
            // 250000 for an Arduino is not in the termios table; it goes through IOSSIOSPEED.
            selected.allowsNonStandardBaudRates = true
            selected.baudRate = NSNumber(value: baudRate)
            selected.open()
        }
    }

    func disconnect() {
        resetProfileState()
        connectingPort = nil
        connectedPort = nil
        queue.async {
            self.port?.close()
            self.port?.delegate = nil
            self.port = nil
            DispatchQueue.main.async {
                self.isConnected = false
                self.status = String(localized: "Kein Gerät verbunden")
            }
        }
    }

    func saveProfile(_ profile: ControllerProfile) {
        guard isConnected, supportsProfiles, profileReady, !isSavingProfile,
              profile.physicalLEDs <= controllerCapacity,
              let bytes = profile.encoded(),
              let payload = ControllerFrame.profilePayload(revision: currentRevision, profile: profile),
              let frame = ControllerFrame(.setProfile, payload: payload).encoded() else {
            profileStatus = String(localized: "Profil kann gerade nicht gespeichert werden")
            return
        }
        expectedSave = bytes
        isSavingProfile = true
        profileStatus = String(localized: "Schreibe Profil auf den Controller…")
        sendControl(frame)
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.generation == token, self.isSavingProfile else { return }
            self.expectedSave = nil
            self.expectedRevision = nil
            self.isSavingProfile = false
            self.profileReady = false
            self.profileStatus = String(localized: "Keine Bestätigung erhalten – Profil erneut laden")
        }
    }

    func reloadProfile() {
        guard isConnected, supportsProfiles,
              let frame = ControllerFrame(.getProfile).encoded() else { return }
        profileReady = false
        profileStatus = String(localized: "Lese Controller-Profil…")
        sendControl(frame)
    }

    var supportsConfigProtocol: Bool {
        controllerFeatures.contains(.configProtocol)
    }

    func requestCapabilities() {
        guard isConnected, supportsConfigProtocol,
              let frame = ControllerFrame(.getCapabilities).encoded() else { return }
        sendControl(frame)
    }

    func reloadHardwareConfig() {
        guard isConnected, supportsProfiles, supportsConfigProtocol,
              let frame = ControllerFrame(.getConfig,
                                          payload: ControllerConfigCodec.getPayload(section: .hardware)).encoded() else { return }
        hardwareConfigReady = false
        sendControl(frame)
    }

    func saveHardwareConfig(_ config: ControllerHardwareConfig) {
        guard isConnected, supportsProfiles, supportsConfigProtocol, hardwareConfigReady, !isSavingHardwareConfig,
              let bytes = config.encoded(),
              let frame = ControllerFrame(.setConfig,
                                          payload: ControllerConfigCodec.setPayload(section: .hardware,
                                                                                    revision: currentHardwareRevision,
                                                                                    data: bytes)).encoded() else {
            hardwareConfigStatus = String(localized: "Hardware-Konfiguration kann gerade nicht gespeichert werden")
            return
        }
        expectedHardwareSave = bytes
        isSavingHardwareConfig = true
        hardwareConfigStatus = String(localized: "Schreibe Hardware-Konfiguration…")
        sendControl(frame)
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.generation == token, self.isSavingHardwareConfig else { return }
            self.expectedHardwareSave = nil; self.expectedHardwareRevision = nil
            self.isSavingHardwareConfig = false; self.hardwareConfigReady = false
            self.hardwareConfigStatus = String(localized: "Keine Bestätigung erhalten – erneut laden")
        }
    }

    func initializeStorage() {
        guard isConnected, canInitializeStorage,
              let frame = ControllerFrame(.initializeStorage).encoded() else { return }
        canInitializeStorage = false
        initializingStorage = true
        profileStatus = String(localized: "Richte Controller-Speicher ein…")
        sendControl(frame)
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.generation == token, self.initializingStorage else { return }
            self.initializingStorage = false
            self.canInitializeStorage = true
            self.profileStatus = String(localized: "Keine Antwort vom Controller-Speicher")
        }
    }

    private func resetProfileState() {
        generation += 1
        parser = ControllerFrameParser()
        supportsProfiles = false
        profileReady = false
        canInitializeStorage = false
        initializingStorage = false
        recognizedProtocol = false
        controllerCapacity = 0
        storedProfile = nil
        controllerID = nil
        controllerFeatures = []
        controllerFirmwareVersion = nil
        currentRevision = 0
        expectedSave = nil; expectedRevision = nil; isSavingProfile = false
        capabilities = nil; storedHardwareConfig = nil; hardwareConfigReady = false
        isSavingHardwareConfig = false; hardwareConfigStatus = nil
        currentHardwareRevision = 0; expectedHardwareSave = nil; expectedHardwareRevision = nil
        profileStatus = String(localized: "Prüfe Controller-Protokoll…")
    }

    private func sendControl(_ data: Data) {
        queue.async {
            guard let port = self.port, port.isOpen else { return }
            if !port.send(data) {
                DispatchQueue.main.async { self.profileStatus = String(localized: "Steuerbefehl konnte nicht gesendet werden") }
            }
        }
    }

    private func handle(_ frame: ControllerFrame) {
        switch frame.message {
        case .hello:
            guard frame.payload.count == 8, frame.payload[0] == 1,
                  frame.payload.readLE16(at: 1) >= 1 else {
                profileStatus = String(localized: "Controller-Protokoll nicht kompatibel")
                return
            }
            guard !recognizedProtocol || (!supportsProfiles && frame.payload[3] == 1) else { return }
            initializingStorage = false
            recognizedProtocol = true
            if currentBaudRate != configuredBaudRate {
                configuredBaudRate = currentBaudRate
                onBaudRateDetected?(currentBaudRate)
            }
            controllerCapacity = Int(frame.payload.readLE16(at: 1))
            let identifier = String(format: "%08X", frame.payload.readLE32(at: 4))
            controllerID = identifier
            let token = generation
            onControllerIdentified?(identifier)
            guard generation == token else { return } // Rejected and disconnected.
            canInitializeStorage = frame.payload[3] == 0
            guard frame.payload[3] == 1 else {
                switch frame.payload[3] {
                case 0: profileStatus = String(localized: "Controller-Speicher nicht eingerichtet")
                case 2: profileStatus = String(localized: "Profil-Version unbekannt – kein Überschreiben möglich")
                default: profileStatus = String(localized: "Controller-Speicher nicht verfügbar")
                }
                return
            }
            supportsProfiles = true
            reloadProfile()
        case .profile:
            guard supportsProfiles,
                  let (revision, profile) = ControllerFrame.parseProfilePayload(frame.payload) else {
                profileStatus = String(localized: "Ungültiges Controller-Profil")
                return
            }
            let wasSave = expectedSave != nil
            if let expectedSave {
                guard expectedRevision == revision, profile.encoded() == expectedSave else {
                    isSavingProfile = false
                    self.expectedSave = nil
                    expectedRevision = nil
                    profileReady = false
                    profileStatus = String(localized: "Rückleseprüfung fehlgeschlagen – Profil unverändert lassen")
                    return
                }
                self.expectedSave = nil
                expectedRevision = nil
                isSavingProfile = false
                profileStatus = String(localized: "Auf Controller gespeichert und geprüft · Revision \(Int(revision))")
            } else {
                profileStatus = String(localized: "Controller-Profil geladen · Revision \(Int(revision))")
            }
            currentRevision = revision
            storedProfile = profile
            profileReady = true
            if !wasSave { onProfileLoaded?(profile) }
        case .noProfile:
            guard supportsProfiles else { return }
            if expectedSave != nil {
                expectedSave = nil
                expectedRevision = nil
                isSavingProfile = false
                profileStatus = String(localized: "Rückleseprüfung fehlgeschlagen – kein Profil vorhanden")
                return
            }
            storedProfile = nil
            currentRevision = 0
            profileReady = true
            profileStatus = String(localized: "Noch kein Profil gespeichert – aktuelle Einstellungen übernehmen")
        case .saved:
            guard isSavingProfile, frame.payload.count == 4 else { return }
            expectedRevision = frame.payload.readLE32(at: 0)
            reloadProfile()
        case .error:
            let code = frame.payload.first ?? 0
            if initializingStorage {
                initializingStorage = false
                canInitializeStorage = true
            }
            expectedSave = nil
            expectedRevision = nil
            isSavingProfile = false
            profileReady = false
            if isSavingHardwareConfig {
                expectedHardwareSave = nil
                expectedHardwareRevision = nil
                isSavingHardwareConfig = false
                hardwareConfigReady = false
                hardwareConfigStatus = String(localized: "Controller hat den Befehl abgelehnt (Code \(Int(code)))")
            } else {
                profileStatus = String(localized: "Controller hat den Befehl abgelehnt (Code \(Int(code)))")
            }
        case .features:
            guard recognizedProtocol, let flags = frame.payload.first else { return }
            controllerFeatures = ControllerFeatures(rawValue: flags)
            if frame.payload.count >= 4 {
                controllerFirmwareVersion = FirmwareVersion(major: Int(frame.payload[1]), minor: Int(frame.payload[2]),
                                                            patch: Int(frame.payload[3]))
            }
            if supportsConfigProtocol {
                requestCapabilities()
                if supportsProfiles { reloadHardwareConfig() }
            }
        case .capabilities:
            guard recognizedProtocol, let parsed = ControllerCapabilities.decode(frame.payload) else { return }
            capabilities = parsed
            onCapabilitiesLoaded?(parsed)
        case .config:
            guard supportsProfiles,
                  let (section, revision, data) = ControllerConfigCodec.parseConfigPayload(frame.payload) else { return }
            if section == .hardware, let config = ControllerHardwareConfig.decode(data) {
                let wasSave = expectedHardwareSave != nil
                if let expectedHardwareSave {
                    guard expectedHardwareRevision == revision, config.encoded() == expectedHardwareSave else {
                        isSavingHardwareConfig = false; self.expectedHardwareSave = nil
                        expectedHardwareRevision = nil; hardwareConfigReady = false
                        hardwareConfigStatus = String(localized: "Rückleseprüfung fehlgeschlagen – unverändert lassen")
                        return
                    }
                    self.expectedHardwareSave = nil; expectedHardwareRevision = nil
                    isSavingHardwareConfig = false
                    hardwareConfigStatus = String(localized: "Gespeichert · Revision \(Int(revision)) (Controller startet ggf. neu)")
                } else {
                    hardwareConfigStatus = String(localized: "Geladen · Revision \(Int(revision))")
                }
                currentHardwareRevision = revision
                storedHardwareConfig = config
                hardwareConfigReady = true
                if !wasSave { onHardwareConfigLoaded?(config) }
            }
        case .noConfig:
            guard supportsProfiles,
                  let section = ControllerConfigCodec.parseNoConfigPayload(frame.payload),
                  section == .hardware else { return }
            storedHardwareConfig = nil
            currentHardwareRevision = 0
            hardwareConfigReady = true
            hardwareConfigStatus = String(localized: "Standard-Pin aktiv – noch keine eigene Hardware-Konfiguration gespeichert")
        case .configSaved:
            guard let (section, revision) = ControllerConfigCodec.parseSavedPayload(frame.payload) else { return }
            if section == .hardware, isSavingHardwareConfig {
                expectedHardwareRevision = revision
                reloadHardwareConfig()
            }
        case .getProfile, .setProfile, .initializeStorage, .getConfig, .setConfig, .getCapabilities:
            break
        }
    }

    /// The protocol the color stream uses for this setting with the connected controller.
    func streamProtocol(for setting: SerialProtocol) -> SerialProtocol {
        setting.resolved(controllerSupportsAdalight: controllerFeatures.contains(.adalight))
    }

    func send(_ colors: [LightingRGB], maximumLEDs: Int, protocol serialProtocol: SerialProtocol) {
        let frame = SerialPacket.frame(colors: colors, maximumLEDs: maximumLEDs, protocol: serialProtocol)
        pendingLock.lock()
        pendingFrame = frame // The newest frame replaces any unsent frame.
        let shouldSchedule = !drainScheduled
        if shouldSchedule { drainScheduled = true }
        pendingLock.unlock()
        if shouldSchedule { queue.async { self.drain() } }
    }

    /// Whether Backglow's AL3 protocol answered on the open port.
    var speaksBackglowProtocol: Bool { recognizedProtocol }

    /// Waits until frames queued so far have been handed to the port, for example before quitting.
    func flush() {
        queue.sync {}
    }

    private func drain() {
        pendingLock.lock()
        let frame = pendingFrame
        pendingFrame = nil
        pendingLock.unlock()
        if let frame, let port, port.isOpen, !port.send(frame) {
            DispatchQueue.main.async { self.status = String(localized: "Serielles Schreiben fehlgeschlagen") }
        }
        // Yield the queue after each frame so profile reads/writes and disconnects
        // are not starved when the LED stream exceeds the serial bandwidth.
        pendingLock.lock()
        let more = pendingFrame != nil
        if !more { drainScheduled = false }
        pendingLock.unlock()
        if more { queue.async { self.drain() } }
    }

    func serialPortWasRemovedFromSystem(_ serialPort: ORSSerialPort) {
        queue.async {
            if self.port === serialPort {
                self.port = nil
            }
            DispatchQueue.main.async {
                self.resetProfileState()
                self.isConnected = false
                self.connectedPort = nil
                self.status = String(localized: "Gerät getrennt")
                self.refreshPorts()
            }
        }
    }

    func serialPortWasOpened(_ serialPort: ORSSerialPort) {
        isConnected = true
        connectedPort = connectingPort?.id == serialPort.path ? connectingPort
            : ports.first(where: { $0.id == serialPort.path })
        status = String(localized: "Verbunden mit \(serialPort.name)")
        let token = generation
        for step in BaudRateSearch.schedule(configured: configuredBaudRate) {
            DispatchQueue.main.asyncAfter(deadline: .now() + step.delay) { [weak self] in
                guard let self, self.generation == token, self.isConnected, !self.recognizedProtocol else { return }
                self.switchBaudRate(to: step.baudRate)
                switch step.action {
                case .probe:
                    self.sendControl(ControllerFrame.probe)
                case .giveUp:
                    self.profileStatus = String(localized: "Ältere Firmware: Farbsteuerung verfügbar, kein Geräteprofil")
                }
            }
        }
    }

    /// Changes the speed of the open port; closing it would reset an Arduino.
    private func switchBaudRate(to rate: Int) {
        guard rate != currentBaudRate else { return }
        currentBaudRate = rate
        parser = ControllerFrameParser()
        queue.async { self.port?.baudRate = NSNumber(value: rate) }
    }

    func serialPort(_ serialPort: ORSSerialPort, didReceive data: Data) {
        guard isConnected else { return }
        for frame in parser.append(data) { handle(frame) }
    }

    func serialPortWasClosed(_ serialPort: ORSSerialPort) {
        isConnected = false
        connectedPort = nil
        status = String(localized: "Anschluss geschlossen")
        resetProfileState()
    }

    func serialPort(_ serialPort: ORSSerialPort, didEncounterError error: Error) {
        isConnected = false
        connectedPort = nil
        status = error.localizedDescription
        resetProfileState()
    }
}
