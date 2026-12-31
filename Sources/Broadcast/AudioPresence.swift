import CoreMedia
import AudioToolbox
import Foundation

// A bounded, in-place RMS activity test, NOT speech recognition or a VU meter.
// Never retains the CMSampleBuffer or exposes sample values. -60 dBFS RMS is
// a deliberately simple diagnostic threshold, not proof that a person spoke.
enum AudioPresence {
    static func mark(_ sample: CMSampleBuffer) -> AudioMark {
        guard CMSampleBufferIsValid(sample), CMSampleBufferDataIsReady(sample),
              CMSampleBufferGetNumSamples(sample) > 0,
              let fmt = CMSampleBufferGetFormatDescription(sample),
              let d = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee,
              d.mFormatID == kAudioFormatLinearPCM, (1...8).contains(d.mChannelsPerFrame),
              d.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else { return .unknown }
        let isFloat = d.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let signed = d.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
        let bits = Int(d.mBitsPerChannel)
        guard (isFloat && bits == 32) || (!isFloat && signed && (bits == 16 || bits == 32)) else {
            return .unknown
        }
        let bytes = bits / 8
        let planar = d.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let channelsPerPlane = planar ? 1 : Int(d.mChannelsPerFrame)
        guard d.mBytesPerFrame == UInt32(channelsPerPlane * bytes) else { return .unknown }
        do {
            return try sample.withAudioBufferList { list, _ -> AudioMark in
                guard list.count == (planar ? Int(d.mChannelsPerFrame) : 1) else { return .unknown }
                var checked = 0
                var squares = 0.0
                for plane in list {
                    guard let raw = plane.mData, Int(plane.mNumberChannels) == channelsPerPlane else {
                        return .unknown
                    }
                    let frames = Int(plane.mDataByteSize) / (bytes * channelsPerPlane)
                    guard frames > 0 else { return .unknown }
                    let visits = min(frames, 128)
                    for j in 0..<visits {
                        let frame = j * (frames - 1) / max(1, visits - 1)
                        for ch in 0..<channelsPerPlane {
                            let pos = (frame * channelsPerPlane + ch) * bytes
                            let amp: Double
                            if bits == 16 {
                                amp = Double(raw.loadUnaligned(fromByteOffset: pos, as: Int16.self)) / 32768
                            } else if isFloat {
                                amp = Double(raw.loadUnaligned(fromByteOffset: pos, as: Float.self))
                            } else {
                                amp = Double(raw.loadUnaligned(fromByteOffset: pos, as: Int32.self)) / 2147483648
                            }
                            guard amp.isFinite else { return .unknown }
                            let level = min(1.0, abs(amp))
                            squares += level * level
                            checked += 1
                        }
                    }
                }
                guard checked > 0 else { return .unknown }
                return (squares / Double(checked) >= 0.000_001) ? .signal : .quiet
            }
        } catch { return .unknown }
    }
}
