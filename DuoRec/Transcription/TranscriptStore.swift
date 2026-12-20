import CryptoKit
import Foundation

nonisolated struct StoredTranscript: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    let savedAt: Date
    let modelName: String?
    let fileName: String
    let fileSize: Int64
    let usesSourceTimeline: Bool
    let segments: [TranscriptSegment]
    let text: String

    init(
        version: Int = Self.currentVersion,
        savedAt: Date = Date(),
        modelName: String?,
        fileName: String,
        fileSize: Int64,
        usesSourceTimeline: Bool,
        segments: [TranscriptSegment],
        text: String
    ) {
        self.version = version
        self.savedAt = savedAt
        self.modelName = modelName
        self.fileName = fileName
        self.fileSize = fileSize
        self.usesSourceTimeline = usesSourceTimeline
        self.segments = segments
        self.text = text
    }

    func renamed(to newFileName: String) -> StoredTranscript {
        StoredTranscript(
            version: version,
            savedAt: savedAt,
            modelName: modelName,
            fileName: newFileName,
            fileSize: fileSize,
            usesSourceTimeline: usesSourceTimeline,
            segments: segments,
            text: text
        )
    }

    func withUpdatedText(_ updatedText: String) -> StoredTranscript {
        StoredTranscript(
            version: version,
            savedAt: Date(),
            modelName: modelName,
            fileName: fileName,
            fileSize: fileSize,
            usesSourceTimeline: usesSourceTimeline,
            segments: segments,
            text: updatedText
        )
    }
}

nonisolated final class TranscriptStore: Sendable {
    static let shared = TranscriptStore()

    let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("DuoRec/Transcripts", isDirectory: true)
    }

    func cacheURL(for audioURL: URL) -> URL {
        let canonical = audioURL.resolvingSymlinksInPath().standardizedFileURL.path
        let digest = SHA256.hash(data: Data(canonical.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(hex).json")
    }

    func save(_ transcript: StoredTranscript, for audioURL: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(transcript)
        try data.write(to: cacheURL(for: audioURL), options: .atomic)
    }

    func load(for audioURL: URL, expectedFileSize: Int64? = nil) -> StoredTranscript? {
        let fileURL = cacheURL(for: audioURL)
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let stored = try? decoder.decode(StoredTranscript.self, from: data),
              stored.version == StoredTranscript.currentVersion else { return nil }

        let targetSize = expectedFileSize ?? Self.fileSize(at: audioURL)
        if let targetSize, stored.fileSize != targetSize {
            return nil
        }
        return stored
    }

    func hasTranscript(for audioURL: URL, expectedFileSize: Int64? = nil) -> Bool {
        load(for: audioURL, expectedFileSize: expectedFileSize) != nil
    }

    func move(from oldURL: URL, to newURL: URL) {
        let oldCache = cacheURL(for: oldURL)
        let newCache = cacheURL(for: newURL)
        guard oldCache != newCache,
              let stored = load(for: oldURL, expectedFileSize: Self.fileSize(at: newURL)) else { return }
        let updated = stored.renamed(to: newURL.lastPathComponent)
        do {
            try save(updated, for: newURL)
            try? FileManager.default.removeItem(at: oldCache)
        } catch {
            // Keep existing cache if migration fails.
        }
    }

    func remove(for audioURL: URL) {
        let fileURL = cacheURL(for: audioURL)
        try? FileManager.default.removeItem(at: fileURL)
    }

    static func fileSize(at url: URL) -> Int64? {
        var address = url
        address.removeAllCachedResourceValues()
        guard let size = try? address.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return Int64(size)
    }
}
