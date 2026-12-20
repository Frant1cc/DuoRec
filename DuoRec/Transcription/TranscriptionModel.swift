import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class TranscriptionModel: ObservableObject {
    enum Phase {
        case idle
        case preparing
        case transcribing
        case finished
        case failed
    }

    @Published var text = ""
    @Published var filter: TranscriptFilter = .all
    @Published private(set) var segments: [TranscriptSegment] = []
    @Published private(set) var usesSourceTimeline = false
    @Published private(set) var fileURL: URL?
    var fileName: String? { fileURL?.lastPathComponent }
    @Published private(set) var phase: Phase = .idle
    @Published var errorMessage: String?

    private var task: Task<Void, Never>?
    let models: WhisperModelStore
    private let engine: any WhisperRecognizing
    private var cancellation = WhisperCancellation()
    private var activeModel: WhisperModel?
    private var activeTrackIndex = 0
    @Published private(set) var progress: Double = 0
    @Published private(set) var runningModelName: String?
    @Published private(set) var savedModelName: String?
    @Published private(set) var loadedFromCache = false
    @Published private(set) var storeRevision = 0
    @Published private(set) var documentID = UUID()
    private let store: TranscriptStore
    private let sourceResolver: (URL) async throws -> URL?
    private let trackExtractor: (URL) async throws -> [AudioTrackExtractor.Track]

    init(models: WhisperModelStore? = nil,
         engine: (any WhisperRecognizing)? = nil,
         store: TranscriptStore = .shared,
         sourceResolver: @escaping (URL) async throws -> URL? = AudioTrackExtractor.transcriptionSourceURL,
         trackExtractor: @escaping (URL) async throws -> [AudioTrackExtractor.Track] = AudioTrackExtractor.transcriptionTracks) {
        self.models = models ?? WhisperModelStore()
        self.engine = engine ?? WhisperTranscriber()
        self.store = store
        self.sourceResolver = sourceResolver
        self.trackExtractor = trackExtractor
    }

    var isWorking: Bool { phase == .preparing || phase == .transcribing }
    var displayModelName: String? { runningModelName ?? savedModelName }

    func chooseFile(outputFolderURL: URL) {
        guard !isWorking else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "transcription.file_picker.title", bundle: InterfaceLanguage.bundle)
        panel.prompt = String(localized: "transcription.file_picker.choose", bundle: InterfaceLanguage.bundle)
        panel.allowedContentTypes = [.audio, .movie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK, let url = panel.url, !isWorking else { return }
        transcribe(url: url, outputFolderURL: outputFolderURL)
    }

    func cancel() {
        documentID = UUID()
        task?.cancel()
        task = nil
        cancellation.cancel()
        progress = 0
        runningModelName = nil
        savedModelName = nil
        loadedFromCache = false
        phase = .idle
        text = ""
        filter = .all
        segments = []
        usesSourceTimeline = false
        fileURL = nil
        errorMessage = nil
    }

    func hasCachedTranscript(for url: URL, expectedFileSize: Int64? = nil) -> Bool {
        _ = storeRevision
        return store.hasTranscript(for: url, expectedFileSize: expectedFileSize)
    }

    @discardableResult
    func openCachedTranscript(for url: URL, outputFolderURL: URL, expectedFileSize: Int64? = nil) -> Bool {
        guard !isWorking else { return false }
        let hasFileScope = url.startAccessingSecurityScopedResource()
        let isSavedRecording = url.deletingLastPathComponent().standardizedFileURL == outputFolderURL.standardizedFileURL
        let hasFolderScope = isSavedRecording && outputFolderURL.startAccessingSecurityScopedResource()
        defer {
            if hasFileScope { url.stopAccessingSecurityScopedResource() }
            if hasFolderScope { outputFolderURL.stopAccessingSecurityScopedResource() }
        }

        guard let stored = store.load(for: url, expectedFileSize: expectedFileSize) else {
            return false
        }
        cancel()
        documentID = UUID()
        fileURL = url
        usesSourceTimeline = stored.usesSourceTimeline
        segments = stored.segments
        text = stored.text
        savedModelName = stored.modelName
        loadedFromCache = true
        progress = 1
        phase = .finished
        return true
    }

    func persistEditedTextIfNeeded(outputFolderURL: URL) {
        guard !isWorking, phase == .finished, !usesSourceTimeline, let url = fileURL else { return }
        let hasFileScope = url.startAccessingSecurityScopedResource()
        let isSavedRecording = url.deletingLastPathComponent().standardizedFileURL == outputFolderURL.standardizedFileURL
        let hasFolderScope = isSavedRecording && outputFolderURL.startAccessingSecurityScopedResource()
        defer {
            if hasFileScope { url.stopAccessingSecurityScopedResource() }
            if hasFolderScope { outputFolderURL.stopAccessingSecurityScopedResource() }
        }
        guard let existing = store.load(for: url), existing.text != text else { return }
        try? store.save(existing.withUpdatedText(text), for: url)
    }

    func didRenameRecording(from previous: URL, to renamed: URL) {
        store.move(from: previous, to: renamed)
        if fileURL?.resolvingSymlinksInPath().standardizedFileURL == previous.resolvingSymlinksInPath().standardizedFileURL {
            fileURL = renamed
        }
        storeRevision += 1
    }

    func didTrashRecordings(_ urls: [URL]) {
        for url in urls {
            store.remove(for: url)
        }
        storeRevision += 1
    }

    @discardableResult
    func retranscribe(outputFolderURL: URL) -> Task<Void, Never>? {
        guard let fileURL, !isWorking else { return nil }
        return transcribe(url: fileURL, outputFolderURL: outputFolderURL)
    }

    @discardableResult
    func transcribe(url: URL, outputFolderURL: URL) -> Task<Void, Never>? {
        guard !isWorking else { return nil }
        cancel()
        let currentGeneration = UUID()
        documentID = currentGeneration
        fileURL = url
        phase = .preparing
        cancellation = WhisperCancellation()
        let runCancellation = cancellation
        activeModel = models.transcriptionModel
        runningModelName = activeModel?.rawValue

        let task = Task {
            defer { runCancellation.cancel() }
            let hasFileScope = url.startAccessingSecurityScopedResource()
            let isSavedRecording = url.deletingLastPathComponent().standardizedFileURL == outputFolderURL.standardizedFileURL
            let hasFolderScope = isSavedRecording && outputFolderURL.startAccessingSecurityScopedResource()
            defer {
                if hasFileScope { url.stopAccessingSecurityScopedResource() }
                if hasFolderScope { outputFolderURL.stopAccessingSecurityScopedResource() }
            }

            do {
                try requireCurrentGeneration(currentGeneration)
                if let dualTrackURL = try await sourceResolver(url) {
                    try requireCurrentGeneration(currentGeneration)
                    usesSourceTimeline = true
                    try await transcribeDualTrackFile(dualTrackURL, generation: currentGeneration)
                } else {
                    _ = try await transcribeAudioFile(
                        url, source: nil, timeOffset: 0, firstMediaTime: 0, generation: currentGeneration
                    )
                }
                guard documentID == currentGeneration, !Task.isCancelled else { return }
                progress = 1
                phase = .finished
                savedModelName = runningModelName
                loadedFromCache = false
                let hasSpeech = usesSourceTimeline ? !segments.isEmpty : !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if !hasSpeech {
                    errorMessage = String(localized: "transcription.error.no_speech", bundle: InterfaceLanguage.bundle)
                } else if let fileSize = TranscriptStore.fileSize(at: url) {
                    let stored = StoredTranscript(
                        modelName: runningModelName,
                        fileName: url.lastPathComponent,
                        fileSize: fileSize,
                        usesSourceTimeline: usesSourceTimeline,
                        segments: segments,
                        text: text
                    )
                    if (try? store.save(stored, for: url)) != nil {
                        storeRevision += 1
                    }
                }
            } catch {
                guard documentID == currentGeneration, !Task.isCancelled else { return }
                phase = .failed
                errorMessage = error.localizedDescription
            }

            guard documentID == currentGeneration else { return }
            self.task = nil
        }
        self.task = task
        return task
    }

    private func transcribeDualTrackFile(_ url: URL, generation currentGeneration: UUID) async throws {
        try requireCurrentGeneration(currentGeneration)
        let tracks = try await trackExtractor(url)
        try requireCurrentGeneration(currentGeneration)
        guard !tracks.isEmpty else { throw WhisperError.unreadableAudio }
        let totalDuration = tracks.reduce(0) { $0 + $1.duration }
        guard totalDuration.isFinite, totalDuration > 0,
              tracks.allSatisfy({ $0.duration.isFinite && $0.duration > 0 }) else {
            throw WhisperError.unreadableAudio
        }
        guard let activeModel, models.installed.contains(activeModel) else { throw WhisperError.modelMissing }
        let modelURL = models.modelURL(for: activeModel)

        var progressRanges: [(start: Double, weight: Double)] = []
        progressRanges.reserveCapacity(tracks.count)
        var completedDuration = 0.0
        for track in tracks {
            progressRanges.append((start: completedDuration / totalDuration, weight: track.duration / totalDuration))
            completedDuration += track.duration
        }
        let ranges = progressRanges
        let inputs = tracks.map { WhisperAudioInput(url: $0.url, trackID: $0.trackID) }

        activeTrackIndex = 0
        phase = .transcribing
        _ = try await engine.transcribe(
            inputs: inputs,
            modelURL: modelURL,
            cancellation: cancellation,
            progress: { [weak self] trackIndex, value in
                Task { @MainActor [weak self] in
                    guard let self, self.documentID == currentGeneration,
                          self.activeTrackIndex == trackIndex, self.isWorking else { return }
                    guard value.isFinite, ranges.indices.contains(trackIndex) else { return }
                    let range = ranges[trackIndex]
                    let combined = range.start + range.weight * max(0, min(1, value))
                    self.progress = max(self.progress, min(1, combined))
                }
            },
            onTrackComplete: { @MainActor [weak self] trackIndex, pieces in
                guard let self, self.documentID == currentGeneration,
                      tracks.indices.contains(trackIndex), ranges.indices.contains(trackIndex) else { return }
                let track = tracks[trackIndex]
                let collected = pieces.map { piece in
                    let start = max(track.firstMediaTime, piece.start + track.startTime)
                    return TranscriptSegment(
                        source: track.source,
                        startTime: start,
                        endTime: max(start, piece.end + track.startTime),
                        text: piece.text
                    )
                }
                self.segments.append(contentsOf: collected)
                self.segments.sort { $0.startTime < $1.startTime }
                let range = ranges[trackIndex]
                self.progress = max(self.progress, min(1, range.start + range.weight))
                self.activeTrackIndex = trackIndex + 1
            }
        )
        try requireCurrentGeneration(currentGeneration)
    }

    private func transcribeAudioFile(
        _ url: URL,
        source: AudioSource?,
        timeOffset: TimeInterval,
        firstMediaTime: TimeInterval,
        generation currentGeneration: UUID,
        progressStart: Double = 0,
        progressWeight: Double = 1
    ) async throws -> [TranscriptSegment] {
        try requireCurrentGeneration(currentGeneration)
        guard let activeModel, models.installed.contains(activeModel) else { throw WhisperError.modelMissing }
        let modelURL = models.modelURL(for: activeModel)
        activeTrackIndex = 0
        phase = .transcribing
        progress = max(progress, progressStart)
        let pieces = try await engine.transcribe(
            url: url, modelURL: modelURL, cancellation: cancellation
        ) { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.documentID == currentGeneration, self.isWorking else { return }
                guard value.isFinite else { return }
                let combined = progressStart + progressWeight * max(0, min(1, value))
                self.progress = max(self.progress, min(1, combined))
            }
        }
        try requireCurrentGeneration(currentGeneration)
        let collected = pieces.map { piece in
            let start = max(firstMediaTime, piece.start + timeOffset)
            return TranscriptSegment(source: source, startTime: start,
                                     endTime: max(start, piece.end + timeOffset), text: piece.text)
        }
        if source != nil {
            segments.append(contentsOf: collected)
            segments.sort { $0.startTime < $1.startTime }
        } else {
            segments = collected
            text = collected.map(\.text).joined()
        }
        progress = max(progress, min(1, progressStart + progressWeight))
        return collected
    }

    private func requireCurrentGeneration(_ expected: UUID) throws {
        try Task.checkCancellation()
        guard documentID == expected else { throw CancellationError() }
    }
}
