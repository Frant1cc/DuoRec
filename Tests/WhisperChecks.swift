import AVFoundation
import CoreMedia
import Foundation

private actor RecognitionProbe: WhisperRecognizing {
    struct Call: Sendable {
        let modelURL: URL
        let cancellation: WhisperCancellation
        let progress: @Sendable (Double) -> Void
    }
    nonisolated let arrivals: AsyncStream<Call>
    private let signal: AsyncStream<Call>.Continuation
    private var pending: [CheckedContinuation<[WhisperPiece], Error>] = []

    init() { (arrivals, signal) = AsyncStream.makeStream() }

    func transcribe(url: URL, modelURL: URL,
                    cancellation: WhisperCancellation,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> [WhisperPiece] {
        try await withCheckedThrowingContinuation { continuation in
            pending.append(continuation)
            signal.yield(Call(modelURL: modelURL, cancellation: cancellation, progress: progress))
        }
    }

    func complete(_ pieces: [WhisperPiece]) { pending.removeFirst().resume(returning: pieces) }
}

private actor BatchRecognitionProbe: WhisperRecognizing {
    private(set) var batchCalls: [[WhisperAudioInput]] = []

    func transcribe(url: URL, modelURL: URL,
                    cancellation: WhisperCancellation,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> [WhisperPiece] {
        fatalError("Dual-track transcription must use the batched API to reuse the loaded model")
    }

    func transcribe(inputs: [WhisperAudioInput], modelURL: URL,
                    cancellation: WhisperCancellation,
                    progress: @escaping @Sendable (Int, Double) -> Void,
                    onTrackComplete: @escaping @Sendable (Int, [WhisperPiece]) async -> Void) async throws -> [[WhisperPiece]] {
        batchCalls.append(inputs)
        var results: [[WhisperPiece]] = []
        for (index, _) in inputs.enumerated() {
            progress(index, 1)
            let pieces = [WhisperPiece(start: Double(index), end: Double(index) + 0.5, text: "track-\(index)")]
            results.append(pieces)
            await onTrackComplete(index, pieces)
        }
        return results
    }
}

@main
struct WhisperChecks {
    @MainActor
    static func main() async throws {
        try checkLanguageDetectionChunks()
        checkSimplifiedChinese()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DuoRec-WhisperChecks-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "DuoRec-WhisperChecks-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for oldLanguage in ["en", "zh", "auto"] {
            defaults.set(oldLanguage, forKey: "whisper.language")
            _ = WhisperModelStore(directory: root, defaults: defaults)
            precondition(defaults.string(forKey: "whisper.language") == nil,
                         "An old forced-language preference survived migration")
        }
        let store = WhisperModelStore(directory: root, defaults: defaults)
        precondition(store.selectedModel == .largeV3Turbo)

        // Incomplete/HTML error responses must never become installed models.
        let invalid = root.appendingPathComponent("invalid.bin")
        try Data("<html>download error</html>".utf8).write(to: invalid)
        let importing = store.importModel(.small, from: invalid)!
        precondition(store.isTransferring)
        precondition(store.importModel(.medium, from: invalid) == nil)
        await importing.value
        precondition(!store.isTransferring && store.installed.isEmpty && store.errorMessage != nil)
        precondition(!FileManager.default.fileExists(atPath: store.modelURL(for: .small).path))
        let remainingFiles = try FileManager.default.contentsOfDirectory(atPath: root.path)
        precondition(remainingFiles.allSatisfy { !$0.hasSuffix(".importing") })

        let partial = store.partialURL(for: .medium)
        try Data(repeating: 0x42, count: 2048).write(to: partial)
        let resumedStore = WhisperModelStore(directory: root, defaults: defaults)
        precondition(resumedStore.pausedDownloads[.medium] == 2048,
                     "App restart did not recover the paused download")
        resumedStore.discardPartial(.medium)
        precondition(resumedStore.pausedDownloads[.medium] == nil)
        precondition(!FileManager.default.fileExists(atPath: partial.path))

        // Sparse stand-ins exercise cache/readiness policy without downloading weights.
        let url = store.modelURL(for: .small)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(WhisperModel.small.byteCount))
        try file.close()
        store.select(.small)
        store.refreshInstalled()
        precondition(!store.isReady, "An unverified model was accepted")
        precondition(store.installedModels.isEmpty && store.transcriptionModel == nil)
        try WhisperModel.small.sha256.write(to: url.appendingPathExtension("verified"), atomically: true, encoding: .utf8)
        store.refreshInstalled()
        precondition(store.isReady)
        let restored = WhisperModelStore(directory: root, defaults: defaults)
        precondition(restored.selectedModel == .small && restored.isReady && restored.transcriptionModel == .small)
        store.select(.medium)
        precondition(store.installedModels == [.small] && store.transcriptionModel == .small && !store.isReady,
                     "Selecting an unavailable model for import must leave an installed model usable for transcription")

        let probe = RecognitionProbe()
        var arrivals = probe.arrivals.makeAsyncIterator()
        let model = TranscriptionModel(models: store, engine: probe, sourceResolver: { _ in nil })
        let audio = root.appendingPathComponent("recording.mp4")
        let first = model.transcribe(url: audio, outputFolderURL: root)!
        let firstCall = await arrivals.next()!
        precondition(firstCall.modelURL == url)
        precondition(model.isWorking && model.runningModelName == "small")
        model.cancel()
        precondition(firstCall.cancellation.isCancelled)
        let second = model.transcribe(url: audio, outputFolderURL: root)!
        _ = await arrivals.next()!
        firstCall.progress(0.95)
        await probe.complete([WhisperPiece(start: 0, end: 1, text: "stale result")])
        await first.value
        precondition(model.isWorking && model.text.isEmpty && model.progress == 0)
        await probe.complete([WhisperPiece(start: 0, end: 1, text: "你好。"),
                              WhisperPiece(start: 1, end: 2, text: " Hello."),
                              WhisperPiece(start: 2, end: 3, text: "こんにちは。")])
        await second.value
        precondition(model.phase == .finished && model.text == "你好。 Hello.こんにちは。" && model.progress == 1)
        precondition(!model.isWorking)

        // Unequal track lengths expose accidental per-track resets/equal weighting.
        let dualProbe = RecognitionProbe()
        var dualArrivals = dualProbe.arrivals.makeAsyncIterator()
        let dual = TranscriptionModel(models: store, engine: dualProbe,
                                      sourceResolver: { $0 }, trackExtractor: { _ in
            [.init(source: .system, url: audio, trackID: 2, startTime: 0, firstMediaTime: 0, duration: 20),
             .init(source: .microphone, url: audio, trackID: 3, startTime: 10, firstMediaTime: 10, duration: 60)]
        })
        let dualTask = dual.transcribe(url: audio, outputFolderURL: root)!
        let systemCall = await dualArrivals.next()!
        systemCall.progress(0.5)
        try await Task.sleep(for: .milliseconds(20))
        precondition(dual.progress == 0.125)
        await dualProbe.complete([WhisperPiece(start: 0, end: 1, text: "你好")])
        let micCall = await dualArrivals.next()!
        precondition(dual.progress == 0.25, "Progress reset when the second track started")
        systemCall.progress(1)
        micCall.progress(0.5)
        try await Task.sleep(for: .milliseconds(20))
        precondition(dual.progress == 0.625)
        micCall.progress(0.1)
        micCall.progress(.nan)
        try await Task.sleep(for: .milliseconds(20))
        precondition(dual.progress == 0.625, "Late/invalid callbacks regressed progress")
        await dualProbe.complete([]) // A silent second track must still finish the job.
        await dualTask.value
        precondition(dual.progress == 1 && dual.phase == .finished && dual.segments.count == 1)

        // Verify dual-track transcription dispatches one batched call with trackIDs so the model loads once.
        let batchProbe = BatchRecognitionProbe()
        let batched = TranscriptionModel(models: store, engine: batchProbe,
                                         sourceResolver: { $0 }, trackExtractor: { _ in
            [.init(source: .system, url: audio, trackID: 2, startTime: 0, firstMediaTime: 0, duration: 20),
             .init(source: .microphone, url: audio, trackID: 3, startTime: 5, firstMediaTime: 5, duration: 20)]
        })
        await batched.transcribe(url: audio, outputFolderURL: root)!.value
        let calls = await batchProbe.batchCalls
        precondition(calls.count == 1 && calls[0].map(\.trackID) == [2, 3],
                     "Dual-track transcription did not reuse one batched inference call with track IDs")
        precondition(batched.phase == .finished && batched.segments.count == 2)
        print("PASS: duration-weighted total progress, track transition, stale callbacks, batched trackID reuse and silent-track completion")

        store.remove(.small)
        precondition(!store.isReady)
        let missing = model.transcribe(url: audio, outputFolderURL: root)!
        await missing.value
        precondition(model.phase == .failed && model.errorMessage != nil)

        // A failed checksum must retain a completed download for diagnostics
        // and re-verification, rather than forcing a gigabyte-sized re-download.
        let failedDownload = store.partialURL(for: .small)
        FileManager.default.createFile(atPath: failedDownload.path, contents: nil)
        let incomplete = try FileHandle(forWritingTo: failedDownload)
        try incomplete.truncate(atOffset: UInt64(WhisperModel.small.byteCount))
        try incomplete.close()
        await store.download(.small)!.value // Full-size sparse fixture; no network.
        precondition(store.errorMessage != nil && !store.isReady)
        precondition(WhisperDownloader.savedBytes(at: failedDownload) == WhisperModel.small.byteCount)
        precondition(store.pausedDownloads[.small] == WhisperModel.small.byteCount)
        store.discardPartial(.small)
        try await checkDirectTrackDecoding(in: root)
        print("PASS: Whisper cache verification, import failure cleanup, preferences, missing model, inference cancellation and stale-result isolation")
    }

    static func checkDirectTrackDecoding(in root: URL) async throws {
        func toneBuffer(index: Int, channels: Int, frequency: Double) -> CMSampleBuffer {
            let frames = 480
            var asbd = AudioStreamBasicDescription(
                mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: UInt32(channels * 4), mFramesPerPacket: 1,
                mBytesPerFrame: UInt32(channels * 4), mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 32, mReserved: 0
            )
            var format: CMAudioFormatDescription?
            precondition(CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format
            ) == noErr)
            let values = (0..<(frames * channels)).map { i in
                Float(sin(Double(index * frames + i / channels) * 2 * .pi * frequency / 48_000)) * 0.1
            }
            var block: CMBlockBuffer?
            precondition(CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: values.count * 4,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                dataLength: values.count * 4, flags: 0, blockBufferOut: &block
            ) == noErr)
            values.withUnsafeBytes { bytes in
                precondition(CMBlockBufferReplaceDataBytes(
                    with: bytes.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes.count
                ) == noErr)
            }
            var buffer: CMSampleBuffer?
            precondition(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault, dataBuffer: block!, formatDescription: format!,
                sampleCount: frames, presentationTimeStamp: CMTime(value: Int64(index * frames), timescale: 48_000),
                packetDescriptions: nil, sampleBufferOut: &buffer
            ) == noErr)
            return buffer!
        }

        let raw = root.appendingPathComponent("direct-raw.mov")
        let mp4 = root.appendingPathComponent("direct.mp4")
        let writer = try DualTrackAudioWriter(outputURL: raw)
        for index in 0..<120 {
            try writer.append(toneBuffer(index: index, channels: 2, frequency: 440), source: .system)
            if index >= 40 {
                try writer.append(toneBuffer(index: index, channels: 1, frequency: 880), source: .microphone)
            }
        }
        _ = try await writer.finish()
        try await AudioRecordingFile.save(raw, to: mp4)

        let tracks = try await AudioTrackExtractor.transcriptionTracks(in: mp4)
        precondition(tracks.count == 2 && tracks.map(\.source) == [.system, .microphone])
        precondition(tracks.allSatisfy { $0.url == mp4 && $0.trackID != nil })

        for (index, track) in tracks.enumerated() {
            let pcmURL = root.appendingPathComponent("direct-track-\(index).pcm")
            try await WhisperTranscriber.decodeAudio(mp4, trackID: track.trackID, to: pcmURL, cancellation: WhisperCancellation())
            let data = try Data(contentsOf: pcmURL)
            let count = data.count / MemoryLayout<Float>.size
            let expectedMinSamples = Int((track.duration - 0.15) * Double(WhisperAudioChunks.sampleRate))
            precondition(count >= expectedMinSamples, "Decoded PCM shorter than expected track duration")
            var sine = [0.0, 0.0]
            var cosine = [0.0, 0.0]
            data.withUnsafeBytes { rawBytes in
                let samples = rawBytes.bindMemory(to: Float.self)
                for frame in 0..<count {
                    let sample = Double(samples[frame])
                    for (freqIndex, frequency) in [440.0, 880.0].enumerated() {
                        let phase = Double(frame) * 2 * .pi * frequency / Double(WhisperAudioChunks.sampleRate)
                        sine[freqIndex] += sample * sin(phase)
                        cosine[freqIndex] += sample * cos(phase)
                    }
                }
            }
            let amplitudes = (0..<2).map { 2 * hypot(sine[$0], cosine[$0]) / Double(count) }
            precondition(amplitudes[index] > 0.03 && amplitudes[1 - index] < 0.005,
                         "Direct trackID decoding leaked audio across tracks")
        }

        // Silent dual-track batch must complete without loading a model at all.
        let silentRaw = root.appendingPathComponent("silent-raw.mov")
        let silentMP4 = root.appendingPathComponent("silent.mp4")
        let silentWriter = try DualTrackAudioWriter(outputURL: silentRaw)
        for index in 0..<60 {
            try silentWriter.append(toneBuffer(index: index, channels: 2, frequency: 0), source: .system)
            try silentWriter.append(toneBuffer(index: index, channels: 1, frequency: 0), source: .microphone)
        }
        _ = try await silentWriter.finish()
        try await AudioRecordingFile.save(silentRaw, to: silentMP4)
        let silentTracks = try await AudioTrackExtractor.transcriptionTracks(in: silentMP4)
        let silentInputs = silentTracks.map { WhisperAudioInput(url: $0.url, trackID: $0.trackID) }
        let silentResults = try await WhisperTranscriber().transcribe(
            inputs: silentInputs,
            modelURL: root.appendingPathComponent("nonexistent-model.bin"),
            cancellation: WhisperCancellation(),
            progress: { _, _ in },
            onTrackComplete: { _, _ in }
        )
        precondition(silentResults.count == 2 && silentResults.allSatisfy(\.isEmpty))
        print("PASS: direct trackID PCM decoding isolates sources, respects late-starting tracks and skips model loading on silent dual tracks")
    }

    static func checkSimplifiedChinese() {
        let traditional = "明天上午9點開會，請準備會議材料與工作計畫。API v2.0 / Hello!"
        let simplified = "明天上午9点开会，请准备会议材料与工作计划。API v2.0 / Hello!"
        for language in ["zh", "yue"] {
            precondition(WhisperTranscriptText.normalized(traditional, languageCode: language) == simplified)
            precondition(WhisperTranscriptText.normalized(simplified, languageCode: language) == simplified)
            precondition(WhisperTranscriptText.normalized("", languageCode: language).isEmpty)
        }
        let japanese = "明日の会議資料を準備します。東京で開発について話します。"
        precondition(WhisperTranscriptText.normalized(japanese, languageCode: "ja") == japanese,
                     "Chinese script normalization changed Japanese kanji")
        for language in ["en", "fr", "ko", ""] {
            let original = "Hello! Café — API v2.0\n\(japanese)"
            precondition(WhisperTranscriptText.normalized(original, languageCode: language) == original)
        }
        print("PASS: Chinese and Cantonese use Simplified Chinese; mixed English, punctuation and Japanese are preserved")
    }

    static func checkLanguageDetectionChunks() throws {
        let params = WhisperTranscriber.transcriptionParameters()
        precondition(params.language == nil && !params.translate && !params.detect_language && params.no_context,
                     "Transcription must auto-detect and preserve the spoken language without context from previous chunks")
        let rate = WhisperAudioChunks.sampleRate
        let cancellation = WhisperCancellation()
        let speech = [Float](repeating: 0.1, count: 5 * rate)
        let pause = [Float](repeating: 0, count: rate * 12 / 10)
        let bilingual = speech + pause + speech
        try bilingual.withUnsafeBufferPointer { samples in
            let first = try WhisperAudioChunks.next(in: samples, from: 0, cancellation: cancellation)!
            precondition(first.upperBound > 5 * rate && first.upperBound < 6 * rate,
                         "A language switch after a pause must get a fresh detection window")
            let second = try WhisperAudioChunks.next(in: samples, from: first.upperBound, cancellation: cancellation)!
            precondition(second.lowerBound > first.upperBound, "Long pauses should be skipped")
            precondition(second.upperBound == samples.count)
        }
        for audio in [[Float](repeating: 0.1, count: 71 * rate + 7),
                      [Float](repeating: 0.0008, count: 31 * rate),
                      [Float](repeating: 0.01, count: 77)] {
            try audio.withUnsafeBufferPointer { samples in
                var end = 0
                while end < samples.count {
                    let range = try WhisperAudioChunks.next(in: samples, from: end, cancellation: cancellation)!
                    precondition(range.lowerBound == end && range.count > 0)
                    precondition(range.count <= WhisperAudioChunks.maximumSamples)
                    end = range.upperBound
                }
                precondition(end == samples.count, "Chunking lost audio or overlapped it")
            }
        }
        for audio in [[Float](repeating: 0, count: 65 * rate),
                      [Float](repeating: 0.00001, count: 10 * rate), []] {
            try audio.withUnsafeBufferPointer {
                let range = try WhisperAudioChunks.next(in: $0, from: 0, cancellation: cancellation)
                precondition(range == nil, "Silence should never be sent to inference")
            }
        }
        var intermittent = [Float](repeating: 0, count: 60 * rate)
        for index in intermittent.indices where index % (5 * rate) < 4 * rate {
            intermittent[index] = 0.1
        }
        try intermittent.withUnsafeBufferPointer { samples in
            var cursor = 0
            var ranges: [Range<Int>] = []
            while let range = try WhisperAudioChunks.next(in: samples, from: cursor, cancellation: cancellation) {
                precondition(range.count <= WhisperAudioChunks.maximumSamples)
                precondition(samples[cursor..<range.lowerBound].allSatisfy { $0 == 0 })
                ranges.append(range)
                cursor = range.upperBound
            }
            precondition(samples[cursor...].allSatisfy { $0 == 0 })
            precondition(ranges.count == 4, "Short pauses created too many inference windows")
            print("PASS: 60 s with 4 s speech / 1 s pauses needs \(ranges.count) calls (previously 13)")
        }
        // Isolated short/quiet speech retains padding and its original timeline.
        let padded = [Float](repeating: 0, count: 10 * rate) +
            [Float](repeating: 0.0008, count: rate / 5) +
            [Float](repeating: 0, count: 10 * rate)
        try padded.withUnsafeBufferPointer { samples in
            let range = try WhisperAudioChunks.next(in: samples, from: 0, cancellation: cancellation)!
            precondition(range.lowerBound == 10 * rate - rate / 5)
            precondition(range.upperBound == 10 * rate + 2 * rate / 5)
            let tail = try WhisperAudioChunks.next(in: samples, from: range.upperBound, cancellation: cancellation)
            precondition(tail == nil)
        }
        cancellation.cancel()
        do {
            _ = try speech.withUnsafeBufferPointer {
                try WhisperAudioChunks.next(in: $0, from: 0, cancellation: cancellation)
            }
            preconditionFailure("Chunk planning ignored cancellation")
        } catch is CancellationError { }
        print("PASS: original-language parameters, silence skipping, quiet speech, padding, bounded chunks and cancellation")
    }
}
