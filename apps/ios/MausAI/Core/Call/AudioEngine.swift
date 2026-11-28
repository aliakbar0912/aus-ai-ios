import AVFoundation

/// Bridge-mode audio pipeline:
///  - captures microphone via AVAudioEngine input tap, converts to PCM16 /
///    16 kHz / mono and hands base64-ready chunks to the caller (WS `call.audio`)
///  - plays incoming PCM16/16k/mono chunks through AVAudioPlayerNode
///  - measures mic RMS (waveform) and detects barge-in (local speech while the
///    remote side is playing) — on barge-in the remote playback is cancelled
///    and the caller sends a `call.control` `barge_in` event.
///
/// Thread-safety: callbacks may fire on the internal audio queue; the class is
/// `@unchecked Sendable` and guards mutable state with a lock. The UI subscribes
/// by hopping back to the main actor.
final class AudioEngine: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let lock = NSLock()

    private let remoteFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var started = false
    private var micEnabled = true

    private var remotePlaying = false
    private var pendingRemoteBuffers = 0
    private var bargeConsecutiveFrames = 0
    private var bargeFiredForEpisode = false

    /// Chunks of PCM16 LE 16 kHz mono mic audio (callers base64-encode them).
    var onMicChunk: ((Data) -> Void)?
    /// Mic RMS level 0…~1, ~10 Hz, for waveform rendering.
    var onMicLevel: ((Float) -> Void)?
    /// Fired once per remote-playback episode when local speech is detected.
    var onBargeIn: (() -> Void)?

    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?

    var isRemotePlaying: Bool {
        lock.lock(); defer { lock.unlock() }
        return remotePlaying
    }

    // MARK: - Lifecycle

    func start() throws {
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        lock.unlock()

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
            try? session.setPreferredSampleRate(16_000)
            try? session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true, options: [])
        } catch {
            throw AudioEngineError.audioSession(error.localizedDescription)
        }

        guard let remoteFormat else {
            throw AudioEngineError.formatUnavailable
        }

        let input = engine.inputNode
        let inFormat = input.inputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            throw AudioEngineError.formatUnavailable
        }

        guard let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let audioConverter = AVAudioConverter(from: inFormat, to: targetFormat) else {
            throw AudioEngineError.formatUnavailable
        }

        lock.lock()
        inputFormat = inFormat
        converter = audioConverter
        lock.unlock()

        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            self?.handleTap(buffer: buffer)
        }

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: remoteFormat)

        engine.prepare()
        do {
            try engine.start()
            player.play()
        } catch {
            input.removeTap(onBus: 0)
            throw AudioEngineError.engineStart(error.localizedDescription)
        }

        lock.lock()
        started = true
        lock.unlock()

        installObservers()
    }

    func stop() {
        lock.lock()
        let wasStarted = started
        started = false
        remotePlaying = false
        pendingRemoteBuffers = 0
        bargeConsecutiveFrames = 0
        bargeFiredForEpisode = false
        lock.unlock()

        guard wasStarted else { return }

        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            self.interruptionObserver = nil
        }
        if let observer = routeChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            self.routeChangeObserver = nil
        }

        player.stop()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        } catch {
            // Non-fatal: deactivation can fail during interruptions.
        }
    }

    func setMicEnabled(_ enabled: Bool) {
        lock.lock()
        micEnabled = enabled
        lock.unlock()
    }

    // MARK: - Remote playback

    /// Schedules a PCM16 LE 16 kHz mono chunk (decoded from WS `call.audio`).
    func play(pcm16 data: Data) {
        lock.lock()
        guard started, remoteFormat != nil else {
            lock.unlock()
            return
        }
        remotePlaying = true
        pendingRemoteBuffers += 1
        lock.unlock()

        guard let format = remoteFormat else { return }
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleCount)) else {
            markRemoteBufferDone()
            return
        }
        buffer.frameLength = AVAudioFrameCount(sampleCount)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let source = raw.bindMemory(to: Int16.self)
            if let channel = buffer.floatChannelData {
                for i in 0..<sampleCount {
                    let value = Float(Int16(littleEndian: source[i]))
                    channel[0][i] = value / 32_767.0
                }
            }
        }
        player.scheduleBuffer(buffer, completionHandler: { [weak self] in
            self?.markRemoteBufferDone()
        })
    }

    /// Immediately stops remote playback (barge-in / call teardown).
    func cancelRemote() {
        player.stop()
        lock.lock()
        remotePlaying = false
        pendingRemoteBuffers = 0
        bargeFiredForEpisode = false
        bargeConsecutiveFrames = 0
        lock.unlock()
    }

    private func markRemoteBufferDone() {
        lock.lock()
        pendingRemoteBuffers = max(0, pendingRemoteBuffers - 1)
        if pendingRemoteBuffers == 0 {
            remotePlaying = false
            bargeFiredForEpisode = false
            bargeConsecutiveFrames = 0
        }
        lock.unlock()
    }

    // MARK: - Mic tap

    private func handleTap(buffer: AVAudioPCMBuffer) {
        lock.lock()
        let enabled = micEnabled
        let isRemote = remotePlaying
        lock.unlock()

        let level = Self.rms(of: buffer)

        if enabled {
            DispatchQueue.main.async { [weak self] in
                self?.onMicLevel?(level)
            }
        }

        guard enabled, level > 0 else { return }

        // Barge-in: sustained local speech while remote audio plays.
        if isRemote {
            let threshold: Float = 0.08
            if level > threshold {
                lock.lock()
                bargeConsecutiveFrames += 1
                let shouldFire = bargeConsecutiveFrames >= 3 && !bargeFiredForEpisode
                if shouldFire { bargeFiredForEpisode = true }
                lock.unlock()
                if shouldFire {
                    cancelRemote()
                    DispatchQueue.main.async { [weak self] in
                        self?.onBargeIn?()
                    }
                }
            } else {
                lock.lock()
                bargeConsecutiveFrames = 0
                lock.unlock()
            }
        }

        // Down-convert to PCM16 16 kHz mono and emit.
        convertToPCM16(buffer: buffer)
    }

    private func convertToPCM16(buffer: AVAudioPCMBuffer) {
        lock.lock()
        let converter = self.converter
        let inputSampleRate = inputFormat?.sampleRate ?? 48_000
        lock.unlock()

        guard let converter else { return }

        let ratio = 16_000.0 / inputSampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard capacity > 0,
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, conversionError == nil, output.frameLength > 0,
              let channel = output.int16ChannelData else { return }

        let byteCount = Int(output.frameLength) * MemoryLayout<Int16>.size
        let data = Data(bytes: channel[0], count: byteCount)

        DispatchQueue.main.async { [weak self] in
            self?.onMicChunk?(data)
        }
    }

    private static func rms(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData else { return 0 }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        var accumulator: Float = 0
        for i in 0..<frames {
            let sample = channel[0][i]
            accumulator += sample * sample
        }
        return sqrtf(accumulator / Float(frames))
    }

    // MARK: - Observers

    private func installObservers() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
            switch type {
            case .began:
                self?.engine.pause()
            case .ended:
                let optionsRaw = (info[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                if options.contains(.shouldResume) {
                    try? AVAudioSession.sharedInstance().setActive(true, options: [])
                    try? self?.engine.start()
                    self?.player.play()
                }
            @unknown default:
                break
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            // Reconnect the player node graph after headphone/BT route changes.
            guard let info = note.userInfo,
                  let reasonRaw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw),
                  reason == .oldDeviceUnavailable else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let self, self.startedState else { return }
                self.engine.connect(self.player, to: self.engine.mainMixerNode, format: self.remoteFormat)
            }
        }
    }

    private var startedState: Bool {
        lock.lock(); defer { lock.unlock() }
        return started
    }

    var engineStarted: Bool {
        startedState
    }
}

enum AudioEngineError: Error, LocalizedError {
    case audioSession(String)
    case formatUnavailable
    case engineStart(String)

    var errorDescription: String? {
        switch self {
        case .audioSession(let detail): return "Microphone session error: \(detail)"
        case .formatUnavailable: return "Audio format unavailable on this device"
        case .engineStart(let detail): return "Audio engine failed to start: \(detail)"
        }
    }
}
