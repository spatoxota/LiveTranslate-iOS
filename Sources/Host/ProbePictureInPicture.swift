import UIKit
import AVFoundation
import AVKit
import CoreVideo
import CoreMedia
import Combine

final class ProbeSurface: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var videoLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

@MainActor
final class ProbePictureInPicture: NSObject, ObservableObject,
    AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    @Published private(set) var status = "Окно не включено"
    @Published private(set) var active = false
    private var controller: AVPictureInPictureController?
    private weak var view: ProbeSurface?
    private var clock: CMTimebase?
    private var paused = false
    private var audioSessionActive = false
    private var pendingStart = false
    private var lastLines = ["ТЕСТ · без перевода", "Ожидаем расширение"]
    private var startID = 0

    func attach(_ target: ProbeSurface) {
        guard view !== target else { return }
        view = target
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            status = "Устройство не поддерживает это окно"; return
        }
        let layer = target.videoLayer
        layer.videoGravity = .resizeAspect
        var t: CMTimebase?
        guard CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
                sourceClock: CMClockGetHostTimeClock(), timebaseOut: &t) == noErr, let t else {
            status = "Не создан таймер отображения"; return
        }
        clock = t; layer.controlTimebase = t
        CMTimebaseSetTime(t, time: .zero)
        CMTimebaseSetRate(t, rate: 1)
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer,
                                                                playbackDelegate: self)
        let ctrl = AVPictureInPictureController(contentSource: source)
        ctrl.delegate = self
        ctrl.requiresLinearPlayback = true
        ctrl.canStartPictureInPictureAutomaticallyFromInline = false
        controller = ctrl
        render(lastLines)
    }

    func start() {
        guard !pendingStart, let c = controller, !active else {
            if controller == nil { status = "Источник PiP пока недоступен" }
            return
        }
        // No sound is generated. Mixing requests coexistence, but whether the
        // other player's audio stays live is an explicit physical-device test.
        do {
            let a = AVAudioSession.sharedInstance()
            try a.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try a.setActive(true); audioSessionActive = true
        } catch { status = "iOS не разрешила медиасеанс PiP"; return }
        paused = false; pendingStart = true; startID += 1
        status = "Ожидаем разрешения iOS на PiP"
        render(lastLines)
        let id = startID
        checkPossible(c, id: id, remaining: 12)
    }

    private func checkPossible(_ c: AVPictureInPictureController, id: Int, remaining: Int) {
        guard id == startID, pendingStart, !active else { return }
        if c.isPictureInPicturePossible {
            c.startPictureInPicture()
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak c] in
                guard let self, let c, self.startID == id, self.pendingStart, !c.isPictureInPictureActive else { return }
                self.pendingStart = false; self.status = "iOS не подтвердила запуск PiP"
                self.releaseAudio()
            }
        } else if remaining > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak c] in
                guard let self, let c else { return }
                self.checkPossible(c, id: id, remaining: remaining - 1)
            }
        } else {
            pendingStart = false; status = "PiP сейчас недоступно. Открой тест ещё раз в приложении."
            releaseAudio()
        }
    }
    func stop() {
        startID += 1; pendingStart = false; paused = false
        if let c = controller, c.isPictureInPictureActive { c.stopPictureInPicture() }
        else { active = false; releaseAudio() }
    }
    private func releaseAudio() {
        if audioSessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioSessionActive = false
        }
    }

    func render(_ lines: [String]) {
        lastLines = Array(lines.prefix(2))
        guard !paused, let v = view, let clock else { return }
        let layer = v.videoLayer
        if layer.status == .failed { layer.flushAndRemoveImage() }
        guard layer.isReadyForMoreMediaData else { return }
        // These are synthetic test cards, never captured frames or text read from
        // another app. Fixed dimensions and bounded producer frequency.
        let w = 640, h = 150
        let attrs: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
        var pix: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA,
                                  attrs as CFDictionary, &pix) == kCVReturnSuccess, let pix else { return }
        guard CVPixelBufferLockBaseAddress(pix, []) == kCVReturnSuccess else { return }
        let didDraw: Bool = {
            guard let address = CVPixelBufferGetBaseAddress(pix),
                  let cg = CGContext(data: address, width: w, height: h, bitsPerComponent: 8,
                          bytesPerRow: CVPixelBufferGetBytesPerRow(pix), space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { return false }
            let rect = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
            cg.setFillColor(UIColor(red: 0.06, green: 0.09, blue: 0.14, alpha: 1).cgColor)
            cg.fill(rect)
            cg.translateBy(x: 0, y: CGFloat(h)); cg.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(cg)
            defer { UIGraphicsPopContext() }
            for (index, value) in lastLines.enumerated() {
                let a: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: index == 0 ? 32 : 37, weight: .semibold),
                    .foregroundColor: index == 0 ? UIColor.systemTeal : UIColor.white
                ]
                (value as NSString).draw(in: CGRect(x: 20, y: index == 0 ? 12 : 74,
                                         width: CGFloat(w - 36), height: 65), withAttributes: a)
            }
            return true
        }()
        CVPixelBufferUnlockBaseAddress(pix, [])
        guard didDraw else { return }
        var desc: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                    imageBuffer: pix, formatDescriptionOut: &desc) == noErr, let desc else { return }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 1),
                    presentationTimeStamp: CMTimebaseGetTime(clock), decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pix,
                    formatDescription: desc, sampleTiming: &timing, sampleBufferOut: &sb) == noErr, let sb else { return }
        layer.enqueue(sb)
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        guard pendingStart else { c.stopPictureInPicture(); return }
        pendingStart = false; active = true; status = "PiP включено"
    }
    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        startID += 1; pendingStart = false; active = false
        status = "iOS не запустила PiP"; releaseAudio()
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        startID += 1; pendingStart = false; active = false; paused = false
        status = "PiP закрыто"; releaseAudio()
    }
    func pictureInPictureController(_ c: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping @Sendable (Bool) -> Void) {
        completionHandler(true)
    }
    func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {
        paused = !playing
        if playing { render(lastLines) }
        c.invalidatePlaybackState()
    }
    func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { paused }
    func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }
    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping @Sendable () -> Void) { completionHandler() }
}
