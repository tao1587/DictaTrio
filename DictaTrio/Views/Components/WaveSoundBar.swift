import SwiftUI

struct WaveSoundBar: View {
    var level: Float
    var isActive: Bool = true

    private static let barCount = 15
    private static let barParams: [(speed: Double, offset: Double, envelope: Double)] = {
        (0..<barCount).map { index in
            let normalizedIndex = Double(index) / Double(max(1, barCount - 1))
            let envelope = 0.4 + 0.6 * sin(normalizedIndex * .pi)
            let duration = 0.65 + Double((index * 7 + 3) % 13) * 0.10
            let offset = Double(index) * 0.85
            return (speed: .pi / duration, offset: offset, envelope: envelope)
        }
    }()

    var body: some View {
        let shouldAnimate = isActive && level > 0.015
        Group {
            if shouldAnimate {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                    let time = context.date.timeIntervalSinceReferenceDate
                    HStack(spacing: 1.5) {
                        ForEach(0..<Self.barCount, id: \.self) { index in
                            Capsule()
                                .fill(Color.white.opacity(0.8))
                                .frame(width: 2.5, height: barHeight(for: index, time: time))
                        }
                    }
                    .frame(height: 18, alignment: .center)
                }
            } else {
                HStack(spacing: 1.5) {
                    ForEach(0..<Self.barCount, id: \.self) { _ in
                        Capsule()
                            .fill(Color.white.opacity(0.8))
                            .frame(width: 2.5, height: 3.0)
                    }
                }
                .frame(height: 18, alignment: .center)
            }
        }
        .animation(.easeOut(duration: 0.18), value: shouldAnimate)
    }

    private func barHeight(for index: Int, time: Double) -> CGFloat {
        let baseHeight: CGFloat = 3.0
        let maxExtra: CGFloat = 14.0
        let param = Self.barParams[index]
        let animValue = (sin(time * param.speed + param.offset) + 1.0) / 2.0
        var percent = (Double(level) * 2.5) + animValue
        if percent > 1.0 {
            percent = 2.0 - percent
        }
        percent = max(0, percent)
        return baseHeight + CGFloat(percent * param.envelope) * maxExtra
    }
}
