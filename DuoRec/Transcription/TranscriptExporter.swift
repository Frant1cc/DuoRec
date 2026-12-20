import Foundation
import UniformTypeIdentifiers

nonisolated enum TranscriptExportFormat: String, CaseIterable, Identifiable, Sendable {
    case markdown
    case plainText
    case srt

    var id: Self { self }

    var fileExtension: String {
        switch self {
        case .markdown: "md"
        case .plainText: "txt"
        case .srt: "srt"
        }
    }

    var contentType: UTType {
        switch self {
        case .markdown: UTType(filenameExtension: "md") ?? .plainText
        case .plainText: .plainText
        case .srt: UTType(filenameExtension: "srt") ?? .plainText
        }
    }
}

nonisolated struct TranscriptLabels: Sendable {
    let systemAudio: String
    let microphone: String
    let defaultTitle: String
    let modelLabel: String
    let meetingPromptHeader: String

    static func localized(for locale: Locale) -> TranscriptLabels {
        let bundle = InterfaceLanguage.bundle(for: locale)
        return TranscriptLabels(
            systemAudio: String(localized: "source.system_audio", bundle: bundle),
            microphone: String(localized: "source.microphone", bundle: bundle),
            defaultTitle: String(localized: "transcription.export.default_title", bundle: bundle),
            modelLabel: String(localized: "transcription.model", bundle: bundle),
            meetingPromptHeader: String(localized: "transcription.meeting_prompt.header", bundle: bundle)
        )
    }
}

nonisolated enum TranscriptExporter {
    static func displayText(
        usesSourceTimeline: Bool,
        segments: [TranscriptSegment],
        text: String,
        filter: TranscriptFilter,
        labels: TranscriptLabels
    ) -> String {
        if usesSourceTimeline {
            return filteredGroupedSegments(segments, filter: filter)
                .map { segment in
                    let sourceName = sourceLabel(for: segment.source, labels: labels)
                    let time = formatDisplayTimestamp(segment.startTime)
                    let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    return "[\(time) · \(sourceName)]\n\(body)"
                }
                .joined(separator: "\n\n")
        }
        return text
    }

    static func plainText(
        usesSourceTimeline: Bool,
        segments: [TranscriptSegment],
        text: String,
        filter: TranscriptFilter,
        labels: TranscriptLabels
    ) -> String {
        displayText(
            usesSourceTimeline: usesSourceTimeline,
            segments: segments,
            text: text,
            filter: filter,
            labels: labels
        )
    }

    static func markdown(
        title: String?,
        usesSourceTimeline: Bool,
        segments: [TranscriptSegment],
        text: String,
        filter: TranscriptFilter,
        modelName: String?,
        labels: TranscriptLabels
    ) -> String {
        let heading = normalizedTitle(title, fallback: labels.defaultTitle)
        var lines: [String] = ["# \(heading)"]
        if let modelName, !modelName.isEmpty {
            lines.append("")
            lines.append("> \(labels.modelLabel): `\(modelName)`")
        }
        lines.append("")

        if usesSourceTimeline {
            let entries = filteredGroupedSegments(segments, filter: filter).map { segment -> String in
                let sourceName = sourceLabel(for: segment.source, labels: labels)
                let time = formatDisplayTimestamp(segment.startTime)
                let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return "### [\(time) · \(sourceName)]\n\n\(body)"
            }
            lines.append(entries.joined(separator: "\n\n"))
        } else {
            lines.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    static func srt(
        usesSourceTimeline: Bool,
        segments: [TranscriptSegment],
        text: String,
        filter: TranscriptFilter,
        labels: TranscriptLabels
    ) -> String {
        let items: [TranscriptSegment]
        if usesSourceTimeline {
            items = filteredGroupedSegments(segments, filter: filter)
        } else if !segments.isEmpty {
            items = segments.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        } else {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            items = trimmed.isEmpty ? [] : [TranscriptSegment(source: nil, startTime: 0, endTime: 5, text: trimmed)]
        }

        guard !items.isEmpty else { return "" }

        var blocks: [String] = []
        blocks.reserveCapacity(items.count)
        for (index, segment) in items.enumerated() {
            let body = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let start = max(0, segment.startTime)
            let end = max(start + 0.1, segment.endTime)
            let content: String
            if let source = segment.source {
                content = "[\(sourceLabel(for: source, labels: labels))] \(body)"
            } else {
                content = body
            }
            blocks.append(
                "\(blocks.count + 1)\n\(formatSRTTimestamp(start)) --> \(formatSRTTimestamp(end))\n\(content)"
            )
            _ = index
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    static func exportContent(
        format: TranscriptExportFormat,
        title: String?,
        usesSourceTimeline: Bool,
        segments: [TranscriptSegment],
        text: String,
        filter: TranscriptFilter,
        modelName: String?,
        labels: TranscriptLabels
    ) -> String {
        switch format {
        case .markdown:
            markdown(
                title: title,
                usesSourceTimeline: usesSourceTimeline,
                segments: segments,
                text: text,
                filter: filter,
                modelName: modelName,
                labels: labels
            )
        case .plainText:
            plainText(
                usesSourceTimeline: usesSourceTimeline,
                segments: segments,
                text: text,
                filter: filter,
                labels: labels
            )
        case .srt:
            srt(
                usesSourceTimeline: usesSourceTimeline,
                segments: segments,
                text: text,
                filter: filter,
                labels: labels
            )
        }
    }

    static func meetingNotesPrompt(
        title: String?,
        content: String,
        labels: TranscriptLabels
    ) -> String {
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContent.isEmpty else { return "" }
        let heading = normalizedTitle(title, fallback: labels.defaultTitle)
        return """
        \(labels.meetingPromptHeader)

        ---
        # \(heading)

        \(trimmedContent)
        """
    }

    static func suggestedFileName(for audioFileName: String?, format: TranscriptExportFormat) -> String {
        let base: String
        if let audioFileName, !audioFileName.isEmpty {
            let stripped = URL(fileURLWithPath: audioFileName).deletingPathExtension().lastPathComponent
            base = stripped.isEmpty ? "DuoRec Transcript" : stripped
        } else {
            base = "DuoRec Transcript"
        }
        return "\(base).\(format.fileExtension)"
    }

    static func formatDisplayTimestamp(_ secondsValue: TimeInterval) -> String {
        let seconds = max(0, Int(secondsValue))
        return seconds >= 3_600
            ? String(format: "%02d:%02d:%02d", seconds / 3_600, (seconds % 3_600) / 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    static func formatSRTTimestamp(_ secondsValue: TimeInterval) -> String {
        let totalMilliseconds = max(0, Int((secondsValue * 1_000).rounded()))
        let hours = totalMilliseconds / 3_600_000
        let minutes = (totalMilliseconds % 3_600_000) / 60_000
        let seconds = (totalMilliseconds % 60_000) / 1_000
        let milliseconds = totalMilliseconds % 1_000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, seconds, milliseconds)
    }

    private static func filteredGroupedSegments(
        _ segments: [TranscriptSegment],
        filter: TranscriptFilter
    ) -> [TranscriptSegment] {
        TranscriptTimeline.grouped(segments).filter {
            filter.includes($0.source) && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static func sourceLabel(for source: AudioSource?, labels: TranscriptLabels) -> String {
        source == .system ? labels.systemAudio : labels.microphone
    }

    private static func normalizedTitle(_ title: String?, fallback: String) -> String {
        guard let title, !title.isEmpty else { return fallback }
        let stripped = URL(fileURLWithPath: title).deletingPathExtension().lastPathComponent
        return stripped.isEmpty ? fallback : stripped
    }
}
