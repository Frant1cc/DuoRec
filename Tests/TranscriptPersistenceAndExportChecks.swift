import Foundation

@main struct TranscriptPersistenceAndExportChecks {
    static func main() throws {
        try checkPersistenceLifecycle()
        checkExporters()
        print("PASS: transcript persistence and multi-format export checks")
    }

    private static func checkPersistenceLifecycle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuoRec-TranscriptStoreChecks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = TranscriptStore(directory: root.appendingPathComponent("Cache", isDirectory: true))
        let audioURL = root.appendingPathComponent("2026-12-20 15-00-00 DuoRec.mp4")
        let payload = Data("fake-audio-bytes".utf8)
        try payload.write(to: audioURL)

        let segments = [
            TranscriptSegment(source: .system, startTime: 1.25, endTime: 4.5, text: "Welcome everyone."),
            TranscriptSegment(source: .microphone, startTime: 5.0, endTime: 7.2, text: "Thanks for joining.")
        ]
        let transcript = StoredTranscript(
            modelName: "large-v3-turbo",
            fileName: audioURL.lastPathComponent,
            fileSize: Int64(payload.count),
            usesSourceTimeline: true,
            segments: segments,
            text: ""
        )

        try store.save(transcript, for: audioURL)
        precondition(store.hasTranscript(for: audioURL))
        let loaded = store.load(for: audioURL)
        precondition(loaded?.modelName == "large-v3-turbo")
        precondition(loaded?.segments == segments)
        precondition(loaded?.usesSourceTimeline == true)

        // Mismatched file size invalidates cached transcript.
        precondition(store.load(for: audioURL, expectedFileSize: Int64(payload.count + 1)) == nil)

        // Renaming migrates cache and updates stored fileName.
        let renamedURL = root.appendingPathComponent("Weekly Sync.mp4")
        try FileManager.default.moveItem(at: audioURL, to: renamedURL)
        store.move(from: audioURL, to: renamedURL)
        precondition(!store.hasTranscript(for: audioURL))
        let migrated = store.load(for: renamedURL)
        precondition(migrated?.fileName == "Weekly Sync.mp4")
        precondition(migrated?.segments == segments)

        // Removing clears cache.
        store.remove(for: renamedURL)
        precondition(!store.hasTranscript(for: renamedURL))
    }

    private static func checkExporters() {
        let labels = TranscriptLabels(
            systemAudio: "系统声音",
            microphone: "麦克风",
            defaultTitle: "DuoRec 转写记录",
            modelLabel: "转写模型",
            meetingPromptHeader: "请整理会议纪要："
        )
        let segments = [
            TranscriptSegment(source: .system, startTime: 5.0, endTime: 10.25, text: "今天讨论发布计划"),
            TranscriptSegment(source: .microphone, startTime: 12.5, endTime: 15.0, text: "好的，我来负责测试")
        ]

        let allText = TranscriptExporter.plainText(
            usesSourceTimeline: true,
            segments: segments,
            text: "",
            filter: .all,
            labels: labels
        )
        precondition(allText.contains("[00:05 · 系统声音]\n今天讨论发布计划"))
        precondition(allText.contains("[00:12 · 麦克风]\n好的，我来负责测试"))

        let micOnly = TranscriptExporter.plainText(
            usesSourceTimeline: true,
            segments: segments,
            text: "",
            filter: .microphone,
            labels: labels
        )
        precondition(!micOnly.contains("系统声音"))
        precondition(micOnly.contains("好的，我来负责测试"))

        let markdown = TranscriptExporter.markdown(
            title: "Weekly Sync.mp4",
            usesSourceTimeline: true,
            segments: segments,
            text: "",
            filter: .all,
            modelName: "large-v3-turbo",
            labels: labels
        )
        precondition(markdown.hasPrefix("# Weekly Sync\n"))
        precondition(markdown.contains("> 转写模型: `large-v3-turbo`"))
        precondition(markdown.contains("### [00:05 · 系统声音]\n\n今天讨论发布计划"))

        let srt = TranscriptExporter.srt(
            usesSourceTimeline: true,
            segments: segments,
            text: "",
            filter: .all,
            labels: labels
        )
        precondition(srt.contains("1\n00:00:05,000 --> 00:00:10,250\n[系统声音] 今天讨论发布计划"))
        precondition(srt.contains("2\n00:00:12,500 --> 00:00:15,000\n[麦克风] 好的，我来负责测试"))

        let singleTrackSRT = TranscriptExporter.srt(
            usesSourceTimeline: false,
            segments: [TranscriptSegment(source: nil, startTime: 3661.5, endTime: 3665.0, text: "Hello world")],
            text: "Hello world",
            filter: .all,
            labels: labels
        )
        precondition(singleTrackSRT.contains("01:01:01,500 --> 01:01:05,000\nHello world"))

        let prompt = TranscriptExporter.meetingNotesPrompt(
            title: "Weekly Sync.mp4",
            content: allText,
            labels: labels
        )
        precondition(prompt.hasPrefix("请整理会议纪要："))
        precondition(prompt.contains("# Weekly Sync"))
        precondition(prompt.contains("今天讨论发布计划"))

        precondition(TranscriptExporter.suggestedFileName(for: "Demo.mp4", format: .markdown) == "Demo.md")
        precondition(TranscriptExporter.suggestedFileName(for: "Demo.mp4", format: .plainText) == "Demo.txt")
        precondition(TranscriptExporter.suggestedFileName(for: "Demo.mp4", format: .srt) == "Demo.srt")
    }
}
