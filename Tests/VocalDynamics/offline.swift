import AVFoundation
import Foundation

@main struct OfflineTest {
    private static func instantiate(leveler: Bool = false) -> AVAudioUnit {
        var unit: AVAudioUnit?; var failure: Error?; var done = false
        VocalDynamicsAudioUnit.instantiate(leveler: leveler) { node, error in unit = node; failure = error; done = true }
        let deadline = Date().addingTimeInterval(10)
        while !done && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        guard let unit else { fatalError("instantiate failed: \(String(describing: failure))") }
        return unit
    }

    static func main() throws {
        let effect = instantiate()
        let level = instantiate(leveler: true)
        let dynamics = effect.auAudioUnit as! VocalDynamicsAudioUnit
        let leveler = level.auAudioUnit as! VocalDynamicsAudioUnit
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        engine.attach(player); engine.attach(effect); engine.attach(level)
        engine.connect(player, to: effect, format: format)
        engine.connect(effect, to: level, format: format)
        engine.connect(level, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        input.frameLength = 512; for i in 0..<512 { input.floatChannelData![0][i] = 0.5; input.floatChannelData![1][i] = 0.25 }
        let output = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 512)!
        dynamics.setControls(gateDB: -96, compressionDB: 0, outputCeilingDB: 0, enabled: true)
        try engine.start(); player.scheduleBuffer(input, at: nil, options: .loops); player.play()
        let status = try engine.renderOffline(512, to: output)
        guard status == .success else { fatalError("render failed: \(status.rawValue)") }
        let samples = output.floatChannelData![0]
        for i in 0..<64 { precondition(abs(samples[i]) < 0.00001) }
        precondition(abs(samples[64] - 0.5) < 0.0001)
        precondition(abs(output.floatChannelData![1][64] - 0.25) < 0.0001)
        precondition(abs(dynamics.latency - 64.0 / 48000.0) < 0.0000001)
        precondition(leveler.latency == 0)

        player.stop()
        for i in 0..<512 {
            input.floatChannelData![0][i] = 0.01
            input.floatChannelData![1][i] = 0.005
        }
        player.scheduleBuffer(input, at: nil, options: .loops)
        player.play()
        leveler.setAutoLevel(true)
        for _ in 0..<360 {
            let status = try engine.renderOffline(512, to: output)
            precondition(status == .success)
        }
        let leveled = output.floatChannelData![0][511]
        precondition(abs(leveled - 0.1) < 0.001, "Expected 0.1, got \(leveled)")
        precondition(abs(output.floatChannelData![1][511] - 0.05) < 0.001)
        print("offline Audio Unit render passed")
        engine.stop()
    }
}
