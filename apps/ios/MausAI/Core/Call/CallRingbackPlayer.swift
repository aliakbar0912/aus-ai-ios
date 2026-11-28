import AVFoundation

/// Generates a classic telephone ringback cadence (two seconds on, four off)
/// while an outgoing MAUS call is waiting to be answered.
@MainActor
final class CallRingbackPlayer {
    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?

    func start() {
        guard engine == nil else { return }

        let audioEngine = AVAudioEngine()
        let sampleRate = 48_000.0
        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: sampleRate,
            channels: 1
        ) else { return }

        let oscillator = RingbackOscillator(sampleRate: sampleRate)
        let source = AVAudioSourceNode { _, _, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            for frame in 0..<Int(frameCount) {
                let sample = oscillator.nextSample()
                for buffer in buffers {
                    guard let data = buffer.mData else { continue }
                    data.assumingMemoryBound(to: Float.self)[frame] = sample
                }
            }
            return noErr
        }

        audioEngine.attach(source)
        audioEngine.connect(source, to: audioEngine.mainMixerNode, format: format)
        audioEngine.prepare()

        do {
            try audioEngine.start()
            self.engine = audioEngine
            self.sourceNode = source
        } catch {
            audioEngine.stop()
        }
    }

    func stop() {
        engine?.stop()
        if let sourceNode, let engine {
            engine.detach(sourceNode)
        }
        sourceNode = nil
        engine = nil
    }
}

/// Render-thread-safe oscillator used by AVAudioSourceNode.
private final class RingbackOscillator: @unchecked Sendable {
    private let lock = NSLock()
    private let sampleRate: Double
    private var phase440 = 0.0
    private var phase480 = 0.0
    private var cadenceSample = 0

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
    }

    func nextSample() -> Float {
        lock.lock()
        defer { lock.unlock() }

        let toneDuration = Int(sampleRate * 2)
        let cycleDuration = Int(sampleRate * 6)
        let isToneOn = cadenceSample < toneDuration

        let sample: Float
        if isToneOn {
            sample = Float((sin(phase440) + sin(phase480)) * 0.075)
        } else {
            sample = 0
        }

        phase440 += 2 * .pi * 440 / sampleRate
        phase480 += 2 * .pi * 480 / sampleRate
        if phase440 >= 2 * .pi { phase440 -= 2 * .pi }
        if phase480 >= 2 * .pi { phase480 -= 2 * .pi }
        cadenceSample = (cadenceSample + 1) % cycleDuration

        return sample
    }
}
