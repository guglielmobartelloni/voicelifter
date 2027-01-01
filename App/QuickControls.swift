import SwiftUI

struct QuickControls: View {
    @ObservedObject var model: Model
    @AppStorage("useExtraEffect") private var useEffect = false
    @Environment(\.openWindow) private var openWindow

    private var active: Bool { model.running || model.starting }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: model.muted ? "mic.slash.fill" : "mic.fill")
                    .foregroundStyle(model.running && !model.muted ? Color.green : Color.secondary)
                Text(model.muted ? "Muted" : model.running ? "Live" : model.starting ? "Starting…" : "Ready")
                    .font(.headline)
                Spacer()
                Button(active ? "Stop" : "Start") {
                    if active { model.stop() }
                    else { model.start(withExtra: useEffect) }
                }
                .disabled(!active && (model.inputUID.isEmpty || model.outputUID.isEmpty))
            }

            QuickMeters(model: model.meters)
            Divider()
            DynamicsKnobs(model: model)

            HStack {
                Button {
                    model.bypass.toggle()
                    model.apply()
                } label: {
                    Label("Bypass", systemImage: "power")
                }
                .tint(model.bypass ? .accentColor : nil)
                .buttonStyle(.bordered)
                .accessibilityAddTraits(model.bypass ? .isSelected : [])

                Spacer()

                Button(action: model.toggleAutoLevel) {
                    Label("Auto Level", systemImage: "waveform")
                }
                .tint(model.autoLevel ? .accentColor : nil)
                .buttonStyle(.bordered)
                .accessibilityAddTraits(model.autoLevel ? .isSelected : [])

                Button {
                    model.muted.toggle()
                    model.apply()
                } label: {
                    Label(model.muted ? "Unmute" : "Mute", systemImage: model.muted ? "speaker.wave.2" : "speaker.slash")
                }
                .tint(model.muted ? .orange : nil)
                .buttonStyle(.bordered)
            }

            master
            Divider()

            if !model.running {
                Text(model.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "mixer")
            } label: {
                Label("Open Mixer", systemImage: "slider.vertical.3")
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(14)
        .frame(width: 316)
    }

    private var master: some View {
        let level = Binding<Double>(
            get: { model.outputGain > 0 ? max(-60, 20 * log10(Double(model.outputGain))) : -60 },
            set: {
                model.outputGain = $0 <= -60 ? 0 : Float(pow(10, $0 / 20))
                model.apply()
            }
        )
        return HStack(spacing: 8) {
            Text("Master").frame(width: 58, alignment: .leading)
            Slider(value: level, in: -60...0) { Text("Master") }
                .labelsHidden()
            Text(model.outputGain > 0 ? String(format: "%.1f dB", level.wrappedValue) : "−∞ dB")
                .monospacedDigit()
                .frame(width: 62, alignment: .trailing)
        }
        .font(.caption)
    }
}

private struct QuickMeters: View {
    @ObservedObject var model: MeterModel

    var body: some View {
        VStack(spacing: 7) {
            meter("Input", first: 0)
            meter("Output", first: 2)
            HStack(spacing: 8) {
                Text("Reduction").frame(width: 58, alignment: .leading)
                track(Double(model.reduction) / 36, color: .orange)
                Text(String(format: "%.1f dB", model.reduction))
                    .frame(width: 62, alignment: .trailing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Reduction")
            .accessibilityValue(String(format: "%.1f dB", model.reduction))
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }

    private func meter(_ label: String, first: Int) -> some View {
        let peak = max(model.peaks[first], model.peaks[first + 1])
        let db = peak > 0.001 ? max(-60, 20 * log10(Double(peak))) : -60
        let readout = peak > 0.001 ? String(format: "%.1f dBFS", db) : "−∞ dBFS"
        let color: Color = db >= 0 ? .red : db >= -12 ? .yellow : .green
        return HStack(spacing: 8) {
            Text(label).frame(width: 58, alignment: .leading)
            track((db + 60) / 60, color: color)
            Text(readout)
                .foregroundStyle(color == .red ? Color.red : Color.secondary)
                .frame(width: 62, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(readout)
    }

    private func track(_ fraction: Double, color: Color) -> some View {
        GeometryReader { geometry in
            Capsule().fill(.primary.opacity(0.10))
                .overlay(alignment: .leading) {
                    Capsule().fill(color)
                        .frame(width: geometry.size.width * min(1, max(0, fraction)))
                }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}
