import SwiftUI

struct NotchTiming: Equatable {
    var rate: Double = 1
    var openResponse: Double = 0.36
    var closeResponse: Double = 0.42
    var contentStagger: Double = 0.045
    var moveDuration: Double = 0.36

    func time(_ seconds: TimeInterval) -> TimeInterval {
        seconds / rate
    }

    func animation(_ animation: Animation, delay: TimeInterval = 0) -> Animation {
        let scaled = rate == 1 ? animation : animation.speed(rate)
        return delay == 0 ? scaled : scaled.delay(time(delay))
    }
}

private struct NotchTimingKey: EnvironmentKey {
    static let defaultValue = NotchTiming()
}

extension EnvironmentValues {
    var notchTiming: NotchTiming {
        get { self[NotchTimingKey.self] }
        set { self[NotchTimingKey.self] = newValue }
    }
}
