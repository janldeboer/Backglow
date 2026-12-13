import Foundation

/// When to probe a freshly opened controller, and at which line speed. Backglow firmware
/// talks at 230400 baud on ESP boards and at 250000 on an ATmega328P (Arduino Uno or Nano),
/// whose 16 MHz clock cannot make 230400 exactly. If the controller does not answer at the
/// configured rate, the other firmware rates are tried on the open port; reopening would
/// reset an Arduino. Older sketches never answer, so the configured rate comes back last.
public enum BaudRateSearch {
    public static let firmwareRates = [230_400, 250_000]

    public enum Action: Equatable, Sendable {
        /// Send the AL3 probe at `baudRate`.
        case probe
        /// Nothing answered: stay at `baudRate`, the configured rate, as older firmware.
        case giveUp
    }

    public struct Step: Equatable, Sendable {
        /// Seconds after the port opened.
        public let delay: TimeInterval
        /// The rate the port must have for this step.
        public let baudRate: Int
        public let action: Action
    }

    public static func schedule(configured: Int) -> [Step] {
        // The configured rate first, long enough for an Arduino to boot after the reset
        // that opening the port causes.
        var steps = [0.4, 1.5, 3.0].map { Step(delay: $0, baudRate: configured, action: .probe) }
        var delay = 3.4
        for rate in firmwareRates where rate != configured {
            steps.append(Step(delay: delay, baudRate: rate, action: .probe))
            steps.append(Step(delay: delay + 0.5, baudRate: rate, action: .probe))
            delay += 1.2
        }
        steps.append(Step(delay: delay, baudRate: configured, action: .giveUp))
        return steps
    }
}
