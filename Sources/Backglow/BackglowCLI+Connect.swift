import BackglowCore
import Foundation

extension BackglowCLI {
    /// Connects through the app's own `SerialDevice`, including the baud rate search, and
    /// reports what the app would see: the rate that answered, controller ID, firmware.
    static func runConnect(_ args: [String]) throws {
        let portPath = try requireOption("--port", in: args)
        let baud = Int(option("--baud", in: args) ?? "230400") ?? 230_400
        let device = SerialDevice()
        guard device.ports.contains(where: { $0.id == portPath }) else {
            throw CLIFailure("USB serial port not found: \(portPath)")
        }
        var detected: Int?
        device.onBaudRateDetected = { rate in
            detected = rate
            writeOut("  [baud] controller answered at \(rate) instead of \(baud)")
        }
        writeOut("Connecting to \(portPath) @ \(baud) baud like the app…")
        device.connect(path: portPath, baudRate: baud)
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, device.controllerFirmwareVersion == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        defer { device.disconnect(); RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }
        writeOut("  status: \(device.status) / \(device.profileStatus)")
        guard device.speaksBackglowProtocol else {
            throw CLIFailure("No Backglow firmware answered at \(baud), 230400 or 250000 baud; the port stays at \(baud).")
        }
        let version = device.controllerFirmwareVersion?.description ?? "before 3.4"
        writeOut("Connected at \(detected ?? baud) baud: controller \(device.controllerID ?? "?"), firmware \(version).")
    }
}
