import ReplayKit
import Foundation
import CoreMedia

final class SampleHandler: RPBroadcastSampleHandler {
    // All state and file writes belong to this serial queue. Samples are measured
    // synchronously in ReplayKit's callback; only scalar observations are enqueued.
    private let state = DispatchQueue(label: "probe.broadcast.state")
    private var store: ProbeStore?
    private var arm: ProbeArm?
    private var timer: DispatchSourceTimer?
    private var phase: ProbePhase = .stopped
    private var tick = 0, video = 0, audio = 0, signalWindows = 0
    private var windowSignal = false, windowQuiet = false, windowUnknown = false
    private var videoAt: Double?, audioAt: Double?, videoPTS: Double?, audioPTS: Double?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        state.sync {
            do {
                let file = try ProbeStore()
                let a = try file.arm()
                guard a.isFresh(at: ProbeStore.now) else { throw ProbeError.expired }
                // A previous launch already consumed this nonce: require a new arm,
                // even in case of extension restart or the host's last snapshot lag.
                if let previous = try? file.pulse(), previous.id == a.id { throw ProbeError.expired }
                store = file; arm = a; phase = .active
                tick = 0; video = 0; audio = 0; signalWindows = 0
                videoAt = nil; audioAt = nil; videoPTS = nil; audioPTS = nil
                windowSignal = false; windowQuiet = false; windowUnknown = false
                try publish()
                let t = DispatchSource.makeTimerSource(queue: state)
                t.schedule(deadline: .now() + 1, repeating: 1.0, leeway: .milliseconds(75))
                t.setEventHandler { [weak self] in self?.heartbeat() }
                timer = t; t.resume()
            } catch { refuse("Не удалось начать. Подготовь новую проверку в приложении и проверь общую группу.") }
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with type: RPSampleBufferType) {
        // Never use, store or inspect microphone buffers. No networking and no media writer.
        guard type == .video || type == .audioApp,
              CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let now = ProbeStore.now
        let rawPTS = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        let pts: Double? = rawPTS.isFinite ? rawPTS : nil
        switch type {
        case .video:
            // Presence only. Black/protected frames cannot be inferred from this count.
            guard CMSampleBufferGetImageBuffer(sampleBuffer) != nil else { return }
            state.sync {
                guard phase == .active else { return }
                video += 1; videoAt = now; videoPTS = pts
            }
        case .audioApp:
            let mark = AudioPresence.mark(sampleBuffer)
            state.sync {
                guard phase == .active else { return }
                audio += 1; audioAt = now; audioPTS = pts
                switch mark {
                case .signal: windowSignal = true
                case .quiet: windowQuiet = true
                case .unknown: windowUnknown = true
                case .absent: break
                }
            }
        default: break
        }
    }

    override func broadcastPaused() {
        state.sync { if phase == .active { phase = .paused; heartbeat() } }
    }
    override func broadcastResumed() {
        state.sync { if phase == .paused { phase = .active; heartbeat() } }
    }
    override func broadcastFinished() {
        state.sync {
            timer?.cancel(); timer = nil
            if phase != .stopped {
                phase = .stopped
                // The terminal snapshot has no content or historical measurements.
                video = 0; audio = 0; signalWindows = 0
                videoAt = nil; audioAt = nil; videoPTS = nil; audioPTS = nil
                windowSignal = false; windowQuiet = false; windowUnknown = false
                if let id = arm?.id, let owner = try? store?.arm(), id == owner.id {
                    try? publish()
                }
            }
            arm = nil; store = nil
        }
    }

    private func heartbeat() {
        guard phase != .stopped, let file = store, let current = arm else { return }
        do {
            guard try file.arm().id == current.id else { throw ProbeError.expired }
            try publish()
        } catch {
            // Device locked, group lost, or session invalidated: discard rather than
            // buffering frames, attempting network delivery or continuing invisibly.
            refuse("Сеанс остановлен: потерян доступ к диагностике.")
        }
    }

    private func publish() throws {
        guard let file = store, let a = arm else { throw ProbeError.expired }
        let mark: AudioMark = windowSignal ? .signal : (windowUnknown ? .unknown : (windowQuiet ? .quiet : .absent))
        if mark == .signal { signalWindows += 1 }
        tick += 1
        let p = ProbePulse(version: ProbeArm.version, id: a.id, tick: tick, sent: ProbeStore.now,
                           phase: phase, video: video, audio: audio, lastVideo: videoAt,
                           lastAudio: audioAt, lastVideoPTS: videoPTS, lastAudioPTS: audioPTS,
                           audioMark: mark, signalWindows: signalWindows)
        try file.publish(p)
        windowSignal = false; windowQuiet = false; windowUnknown = false
    }

    private func refuse(_ message: String) {
        timer?.cancel(); timer = nil; phase = .stopped; arm = nil; store = nil
        let e = NSError(domain: "org.spatoxota.LiveTranslateProbe.capture", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: message])
        DispatchQueue.main.async { [weak self] in self?.finishBroadcastWithError(e) }
    }
}
