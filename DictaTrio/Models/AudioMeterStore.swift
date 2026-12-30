import Observation
import SwiftUI

/// Isolated high-frequency audio meter so 10–25 Hz level updates only invalidate tiny waveform leaves,
/// never triggering full SwiftUI diffs across AppState / CaptionView / SettingsView / MenuBarView.
@Observable
@MainActor
final class AudioMeterStore {
    private(set) var level: Float = 0.0

    func update(with raw: Float, smoothing: Float = 0.7) {
        let next = level * smoothing + raw * (1.0 - smoothing)
        let clamped = next < 0.001 ? 0.0 : min(next, 1.0)
        if abs(clamped - level) >= 0.002 || (clamped == 0.0 && level != 0.0) {
            level = clamped
        }
    }

    func reset() {
        if level != 0.0 {
            level = 0.0
        }
    }
}

struct LiveWaveSoundBar: View {
    let meter: AudioMeterStore
    var isActive: Bool = true

    var body: some View {
        WaveSoundBar(level: meter.level, isActive: isActive)
    }
}

struct PracticeWaveformView: View {
    let meter: AudioMeterStore
    let active: Bool
    let accent: Color

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<21, id: \.self) { index in
                let x = Double(index)
                let amplitude = abs(sin(x * 0.88)) * sin(.pi * x / 20.0)
                let level = active ? min(1, Double(meter.level) * 12) : 0.7
                Capsule().fill(accent.opacity(0.4 + 0.5 * amplitude))
                    .frame(width: 3, height: 4 + amplitude * 34 * level)
            }
        }
        .frame(height: 36)
        .animation(.easeOut(duration: 0.1), value: meter.level)
    }
}
