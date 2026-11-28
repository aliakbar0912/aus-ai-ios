import AVFoundation

/// A traditional telephone ringback cadence: two seconds of dual tone,
/// followed by four seconds of silence, repeated until the call is answered.
@MainActor
final class CallRingbackPlayer {
    private var player: AVAudioPlayer?

    func start() {
        guard player?.isPlaying != true else { return }

        do {
            let audio = Self.makeRingbackWave()
            let ringback = try AVAudioPlayer(data: audio, fileTypeHint: AVFileType.wav.rawValue)
            ringback.numberOfLoops = -1
            ringback.volume = 0.8
            ringback.prepareToPlay()
            guard ringback.play() else { return }
            player = ringback
        } catch {
            player = nil
        }
    }

    func stop() {
        player?.stop()
        player = nil
    }

    /// Build a self-contained WAV in memory, avoiding bundled audio assets.
    private static func makeRingbackWave() -> Data {
        let sampleRate: UInt32 = 44_100
        let seconds: UInt32 = 6
        let sampleCount = sampleRate * seconds
        let bytesPerSample: UInt16 = 2
        let dataSize = sampleCount * UInt32(bytesPerSample)
        let byteRate = sampleRate * UInt32(bytesPerSample)

        var wav = Data()
        wav.append(contentsOf: Array("RIFF".utf8))
        wav.appendLE(UInt32(36) + dataSize)
        wav.append(contentsOf: Array("WAVE".utf8))
        wav.append(contentsOf: Array("fmt ".utf8))
        wav.appendLE(UInt32(16))
        wav.appendLE(UInt16(1)) // PCM
        wav.appendLE(UInt16(1)) // mono
        wav.appendLE(sampleRate)
        wav.appendLE(byteRate)
        wav.appendLE(bytesPerSample)
        wav.appendLE(UInt16(16))
        wav.append(contentsOf: Array("data".utf8))
        wav.appendLE(dataSize)

        let toneSamples = Int(sampleRate * 2)
        for index in 0..<Int(sampleCount) {
            let value: Int16
            if index < toneSamples {
                let time = Double(index) / Double(sampleRate)
                let fadeIn = min(1.0, time / 0.015)
                let fadeOut = min(1.0, (2.0 - time) / 0.025)
                let envelope = max(0, min(fadeIn, fadeOut))
                let tone = (sin(2 * .pi * 440 * time) + sin(2 * .pi * 480 * time)) * 0.22 * envelope
                value = Int16(max(-1, min(1, tone)) * Double(Int16.max))
            } else {
                value = 0
            }
            wav.appendLE(value)
        }
        return wav
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}
