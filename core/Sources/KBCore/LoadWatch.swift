import Foundation

/// Decides when MindWheel calms down: no animations and fewer background checks while it uses much of the CPU, the
/// Mac runs hot or is on Low Power Mode. It waits for a few busy samples before calming and for many quiet ones before
/// easing, so it doesn't flip back and forth, and says it at most once an hour.
public struct LoadWatch: Sendable {
    public struct Sample: Sendable {
        /// MindWheel's own CPU use since the last sample, in percent of one core.
        public var cpu: Double
        /// 0 nominal, 1 fair, 2 serious, 3 critical, as macOS reports it.
        public var thermal: Int
        public var lowPower: Bool

        public init(cpu: Double, thermal: Int = 0, lowPower: Bool = false) {
            self.cpu = cpu
            self.thermal = thermal
            self.lowPower = lowPower
        }
    }

    public enum Change: Equatable, Sendable {
        /// Calmed down; `say` is what to tell the user, nil when it was said within the hour.
        case calmed(reason: String, say: String?)
        case eased
    }

    public var busyAbove = 50.0
    public var quietBelow = 20.0
    public var busySamples = 3
    public var quietSamples = 10
    public var sayEvery: TimeInterval = 3600

    public private(set) var calm = false
    public private(set) var reason = ""
    public private(set) var recent: [Double] = []
    private var quietRun = 0
    private var said: Date?

    public init() {}

    public var averageCPU: Double { recent.isEmpty ? 0 : recent.reduce(0, +) / Double(recent.count) }

    public mutating func add(_ s: Sample, now: Date = Date()) -> Change? {
        recent.append(s.cpu)
        if recent.count > busySamples { recent.removeFirst(recent.count - busySamples) }
        let busy = recent.count == busySamples && averageCPU > busyAbove
        let why: String? = s.thermal >= 2 ? "the Mac is running hot"
            : s.lowPower ? "the Mac is in Low Power Mode"
            : busy ? "it was using \(Int(averageCPU.rounded()))% CPU" : nil
        if calm {
            if why == nil && s.cpu < quietBelow && s.thermal < 2 && !s.lowPower {
                quietRun += 1
            } else {
                quietRun = 0
            }
            guard quietRun >= quietSamples else { return nil }
            calm = false
            reason = ""
            quietRun = 0
            return .eased
        }
        guard let why else { return nil }
        calm = true
        reason = why
        quietRun = 0
        let say = said.map { now.timeIntervalSince($0) >= sayEvery } ?? true
        if say { said = now }
        return .calmed(reason: why, say: say ? Self.sayingFor(why) : nil)
    }

    public static func sayingFor(_ reason: String) -> String {
        "MindWheel is taking it easy because \(reason): animations stand still and background checks run less often until it's quieter."
    }
}
