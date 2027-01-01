import AVFoundation
import AudioToolbox

private final class DynamicsResources {
    let state: OpaquePointer
    let channels: Int
    let capacity: Int
    let samples: UnsafeMutablePointer<Float>
    let list: UnsafeMutableAudioBufferListPointer
    init?(rate: Double, channels: Int, capacity: Int) {
        guard let state = vd_create(rate, UInt32(channels)) else { return nil }
        self.state = state; self.channels = channels; self.capacity = capacity
        samples = .allocate(capacity: channels * capacity)
        samples.initialize(repeating: 0, count: channels * capacity)
        list = AudioBufferList.allocate(maximumBuffers: channels)
        for c in 0..<channels {
            list[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(capacity * 4), mData: samples.advanced(by: c * capacity))
        }
    }
    deinit { vd_destroy(state); samples.deinitialize(count: channels * capacity); samples.deallocate(); free(list.unsafeMutablePointer) }
}

private final class RenderResources { var current: DynamicsResources? }

final class VocalDynamicsAudioUnit: AUAudioUnit {
    private var inputBus: AUAudioUnitBus!
    private var outputBus: AUAudioUnitBus!
    private var inputs: AUAudioUnitBusArray!
    private var outputs: AUAudioUnitBusArray!
    private let renderResources = RenderResources()
    private let controlLock = NSLock()
    private var controls: (Float, Float, Float, Bool) = (-96, 0, 0, true)
    private static let component = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: 0x7664796e, componentManufacturer: 0x706d6963, componentFlags: 0, componentFlagsMask: 0)
    private static let registration: Void = {
        AUAudioUnit.registerSubclass(VocalDynamicsAudioUnit.self, as: component, name: "Processed Microphone: Vocal Dynamics", version: UInt32.max)
    }()
    static func instantiate(completion: @escaping (AVAudioUnit?, Error?) -> Void) {
        _ = registration
        AVAudioUnit.instantiate(with: component, options: [], completionHandler: completion)
    }
    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        inputBus = try AUAudioUnitBus(format: format); outputBus = try AUAudioUnitBus(format: format)
        inputBus.maximumChannelCount = 2; outputBus.maximumChannelCount = 2
        inputs = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        outputs = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        maximumFramesToRender = 4096
    }
    override var inputBusses: AUAudioUnitBusArray { inputs }
    override var outputBusses: AUAudioUnitBusArray { outputs }
    override var latency: TimeInterval { 64.0 / outputBus.format.sampleRate }
    override func allocateRenderResources() throws {
        let inf = inputBus.format, outf = outputBus.format
        guard inf.commonFormat == .pcmFormatFloat32, outf.commonFormat == .pcmFormatFloat32,
              !inf.isInterleaved, !outf.isInterleaved, inf.channelCount == outf.channelCount,
              (1...2).contains(Int(inf.channelCount)), inf.sampleRate == outf.sampleRate,
              let r = DynamicsResources(rate: inf.sampleRate, channels: Int(inf.channelCount), capacity: Int(maximumFramesToRender)) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        try super.allocateRenderResources()
        controlLock.lock(); renderResources.current = r
        vd_set_controls(r.state, controls.0, controls.1, controls.2, controls.3 ? 1 : 0)
        controlLock.unlock()
    }
    override func deallocateRenderResources() {
        super.deallocateRenderResources()
        controlLock.lock(); renderResources.current = nil; controlLock.unlock()
    }
    func setControls(gateDB: Float, compressionDB: Float, outputCeilingDB: Float, enabled: Bool) {
        controlLock.lock(); defer { controlLock.unlock() }
        controls = (gateDB, compressionDB, outputCeilingDB, enabled)
        if let r = renderResources.current { vd_set_controls(r.state, gateDB, compressionDB, outputCeilingDB, enabled ? 1 : 0) }
    }
    func takeGainReductionDB() -> Float {
        controlLock.lock(); defer { controlLock.unlock() }
        return renderResources.current.map { vd_take_gain_reduction($0.state) } ?? 0
    }
    override var internalRenderBlock: AUInternalRenderBlock {
        let holder = renderResources
        return { flags, timestamp, count, _, outputData, _, pullInput in
            guard let r = holder.current else { return kAudioUnitErr_Uninitialized }
            guard count <= r.capacity, let pullInput = pullInput else { return kAudioUnitErr_TooManyFramesToProcess }
            for c in 0..<r.channels { r.list[c].mData = UnsafeMutableRawPointer(r.samples.advanced(by: c * r.capacity)); r.list[c].mDataByteSize = count * 4 }
            let status = pullInput(flags, timestamp, count, 0, r.list.unsafeMutablePointer)
            if status != noErr { return status }
            let silent = flags.pointee.contains(.unitRenderAction_OutputIsSilence)
            let output = UnsafeMutableAudioBufferListPointer(outputData)
            guard output.count == r.channels else { return kAudioUnitErr_FormatNotSupported }
            var in0 = r.list[0].mData?.assumingMemoryBound(to: Float.self)
            var in1 = r.channels == 2 ? r.list[1].mData?.assumingMemoryBound(to: Float.self) : in0
            if silent { r.samples.update(repeating: 0, count: r.channels * r.capacity); in0 = r.samples; in1 = r.channels == 2 ? r.samples.advanced(by: r.capacity) : in0 }
            guard let a = in0, let b = in1 else { return kAudioUnitErr_NoConnection }
            for c in 0..<r.channels { if output[c].mData == nil { output[c].mData = UnsafeMutableRawPointer(r.samples.advanced(by: c * r.capacity)) }; output[c].mDataByteSize = count * 4 }
            guard let o0 = output[0].mData?.assumingMemoryBound(to: Float.self), let o1 = (r.channels == 2 ? output[1].mData : output[0].mData)?.assumingMemoryBound(to: Float.self) else { return kAudioUnitErr_NoConnection }
            var ins: (UnsafePointer<Float>?, UnsafePointer<Float>?) = (UnsafePointer(a), UnsafePointer(b))
            var outs: (UnsafeMutablePointer<Float>?, UnsafeMutablePointer<Float>?) = (o0, o1)
            withUnsafePointer(to: &ins) { ip in
                withUnsafePointer(to: &outs) { op in
                    ip.withMemoryRebound(to: Optional<UnsafePointer<Float>>.self, capacity: 2) { i in
                        op.withMemoryRebound(to: Optional<UnsafeMutablePointer<Float>>.self, capacity: 2) { o in vd_process(r.state, i, o, count) }
                    }
                }
            }
            flags.pointee.remove(.unitRenderAction_OutputIsSilence)
            return noErr
        }
    }
    override func reset() { super.reset(); controlLock.lock(); if let r = renderResources.current { vd_reset(r.state) }; controlLock.unlock() }
}
