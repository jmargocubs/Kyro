#if os(iOS) || KYRO_PODCAST_HOST_TESTS
import AVFoundation
import MediaToolbox

// Build 145: attaches PodcastAudioProcessor to an AVPlayerItem through
// AVAudioMix + MTAudioProcessingTap. AVFoundation runs the tap on its audio
// thread for file and progressive HTTP sources (MP3, AAC, M4A, WAV...). HLS
// playlists are not tapped, so their audio plays unprocessed.

/// Shared between the main thread (parameters) and the audio thread (meter).
/// Fields are single machine words; a torn read is impossible on arm64.
final class PodcastAudioTapContext: @unchecked Sendable {
    var parameters = PodcastAudioParameters()
    private(set) var meter = PodcastAudioMeter()
    fileprivate var processor: PodcastAudioProcessor?
    fileprivate var channelPointers: [UnsafeMutablePointer<Float>] = []
    fileprivate var interleavedScratch: [UnsafeMutablePointer<Float>] = []
    fileprivate var interleaved = false
    fileprivate var supported = false
    fileprivate var maxFrames = 0
    /// True while AVFoundation has the tap prepared with a format Kyro processes.
    var isProcessing: Bool { supported }
    /// True once it was ever prepared that way (diagnostics and checks).
    fileprivate(set) var wasPrepared = false
    /// True when AVFoundation offered a format Kyro leaves untouched.
    fileprivate(set) var rejectedFormat = false
    /// Uptime of the last processed block, written by the audio thread.
    private(set) var lastProcessed: UInt64 = 0

    /// Whether audio ran through the processor in the last `seconds`.
    func processed(within seconds: Double) -> Bool {
        let last = lastProcessed, now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        return last > 0 && Double(now &- min(last, now)) <= seconds * 1_000_000_000
    }

    fileprivate func publish(_ value: PodcastAudioMeter) {
        meter = value
        lastProcessed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    deinit {
        for pointer in interleavedScratch { pointer.deallocate() }
    }
}

enum PodcastAudioTap {
    /// An audio mix that runs the processor on `track`, or nil when the tap
    /// cannot be created.
    static func audioMix(for track: AVAssetTrack, context: PodcastAudioTapContext) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(context).toOpaque(),
            init: tapInit, finalize: tapFinalize, prepare: tapPrepare, unprepare: tapUnprepare, process: tapProcess)
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged<PodcastAudioTapContext>.fromOpaque(callbacks.clientInfo!).release()
            return nil
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    /// Whether an address can carry a tap (HLS playlists cannot).
    static func supports(_ url: URL) -> Bool {
        !["m3u8", "m3u"].contains(url.pathExtension.lowercased())
    }
}

private let placeholderChannel = UnsafeMutablePointer<Float>.allocate(capacity: 1)

private func context(_ tap: MTAudioProcessingTap) -> PodcastAudioTapContext {
    Unmanaged<PodcastAudioTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
}

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
    storageOut.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<PodcastAudioTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, maxFrames, format in
    let box = context(tap)
    let description = format.pointee
    let isFloat = description.mFormatFlags & kAudioFormatFlagIsFloat != 0 && description.mBitsPerChannel == 32
    let channels = Int(description.mChannelsPerFrame)
    box.interleaved = description.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 && channels > 1
    box.supported = description.mFormatID == kAudioFormatLinearPCM && isFloat && (1...8).contains(channels)
    box.maxFrames = Int(maxFrames)
    box.rejectedFormat = !box.supported
    guard box.supported else { return }
    box.wasPrepared = true
    box.processor = PodcastAudioProcessor(sampleRate: description.mSampleRate, channels: channels)
    box.channelPointers = []
    if box.interleaved {
        // De-interleave into preallocated scratch buffers (allocated here, not per callback).
        box.interleavedScratch = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: Int(maxFrames)) }
        box.channelPointers = box.interleavedScratch
    } else {
        // Placeholders; each callback points them at AVFoundation's own buffers.
        box.channelPointers = Array(repeating: placeholderChannel, count: channels)
    }
}

private let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
    let box = context(tap)
    box.processor = nil
    box.supported = false
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frameCount, _, bufferList, framesOut, flagsOut in
    let status = MTAudioProcessingTapGetSourceAudio(tap, frameCount, bufferList, flagsOut, nil, framesOut)
    guard status == noErr else { return }
    let box = context(tap)
    guard box.supported, let processor = box.processor else { return }
    let frames = min(Int(framesOut.pointee), box.maxFrames)
    guard frames > 0 else { return }
    let list = UnsafeMutableAudioBufferListPointer(bufferList)
    if box.interleaved {
        guard let data = list.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
        let channels = box.interleavedScratch.count
        for c in 0..<channels { for i in 0..<frames { box.interleavedScratch[c][i] = data[i * channels + c] } }
        processor.process(box.interleavedScratch, frames: frames, parameters: box.parameters)
        for c in 0..<channels { for i in 0..<frames { data[i * channels + c] = box.interleavedScratch[c][i] } }
    } else {
        let count = min(list.count, box.channelPointers.count)
        for c in 0..<count {
            guard let data = list[c].mData?.assumingMemoryBound(to: Float.self) else { return }
            box.channelPointers[c] = data
        }
        processor.process(box.channelPointers, frames: frames, parameters: box.parameters)
    }
    box.publish(processor.meter)
}
#endif
