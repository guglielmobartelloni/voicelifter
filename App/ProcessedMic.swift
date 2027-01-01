import SwiftUI
import AVFoundation
import AudioToolbox
import CoreAudio
import Darwin

let virtualDeviceUID = "it.processedmicrophone.loopback.device"

struct Device: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

func devices(input: Bool) -> [Device] {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.compactMap { id in
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &n) == noErr, n > 0 else { return nil }
        func string(_ selector: AudioObjectPropertySelector) -> String? {
            var p = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var s: CFString = "" as CFString
            var bytes = UInt32(MemoryLayout<CFString>.size)
            guard AudioObjectGetPropertyData(id, &p, 0, nil, &bytes, &s) == noErr else { return nil }
            return s as String
        }
        guard let uid = string(kAudioDevicePropertyDeviceUID), let name = string(kAudioObjectPropertyName) else { return nil }
        return Device(id: id, uid: uid, name: name)
    }
}

// These are published by the audio tap and consumed by the UI timer without locks
// or dispatching work from the render thread.
final class MeterValues {
    // Float bit patterns are ordered for nonnegative values. Atomic max retains
    // transients until the UI consumes them; RMS is the most recent block.
    private let cells = UnsafeMutablePointer<Int32>.allocate(capacity: 8)
    init() { cells.initialize(repeating: 0, count: 8) }
    deinit { cells.deinitialize(count: 8); cells.deallocate() }
    func record(_ buffer: AVAudioPCMBuffer, offset: Int) {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength)
        for c in 0..<2 {
            let channel = min(c, Int(buffer.format.channelCount)-1)
            var peak: Float = 0, sum: Float = 0
            for i in 0..<count { let x = data[channel][i]; peak = max(peak, abs(x)); sum += x*x }
            let bits = Int32(bitPattern: peak.bitPattern); let p = cells + offset + c
            var old = OSAtomicAdd32(0, p)
            while bits > old && !OSAtomicCompareAndSwap32Barrier(old, bits, p) { old = OSAtomicAdd32(0, p) }
            let rms = Int32(bitPattern: sqrt(sum / Float(count)).bitPattern); let q = cells + offset + 2 + c
            var previous = OSAtomicAdd32(0, q)
            while !OSAtomicCompareAndSwap32Barrier(previous, rms, q) { previous = OSAtomicAdd32(0, q) }
        }
    }
    func read() -> [Float] {
        (0..<8).map { i in
            let p = cells + i; var v = OSAtomicAdd32(0, p)
            if i % 4 < 2 { while !OSAtomicCompareAndSwap32Barrier(v, 0, p) { v = OSAtomicAdd32(0, p) } }
            return Float(bitPattern: UInt32(bitPattern: v))
        }
    }
}
final class MeterModel: ObservableObject {
    private(set) var peaks = [Float](repeating: 0, count: 4)
    private(set) var rms = [Float](repeating: 0, count: 4)
    private(set) var holds = [Float](repeating: 0, count: 4)
    private(set) var clips = [Bool](repeating: false, count: 4)
    private(set) var reduction: Float = 0
    private var holdUntil = [TimeInterval](repeating: 0, count: 4)
    func update(_ values: [Float], reduction: Float) {
        objectWillChange.send()
        let now = ProcessInfo.processInfo.systemUptime
        for i in 0..<4 {
            let base = i < 2 ? 0 : 4; let channel = i % 2
            let peak = values[base + channel]
            peaks[i] = max(peak, peaks[i] * 0.88)
            rms[i] = max(values[base + 2 + channel], rms[i] * 0.92)
            if peak >= holds[i] { holds[i] = peak; holdUntil[i] = now + 1.5 }
            else if now > holdUntil[i] { holds[i] *= 0.95 }
            if peak >= 1 { clips[i] = true }
        }
        self.reduction = max(reduction, self.reduction * 0.9)
    }
    func reset() {
        objectWillChange.send()
        clips = [Bool](repeating: false, count: 4)
    }

    func clearLevels() {
        objectWillChange.send()
        peaks = [0, 0, 0, 0]
        rms = [0, 0, 0, 0]
        holds = [0, 0, 0, 0]
        holdUntil = [0, 0, 0, 0]
        reduction = 0
    }
}

func channelCount(_ id: AudioDeviceID, input: Bool) -> Int? {
    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return nil }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return nil }
    let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    return list.reduce(0) { $0 + Int($1.mNumberChannels) }
}
func sampleRate(_ id: AudioDeviceID) -> Double? {
    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var value: Float64 = 0
    var size = UInt32(MemoryLayout<Float64>.size)
    return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr ? value : nil
}

private func deviceProperty(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> UInt32? {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : nil
}

final class Model: ObservableObject {
    @Published var inputs = devices(input: true).filter { $0.uid != virtualDeviceUID }
    @Published var outputs = devices(input: false).filter { $0.uid == virtualDeviceUID }
    @Published var inputUID = UserDefaults.standard.string(forKey: "inputUID") ?? ""
    @Published var outputUID = ""
    @Published var status = "Select a microphone to get started."
    @Published var running = false
    @Published var starting = false
    private var generation = 0
    @Published var muted = false
    @Published var outputGain: Float = 1
    @Published var bypass = false
    @Published private(set) var autoLevel = UserDefaults.standard.bool(forKey: "autoLevel")
    @Published var dynamicsLinked = false
    @Published var pre: Float = 0
    @Published var post: Float = 0
    @Published var effects: [AVAudioUnitComponent] = []
    @Published var selectedEffect = 0
    private var engine: AVAudioEngine?
    private var dynamics: VocalDynamicsAudioUnit?
    private var leveler: VocalDynamicsAudioUnit?
    let meters = MeterModel()
    private var extra: AVAudioUnit?
    private var aggregate: AudioDeviceID = kAudioObjectUnknown
    private var meterValues: MeterValues?
    private var meterTimer: Timer?
    @Published var threshold: Float = UserDefaults.standard.object(forKey: "compDB") as? Float ?? -10
    @Published var gateDB: Float = UserDefaults.standard.object(forKey: "gateDB") as? Float ?? -96
    @Published var ceilingDB: Float = UserDefaults.standard.object(forKey: "ceilingDB") as? Float ?? -1
    @Published var parameters: [AUParameter] = []

    init() {
        let d = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: 0, componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)
        effects = AVAudioUnitComponentManager.shared().components(matching: d)
        outputUID = outputs.first?.uid ?? ""
        if let key = UserDefaults.standard.string(forKey: "effectKey"), let index = effects.firstIndex(where: { effectKey($0) == key }) { selectedEffect = index }
    }
    func effectKey(_ component: AVAudioUnitComponent) -> String {
        let d = component.audioComponentDescription
        return "\(d.componentType)-\(d.componentSubType)-\(d.componentManufacturer)"
    }
    func saveEffect() {
        guard let extra, effects.indices.contains(selectedEffect), let state = extra.auAudioUnit.fullState,
              let data = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0) else { return }
        UserDefaults.standard.set(data, forKey: "auState." + effectKey(effects[selectedEffect]))
    }
    func setParameter(_ parameter: AUParameter, _ value: Float) { parameter.value = value; objectWillChange.send() }
    func refresh() { inputs = devices(input: true).filter { $0.uid != virtualDeviceUID }; outputs = devices(input: false).filter { $0.uid == virtualDeviceUID }; outputUID = outputs.first?.uid ?? "" }
    func stop() {
        saveEffect(); parameters = []; status = "Select a microphone and click Start."
        generation += 1; starting = false
        meterTimer?.invalidate(); meterTimer = nil
        engine?.stop()
        engine?.mainMixerNode.removeTap(onBus: 0)
        engine = nil; dynamics = nil; leveler = nil; extra = nil; meterValues = nil
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = kAudioObjectUnknown }
        running = false; pre = 0; post = 0; meters.clearLevels()
    }
    func saveDynamics() {
        UserDefaults.standard.set(threshold, forKey: "compDB")
        UserDefaults.standard.set(gateDB, forKey: "gateDB")
        UserDefaults.standard.set(ceilingDB, forKey: "ceilingDB")
    }
    func apply() {
        extra?.auAudioUnit.shouldBypassEffect = bypass; engine?.mainMixerNode.outputVolume = muted ? 0 : outputGain
        applyDynamics()
        leveler?.setAutoLevel(autoLevel && !bypass)
    }
    func toggleAutoLevel() {
        autoLevel.toggle()
        leveler?.setAutoLevel(autoLevel && !bypass)
        UserDefaults.standard.set(autoLevel, forKey: "autoLevel")
    }
    func applyDynamics() {
        dynamics?.setControls(gateDB: gateDB, compressionDB: threshold, outputCeilingDB: ceilingDB, enabled: !bypass)
    }
    func start(withExtra: Bool) {
        stop()
        guard let source = inputs.first(where: { $0.uid == inputUID }), let sink = outputs.first(where: { $0.uid == outputUID }) else { status = "Select a microphone and make sure the VoiceLifter driver is installed."; return }
        guard source.id != sink.id else { status = "Select a physical microphone."; return }
        UserDefaults.standard.set(inputUID, forKey: "inputUID")
        if withExtra && effects.indices.contains(selectedEffect) { UserDefaults.standard.set(effectKey(effects[selectedEffect]), forKey: "effectKey") }
        starting = true; status = "Waiting for microphone access and preparing audio…"
        let token = generation
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async {
                guard self.generation == token else { return }
                guard granted else { self.starting = false; self.status = "Microphone access denied. Check System Settings."; return }
                if withExtra && self.effects.indices.contains(self.selectedEffect) {
                    AVAudioUnit.instantiate(with: self.effects[self.selectedEffect].audioComponentDescription, options: []) { unit, error in
                        DispatchQueue.main.async {
                            guard self.generation == token else { return }
                            guard let unit else { self.starting = false; self.status = "Could not load Audio Unit: \(error?.localizedDescription ?? "unknown error")"; return }
                            self.loadDynamics(source: source, sink: sink, extra: unit, token: token)
                        }
                    }
                } else { self.loadDynamics(source: source, sink: sink, extra: nil, token: token) }
            }
        }
    }
    private func loadDynamics(source: Device, sink: Device, extra: AVAudioUnit?, token: Int) {
        VocalDynamicsAudioUnit.instantiate { unit, error in
            DispatchQueue.main.async {
                guard self.generation == token else { return }
                guard let unit else { self.starting = false; self.status = "Compressor unavailable: \(error?.localizedDescription ?? "unknown error")"; return }
                VocalDynamicsAudioUnit.instantiate(leveler: true) { level, error in
                    DispatchQueue.main.async {
                        guard self.generation == token else { return }
                        guard let level, let leveler = level.auAudioUnit as? VocalDynamicsAudioUnit else {
                            self.starting = false
                            self.status = "Auto Level unavailable: \(error?.localizedDescription ?? "unknown error")"
                            return
                        }
                        self.configure(source: source, sink: sink, extra: extra, dyn: unit, level: level, leveler: leveler)
                    }
                }
            }
        }
    }
    private func configure(source: Device, sink: Device, extra: AVAudioUnit?, dyn: AVAudioUnit,
                           level: AVAudioUnit, leveler: VocalDynamicsAudioUnit) {
        guard let rate = sampleRate(source.id), let current = sampleRate(sink.id) else { starting = false; status = "Could not read the device sample rate."; return }
        if abs(rate - current) >= 0.5 {
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyAvailableNominalSampleRates, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(sink.id, &address, 0, nil, &size) == noErr else { starting = false; status = "Could not read supported VoiceLifter sample rates."; return }
            var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
            guard AudioObjectGetPropertyData(sink.id, &address, 0, nil, &size, &ranges) == noErr, ranges.contains(where: { $0.mMinimum <= rate && rate <= $0.mMaximum }) else { starting = false; status = "VoiceLifter does not support this microphone sample rate."; return }
            address.mSelector = kAudioDevicePropertyNominalSampleRate
            var requested = rate
            let result = AudioObjectSetPropertyData(sink.id, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &requested)
            guard result == noErr else { starting = false; status = "Could not set the VoiceLifter sample rate (\(result))."; return }
            starting = true
            let token = generation
            func waitForRate(_ attempts: Int) {
                guard self.generation == token else { return }
                if let actual = sampleRate(sink.id), abs(actual - rate) < 0.5 {
                    self.configure(source: source, sink: sink, extra: extra, dyn: dyn, level: level, leveler: leveler)
                } else if attempts == 0 {
                    self.starting = false; self.status = "Timed out while changing the VoiceLifter sample rate."
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { waitForRate(attempts - 1) }
                }
            }
            waitForRate(50); return
        }
        starting = false
        guard let micInputs = channelCount(source.id, input: true), micInputs > 0,
              let micOutputs = channelCount(source.id, input: false),
              let sinkOutputs = channelCount(sink.id, input: false), (1...2).contains(sinkOutputs),
              let micRate = sampleRate(source.id), let sinkRate = sampleRate(sink.id),
              micRate > 0, abs(micRate - sinkRate) < 0.5 else {
            status = "Channels are unavailable or sample rates differ. Match the VoiceLifter sample rate to the microphone."; return
        }
        let usbClock = deviceProperty(source.id, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeUSB
        let sinkIdle = deviceProperty(sink.id, kAudioDevicePropertyDeviceIsRunningSomewhere) == 0
        let sourceIdle = deviceProperty(source.id, kAudioDevicePropertyDeviceIsRunningSomewhere) == 0
        // A host may already have opened the virtual microphone with its own buffer size.
        // An aggregate buffer request can propagate to its subdevices as well.
        let canTuneBuffer = sinkIdle && sourceIdle && !usbClock
        if canTuneBuffer { preferLowLatencyBuffer(on: sink.id) }
        // Keep the physical device first: its first input channel is the microphone;
        // its output channels precede those of the virtual device.
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "VoiceLifter Private",
            kAudioAggregateDeviceUIDKey: "it.processedmicrophone.aggregate.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceMainSubDeviceKey: usbClock ? source.uid : sink.uid,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: source.uid, kAudioSubDeviceDriftCompensationKey: usbClock ? 0 : 1],
                [kAudioSubDeviceUIDKey: sink.uid, kAudioSubDeviceDriftCompensationKey: usbClock ? 1 : 0]
            ]
        ]
        var aggregateID: AudioDeviceID = kAudioObjectUnknown
        let create = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregateID)
        guard create == noErr else { status = "Could not create the aggregate device (\(create))."; return }
        aggregate = aggregateID
        let physicalBefore = deviceProperty(source.id, kAudioDevicePropertyBufferFrameSize)
        if canTuneBuffer { preferLowLatencyBuffer(on: aggregateID) }
        let physicalAfter = deviceProperty(source.id, kAudioDevicePropertyBufferFrameSize)
        if let before = physicalBefore, let after = physicalAfter, before != after {
            stop(); status = "The microphone buffer changed from \(before) to \(after) frames during setup. Startup stopped."; return
        }
        let e = AVAudioEngine()
        guard let inputAU = e.inputNode.audioUnit, let outputAU = e.outputNode.audioUnit else { stop(); status = "Audio Unit I/O is unavailable."; return }
        var inputID = aggregateID, outputID = aggregateID
        let a = AudioUnitSetProperty(inputAU, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &inputID, UInt32(MemoryLayout<AudioDeviceID>.size))
        let b = AudioUnitSetProperty(outputAU, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &outputID, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard a == noErr && b == noErr else { stop(); status = "Could not select the aggregate device (\(a), \(b))."; return }
        // HAL output channel map: -1 silences physical output channels. Input map
        // selects the first physical microphone channel and excludes virtual input.
        func format(_ au: AudioUnit, _ scope: AudioUnitScope, _ bus: AudioUnitElement) -> AudioStreamBasicDescription? {
            var f = AudioStreamBasicDescription(); var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            return AudioUnitGetProperty(au, kAudioUnitProperty_StreamFormat, scope, bus, &f, &size) == noErr ? f : nil
        }
        guard let inputFormat = format(inputAU, kAudioUnitScope_Output, 1), inputFormat.mChannelsPerFrame > 0,
              let outputFormat = format(outputAU, kAudioUnitScope_Input, 0), outputFormat.mChannelsPerFrame >= UInt32(sinkOutputs),
              channelCount(aggregateID, input: false) == micOutputs + sinkOutputs else {
            stop(); status = "Unsupported aggregate format or channel layout. Check the audio devices."; return
        }
        var inputMap = [Int32](repeating: -1, count: Int(inputFormat.mChannelsPerFrame))
        inputMap[0] = 0
        var outputMap = [Int32](repeating: -1, count: micOutputs) + (0..<sinkOutputs).map { Int32($0) }
        let im = inputMap.withUnsafeMutableBytes { AudioUnitSetProperty(inputAU, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 1, $0.baseAddress, UInt32($0.count)) }
        let om = outputMap.withUnsafeMutableBytes { AudioUnitSetProperty(outputAU, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Input, 0, $0.baseAddress, UInt32($0.count)) }
        guard im == noErr && om == noErr else { stop(); status = "Could not map audio channels (\(im), \(om))."; return }
        guard let stereo = AVAudioFormat(standardFormatWithSampleRate: sinkRate, channels: 2) else { stop(); status = "Stereo format unavailable."; return }
        let inputMixer = AVAudioMixerNode()
        e.attach(inputMixer); e.attach(dyn); e.attach(level)
        // The aggregate exposes physical and virtual input channels. The HAL map
        // silences all but the first; the mixer converts that layout to stereo.
        e.connect(e.inputNode, to: inputMixer, format: nil)
        e.connect(inputMixer, to: dyn, format: stereo)
        if let extra {
            e.attach(extra)
            e.connect(dyn, to: extra, format: stereo)
        }
        e.connect(extra ?? dyn, to: level, format: stereo)
        e.connect(level, to: e.mainMixerNode, format: stereo)
        let levels = MeterValues()
        inputMixer.installTap(onBus: 0, bufferSize: 512, format: stereo) { buffer, _ in levels.record(buffer, offset: 0) }
        e.mainMixerNode.installTap(onBus: 0, bufferSize: 512, format: nil) { buffer, _ in levels.record(buffer, offset: 4) }
        self.engine = e; self.dynamics = dyn.auAudioUnit as? VocalDynamicsAudioUnit; self.leveler = leveler; self.extra = extra; self.meterValues = levels; apply()
        do {
            try e.start(); running = true
            let timer = Timer(timeInterval: 1.0 / 25.0, repeats: true) { [weak self, levels] _ in
                guard let self else { return }
                self.meters.update(levels.read(), reduction: self.dynamics?.takeGainReductionDB() ?? 0)
            }
            // Keep sampling meters during AppKit mouse event tracking.
            RunLoop.main.add(timer, forMode: .common)
            meterTimer = timer
            func frames(_ id: AudioDeviceID) -> String {
                deviceProperty(id, kAudioDevicePropertyBufferFrameSize).map(String.init) ?? "?"
            }
            status = "\(Int(sinkRate)) Hz · Buffer: \(frames(aggregateID)) aggregate / \(frames(sink.id)) virtual frames · Input: 1 of \(micInputs) · Output: \(sinkOutputs) ch"
        } catch { stop(); status = "Could not start. Check whether the Audio Unit supports stereo. \(error.localizedDescription)" }

    }

    private func preferLowLatencyBuffer(on device: AudioDeviceID) {
        var frames: UInt32 = 128
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSizeRange, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var range = AudioValueRange()
        var size = UInt32(MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &range) == noErr,
              range.mMinimum <= Double(frames), range.mMaximum >= Double(frames) else { return }
        address.mSelector = kAudioDevicePropertyBufferFrameSize
        _ = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &frames)
    }
}

private let consoleEdge = Color(red: 0.06, green: 0.08, blue: 0.12)
private let consoleTint = Color(red: 0.43, green: 0.77, blue: 1.0)
private let signalGreen = Color(red: 0.41, green: 0.82, blue: 0.54)

struct ConsoleButton: View {
    let title: String
    var icon: String? = nil
    var active = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).imageScale(.small) }
                if !title.isEmpty { Text(title).lineLimit(1) }
            }
            .font(.system(size: 11, weight: .semibold))
            .frame(height: 27)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(ConsoleButtonStyle(active: active))
    }
}

private struct ConsoleButtonStyle: ButtonStyle {
    let active: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(active ? Color(white: 0.99) : Color(white: 0.84))
            .background {
                RoundedRectangle(cornerRadius: 7).fill(
                    LinearGradient(
                        colors: active ? [Color(red: 0.24, green: 0.47, blue: 0.74), Color(red: 0.16, green: 0.30, blue: 0.54)] :
                            [Color(red: 0.24, green: 0.28, blue: 0.36), Color(red: 0.17, green: 0.20, blue: 0.27)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(active ? 0.28 : 0.13), lineWidth: 0.7) }
                .shadow(color: .black.opacity(0.26), radius: 2, y: 1)
            }
            .brightness(configuration.isPressed ? -0.10 : 0)
    }
}

struct MasterFader: View {
    @Binding var gain: Float
    private let marks: [(String, Double)] = [
        ("0", 0), ("6", -6), ("12", -12), ("18", -18),
        ("24", -24), ("36", -36), ("48", -48), ("∞", -60)
    ]
    private var db: Double { gain > 0 ? max(-60, 20 * log10(Double(gain))) : -60 }
    private var readout: String { gain > 0 ? String(format: "%.1f dB", db) : "−∞ dB" }

    // Give the upper portion of the track finer control near unity.
    private func position(_ db: Double) -> CGFloat { pow(-db / 60, 0.69) }

    var body: some View {
        VStack(spacing: 8) {
            Text(readout)
                .font(.system(size: 14, weight: .medium, design: .monospaced))
                .contentTransition(.identity)
                .frame(width: 82, height: 26)
                .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 3))
            GeometryReader { geo in
                let inset: CGFloat = 17
                let travel = geo.size.height - 2 * inset
                let axis: CGFloat = 51
                ZStack {
                    Canvas { context, _ in
                        for tick in stride(from: 0, through: 60, by: 2) {
                            let y = inset + travel * position(-Double(tick))
                            let major = marks.contains { $0.1 == -Double(tick) }
                            let length: CGFloat = major ? 11 : 5
                            let line = CGRect(x: axis - 9 - length, y: y, width: length, height: tick == 0 ? 1.5 : 1)
                            context.fill(Path(line), with: .color(Color.white.opacity(tick == 0 ? 0.9 : major ? 0.45 : 0.22)))
                        }
                    }
                    ForEach(marks, id: \.0) { label, level in
                        Text(label)
                            .font(.system(size: 10, weight: level == 0 ? .bold : .regular, design: .monospaced))
                            .foregroundStyle(level == 0 ? Color.white : Color(white: 0.72))
                            .frame(width: 22, alignment: .trailing)
                            .position(x: 12, y: inset + travel * position(level))
                    }
                    Capsule().fill(Color(white: 0.115))
                        .frame(width: 6, height: travel + 9)
                        .overlay { Capsule().strokeBorder(Color.black.opacity(0.7), lineWidth: 1) }
                        .position(x: axis, y: geo.size.height / 2)
                    faderCap.position(x: axis, y: inset + travel * position(db))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    let fraction = min(1, max(0, (event.location.y - inset) / travel))
                    gain = fraction >= 1 ? 0 : Float(pow(10, -3 * pow(fraction, 1 / 0.69)))
                })
                .onTapGesture(count: 2) { gain = 1 }
            }.frame(width: 76, height: 253)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Output fader")
        .accessibilityValue(readout)
        .accessibilityAdjustableAction { direction in
            let next = min(0, db + (direction == .increment ? 0.5 : -0.5))
            gain = next <= -60 ? 0 : Float(pow(10, next / 20))
        }
    }

    private var faderCap: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(LinearGradient(stops: [
                .init(color: Color(white: 0.84), location: 0),
                .init(color: Color(white: 0.64), location: 0.45),
                .init(color: Color(white: 0.74), location: 0.55),
                .init(color: Color(white: 0.49), location: 1)
            ], startPoint: .top, endPoint: .bottom))
            .overlay {
                Canvas { context, size in
                    for y in stride(from: 4.0, to: size.height - 3, by: 3.1) {
                        let rib = CGRect(x: 2, y: y, width: size.width - 4, height: 0.6)
                        context.fill(Path(rib), with: .color(.black.opacity(0.24)))
                    }
                }
            }
            .overlay { Rectangle().fill(Color(white: 0.21)).frame(height: 1.5).padding(.horizontal, 2) }
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.8), lineWidth: 1) }
            .frame(width: 29, height: 44)
            .shadow(color: .black.opacity(0.6), radius: 2, x: 1, y: 3)
    }
}

struct StereoMeter: View {
    @ObservedObject var model: MeterModel
    let output: Bool
    private let height: CGFloat = 227
    private let levels = [0, -6, -12, -18, -24, -36, -48, -60]

    private func db(_ sample: Float) -> Double {
        min(0, max(-60, 20 * log10(Double(max(0.001, sample)))))
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .top, spacing: 5) {
                GeometryReader { _ in
                    ForEach(levels, id: \.self) { mark in
                        Text("\(mark)")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .position(x: 9, y: 4 + (height - 8) * CGFloat(-mark) / 60)
                    }
                }.frame(width: 19, height: height)
                let first = output ? 2 : 0
                meter(first, label: "L")
                meter(first + 1, label: "R")
            }
            HStack(spacing: 4) {
                let first = output ? 2 : 0
                let clip = model.clips[first] || model.clips[first + 1]
                Circle().fill(clip ? Color.red : Color(white: 0.21)).frame(width: 5, height: 5)
                Text("CLIP").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(clip ? Color.red : Color(white: 0.67))
            }
            .onTapGesture { model.reset() }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Reset clip indicators")
            .accessibilityAction { model.reset() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(output ? "Output level" : "Input level")
    }

    private func meter(_ index: Int, label: String) -> some View {
        VStack(spacing: 4) {
            Canvas { context, size in
                let peak = db(model.peaks[index])
                let average = db(model.rms[index])
                let held = db(model.holds[index])
                let cellHeight = size.height / 40
                for cell in 0..<40 {
                    let threshold = -Double(cell) * 1.5
                    let hue = threshold >= -3 ? Color(red: 1, green: 0.44, blue: 0.30) :
                        threshold >= -12 ? Color(red: 0.94, green: 0.75, blue: 0.32) : signalGreen
                    let lit = threshold <= average && model.rms[index] > 0.001
                    let transient = threshold <= peak && model.peaks[index] > 0.001
                    let rect = CGRect(x: 1, y: Double(cell) * cellHeight + 1, width: size.width - 2, height: cellHeight - 1.4)
                    context.fill(Path(rect), with: .color(lit ? hue : transient ? hue.opacity(0.48) : Color(white: 0.19)))
                }
                if model.holds[index] > 0.001 {
                    let y = min(size.height - 1, -held / 60 * size.height)
                    context.fill(Path(CGRect(x: 1, y: y, width: size.width - 2, height: 1.5)), with: .color(Color(white: 0.90)))
                }
            }
            .frame(width: 10, height: height)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 2))
            Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(model.peaks[index] <= 0.001 ? "silence" : String(format: "%.1f dBFS", db(model.peaks[index])))
    }
}

struct ContentView: View {
    @ObservedObject var model: Model
    @AppStorage("useExtraEffect") private var useEffect = false
    @State private var showParameters = false

    var body: some View {
        VStack(spacing: 12) {
            toolbar
            HStack(alignment: .top, spacing: 9) {
                panel("Input", icon: "mic.fill", width: 100) {
                    StereoMeter(model: model.meters, output: false)
                        .padding(.top, 16)
                }
                panel("Vocal Dynamics", icon: "waveform", width: 301) { dynamics }
                panel("Master", icon: "speaker.wave.2", width: 178) {
                    Spacer(minLength: 0)
                    HStack(alignment: .top, spacing: 11) {
                        MasterFader(gain: Binding(
                            get: { model.outputGain },
                            set: { model.outputGain = $0; model.apply() }
                        ))
                        StereoMeter(model: model.meters, output: true).padding(.top, 33)
                    }
                    HStack(spacing: 5) {
                        ConsoleButton(title: "Auto Level", icon: "waveform", active: model.autoLevel, action: model.toggleAutoLevel)
                            .accessibilityAddTraits(model.autoLevel ? .isSelected : [])
                            .help("Boost quiet speech toward −20 dBFS")
                        ConsoleButton(title: "Mute", icon: "speaker.slash", active: model.muted) {
                            model.muted.toggle()
                            model.apply()
                        }
                        .frame(width: 60)
                    }
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(consoleTint)
                Text(model.outputs.first?.name ?? "VoiceLifter device unavailable")
                    .fontWeight(.medium)
                Spacer(minLength: 8)
                Text(model.status).lineLimit(2).multilineTextAlignment(.trailing)
            }.font(.system(size: 10)).foregroundStyle(.secondary)
                .frame(minHeight: 25)
        }
        .padding(14)
        .frame(width: 625)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            LinearGradient(colors: [
                Color(red: 0.14, green: 0.17, blue: 0.24),
                Color(red: 0.08, green: 0.10, blue: 0.15)
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showParameters, onDismiss: model.saveEffect) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Audio Unit Parameters").font(.headline)
                ScrollView {
                    VStack {
                        ForEach(model.parameters, id: \.address) { parameter in
                            HStack {
                                Text(parameter.displayName).frame(width: 170, alignment: .leading)
                                Slider(value: Binding(get: { parameter.value }, set: { model.setParameter(parameter, $0) }), in: parameter.minValue...parameter.maxValue)
                                Text(parameter.string(fromValue: nil)).frame(width: 110)
                            }
                        }
                    }
                }
                Button("Close") { showParameters = false }
            }.padding(20).frame(width: 650, height: 480)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Picker("Microphone", selection: $model.inputUID) {
                Text("Select…").tag("")
                ForEach(model.inputs) { Text($0.name).tag($0.uid) }
            }
            .labelsHidden()
            .frame(width: 191)
            .disabled(model.running || model.starting)
            ConsoleButton(title: "", icon: "arrow.clockwise") { model.refresh() }
                .frame(width: 30)
                .accessibilityLabel("Refresh devices")
                .disabled(model.running || model.starting)
            Spacer()
            Circle().fill(model.running ? signalGreen : model.starting ? .orange : .gray)
                .frame(width: 6, height: 6)
            Text(model.running ? "Live" : model.starting ? "Starting" : "Ready")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            ConsoleButton(
                title: model.running || model.starting ? "Stop" : "Start",
                icon: model.running || model.starting ? "stop.fill" : "play.fill",
                active: !model.running && !model.starting
            ) {
                if model.running || model.starting { model.stop() }
                else { model.start(withExtra: useEffect) }
            }.frame(width: 82)
        }
    }

    private var dynamics: some View {
        VStack(spacing: 15) {
            DynamicsKnobs(model: model).padding(.top, 6)
            ReductionDisplay(model: model.meters)
            HStack(spacing: 7) {
                ConsoleButton(title: "Link Comp / Gain", icon: "link", active: model.dynamicsLinked) { model.dynamicsLinked.toggle() }
                    .accessibilityLabel("Link Comp and Gain")
                ConsoleButton(title: "Bypass", icon: "power", active: model.bypass) {
                    model.bypass.toggle()
                    model.apply()
                }
            }
            Divider().overlay(Color.white.opacity(0.05))
            VStack(spacing: 8) {
                ConsoleButton(title: "Audio Unit", icon: "puzzlepiece.extension", active: useEffect) {
                    useEffect.toggle()
                }.disabled(model.running || model.starting)
                if useEffect {
                    Picker("Effect", selection: $model.selectedEffect) {
                        ForEach(model.effects.indices, id: \.self) { Text(model.effects[$0].name).tag($0) }
                    }.labelsHidden().disabled(model.running || model.starting)
                    if model.running && !model.parameters.isEmpty {
                        ConsoleButton(title: "Parameters", icon: "slider.horizontal.3") { showParameters = true }
                    }
                }
            }
        }
    }

    private func panel<Controls: View>(_ name: String, icon: String, width: CGFloat, @ViewBuilder controls: () -> Controls) -> some View {
        VStack(spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(consoleTint)
                Text(name).fontWeight(.semibold)
                Spacer(minLength: 0)
            }.font(.system(size: 11))
                .padding(.bottom, 5)
            controls()
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: width, height: 374, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 12).fill(
                LinearGradient(colors: [
                    Color(red: 0.19, green: 0.22, blue: 0.30),
                    Color(red: 0.13, green: 0.16, blue: 0.22)
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
            )
        }
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.13), lineWidth: 0.7) }
        .shadow(color: consoleEdge.opacity(0.6), radius: 5, y: 3)
    }
}

struct DynamicsKnobs: View {
    @ObservedObject var model: Model

    var body: some View {
        HStack(spacing: 8) {
            RotaryControl(title: "Gate", value: $model.gateDB, range: -96...0, offAtMinimum: true, onCommit: model.saveDynamics) { _ in
                model.applyDynamics()
            }
            RotaryControl(title: "Comp", value: $model.threshold, range: -36...0, onCommit: model.saveDynamics) { delta in
                if model.dynamicsLinked { model.ceilingDB = min(0, max(-36, model.ceilingDB + delta)) }
                model.applyDynamics()
            }
            RotaryControl(title: "Gain", value: $model.ceilingDB, range: -36...0, onCommit: model.saveDynamics) { delta in
                if model.dynamicsLinked { model.threshold = min(0, max(-36, model.threshold + delta)) }
                model.applyDynamics()
            }
        }
    }
}

struct RotaryControl: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var offAtMinimum = false
    let onCommit: () -> Void
    let onAdjust: (Float) -> Void

    private var progress: Double { Double((value - range.lowerBound) / (range.upperBound - range.lowerBound)) }
    private var display: String {
        offAtMinimum && value <= range.lowerBound + 0.01 ? "Off" : String(format: "%.1f dB", value)
    }

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold))
            ZStack {
                Circle().trim(from: 0, to: 0.75)
                    .stroke(Color.black.opacity(0.38), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().trim(from: 0, to: 0.75 * progress)
                    .stroke(consoleTint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().fill(LinearGradient(
                    colors: [Color(red: 0.33, green: 0.37, blue: 0.46), Color(red: 0.17, green: 0.20, blue: 0.27)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .overlay { Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.8) }
                .shadow(color: .black.opacity(0.48), radius: 3, y: 2)
                .padding(7)

                Capsule().fill(Color(white: 0.92)).frame(width: 2, height: 8)
                    .offset(y: -14)
                    .rotationEffect(.degrees(-135 + progress * 270))
            }
            .frame(width: 57, height: 57)
            .overlay {
                RotaryMouseInput(value: value, span: range.upperBound - range.lowerBound, adjust: adjust, commit: onCommit)
                    .accessibilityHidden(true)
            }
            Text(display)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(consoleTint)
                .frame(height: 20)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(display)
        .accessibilityAdjustableAction { direction in
            adjust(value + (direction == .increment ? 0.5 : -0.5))
            onCommit()
        }
    }

    private func adjust(_ proposed: Float) {
        let next = min(range.upperBound, max(range.lowerBound, (proposed * 10).rounded() / 10))
        let delta = next - value
        guard delta != 0 else { return }
        value = next
        onAdjust(delta)
    }
}

// Keep mouse capture in AppKit across SwiftUI view updates during the drag.
private struct RotaryMouseInput: NSViewRepresentable {
    let value: Float
    let span: Float
    let adjust: (Float) -> Void
    let commit: () -> Void

    func makeNSView(context: Context) -> MouseView { MouseView() }

    func updateNSView(_ view: MouseView, context: Context) {
        view.input = self
    }

    final class MouseView: NSView {
        var input: RotaryMouseInput?
        private var start: (point: NSPoint, value: Float)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let input else { return }
            start = (event.locationInWindow, input.value)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let input else { return }
            let point = event.locationInWindow
            let distance = point.x - start.point.x + point.y - start.point.y
            input.adjust(start.value + Float(distance) * input.span / 135)
        }

        override func mouseUp(with event: NSEvent) {
            guard start != nil else { return }
            start = nil
            input?.commit()
        }
    }
}

struct ReductionDisplay: View {
    @ObservedObject var model: MeterModel
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Reduction").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.1f dB", model.reduction))
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.black.opacity(0.36))
                    Capsule().fill(LinearGradient(colors: [Color(red: 0.73, green: 0.44, blue: 0.24), .orange], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * min(Double(model.reduction) / 36, 1))
                }
            }.frame(height: 5)
        }
        .padding(10)
        .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

@main struct VoiceLifterApp: App {
    @StateObject private var model = Model()

    var body: some Scene {
        Window("VoiceLifter", id: "mixer") {
            ContentView(model: model)
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            QuickControls(model: model)
        } label: {
            Label("VoiceLifter", systemImage: model.muted ? "mic.slash" : model.running ? "mic.fill" : "mic")
        }
        .menuBarExtraStyle(.window)
    }
}
