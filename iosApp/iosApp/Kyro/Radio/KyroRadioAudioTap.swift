#if os(iOS) || KYRO_STANDALONE_TESTS
import AVFoundation
import MediaToolbox

// Build 155: runs `KyroRadioEQProcessor` on an Internet Radio AVPlayerItem
// through AVAudioMix + MTAudioProcessingTap, the mechanism Podcasts uses
// (Build 145). AVFoundation calls the tap on its own audio thread for
// progressive HTTP streams (MP3, AAC); HLS playlists are not tapped.

final class KyroRadioTapContext: @unchecked Sendable {
    let control: KyroRadioDSPControl
    fileprivate var processor: KyroRadioEQProcessor?
    fileprivate var channelPointers: [UnsafeMutablePointer<Float>] = []
    fileprivate var scratch: [UnsafeMutablePointer<Float>] = []
    fileprivate var interleaved = false
    fileprivate var supported = false
    fileprivate var maxFrames = 0
    /// AVFoundation prepared the tap with a format Kyro processes.
    fileprivate(set) var wasPrepared = false
    /// AVFoundation offered a format Kyro leaves untouched.
    fileprivate(set) var rejectedFormat = false

    init(control: KyroRadioDSPControl) { self.control = control }

    deinit { for pointer in scratch { pointer.deallocate() } }
}

enum KyroRadioAudioTap {
    static func audioMix(for track: AVAssetTrack, context: KyroRadioTapContext) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(context).toOpaque(),
            init: radioTapInit, finalize: radioTapFinalize, prepare: radioTapPrepare,
            unprepare: radioTapUnprepare, process: radioTapProcess)
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged<KyroRadioTapContext>.fromOpaque(callbacks.clientInfo!).release()
            return nil
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    /// HLS playlists cannot carry a tap.
    static func supports(_ url: URL, isHLS: Bool) -> Bool {
        !isHLS && !["m3u8", "m3u"].contains(url.pathExtension.lowercased())
    }
}

private let radioPlaceholder = UnsafeMutablePointer<Float>.allocate(capacity: 1)

private func radioContext(_ tap: MTAudioProcessingTap) -> KyroRadioTapContext {
    Unmanaged<KyroRadioTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
}

private let radioTapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
    storageOut.pointee = clientInfo
}

private let radioTapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<KyroRadioTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let radioTapPrepare: MTAudioProcessingTapPrepareCallback = { tap, maxFrames, format in
    let box = radioContext(tap)
    let description = format.pointee
    let isFloat = description.mFormatFlags & kAudioFormatFlagIsFloat != 0 && description.mBitsPerChannel == 32
    let channels = Int(description.mChannelsPerFrame)
    box.interleaved = description.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 && channels > 1
    box.supported = description.mFormatID == kAudioFormatLinearPCM && isFloat && (1...8).contains(channels)
    box.maxFrames = Int(maxFrames)
    box.rejectedFormat = !box.supported
    guard box.supported else { return }
    box.wasPrepared = true
    box.processor = KyroRadioEQProcessor(sampleRate: description.mSampleRate, channels: channels)
    for pointer in box.scratch { pointer.deallocate() }
    box.scratch = []
    if box.interleaved {
        box.scratch = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: Int(maxFrames)) }
        box.channelPointers = box.scratch
    } else {
        box.channelPointers = Array(repeating: radioPlaceholder, count: channels)
    }
}

private let radioTapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
    let box = radioContext(tap)
    box.processor = nil
    box.supported = false
}

private let radioTapProcess: MTAudioProcessingTapProcessCallback = { tap, frameCount, _, bufferList, framesOut, flagsOut in
    let status = MTAudioProcessingTapGetSourceAudio(tap, frameCount, bufferList, flagsOut, nil, framesOut)
    guard status == noErr else { return }
    let box = radioContext(tap)
    guard box.supported, let processor = box.processor else { return }
    let parameters = box.control.parametersForAudio()
    // Effects off: the source audio passes through untouched.
    guard parameters.isActive else {
        processor.process(box.channelPointers, frames: 0, parameters: parameters)
        box.control.didProcess(processor, active: false)
        return
    }
    let frames = min(Int(framesOut.pointee), box.maxFrames)
    guard frames > 0 else { return }
    let list = UnsafeMutableAudioBufferListPointer(bufferList)
    if box.interleaved {
        guard let data = list.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
        let channels = box.scratch.count
        for c in 0..<channels { for i in 0..<frames { box.scratch[c][i] = data[i * channels + c] } }
        processor.process(box.scratch, frames: frames, parameters: parameters)
        for c in 0..<channels { for i in 0..<frames { data[i * channels + c] = box.scratch[c][i] } }
    } else {
        let count = min(list.count, box.channelPointers.count)
        for c in 0..<count {
            guard let data = list[c].mData?.assumingMemoryBound(to: Float.self) else { return }
            box.channelPointers[c] = data
        }
        processor.process(box.channelPointers, frames: frames, parameters: parameters)
    }
    box.control.didProcess(processor, active: true)
}
#endif
