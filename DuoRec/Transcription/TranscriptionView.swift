import AppKit
import SwiftUI

struct TranscriptionView: View {
    @EnvironmentObject private var recorder: RecorderModel
    @Environment(\.locale) private var locale
    @ObservedObject var model: TranscriptionModel
    @ObservedObject var models: WhisperModelStore
    @State private var selectedText = ""
    @State private var feedback: ActionFeedback?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !models.installed.isEmpty {
                Picker("transcription.model", selection: Binding(
                    get: { models.transcriptionModel },
                    set: { selection in
                        if let selection { models.select(selection) }
                    }
                )) {
                    ForEach(models.installedModels) { whisperModel in
                        Text(verbatim: whisperModel.rawValue).tag(Optional(whisperModel))
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(model.isWorking)
            } else if !model.isWorking {
                Label("whisper.model_required", systemImage: "arrow.down.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }

            if model.phase != .idle {
                HStack(spacing: 10) {
                    if model.isWorking {
                        ProgressView().controlSize(.small)
                        Text(model.phase == .preparing
                             ? "transcription.status.preparing"
                             : "transcription.status.transcribing")
                        if model.phase == .transcribing {
                            Text(model.progress, format: .percent.precision(.fractionLength(0)))
                                .monospacedDigit()
                                .help("whisper.total_progress")
                        }
                    } else if model.phase == .finished {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(model.loadedFromCache ? "transcription.status.cached" : "transcription.status.finished")
                    } else if model.phase == .failed {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                        Text("transcription.status.failed")
                    }
                    Spacer()
                    if let fileName = model.fileName {
                        Text(fileName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(fileName)
                    }
                    if model.isWorking {
                        Button("transcription.cancel") { model.cancel() }
                    } else if model.fileURL != nil, !models.installed.isEmpty {
                        Button("transcription.retranscribe") {
                            model.retranscribe(outputFolderURL: recorder.outputFolderURL)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            if model.usesSourceTimeline {
                Picker("transcription.filter.title", selection: $model.filter) {
                    Text("transcription.filter.all").tag(TranscriptFilter.all)
                    Text("source.system_audio").tag(TranscriptFilter.system)
                    Text("source.microphone").tag(TranscriptFilter.microphone)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Group {
                if model.fileName == nil {
                    ContentUnavailableView {
                        Label("transcription.empty.title", systemImage: "doc.text")
                    } description: {
                        Text("transcription.empty.description")
                    }
                } else if model.usesSourceTimeline {
                    TranscriptTextView(
                        text: .constant(currentDisplayText),
                        isEditable: false,
                        selectedText: $selectedText,
                        onCopy: reportCopyResult
                    )
                } else {
                    ZStack(alignment: .topLeading) {
                        TranscriptTextView(
                            text: $model.text,
                            isEditable: !model.isWorking,
                            selectedText: $selectedText,
                            onCopy: reportCopyResult
                        )
                        if model.text.isEmpty {
                            Text("transcription.placeholder")
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 16)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))

            if let feedback {
                Label(
                    feedback.message,
                    systemImage: feedback.succeeded ? "checkmark.circle.fill" : "exclamationmark.circle"
                )
                .font(.caption)
                .foregroundStyle(feedback.succeeded ? .green : .orange)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.chooseFile(outputFolderURL: recorder.outputFolderURL)
                } label: {
                    Label("transcription.import", systemImage: "square.and.arrow.down")
                        .labelStyle(.titleAndIcon)
                }
                .help("transcription.import_help")
                .disabled(model.isWorking || models.installed.isEmpty)

                Menu {
                    Button("transcription.copy_all", action: copyAll)
                    Button("transcription.copy_selected", action: copySelected)
                        .disabled(selectedText.isEmpty)
                    Divider()
                    Button("transcription.copy_meeting_prompt", action: copyMeetingPrompt)
                } label: {
                    Label("transcription.copy", systemImage: "doc.on.doc")
                        .labelStyle(.titleAndIcon)
                }
                .help("transcription.copy_menu_help")
                .disabled(!hasExportableContent || model.isWorking)

                Menu {
                    Button("transcription.export.markdown") { exportTranscript(as: .markdown) }
                    Button("transcription.export.plain_text") { exportTranscript(as: .plainText) }
                    Button("transcription.export.srt") { exportTranscript(as: .srt) }
                } label: {
                    Label("transcription.export", systemImage: "square.and.arrow.up")
                        .labelStyle(.titleAndIcon)
                }
                .help("transcription.export_help")
                .disabled(!hasExportableContent || model.isWorking)
            }
        }
        .onChange(of: model.documentID) { _, _ in
            selectedText = ""
            feedback = nil
        }
        .onChange(of: model.filter) { _, _ in
            selectedText = ""
            feedback = nil
        }
        .onChange(of: locale) { _, _ in
            if model.usesSourceTimeline {
                selectedText = ""
                feedback = nil
            }
        }
        .task(id: model.text) {
            guard !model.usesSourceTimeline, model.phase == .finished, !model.isWorking else { return }
            do {
                try await Task.sleep(for: .milliseconds(400))
                model.persistEditedTextIfNeeded(outputFolderURL: recorder.outputFolderURL)
            } catch {
                // Superseded by newer edits.
            }
        }
        .task(id: feedback?.id) {
            guard feedback != nil else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                feedback = nil
            } catch {
                // A new action or page navigation cancels the previous timeout.
            }
        }
        .alert("transcription.error.title", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("common.ok") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var labels: TranscriptLabels {
        TranscriptLabels.localized(for: locale)
    }

    private var currentDisplayText: String {
        TranscriptExporter.displayText(
            usesSourceTimeline: model.usesSourceTimeline,
            segments: model.segments,
            text: model.text,
            filter: model.filter,
            labels: labels
        )
    }

    private var hasExportableContent: Bool {
        !currentDisplayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func copyAll() {
        let value = currentDisplayText
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        reportCopyResult(TranscriptClipboard.copy(value))
    }

    private func copySelected() {
        guard !selectedText.isEmpty else { return }
        reportCopyResult(TranscriptClipboard.copy(selectedText))
    }

    private func copyMeetingPrompt() {
        let prompt = TranscriptExporter.meetingNotesPrompt(
            title: model.fileName,
            content: currentDisplayText,
            labels: labels
        )
        guard !prompt.isEmpty else { return }
        let succeeded = TranscriptClipboard.copy(prompt)
        feedback = ActionFeedback(
            message: succeeded ? "transcription.copied_meeting_prompt" : "transcription.copy_failed",
            succeeded: succeeded
        )
    }

    private func exportTranscript(as format: TranscriptExportFormat) {
        let content = TranscriptExporter.exportContent(
            format: format,
            title: model.fileName,
            usesSourceTimeline: model.usesSourceTimeline,
            segments: model.segments,
            text: model.text,
            filter: model.filter,
            modelName: model.displayModelName,
            labels: labels
        )
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let bundle = InterfaceLanguage.bundle(for: locale)
        let panel = NSSavePanel()
        panel.title = String(localized: "transcription.export_panel.title", bundle: bundle)
        panel.prompt = String(localized: "transcription.export", bundle: bundle)
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = TranscriptExporter.suggestedFileName(for: model.fileName, format: format)
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try content.write(to: destination, atomically: true, encoding: .utf8)
            feedback = ActionFeedback(message: "transcription.exported", succeeded: true)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    private func reportCopyResult(_ succeeded: Bool) {
        feedback = ActionFeedback(
            message: succeeded ? "transcription.copied" : "transcription.copy_failed",
            succeeded: succeeded
        )
    }
}

private struct ActionFeedback {
    let id = UUID()
    let message: LocalizedStringKey
    let succeeded: Bool
}

private enum TranscriptClipboard {
    static func copy(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(value, forType: .string)
    }
}

private struct TranscriptTextView: NSViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    @Binding var selectedText: String
    var onCopy: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, selectedText: $selectedText)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false

        let textView = CopyFeedbackTextView()
        textView.onCopy = onCopy
        textView.frame = scrollView.contentView.bounds
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .systemFont(ofSize: 14)
        textView.textContainerInset = NSSize(width: 14, height: 14)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: .greatestFiniteMagnitude)
        textView.delegate = context.coordinator
        textView.string = text
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? CopyFeedbackTextView else { return }
        textView.onCopy = onCopy
        textView.isEditable = isEditable
        if textView.string != text {
            context.coordinator.isUpdating = true
            textView.string = text
            context.coordinator.isUpdating = false
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        @Binding var selectedText: String
        var isUpdating = false

        init(text: Binding<String>, selectedText: Binding<String>) {
            _text = text
            _selectedText = selectedText
        }

        func textDidChange(_ notification: Notification) {
            guard !isUpdating, let textView = notification.object as? NSTextView else { return }
            text = textView.string
            updateSelection(from: textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isUpdating else { return }
            guard let textView = notification.object as? NSTextView else { return }
            updateSelection(from: textView)
        }

        private func updateSelection(from textView: NSTextView) {
            selectedText = TranscriptSelection.selectedText(
                in: textView.string,
                range: textView.selectedRange()
            ) ?? ""
        }
    }
}

private final class CopyFeedbackTextView: NSTextView {
    var onCopy: ((Bool) -> Void)?

    override func copy(_ sender: Any?) {
        guard let value = TranscriptSelection.selectedText(in: string, range: selectedRange()),
              !value.isEmpty else { return }
        onCopy?(TranscriptClipboard.copy(value))
    }
}
