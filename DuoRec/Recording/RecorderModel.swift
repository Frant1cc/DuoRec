@preconcurrency import AVFoundation
import AppKit
import Combine
import CoreGraphics
import CoreMedia
import OSLog
@preconcurrency import ScreenCaptureKit

@MainActor
final class RecorderModel: ObservableObject {
    @Published private(set) var lifecycle = RecorderLifecycle()
    var state: RecorderLifecycle.Capture { lifecycle.capture }

    @Published private(set) var systemLevel = 0.0
    @Published private(set) var microphoneLevel = 0.0
    @Published private(set) var elapsedSeconds = 0
    @Published private(set) var screenAccess: ScreenRecordingAccess = .checking
    @Published private(set) var hasMicrophonePermission = false
    @Published private(set) var microphones: [AVCaptureDevice] = []
    @Published var selectedMicrophoneID: String?
    @Published var errorMessage: String?
    @Published private(set) var lastRecordingURL: URL?
    @Published private(set) var outputFolderURL: URL
    @Published var microphoneBoostDB: Float {
        didSet { UserDefaults.standard.set(microphoneBoostDB, forKey: Self.microphoneBoostKey) }
    }

    private let captureQueue = DispatchQueue(label: "com.frant1c.interview-recorder.capture", qos: .userInitiated)
    private var captureOutput: CaptureOutput?
    private var stream: SCStream?
    private var monitorStream: SCStream?
    private var monitorOutput: CaptureOutput?
    private var rawRecordingURL: URL?
    private var preparationTask: Task<Void, Never>?
    private var preparationID: UUID?
    private var finishTask: Task<Bool, Never>?
    private var sessionID: UUID?
    private var pendingCaptureError: String?
    private var didCheckRecovery = false
    private var lastSaveSucceeded = true
    @Published private(set) var hasRecoveryFiles = false
    private var elapsedTask: Task<Void, Never>?
    private var isAccessingSecurityScopedOutput = false
    private var permissionCheckTask: Task<ScreenRecordingAccess, Never>?
    private var permissionRevision = 0
    private let screenCapturePreflight: () -> Bool
    private let screenPermissionProbe: () async throws -> Void
    private let permissionLogger = Logger(subsystem: "frant1c.duorec", category: "RecordingPermission")

    private static let outputFolderBookmarkKey = "outputFolderBookmark"
    private static let microphoneBoostKey = "microphoneBoostDB"

    init(screenCapturePreflight: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
         screenPermissionProbe: @escaping () async throws -> Void = {
             _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
         }) {
        self.screenCapturePreflight = screenCapturePreflight
        self.screenPermissionProbe = screenPermissionProbe
        outputFolderURL = Self.defaultOutputFolderURL()
        microphoneBoostDB = UserDefaults.standard.object(forKey: Self.microphoneBoostKey) == nil
            ? 6
            : UserDefaults.standard.float(forKey: Self.microphoneBoostKey)
        restoreOutputFolderBookmark()
    }

    var isRecording: Bool { state == .recording }
    var isMonitoring: Bool { state == .monitoring }
    var isPreparing: Bool { state.isPreparing }
    var isFinishing: Bool { state.isFinishing }
    var isTerminating: Bool { lifecycle.availability == .terminating }
    var isUpdateSessionActive: Bool { lifecycle.availability == .updating }
    var isBusy: Bool { lifecycle.isBusy }
    var isTransitioning: Bool { !lifecycle.canPerformPrimaryAction }
    var canToggleMonitoring: Bool { lifecycle.canToggleMonitoring }
    var canEditSettings: Bool { lifecycle.canEditSettings }
    var canCheckForUpdates: Bool { lifecycle.canCheckForUpdates }

    func updateSessionChanged(isActive: Bool) {
        lifecycle.updateSessionChanged(isActive: isActive)
    }

    var hasAllPermissions: Bool { hasScreenPermission && hasMicrophonePermission }
    var hasScreenPermission: Bool { screenAccess == .granted }

    func outputFolderDisplayName(bundle: Bundle) -> String {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        if outputFolderURL == downloads?.appendingPathComponent("DuoRec", isDirectory: true) {
            return String(localized: "output.default_folder_name", bundle: bundle)
        }
        return outputFolderURL.lastPathComponent
    }

    func statusText(bundle: Bundle) -> String {
        if isUpdateSessionActive { return String(localized: "updates.in_progress", bundle: bundle) }
        return switch state {
        case .idle: String(localized: "status.ready", bundle: bundle)
        case .monitoring: String(localized: "status.monitoring", bundle: bundle)
        case .startingRecording, .startingMonitoring, .stoppingMonitoring:
            String(localized: "status.preparing", bundle: bundle)
        case .recording: String(localized: "status.recording", bundle: bundle)
        case .saving, .recovering: String(localized: "status.finishing", bundle: bundle)
        }
    }

    func primaryActionTitle(bundle: Bundle) -> String {
        switch state {
        case .idle, .monitoring: String(localized: "action.start_recording", bundle: bundle)
        case .startingRecording, .startingMonitoring, .stoppingMonitoring:
            String(localized: "action.preparing", bundle: bundle)
        case .recording: String(localized: "action.stop_and_save", bundle: bundle)
        case .saving, .recovering: String(localized: "action.saving", bundle: bundle)
        }
    }

    var formattedElapsedTime: String {
        let hours = elapsedSeconds / 3600
        let minutes = (elapsedSeconds % 3600) / 60
        let seconds = elapsedSeconds % 60
        return hours > 0
            ? String(format: "%02d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%02d:%02d", minutes, seconds)
    }

    func refreshPermissions() async {
        hasMicrophonePermission = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        guard !isBusy, permissionCheckTask == nil else { return }
        // Lifecycle notifications must never enumerate ScreenCaptureKit content:
        // that API can show a permission dialog and re-activate the app on dismissal.
        // Preflight is only a hint. A false result must not override a successful
        // ScreenCaptureKit request or prevent the user from attempting capture.
        if screenCapturePreflight() {
            screenAccess = .granted
        } else if screenAccess == .checking {
            screenAccess = .needsAuthorization
        }
    }

    func requestScreenPermission() async {
        guard canEditSettings else { return }
        if let permissionCheckTask {
            _ = await permissionCheckTask.value
            return
        }

        screenAccess = .checking
        let revision = permissionRevision
        let task = Task {
            await ScreenRecordingAccess.check(using: screenPermissionProbe)
        }
        permissionCheckTask = task
        let result = await task.value
        permissionCheckTask = nil
        guard revision == permissionRevision else { return }
        screenAccess = result
        permissionLogger.notice("Permission check: \(String(describing: result), privacy: .public)")
    }

    private func captureAccessSucceeded() {
        permissionRevision += 1
        screenAccess = .granted
    }

    private func captureAccessFailed(_ error: Error) {
        guard ScreenRecordingAccess.isPermissionDenial(error) else { return }
        permissionRevision += 1
        screenAccess = .denied
        permissionLogger.error("ScreenCaptureKit denied capture access")
    }

    func refreshMicrophones() {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        microphones = session.devices

        if selectedMicrophoneID == nil || !microphones.contains(where: { $0.uniqueID == selectedMicrophoneID }) {
            selectedMicrophoneID = AVCaptureDevice.default(for: .audio)?.uniqueID ?? microphones.first?.uniqueID
        }
    }

    func requestPermissions() async {
        guard canEditSettings else { return }
        await requestScreenPermission()
        await requestMicrophonePermission()
    }

    private func requestMicrophonePermission() async {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            hasMicrophonePermission = await AVCaptureDevice.requestAccess(for: .audio)
        } else {
            hasMicrophonePermission = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
        refreshMicrophones()
    }

    func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    func chooseOutputFolder() {
        guard canEditSettings else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "folder_picker.title", bundle: InterfaceLanguage.bundle)
        panel.prompt = String(localized: "folder_picker.choose", bundle: InterfaceLanguage.bundle)
        panel.message = String(localized: "folder_picker.message", bundle: InterfaceLanguage.bundle)
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = outputFolderURL

        guard panel.runModal() == .OK, let url = panel.url, canEditSettings else { return }
        outputFolderURL = url

        do {
            let bookmark = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(bookmark, forKey: Self.outputFolderBookmarkKey)
        } catch {
            errorMessage = String(localized: "error.folder_bookmark", bundle: InterfaceLanguage.bundle)
        }
    }

    func startRecording() async {
        guard lifecycle.canStartRecording else { return }
        lifecycle.capture = .startingRecording
        let operationID = UUID()
        preparationID = operationID
        let task = Task { await prepareRecording() }
        preparationTask = task
        await task.value
        if preparationID == operationID {
            preparationTask = nil
            preparationID = nil
        }
    }

    private func prepareRecording() async {
        if monitorStream != nil {
            await stopInputMonitoring()
        }
        let id = UUID()
        sessionID = id
        lastSaveSucceeded = true
        pendingCaptureError = nil
        errorMessage = nil
        systemLevel = 0
        microphoneLevel = 0

        do {
            // makeStream performs the one real screen-access request for this
            // recording; do not issue a separate permission probe first.
            await requestMicrophonePermission()
            guard hasMicrophonePermission else {
                throw RecorderError.permission(String(localized: "error.permission.microphone", bundle: InterfaceLanguage.bundle))
            }
            try beginAccessingOutputFolder()
            let rawURL = try makeRawRecordingURL()
            rawRecordingURL = rawURL

            let writer = try DualTrackAudioWriter(outputURL: rawURL)
            let output = CaptureOutput(
                writer: writer,
                microphoneGainDB: microphoneBoostDB,
                levelHandler: makeLevelHandler(session: id),
                errorHandler: makeCaptureErrorHandler(session: id)
            )

            captureOutput = output
            let stream = try await makeStream(output: output)
            self.stream = stream
            try await stream.startCapture()
            captureAccessSucceeded()

            lifecycle.capture = .recording
            startElapsedTimer()
            if let pendingCaptureError {
                await handleCaptureFailure(pendingCaptureError, session: id)
            }
        } catch {
            captureAccessFailed(error)
            await cleanUpAfterFailure()
            errorMessage = userFacingMessage(for: error)
            lifecycle.capture = .idle
        }
    }

    func toggleInputMonitoring() async {
        guard lifecycle.canToggleMonitoring else { return }
        let wasMonitoring = isMonitoring
        lifecycle.capture = wasMonitoring ? .stoppingMonitoring : .startingMonitoring
        let operationID = UUID()
        preparationID = operationID
        let task = Task {
            if wasMonitoring {
                await stopInputMonitoring()
                lifecycle.capture = .idle
            } else {
                await startInputMonitoring()
            }
        }
        preparationTask = task
        await task.value
        if preparationID == operationID {
            preparationTask = nil
            preparationID = nil
        }
    }

    private func startInputMonitoring() async {
        let id = UUID()
        sessionID = id
        pendingCaptureError = nil
        errorMessage = nil

        do {
            await requestMicrophonePermission()
            guard hasMicrophonePermission else {
                throw RecorderError.permission(String(localized: "error.permission.microphone", bundle: InterfaceLanguage.bundle))
            }
            let output = CaptureOutput(
                writer: nil,
                microphoneGainDB: microphoneBoostDB,
                levelHandler: makeLevelHandler(session: id),
                errorHandler: makeCaptureErrorHandler(session: id)
            )
            let stream = try await makeStream(output: output)
            monitorOutput = output
            monitorStream = stream
            try await stream.startCapture()
            captureAccessSucceeded()
            lifecycle.capture = .monitoring
            if let pendingCaptureError {
                await handleCaptureFailure(pendingCaptureError, session: id)
            }
        } catch {
            captureAccessFailed(error)
            await stopInputMonitoring()
            lifecycle.capture = .idle
            errorMessage = userFacingMessage(for: error)
        }
    }

    private func stopInputMonitoring() async {
        // Invalidate callbacks before stopCapture suspends or emits a stop error.
        sessionID = nil
        pendingCaptureError = nil
        if let monitorStream {
            try? await monitorStream.stopCapture()
        }
        monitorStream = nil
        monitorOutput = nil
        systemLevel = 0
        microphoneLevel = 0
    }

    func stopRecording() async {
        _ = await finishRecording()
    }

    private func handleCaptureFailure(_ message: String, session id: UUID) async {
        guard sessionID == id else { return }
        switch state {
        case .startingRecording, .startingMonitoring:
            pendingCaptureError = message
        case .recording:
            errorMessage = message
            _ = await finishRecording()
        case .monitoring:
            errorMessage = message
            await toggleInputMonitoring()
        default:
            break
        }
    }

    private func finishRecording() async -> Bool {
        if let finishTask { return await finishTask.value }
        guard state == .recording, let stream, let captureOutput else { return lastSaveSucceeded }
        lifecycle.capture = .saving
        elapsedTask?.cancel()
        elapsedTask = nil
        let task = Task { await saveRecording(stream: stream, output: captureOutput) }
        finishTask = task
        let saved = await task.value
        finishTask = nil
        lastSaveSucceeded = saved
        lifecycle.capture = .idle
        return saved
    }

    private func saveRecording(stream: SCStream, output: CaptureOutput) async -> Bool {
        defer {
            self.stream = nil
            captureOutput = nil
            rawRecordingURL = nil
            sessionID = nil
            pendingCaptureError = nil
            endAccessingOutputFolder()
            systemLevel = 0
            microphoneLevel = 0
        }
        do {
            let rawURL = try await RecordingFinalizer.finish(
                stopping: { try await stream.stopCapture() },
                finishing: { try await output.finish() }
            )
            try await saveRecordingFile(rawURL)
            NSSound(named: "Glass")?.play()
            return true
        } catch {
            // A failed writer may still contain readable movie fragments. Only
            // advertise a backup after AVFoundation has verified its audio.
            if let rawRecordingURL, await preserveReadableRecording(rawRecordingURL) {
                errorMessage = String(localized: "error.saved_raw_recording", bundle: InterfaceLanguage.bundle)
                return true
            }
            hasRecoveryFiles = true
            errorMessage = String(localized: "error.recording_retained", bundle: InterfaceLanguage.bundle) + "\n" + error.localizedDescription
            return false
        }
    }

    private func saveRecordingFile(_ rawURL: URL) async throws {
        let destination = finalURL()
        try await AudioRecordingFile.save(rawURL, to: destination)
        lastRecordingURL = destination
    }

    private func preserveReadableRecording(_ rawURL: URL) async -> Bool {
        do {
            lastRecordingURL = try await preserveRawRecording(rawURL)
            return true
        } catch {
            return false
        }
    }

    func prepareForTermination() async -> Bool {
        guard !isTerminating else { return false }
        lifecycle.availability = .terminating
        if let preparationTask { await preparationTask.value }
        let saved = await finishRecording()
        await stopInputMonitoring()
        if state == .monitoring { lifecycle.capture = .idle }
        // Keep new recordings disabled until AppKit has actually exited.
        if !saved { lifecycle.availability = .available }
        return saved
    }

    func recoverInterruptedRecordings() async {
        guard !didCheckRecovery, lifecycle.canRecover else { return }
        didCheckRecovery = true
        lifecycle.capture = .recovering
        let task = Task { await recoverFiles() }
        finishTask = task
        _ = await task.value
        finishTask = nil
        lifecycle.capture = .idle
    }

    private func recoverFiles() async -> Bool {
        defer { endAccessingOutputFolder() }
        do {
            let folder = try recoveryFolder()
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("active-") && ["mov", "m4a"].contains($0.pathExtension) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !files.isEmpty else { return true }
            try beginAccessingOutputFolder()
            var failed = false
            for file in files {
                do { try await saveRecordingFile(file) }
                catch { failed = true }
            }
            hasRecoveryFiles = failed
            if failed { errorMessage = String(localized: "error.recovery_retained", bundle: InterfaceLanguage.bundle) }
            return !failed
        } catch {
            hasRecoveryFiles = true
            errorMessage = String(localized: "error.recovery_retained", bundle: InterfaceLanguage.bundle) + "\n" + error.localizedDescription
            return false
        }
    }

    func revealRecoveryFiles() {
        if let folder = try? recoveryFolder() { NSWorkspace.shared.open(folder) }
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func didTrashRecordings(_ urls: [URL]) {
        if let lastRecordingURL, urls.contains(lastRecordingURL) {
            self.lastRecordingURL = nil
        }
    }

    func didRenameRecording(from previous: URL, to renamed: URL) {
        guard let lastRecordingURL, lastRecordingURL.lastPathComponent == previous.lastPathComponent,
              lastRecordingURL.deletingLastPathComponent().resolvingSymlinksInPath()
                == previous.deletingLastPathComponent().resolvingSymlinksInPath()
        else { return }
        self.lastRecordingURL = renamed
    }

    private func startElapsedTimer() {
        elapsedSeconds = 0
        elapsedTask?.cancel()
        elapsedTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                self?.elapsedSeconds += 1
            }
        }
    }

    private func preferredDisplay(from displays: [SCDisplay]) -> SCDisplay? {
        let mainID = CGMainDisplayID()
        return displays.first(where: { $0.displayID == mainID }) ?? displays.first
    }

    private func makeStream(output: CaptureOutput) async throws -> SCStream {
        if let permissionCheckTask {
            // A simultaneous click on Grant Permissions already requested access.
            // If it is denied, do not immediately request it a second time.
            let result = await permissionCheckTask.value
            switch result {
            case .denied:
                throw RecorderError.permission(String(localized: "error.permission.screen_denied", bundle: InterfaceLanguage.bundle))
            case .unavailable(let detail):
                throw RecorderError.permission(detail)
            default: break
            }
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = preferredDisplay(from: content.displays) else {
            throw RecorderError.noDisplay
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.queueDepth = 3
        configuration.showsCursor = false
        configuration.capturesAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.excludesCurrentProcessAudio = true
        configuration.captureMicrophone = true
        configuration.microphoneCaptureDeviceID = selectedMicrophoneID

        let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: captureQueue)
        try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: captureQueue)
        return stream
    }

    private func makeLevelHandler(session id: UUID) -> @Sendable (AudioSource, Double) -> Void {
        { [weak self] source, level in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == id, self.state.acceptsLevels else { return }
                switch source {
                case .system: self.systemLevel = level
                case .microphone: self.microphoneLevel = level
                }
            }
        }
    }

    private func makeCaptureErrorHandler(session id: UUID) -> @Sendable (String) -> Void {
        { [weak self] message in
            Task { @MainActor [weak self] in
                await self?.handleCaptureFailure(message, session: id)
            }
        }
    }

    private func makeRawRecordingURL() throws -> URL {
        try recoveryFolder().appendingPathComponent("active-\(UUID().uuidString).mov")
    }

    private func recoveryFolder() throws -> URL {
        let fileManager = FileManager.default
        let support = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("DuoRec", isDirectory: true)
        try fileManager.createDirectory(at: support, withIntermediateDirectories: true)
        return support
    }

    private func finalURL() -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let baseName = "\(formatter.string(from: Date())) DuoRec"
        var suffix = 1
        while true {
            let name = suffix == 1 ? baseName : "\(baseName) \(suffix)"
            let candidate = outputFolderURL.appendingPathComponent(name).appendingPathExtension("mp4")
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }

    private func preserveRawRecording(_ rawURL: URL) async throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let destination = uniqueURL(
            in: outputFolderURL,
            baseName: "\(formatter.string(from: Date())) DuoRec - \(String(localized: "recording.raw_tracks_filename", bundle: InterfaceLanguage.bundle))",
            extension: rawURL.pathExtension
        )
        try await AudioRecordingFile.preserve(rawURL, to: destination)
        return destination
    }

    private static func defaultOutputFolderURL() -> URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return downloads.appendingPathComponent("DuoRec", isDirectory: true)
    }

    private func restoreOutputFolderBookmark() {
        guard let bookmark = UserDefaults.standard.data(forKey: Self.outputFolderBookmarkKey) else { return }

        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmark,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            outputFolderURL = url

            if isStale {
                let refreshedBookmark = try url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                UserDefaults.standard.set(refreshedBookmark, forKey: Self.outputFolderBookmarkKey)
            }
        } catch {
            UserDefaults.standard.removeObject(forKey: Self.outputFolderBookmarkKey)
            outputFolderURL = Self.defaultOutputFolderURL()
        }
    }

    private func beginAccessingOutputFolder() throws {
        let defaultFolder = Self.defaultOutputFolderURL()
        if outputFolderURL != defaultFolder {
            isAccessingSecurityScopedOutput = outputFolderURL.startAccessingSecurityScopedResource()
            guard isAccessingSecurityScopedOutput else {
                throw RecorderError.outputFolderAccess
            }
        }
        try FileManager.default.createDirectory(
            at: outputFolderURL,
            withIntermediateDirectories: true
        )
    }

    private func endAccessingOutputFolder() {
        guard isAccessingSecurityScopedOutput else { return }
        outputFolderURL.stopAccessingSecurityScopedResource()
        isAccessingSecurityScopedOutput = false
    }

    private func uniqueURL(in folder: URL, baseName: String, extension fileExtension: String) -> URL {
        let fileManager = FileManager.default
        var candidate = folder.appendingPathComponent(baseName).appendingPathExtension(fileExtension)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(baseName) \(suffix)").appendingPathExtension(fileExtension)
            suffix += 1
        }
        return candidate
    }

    private func cleanUpAfterFailure() async {
        if let stream { try? await stream.stopCapture() }
        if let captureOutput {
            do {
                let rawURL = try await captureOutput.finish()
                do { try await saveRecordingFile(rawURL) }
                catch {
                    lastSaveSucceeded = await preserveReadableRecording(rawURL)
                    hasRecoveryFiles = hasRecoveryFiles || !lastSaveSucceeded
                }
            } catch AudioWriterError.noAudio {
                if let rawRecordingURL { try? FileManager.default.removeItem(at: rawRecordingURL) }
            } catch {
                hasRecoveryFiles = true
                lastSaveSucceeded = false
            }
        }
        stream = nil
        captureOutput = nil
        rawRecordingURL = nil
        sessionID = nil
        pendingCaptureError = nil
        endAccessingOutputFolder()
        elapsedTask?.cancel()
        elapsedTask = nil
        systemLevel = 0
        microphoneLevel = 0
    }

    private func userFacingMessage(for error: Error) -> String {
        if ScreenRecordingAccess.isPermissionDenial(error) {
            return String(localized: "error.permission.screen_denied", bundle: InterfaceLanguage.bundle)
        }
        if let recorderError = error as? RecorderError {
            return recorderError.localizedDescription
        }
        return String(
            format: String(localized: "error.retry_after_permission_change", bundle: InterfaceLanguage.bundle),
            error.localizedDescription
        )
    }
}

private enum RecorderError: LocalizedError {
    case permission(String)
    case noDisplay
    case outputFolder
    case outputFolderAccess

    var errorDescription: String? {
        switch self {
        case .permission(let message): message
        case .noDisplay: String(localized: "error.no_display", bundle: InterfaceLanguage.bundle)
        case .outputFolder: String(localized: "error.output_folder", bundle: InterfaceLanguage.bundle)
        case .outputFolderAccess: String(localized: "error.output_folder_access", bundle: InterfaceLanguage.bundle)
        }
    }
}
