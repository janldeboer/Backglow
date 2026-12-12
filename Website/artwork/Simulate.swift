// Build alongside Sources/BackglowCore. No screen capture or hardware access.
import Foundation

@main
struct Simulate {
    static func main() throws {
        var config = LightingConfiguration()
        config.columns = 36
        config.rows = 20
        config.ledCount = config.maximumZoneCount
        config.deviceLEDCount = config.ledCount
        config.startOffset = 0
        config.reversed = false
        config.framesPerSecond = 24
        config.serialProtocol = .adalight
        config.calibration.gamma = 1.45
        config.calibration.saturation = 1.65
        config.normalize()
        let width = 960, height = 540
        let zones = PerimeterLayout.zones(width: width, height: height, configuration: config)
        let size = SerialPacket.frameByteCount(colorCount: zones.count, maximumLEDs: zones.count,
                                               protocol: config.serialProtocol)
        let hz = SerialPacket.outputFrequency(frameBytes: size, baudRate: config.baudRate)
        precondition(zones.count == 108 && hz == 60)
        let input = FileHandle.standardInput
        let frameSize = width * height * 4
        var targets = [[LightingRGB]]()
        for _ in 0..<240 {
            let frame = input.readData(ofLength: frameSize)
            precondition(frame.count == frameSize)
            targets.append(frame.withUnsafeBytes { bytes in
                zones.map { zone in
                    let linear = PixelAnalysis.average(bytes: bytes, bytesPerRow: width * 4,
                        imageWidth: width, imageHeight: height, rect: zone.rect)
                    let calibrated = ColorProcessing.calibrated(linear, with: config.ledCalibration)
                    let color = ColorProcessing.corrected(calibrated.srgbEncoded, with: config.calibration)
                    return ColorProcessing.withMinimumBacklight(color, calibration: config.ledCalibration)
                }
            })
        }
        var spring = SpringColorSmoother()
        spring.configure(smoothing: config.calibration.smoothing)
        var filter = AntiFlickerFilter()
        // Run a complete warm-up loop so the spring carries across the seam.
        for tick in 0..<1200 {
            let index = tick * config.framesPerSecond / Int(hz) % targets.count
            spring.setTarget(targets[index])
            let frame = spring.advance(by: 1 / hz)
            let output = filter.apply(ColorProcessing.limitingPower(frame, to: config.ledCalibration.powerLimit))
            let packet = SerialPacket.adalightFrame(colors: output, ledCount: zones.count)
            if tick >= 600 { FileHandle.standardOutput.write(packet.dropFirst(6)) }
        }
    }
}
