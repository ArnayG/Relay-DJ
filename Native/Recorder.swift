import AppKit
import AVFoundation
import AudioToolbox
import UniformTypeIdentifiers
import Synchronization
import os

/// Master bus only. Preview audio belongs to the separate audition engine.
final class Recorder {
    private var writer: MasterWAV?
    private var mixer: AVAudioMixerNode?
    private var check: Timer?
    private var configuration: NSObjectProtocol?
    private var filename = ""
    private var lastStatus = "Ready to record"
    var recording: Bool { writer != nil }
    var status: String {
        guard let writer else { return lastStatus }
        let elapsed = Int(Double(writer.frames.load(ordering: .relaxed)) / writer.sampleRate)
        return String(format: "REC %02d:%02d:%02d", elapsed/3600, elapsed/60%60, elapsed%60)
    }

    func toggle(_ engine: AVAudioEngine) throws {
        if recording { stop(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.canCreateDirectories = true
        panel.title = "Record master mix"
        panel.prompt = "Record"
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        panel.nameFieldStringValue = "DJ Mix " + formatter.string(from: Date()) + ".wav"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let node = engine.mainMixerNode
        if !engine.isRunning { try engine.start() }
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount == 2, format.sampleRate > 0 else {
            throw NSError(domain: "Recorder", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Choose a stereo master output before recording."
            ])
        }
        let sink = try MasterWAV(url: url, format: format)
        filename = url.lastPathComponent
        writer = sink
        mixer = node
        node.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
            sink.enqueue(buffer)
        }
        configuration = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self, weak sink] _ in
            if let self, let sink, self.writer === sink {
                self.finish(reason: "Audio output changed")
            }
        }
        // Never present UI or queue a closure per audio buffer.
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, let w = self.writer else { return }
            if w.failure.load(ordering: .relaxed) != noErr { self.stop() }
            else if w.atLimit.load(ordering: .relaxed) { self.finish(reason: "WAV size limit reached") }
        }
        check = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() { finish(reason: nil) }

    private func finish(reason: String?) {
        guard let sink = writer else { return }
        check?.invalidate()
        check = nil
        if let configuration { NotificationCenter.default.removeObserver(configuration) }
        configuration = nil
        mixer?.removeTap(onBus: 0)
        mixer = nil
        writer = nil
        let error = sink.close()
        if error != noErr { lastStatus = "Recording interrupted (\(error)) • check \(filename)" }
        else if let reason { lastStatus = reason + " • " + filename }
        else { lastStatus = "Saved " + filename }
    }
    deinit { stop() }
}

final class MasterWAV: @unchecked Sendable {
    let frames = Atomic<Int>(0)
    let failure = Atomic<OSStatus>(noErr)
    let atLimit = Atomic<Bool>(false)
    let sampleRate: Double
    private let file: OSAllocatedUnfairLock<ExtAudioFileRef?>

    init(url: URL, format: AVAudioFormat) throws {
        sampleRate = format.sampleRate
        var wav = AudioStreamBasicDescription(
            mSampleRate: format.sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 6, mFramesPerPacket: 1, mBytesPerFrame: 6,
            mChannelsPerFrame: 2, mBitsPerChannel: 24, mReserved: 0)
        var handle: ExtAudioFileRef?
        let created = ExtAudioFileCreateWithURL(url as CFURL, kAudioFileWAVEType,
            &wav, nil, AudioFileFlags.eraseFile.rawValue, &handle)
        guard created == noErr, let handle else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(created))
        }
        let configured = ExtAudioFileSetProperty(handle, kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size), format.streamDescription)
        // Core Audio preallocates its bounded asynchronous ring here, off the tap.
        let primed = configured == noErr ? ExtAudioFileWriteAsync(handle, 0, nil) : configured
        guard primed == noErr else {
            ExtAudioFileDispose(handle)
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(primed))
        }
        file = OSAllocatedUnfairLock(uncheckedState: handle)
    }

    func enqueue(_ buffer: AVAudioPCMBuffer) {
        // Only close() can own this gate concurrently. The callback never waits.
        file.withLockIfAvailableUnchecked { slot in
            guard let slot, failure.load(ordering: .relaxed) == noErr else { return }
            let next = frames.load(ordering: .relaxed) + Int(buffer.frameLength)
            // Reserve space for headers in the 32-bit RIFF size field.
            guard next <= 0xffff0000 / 6 else { atLimit.store(true, ordering: .relaxed); return }
            let result = ExtAudioFileWriteAsync(slot, buffer.frameLength, buffer.audioBufferList)
            if result == noErr { frames.store(next, ordering: .relaxed) }
            else { failure.store(result, ordering: .relaxed) }
        }
    }

    func close() -> OSStatus {
        let handle = file.withLockUnchecked { slot in
            defer { slot = nil }
            return slot
        }
        let flushed = handle.map { ExtAudioFileDispose($0) } ?? noErr
        return flushed == noErr ? failure.load(ordering: .relaxed) : flushed
    }
    deinit { _ = close() }
}
