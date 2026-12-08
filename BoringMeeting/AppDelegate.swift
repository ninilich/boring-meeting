import SwiftUI
import AppKit
import SwiftData
import Combine
import UserNotifications
import AVFoundation
import CoreGraphics
import ScreenCaptureKit
import Heartbeat
import SQLite3
import os

private let compactLog = Logger(subsystem: "org.ninil.boringmeeting", category: "compact")

private func describe(_ w: NSWindow?) -> String {
    guard let w else { return "nil" }
    return "#\(w.windowNumber) visible=\(w.isVisible) mini=\(w.isMiniaturized) key=\(w.isKeyWindow) frame=\(NSStringFromRect(w.frame))"
}

/// Manages menu bar icon and application menu
@MainActor
class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject, NSWindowDelegate {
    
    // Menu bar icon (top-right corner of macOS)
    var statusItem: NSStatusItem?
    
    // Audio capture manager
    var audioCaptureManager: AudioCaptureManager?
    
    // Recording state
    @Published private(set) var isRecording = false
    var recordingTimer: Timer?
    var recordingStartTime: Date?
    @Published var recordingDuration: TimeInterval = 0
    @Published private(set) var isFinalizingRecording = false
    @Published var showRecordingInterruptedAlert = false
    @Published var recordingInterruptedMessage = ""
    /// Why the running recording is being stopped by the app itself (not by the user); shown after the save
    private var pendingStopReason: StopReason?
    /// Mirror of `AudioCaptureManager.sourceHint` for the views (nil unless recording and something is off).
    @Published private(set) var sourceHint: SourceHint?

    /// Single source of truth for the recording lifecycle; `isRecording` and
    /// `isFinalizingRecording` are mirrors for the views.
    @Published private(set) var phase: RecordingPhase = .idle {
        didSet {
            isRecording = phase.showsAsRecording
            isFinalizingRecording = phase.isFinalizing
            transcriptionManager.isCaptureBusy = phase.isActive
            updateRecordingSleepActivity()
            updateMenu()
            syncMenuBarIconVisibility()
        }
    }
    private var startTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var screenAccessRequested = false
    private var powerOffNotified = false
    private var powerOffResetTask: Task<Void, Never>?
    /// Keeps the Mac awake while a recording is active (start, recording and the whole stop pipeline). At most one.
    private var recordingSleepActivity: NSObjectProtocol?
    /// A capture issue that arrived while the phase was still `.starting`; replayed once the recording is running.
    private var earlyCaptureIssue: CaptureIssue?
    private var terminationReplied = OneShotFlag()
    private var terminationPending = false

    // Permissions state
    @Published var microphoneAuthorized = false
    @Published var screenCaptureAuthorized = false
    
    // SwiftData container
    let modelContainer: ModelContainer
    let aiModelManager: AIModelManager
    let transcriptionManager: TranscriptionManager
    let updateChecker: UpdateCheckerService
    let whatsNewService: WhatsNewService
    let cliAPIServer: CLIAPIServer
    private var storeWasRecovered: Bool
    @Published var suppressWhatsNewForCurrentVersion = false
    private var cancellables: Set<AnyCancellable> = []
    private var cleanupTimer: Timer?

    override init() {
        let schema = Schema([Meeting.self])
        let appSupportURL = URL.applicationSupportDirectory
        let boringMeetingDir = appSupportURL.appending(path: "BoringMeeting")
        try? FileManager.default.createDirectory(at: boringMeetingDir, withIntermediateDirectories: true)
        let storeURL = boringMeetingDir.appending(path: "default.store", directoryHint: .notDirectory)
        let legacyURL = appSupportURL.appending(path: "default.store", directoryHint: .notDirectory)
        if !FileManager.default.fileExists(atPath: storeURL.path),
           FileManager.default.fileExists(atPath: legacyURL.path),
           AppDelegate.isMeetingStore(at: legacyURL) {
            try? FileManager.default.moveItem(at: legacyURL, to: storeURL)
            for suffix in ["-shm", "-wal"] {
                let src = appSupportURL.appending(path: "default.store\(suffix)", directoryHint: .notDirectory)
                let dst = boringMeetingDir.appending(path: "default.store\(suffix)", directoryHint: .notDirectory)
                try? FileManager.default.moveItem(at: src, to: dst)
            }
        }
        let (container, recovered) = AppDelegate.openOrRecoverStore(schema: schema, at: storeURL)
        modelContainer = container
        storeWasRecovered = recovered
        aiModelManager = AIModelManager()
        transcriptionManager = TranscriptionManager(modelContainer: modelContainer, modelManager: aiModelManager)
        updateChecker = UpdateCheckerService()
        whatsNewService = WhatsNewService()
        cliAPIServer = CLIAPIServer(modelContainer: modelContainer, transcriptionManager: transcriptionManager)
        print("✅ SwiftData initialized\(recovered ? " (recovered from corrupted store)" : "")")
        super.init()
    }
    
    // Main recordings window (registered by MainWindowAccessor; nil after the red button closed it)
    weak var recordingsWindow: NSWindow?

    /// Reopens the main scene when the window is gone (captured from ContentView's openWindow action)
    var openMainWindowAction: (() -> Void)?
    
    // Compact mode (floating recorder). Not persisted: the app always launches in `.full`.
    @Published private(set) var compactMode: CompactMode = .full
    private var compactPanel: CompactPanelController?
    /// Exit while the main window handle was nil: the panel stays until the reopened window registers.
    private var pendingPanelHide = false
    private var compactStateCancellable: AnyCancellable?
    private var mainWindowObservers: [NSObjectProtocol] = []

    // Settings window
    var settingsWindow: NSWindow?

    // What's New window
    var whatsNewWindow: NSWindow?

    // Versions history window
    var versionsHistoryWindow: NSWindow?
    
    /// Called when app launches
    func applicationDidFinishLaunching(_ notification: Notification) {
        
        // Initialize audio capture manager
        audioCaptureManager = AudioCaptureManager()
        audioCaptureManager?.onCaptureIssue = { [weak self] issue in
            Task { @MainActor in
                self?.handleCaptureIssue(issue)
            }
        }
        
        audioCaptureManager?.$sourceHint
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.sourceHint = $0 }
            .store(in: &cancellables)

        // Create menu bar icon based on persisted setting
        syncMenuBarIconVisibility()

        AppSettings.shared.$hideMenuBarIcon
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncMenuBarIconVisibility()
            }
            .store(in: &cancellables)

        // Live size changes for the compact panel (a no-op until the panel exists; it reads the setting on creation)
        AppSettings.shared.$compactScale
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] scale in self?.compactPanel?.applyScale(scale) }
            .store(in: &cancellables)

        configureSystemHelpMenuItem()

        // Request local notification permission for completion notifications
        requestNotificationPermissionIfNeeded()

        // Initialize permissions state for UI
        refreshPermissionStatus()
        
        // Don't request permissions on launch - let them be requested naturally on first recording
        // This avoids hanging when user clicks "Reopen" after granting Screen Recording permission

        // Reset any meetings stuck in "in progress" from a previous interrupted session
        transcriptionManager.recoverInterruptedTranscriptions()

        // Logout/shutdown/restart detection (quit confirmation is skipped for these)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWillPowerOff),
            name: NSWorkspace.willPowerOffNotification,
            object: nil
        )

        // A recording does not survive sleep: stop it explicitly and say why
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemWillSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )

        // Recover transcriptions interrupted by system sleep
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )

        // One-time migration: seed speed factor statistics from existing completed meetings
        migrateTranscriptionSpeedFactorsIfNeeded()

        // Auto-delete old recordings if configured
        cleanupOldMeetingsIfNeeded()
        scheduleCleanupTimer()

        // Start CLI API server if enabled
        syncCLIAPIServer()
        AppSettings.shared.$cliAPIEnabled
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncCLIAPIServer() }
            .store(in: &cancellables)
        AppSettings.shared.$cliAPIPort
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncCLIAPIServer() }
            .store(in: &cancellables)

        // Start device tracking for analytics
        Heartbeat.start()

        updateChecker.$knownUpdate
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateMenu()
            }
            .store(in: &cancellables)

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.updateChecker.checkForUpdatesIfNeeded(
                automaticChecksEnabled: AppSettings.shared.updatesCheckEnabled,
                intervalDays: AppSettings.updateCheckIntervalDays
            )
            self.updateMenu()
            self.presentWhatsNewIfNeeded()
        }

        if storeWasRecovered {
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Database Recovered"
                alert.informativeText = "The meetings database was corrupted and could not be opened. A new empty database has been created.\n\nYour audio recordings are still on disk — only the database entries were lost. A backup of the corrupted database was saved in Application Support/BoringMeeting/."
                alert.alertStyle = .warning
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        }

        sweepOrphanedRecordingFolders()
    }

    // MARK: - Orphan sweep

    /// Names of the recording folders referenced by meetings. Nil if the fetch fails.
    private func knownRecordingFolderNames() -> Set<String>? {
        var descriptor = FetchDescriptor<Meeting>()
        descriptor.propertiesToFetch = [\.audioFilePath]
        guard let meetings = try? modelContainer.mainContext.fetch(descriptor) else { return nil }
        return Set(meetings.flatMap { OrphanPolicy.knownFolderNames(fromAudioPath: $0.audioFilePath) })
    }

    /// Cheap per-folder check: true if any meeting's path mentions the folder (substring match, so conservative).
    /// Returns true when the fetch fails.
    private func isRecordingFolderReferenced(_ name: String) -> Bool {
        var descriptor = FetchDescriptor<Meeting>(
            predicate: #Predicate { $0.audioFilePath.contains(name) }
        )
        descriptor.fetchLimit = 1
        descriptor.propertiesToFetch = [\.audioFilePath]
        guard let found = try? modelContainer.mainContext.fetch(descriptor) else { return true }
        return !found.isEmpty
    }

    /// Unreferenced recording folders that still hold audio (shown in Settings). Zero while a recording is active.
    func unfinishedRecordingFolders() async -> [RecordingFolderInfo] {
        guard phase == .idle, let known = knownRecordingFolderNames() else { return [] }
        let root = AppSettings.recordingsRootURL
        return await Task.detached(priority: .utility) {
            let folders = RecordingsFolderScanner.scan(root: root)
            return OrphanPolicy.unfinishedFolders(folders: folders, knownFolderNames: known, now: Date())
        }.value
    }

    /// Silently removes `recording_*` folders that no meeting references (only folders without audio; never uses the Trash).
    private func sweepOrphanedRecordingFolders() {
        // After a database recovery every folder lacks a row: never delete anything then.
        guard !storeWasRecovered, phase == .idle,
              let known = knownRecordingFolderNames(),
              let meetingCount = try? modelContainer.mainContext.fetchCount(FetchDescriptor<Meeting>()) else { return }

        let root = AppSettings.recordingsRootURL
        Task.detached(priority: .utility) { [weak self] in
            let folders = RecordingsFolderScanner.scan(root: root)
            if OrphanPolicy.shouldSkipSweep(meetingCount: meetingCount, folderCount: folders.count) {
                print("[OrphanSweep] Skipped: no meetings in the store but \(folders.count) recording folder(s) on disk")
                return
            }
            let plan = OrphanPolicy.plan(
                folders: folders,
                knownFolderNames: known,
                now: Date()
            )
            let fm = FileManager.default
            for item in plan {
                // Re-check right before acting: no active recording, still unreferenced.
                let allowed = await MainActor.run { [weak self] () -> Bool in
                    guard let self, self.phase == .idle else { return false }
                    return !self.isRecordingFolderReferenced(item.folder.name)
                }
                guard allowed else { continue }

                switch item.action {
                case .deleteOutright:
                    do {
                        try fm.removeItem(at: item.folder.url)
                        print("[OrphanSweep] Deleted \(item.folder.name)")
                    } catch {
                        print("[OrphanSweep] Delete failed for \(item.folder.name): \(error)")
                    }
                case .keepUnfinished:
                    print("[OrphanSweep] Kept unfinished recording \(item.folder.name)")
                }
            }
        }
    }

    private func configureSystemHelpMenuItem() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let helpMenu = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "Help" })?.submenu else { return }
            guard let helpItem = helpMenu.items.first(where: { $0.title == "BoringMeeting Help" }) else { return }

            helpItem.target = self
            helpItem.action = #selector(openAboutFromSystemHelp)
        }
    }
    
    /// Called by MainWindowAccessor when the main window gets attached to the view hierarchy.
    func registerMainWindow(_ window: NSWindow) {
        compactLog.debug("registerMainWindow window=\(describe(window), privacy: .public) previousHandle=\(describe(self.recordingsWindow), privacy: .public) pendingPanelHide=\(self.pendingPanelHide, privacy: .public)")
        recordingsWindow = window
        // SwiftUI frame(minWidth/minHeight) is only a layout hint, not an NSWindow constraint.
        window.minSize = NSSize(width: 920, height: 500)
        // Standard system show/hide animation for the swap with the compact panel.
        window.animationBehavior = .documentWindow
        observeMainWindow(window)
        if pendingPanelHide {
            pendingPanelHide = false
            compactPanel?.setVisible(false)
        }
    }

    /// The window can come back by paths we do not control (Dock, Window menu, Cmd-Tab): leave compact mode then.
    private func observeMainWindow(_ window: NSWindow) {
        let center = NotificationCenter.default
        for token in mainWindowObservers { center.removeObserver(token) }
        mainWindowObservers.removeAll()
        let names: [Notification.Name] = [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification]
        for name in names {
            let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    compactLog.debug("mainWindowObserver \(name.rawValue, privacy: .public) mode=\(String(describing: self.compactMode), privacy: .public) window=\(describe(self.recordingsWindow), privacy: .public)")
                    guard self.compactMode == .compact,
                          let window = self.recordingsWindow, window.isVisible else { return }
                    self.applyCompact(.mainWindowBecameVisible)
                }
            }
            mainWindowObservers.append(token)
        }
    }

    // MARK: - Compact mode

    func enterCompactMode() { applyCompact(.enterRequested) }
    func exitCompactMode() { applyCompact(.exitRequested) }

    func toggleCompactMode() {
        if compactMode == .compact { exitCompactMode() } else { enterCompactMode() }
    }

    @objc private func toggleCompactModeFromMenu() { toggleCompactMode() }

    @objc private func showRecordingsFromMenu() { exitCompactMode() }

    /// Runs the pure reducer and executes the effects. Enter: panel first, then hide the window.
    /// Exit: window first, then hide the panel, so at least one surface is always visible.
    private func applyCompact(_ event: CompactEvent) {
        let (newMode, effects) = CompactMode.next(compactMode, event)
        compactLog.debug("applyCompact event=\(String(describing: event), privacy: .public) old=\(String(describing: self.compactMode), privacy: .public) new=\(String(describing: newMode), privacy: .public) panelVisible=\(String(describing: effects.panelVisible), privacy: .public) mainWindow=\(String(describing: effects.mainWindow), privacy: .public) handle=\(describe(self.recordingsWindow), privacy: .public)")
        // Leaving compact with a pending dropout notice: clear the flag first so the SwiftUI alert cannot also
        // present, then show one NSAlert after the window is back.
        var interruptedNotice: String?
        if compactMode == .compact, newMode == .full, showRecordingInterruptedAlert {
            interruptedNotice = recordingInterruptedMessage
            showRecordingInterruptedAlert = false
        }
        compactMode = newMode
        if effects.panelVisible == true {
            pendingPanelHide = false
            ensureCompactPanel().setVisible(true)
        }
        switch effects.mainWindow {
        case .show: showMainWindow()
        case .hide: hideMainWindow()
        case .none: break
        }
        if effects.panelVisible == false {
            if effects.mainWindow == .show, !(recordingsWindow.map { $0.isVisible || $0.isMiniaturized } ?? false) {
                // No window handle (closed with the red button): keep the panel until the reopened window registers.
                pendingPanelHide = true
            } else {
                compactPanel?.setVisible(false)
            }
        }
        updateMenu()
        if let message = interruptedNotice {
            DispatchQueue.main.async { [weak self] in
                self?.presentRecordingInterruptedAlert(message: message)
            }
        }
    }

    private func presentRecordingInterruptedAlert(message: String) {
        guard !terminationPending else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Recording Stopped"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func ensureCompactPanel() -> CompactPanelController {
        if let compactPanel {
            compactLog.debug("ensureCompactPanel reused")
            return compactPanel
        }
        compactLog.debug("ensureCompactPanel creating")
        let level = audioCaptureManager?.$inputLevel.eraseToAnyPublisher()
            ?? Empty<Float, Never>(completeImmediately: false).eraseToAnyPublisher()
        let panel = CompactPanelController(
            state: currentCompactState(),
            level: level,
            scale: AppSettings.shared.compactScale,
            onPrimary: { [weak self] in self?.compactPrimaryAction() },
            onExpand: { [weak self] in self?.exitCompactMode() }
        )
        compactPanel = panel
        // @Published publishes in willSet: hop to the next run loop turn so the values are already stored.
        compactStateCancellable = Publishers.MergeMany(
            $phase.map { _ in () }.eraseToAnyPublisher(),
            $recordingDuration.map { _ in () }.eraseToAnyPublisher(),
            $showRecordingInterruptedAlert.map { _ in () }.eraseToAnyPublisher(),
            $recordingInterruptedMessage.map { _ in () }.eraseToAnyPublisher(),
            $sourceHint.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] in
            guard let self else { return }
            self.compactPanel?.setState(self.currentCompactState())
            self.compactPanel?.setHint(self.sourceHint)
        }
        panel.setHint(sourceHint)
        return panel
    }

    private func currentCompactState() -> CompactRecorderState {
        CompactRecorderState(
            phase: phase,
            elapsed: recordingDuration,
            interruptedMessage: showRecordingInterruptedAlert ? recordingInterruptedMessage : nil
        )
    }

    /// Same entry points as the menu bar item; a click while starting cancels the start.
    private func compactPrimaryAction() {
        switch currentCompactState().primaryAction {
        case .start: startRecordingFromUI()
        case .stop: stopRecordingFromUI()
        case .none: break
        }
    }

    /// Menu bar app: it must keep running with no windows (compact mode hides the main window, the red button closes it).
    /// SwiftUI's single `Window` scene otherwise quits the app when the last regular window goes away.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        compactLog.debug("applicationShouldTerminateAfterLastWindowClosed asked mode=\(String(describing: self.compactMode), privacy: .public) handle=\(describe(self.recordingsWindow), privacy: .public) -> false")
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        endRecordingSleepActivity()
        compactPanel?.tearDown()
    }

    /// Brings the main window to the front, reopening the scene if the window is gone.
    @objc func showMainWindow() {
        compactLog.debug("showMainWindow before handle=\(describe(self.recordingsWindow), privacy: .public) hasOpenAction=\(self.openMainWindowAction != nil, privacy: .public)")
        NSApp.activate(ignoringOtherApps: true)
        guard let window = recordingsWindow else {
            openMainWindowAction?()
            return
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        compactLog.debug("showMainWindow after handle=\(describe(window), privacy: .public)")
    }

    /// Hides the main window without closing it (never close(): that would destroy the handle).
    func hideMainWindow() {
        compactLog.debug("hideMainWindow before handle=\(describe(self.recordingsWindow), privacy: .public)")
        recordingsWindow?.orderOut(nil)
        compactLog.debug("hideMainWindow after handle=\(describe(self.recordingsWindow), privacy: .public)")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        compactLog.debug("applicationShouldHandleReopen hasVisibleWindows=\(flag, privacy: .public) mode=\(String(describing: self.compactMode), privacy: .public) handle=\(describe(self.recordingsWindow), privacy: .public)")
        if compactMode == .compact {
            applyCompact(.exitRequested)
            // applyCompact already requested a reopen when the handle is gone: one request only.
            return false
        }
        guard let window = recordingsWindow else {
            // Window is gone: let SwiftUI reopen the scene.
            return true
        }
        if !window.isVisible || window.isMiniaturized {
            showMainWindow()
        }
        return false
    }

    /// Setup dropdown menu
    private func setupMenu() {
        guard statusItem != nil else { return }
        let menu = NSMenu()
        
        // Recording button (changes based on state)
        let recordItem = NSMenuItem(
            title: isRecording ? "● Stop Recording" : "Start Recording",
            action: #selector(toggleRecording),
            keyEquivalent: "r"
        )
        recordItem.tag = 100 // Tag to find and update later
        
        // Set icon for menu item
        if !isRecording {
            recordItem.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
        } else {
            recordItem.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)
        }
        
        menu.addItem(recordItem)
        
        // Separator
        menu.addItem(NSMenuItem.separator())
        
        // Show Recordings
        let showItem = NSMenuItem(
            title: "Show Recordings",
            action: #selector(showRecordingsFromMenu),
            keyEquivalent: ""
        )
        showItem.target = self
        showItem.image = NSImage(systemSymbolName: "list.bullet.rectangle", accessibilityDescription: nil)
        menu.addItem(showItem)

        // Compact Mode (checkmark while active)
        let compactItem = NSMenuItem(
            title: "Compact Mode",
            action: #selector(toggleCompactModeFromMenu),
            keyEquivalent: ""
        )
        compactItem.tag = 300
        compactItem.target = self
        compactItem.state = compactMode == .compact ? .on : .off
        compactItem.image = NSImage(systemSymbolName: "pip.enter", accessibilityDescription: nil)
        menu.addItem(compactItem)

        // Settings
        let settingsItem = NSMenuItem(
            title: "Settings...",
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settingsItem.tag = 200
        settingsItem.image = settingsMenuImage(showBadge: updateChecker.hasKnownUpdate)
        menu.addItem(settingsItem)
        
        // Separator
        menu.addItem(NSMenuItem.separator())
        
        // Quit button
        let quitItem = NSMenuItem(
            title: "Quit BoringMeeting",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        menu.addItem(quitItem)
        
        statusItem?.menu = menu
    }

    private func ensureStatusItem() {
        guard statusItem == nil else { return }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem?.button {
            let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            button.image = NSImage(systemSymbolName: "waveform.and.mic", accessibilityDescription: "BoringMeeting")?.withSymbolConfiguration(config)
        }

        setupMenu()
        updateMenuBarIcon()
    }

    private func removeStatusItem() {
        guard let statusItem else { return }
        NSStatusBar.system.removeStatusItem(statusItem)
        self.statusItem = nil
    }

    private func syncCLIAPIServer() {
        let settings = AppSettings.shared
        if settings.cliAPIEnabled {
            cliAPIServer.start(on: settings.cliAPIPort)
        } else {
            cliAPIServer.stop()
        }
    }

    private func syncMenuBarIconVisibility() {
        let hideMenuBarIcon = AppSettings.shared.hideMenuBarIcon

        if hideMenuBarIcon {
            if isRecording || isFinalizingRecording {
                ensureStatusItem()
                updateMenu()
                return
            }
            removeStatusItem()
            return
        }

        ensureStatusItem()
        updateMenu()
    }
    
    /// Toggle recording on/off
    @objc func toggleRecording() {
        toggleRecordingFromUI()
    }

    /// Start recording from SwiftUI actions (toolbar/commands)
    func startRecordingFromUI() {
        guard phase == .idle, !terminationPending else { return }

        print("▶️ UI requested recording start")

        // Permission gate
        refreshPermissionStatus()
        switch PermissionGate.evaluate(mic: currentMicState(), screen: currentScreenState()) {
        case .proceed:
            break
        case .waitForSystemPrompt:
            requestPermissionsIfNeeded()
            print("⛔️ Recording start waiting for the system permission prompt")
            return
        case .blocked(let failure):
            print("⛔️ Recording start blocked by permission gate: \(failure.title)")
            presentStartFailureAlert(failure)
            return
        }

        // Preflight confirmations (warn only, never block)
        let confirmations = RecordingPreflight.confirmations(
            freeBytes: availableDiskBytes(),
            transcriptionActive: transcriptionManager.hasActiveWork,
            warnEnabled: AppSettings.shared.warnRecordingDuringTranscription
        )
        for confirmation in confirmations {
            switch confirmation {
            case .transcriptionRunning:
                guard confirmTranscriptionRunning() else {
                    print("⛔️ Recording start cancelled at transcription warning")
                    return
                }
            case .lowDisk(let freeBytes):
                guard confirmLowDiskSpace(freeBytes: freeBytes) else {
                    print("⛔️ Recording start cancelled at low disk space warning")
                    return
                }
            }
        }

        beginStart()
    }

    /// Stop recording from SwiftUI actions (toolbar/main screen)
    func stopRecordingFromUI() {
        requestStop()
    }

    /// Toggle recording from SwiftUI actions
    func toggleRecordingFromUI() {
        if phase.showsAsRecording {
            stopRecordingFromUI()
        } else {
            startRecordingFromUI()
        }
    }

    var allPermissionsGranted: Bool {
        microphoneAuthorized && screenCaptureAuthorized
    }

    func refreshPermissionStatus() {
        microphoneAuthorized = isMicrophoneAuthorized()
        screenCaptureAuthorized = isScreenCaptureAuthorized()
    }

    func requestPermissionsFromUI() {
        requestPermissionsIfNeeded()
        refreshPermissionStatus()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
            Task { @MainActor in
                self?.refreshPermissionStatus()
            }
        }
    }

    func openPermissionSettingsFromUI() {
        openPermissionSettings()
    }
    
    private func apply(_ event: RecordingEvent) {
        phase = RecordingPhase.next(phase, event)
    }

    /// Idle: no assertion. Any other phase: exactly one assertion, held until the phase is idle again.
    private func updateRecordingSleepActivity() {
        if phase.isActive {
            guard recordingSleepActivity == nil else { return }
            recordingSleepActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Recording audio"
            )
        } else {
            endRecordingSleepActivity()
        }
    }

    private func endRecordingSleepActivity() {
        guard let activity = recordingSleepActivity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        recordingSleepActivity = nil
    }

    /// Start recording: the capture start runs in a cancellable task with one retry for transient failures.
    private func beginStart() {
        apply(.startRequested)
        recordingDuration = 0
        showRecordingInterruptedAlert = false
        pendingStopReason = nil
        earlyCaptureIssue = nil

        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let audioCaptureManager = self.audioCaptureManager else {
                self.apply(.startFailed)
                return
            }

            var attempt = 1
            while true {
                do {
                    try await audioCaptureManager.startRecording()
                    self.handleStartSucceeded()
                    return
                } catch {
                    if StartRetryPolicy.shouldRetry(error: error, attempt: attempt), !Task.isCancelled {
                        print("⚠️ Recording start failed (attempt \(attempt)), retrying: \(error.localizedDescription)")
                        attempt += 1
                        try? await Task.sleep(for: .seconds(StartRetryPolicy.delay))
                        if Task.isCancelled {
                            self.handleStartFailed(CancellationError())
                            return
                        }
                        continue
                    }
                    self.handleStartFailed(error)
                    return
                }
            }
        }
    }

    private func handleStartSucceeded() {
        print("✅ Audio recording started successfully")
        startTask = nil
        recordingStartTime = Date()
        recordingDuration = 0
        apply(.startSucceeded)
        let earlyIssue = earlyCaptureIssue
        earlyCaptureIssue = nil

        if phase == .stopping {
            // Stop was requested while starting: finish the capture that just started.
            runStopPipeline()
            return
        }

        print("🔴 Recording started")
        autoEnterCompactIfNeeded()
        recordingTimer?.invalidate()
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.updateRecordingDuration()
            }
        }

        // A loss reported before the phase became `.recording` was held back; handle it now (it clears itself:
        // the first handling stops the recording; the manager reports only a write error or the all-lost stop, once).
        if let earlyIssue { handleCaptureIssue(earlyIssue) }
    }

    /// Opt-in: switch to compact mode once a recording has really started.
    private func autoEnterCompactIfNeeded() {
        let windowState: MainWindowState
        if let window = recordingsWindow {
            if window.styleMask.contains(.fullScreen) { windowState = .fullScreen }
            else if window.isMiniaturized { windowState = .miniaturized }
            else { windowState = window.isVisible ? .visible : .hidden }
        } else {
            windowState = .none
        }
        let context = AutoCompactContext(
            enabled: AppSettings.shared.autoCompactOnRecordingStart,
            mode: compactMode,
            phase: phase,
            terminationPending: terminationPending,
            mainWindow: windowState,
            mainWindowHasSheet: recordingsWindow?.attachedSheet != nil
        )
        if AutoCompactPolicy.onRecordingStarted(context) == .enter {
            applyCompact(.enterRequested)
        }
    }

    private func handleStartFailed(_ error: Error) {
        print("❌ Failed to start recording: \(error.localizedDescription)")
        let stopWasRequested = phase == .stopping
        startTask = nil
        earlyCaptureIssue = nil
        recordingTimer?.invalidate()
        recordingTimer = nil
        apply(.startFailed)

        guard !stopWasRequested,
              let failure = RecordingStartFailure.make(error: error, mic: currentMicState()) else { return }
        presentStartFailureAlert(failure)
    }

    /// Stop recording (menu, UI, source dropout, quit)
    private func requestStop() {
        switch phase {
        case .starting:
            apply(.stopRequested)
            startTask?.cancel()
        case .recording:
            apply(.stopRequested)
            recordingTimer?.invalidate()
            recordingTimer = nil
            if let start = recordingStartTime {
                recordingDuration = Date().timeIntervalSince(start)
            }
            print("⏹ Recording stopped - Duration: \(formatDuration(recordingDuration))")
            runStopPipeline()
        case .idle, .stopping:
            return
        }
    }

    /// Finalize the capture, save the meeting. Phase must be `.stopping`.
    private func runStopPipeline() {
        guard let audioCaptureManager = audioCaptureManager else {
            apply(.stopFinished)
            presentPendingStopMessage(saved: false)
            return
        }

        if let start = recordingStartTime {
            recordingDuration = Date().timeIntervalSince(start)
        }

        stopTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await audioCaptureManager.stopRecording()
            let saved = self.handleStopResult(result)
            self.recordingStartTime = nil
            self.stopTask = nil
            self.apply(.stopFinished)
            self.presentPendingStopMessage(saved: saved)
        }
    }

    /// A forced stop shows its message (and posts the local notification) only after the stop pipeline finished.
    /// `saved` is false when the recording could not be saved; the text then makes no "saved" claim.
    private func presentPendingStopMessage(saved: Bool) {
        guard let reason = pendingStopReason else { return }
        pendingStopReason = nil
        recordingInterruptedMessage = SourceLossPolicy.message(for: reason, saved: saved)
        showRecordingInterruptedAlert = true
        notifyForcedStopIfNeeded(reason, saved: saved)
    }

    /// Duration stored with the meeting. For the all-lost forced stop it is the moment the last source went away
    /// (the same time the stop message names): the grace period after that holds no audio. Other stops use the wall clock.
    private func savedDuration() -> TimeInterval {
        if case .sourcesLost(let loss)? = pendingStopReason {
            return min(max(0, loss.atElapsed), recordingDuration)
        }
        return recordingDuration
    }

    /// Returns false when the recording could not be saved.
    @discardableResult
    private func handleStopResult(_ result: RecordingStopResult) -> Bool {
        switch result {
        case .saved(let url):
            saveMeeting(audioURL: url, duration: savedDuration())
            print("✅ Recording saved successfully")
            // A forced stop already posted its own notification
            if pendingStopReason == nil { deliverRecordingCompletedNotification() }
            return true
        case .savedMicOnlyAfterMixFailure(let url):
            saveMeeting(audioURL: url, duration: savedDuration())
            print("⚠️ Recording saved with microphone track only (mix failed)")
            if pendingStopReason == nil { deliverRecordingCompletedNotification() }
            presentInfoAlert(
                title: "Recording saved without system audio",
                message: "The microphone and system audio could not be combined, so the meeting contains the microphone track only. The recording was saved."
            )
            return true
        case .savedSystemOnlyAfterMixFailure(let url):
            saveMeeting(audioURL: url, duration: savedDuration())
            print("⚠️ Recording saved with system audio track only (mix failed, microphone track unusable)")
            if pendingStopReason == nil { deliverRecordingCompletedNotification() }
            presentInfoAlert(
                title: "Recording saved without the microphone",
                message: "The microphone track could not be used, so the meeting contains the system audio track only. The recording was saved."
            )
            return true
        case .failed:
            print("❌ Failed to get recording URL")
            // A forced stop shows one alert (the forced-stop message with saved: false) instead of a second one
            guard pendingStopReason == nil else { return false }
            presentInfoAlert(
                title: "Recording could not be saved",
                message: "The recording could not be finalized. Any audio that was captured is kept in the recordings folder and listed under unfinished recordings in Settings. Check that the disk has free space and try again."
            )
            return false
        }
    }

    /// Seconds since the recording started.
    private func recordingElapsed() -> TimeInterval {
        recordingStartTime.map { Date().timeIntervalSince($0) } ?? recordingDuration
    }

    /// Any lost source, a write error or sleep ends the recording: explicit stop, everything recorded so far is saved.
    /// The message is shown after the save; there is no automatic restart.
    private func handleCaptureIssue(_ issue: CaptureIssue) {
        // A second loss that arrives while the forced stop is already running: same stop, message names both.
        if phase == .stopping, case .sourcesLost(let loss) = issue,
           case .sourcesLost(let existing)? = pendingStopReason {
            pendingStopReason = .sourcesLost(existing.merged(with: loss))
            return
        }

        // Reported between the capture becoming active and the phase becoming `.recording`: keep it for the replay.
        if phase == .starting {
            if case .sourcesLost(let new) = issue, case .sourcesLost(let held)? = earlyCaptureIssue {
                earlyCaptureIssue = .sourcesLost(held.merged(with: new))
            } else if earlyCaptureIssue == nil {
                earlyCaptureIssue = issue
            }
            return
        }

        let captured = audioCaptureManager?.capturedSources ?? []
        guard case .stop(let reason) = SourceLossPolicy.decide(issue: issue, phase: phase, captured: captured) else { return }

        print("⚠️ Stopping recording after capture issue: \(issue)")

        updateRecordingDuration()
        pendingStopReason = reason

        requestStop()
    }

    private func notifyForcedStopIfNeeded(_ reason: StopReason, saved: Bool) {
        let mainWindowVisible = compactMode == .full && (recordingsWindow?.isVisible ?? false)
        guard ForcedStopNotificationPolicy.shouldNotify(reason: reason, appIsActive: NSApp.isActive,
                                                        mainWindowVisible: mainWindowVisible) else { return }
        let content = ForcedStopNotificationPolicy.content(for: reason, saved: saved)
        deliverNotification(title: content.title, body: content.body)
    }

    // MARK: - Alerts and preflight

    private func currentMicState() -> PermissionState {
        PermissionState(avStatus: AVCaptureDevice.authorizationStatus(for: .audio))
    }

    private func currentScreenState() -> PermissionState {
        PermissionState(screenPreflightGranted: CGPreflightScreenCaptureAccess(), requestedBefore: screenAccessRequested)
    }

    /// Free bytes on the volume holding the recordings, nil if it cannot be read.
    private func availableDiskBytes() -> Int64? {
        guard let root = try? AppSettings.ensureRecordingsRootExists() else { return nil }
        let values = try? root.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage { return important }
        if let available = values?.volumeAvailableCapacity { return Int64(available) }
        return nil
    }

    /// Warns that a transcription is running. Returns true when the user chooses Start Anyway.
    private func confirmTranscriptionRunning() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Transcription is running"
        alert.informativeText = "A transcription is in progress. Recording now may slow down your Mac and affect recording quality. The transcription will continue, and any queued recordings will wait until this recording ends."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Start Anyway")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Warns about low disk space. Returns true when the user chooses to record anyway.
    private func confirmLowDiskSpace(freeBytes: Int64) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Low disk space"
        alert.informativeText = DiskSpace.lowSpaceMessage(freeBytes: freeBytes)
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Record Anyway")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func presentStartFailureAlert(_ failure: RecordingStartFailure) {
        guard !terminationPending else {
            print("⚠️ \(failure.title) (alert skipped while quitting)")
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = failure.title
        alert.informativeText = failure.message
        alert.alertStyle = .warning
        if failure.pane != nil {
            alert.addButton(withTitle: "Open Settings")
            alert.addButton(withTitle: "Cancel")
        } else {
            alert.addButton(withTitle: "OK")
        }
        if alert.runModal() == .alertFirstButtonReturn, let pane = failure.pane {
            NSWorkspace.shared.open(pane.url)
        }
    }

    private func presentInfoAlert(title: String, message: String) {
        guard !terminationPending else {
            print("⚠️ \(title) (alert skipped while quitting)")
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Save meeting to database
    private func saveMeeting(audioURL: URL, duration: TimeInterval) {
        let modelContext = modelContainer.mainContext
        
        // Get file size
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: audioURL.path)[.size] as? Int64) ?? 0
        
        // Create relative path from storage root for reliable reopen/delete
        let relativePath = makeRelativeAudioPath(from: audioURL)
        
        // Create meeting object
        let settings = AppSettings.shared
        let meeting = Meeting(
            date: recordingStartTime ?? Date(),
            duration: duration,
            audioFilePath: relativePath,
            title: settings.generateRecordingTitle(for: recordingStartTime ?? Date())
        )
        meeting.fileSize = fileSize
        
        // Insert into database
        modelContext.insert(meeting)
        
        do {
            try modelContext.save()
            print("✅ Meeting saved to database: \(meeting.title)")
        } catch {
            print("❌ Failed to save meeting: \(error.localizedDescription)")
            presentInfoAlert(
                title: "Failed to Save Meeting",
                message: "The recording was saved to disk but could not be added to the database. The audio file stays in the recordings folder and will be listed under unfinished recordings in Settings.\n\nError: \(error.localizedDescription)"
            )
        }
    }
    
    /// Update recording duration and menu
    private func updateRecordingDuration() {
        guard let startTime = recordingStartTime else { return }
        recordingDuration = Date().timeIntervalSince(startTime)
        updateMenu()
    }
    
    /// Update menu items based on current state
    private func updateMenu() {
        guard let menu = statusItem?.menu else { return }
        
        // Find and update recording button
        if let recordItem = menu.item(withTag: 100) {
            if isRecording {
                let duration = formatDuration(recordingDuration)
                recordItem.title = "● Stop Recording \(duration)"
                recordItem.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)
            } else if isFinalizingRecording {
                recordItem.title = "Finishing Recording…"
                recordItem.image = NSImage(systemSymbolName: "hourglass", accessibilityDescription: nil)
            } else {
                recordItem.title = "Start Recording"
                recordItem.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
            }
        }

        if let settingsItem = menu.item(withTag: 200) {
            settingsItem.image = settingsMenuImage(showBadge: updateChecker.hasKnownUpdate)
        }

        menu.item(withTag: 300)?.state = compactMode == .compact ? .on : .off
        
        // Update menu bar icon to show recording state
        updateMenuBarIcon()
    }
    
    /// Update menu bar icon based on recording state
    private func updateMenuBarIcon() {
        guard let button = statusItem?.button else { return }
        let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        guard let base = NSImage(systemSymbolName: "waveform.and.mic", accessibilityDescription: "BoringMeeting")?
            .withSymbolConfiguration(config) else { return }

        if isRecording {
            button.image = menuBarIconWithDot(base: base)
            button.contentTintColor = nil
        } else {
            button.image = base
            button.contentTintColor = nil
        }
    }

    private func menuBarIconWithDot(base: NSImage) -> NSImage {
        let dotDiameter: CGFloat = 5
        let padding: CGFloat = 2
        let totalWidth = base.size.width + dotDiameter + padding
        let totalHeight = base.size.height

        let result = NSImage(size: NSSize(width: totalWidth, height: totalHeight), flipped: false) { _ in
            base.draw(in: NSRect(origin: .zero, size: base.size))

            let dotX = base.size.width + padding - 1
            let dotY = totalHeight - dotDiameter  // top-right corner
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: dotX, y: dotY, width: dotDiameter, height: dotDiameter)).fill()
            return true
        }
        result.isTemplate = false
        return result
    }

    private func settingsMenuImage(showBadge: Bool) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        guard let base = NSImage(systemSymbolName: "gear", accessibilityDescription: nil)?.withSymbolConfiguration(config) else {
            return nil
        }

        guard showBadge else {
            return base
        }

        let dotDiameter: CGFloat = 5
        let result = NSImage(size: base.size, flipped: false) { _ in
            base.draw(in: NSRect(origin: .zero, size: base.size))

            let dotX = max(base.size.width - dotDiameter - 1, 0)
            let dotY = max(base.size.height - dotDiameter - 1, 0)

            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: dotX, y: dotY, width: dotDiameter, height: dotDiameter)).fill()
            return true
        }
        result.isTemplate = false
        return result
    }
    
    /// Format duration as MM:SS
    private func formatDuration(_ duration: TimeInterval) -> String {
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
    
    /// Open settings window
    @objc func openSettings() {
        openSettingsWindow(tab: updateChecker.hasKnownUpdate ? .about : .general)
    }

    @objc private func openAboutFromSystemHelp() {
        openSettingsWindow(tab: .about)
    }

    private func makeSettingsRootView(tab: SettingsTab) -> AnyView {
        AnyView(
            SettingsView(initialTab: tab)
                .environmentObject(aiModelManager)
                .environmentObject(updateChecker)
                .environmentObject(self)
        )
    }

    private func presentWhatsNewIfNeeded() {
        guard whatsNewService.shouldShowOnLaunch(settings: .shared) else { return }
        presentWhatsNew(force: false)
    }

    func presentWhatsNew(force: Bool) {
        guard let release = whatsNewService.currentReleaseNote() else { return }

        if !force && !whatsNewService.shouldShowOnLaunch(settings: .shared) {
            return
        }

        suppressWhatsNewForCurrentVersion = whatsNewService.isSuppressedForCurrentVersion(settings: .shared)
        whatsNewService.markSeen(release.version, settings: .shared)
        openWhatsNewWindow(for: release)
    }

    func dismissWhatsNew(savePreference: Bool = true) {
        if savePreference {
            whatsNewService.setSuppressedForCurrentVersion(suppressWhatsNewForCurrentVersion, settings: .shared)
        }
        whatsNewWindow?.close()
    }

    func openVersionsHistory() {
        NSApp.activate(ignoringOtherApps: true)
        let historyView = AnyView(VersionsHistoryView(releases: whatsNewService.allReleaseNotes()))

        if let window = versionsHistoryWindow {
            if let hostingController = window.contentViewController as? NSHostingController<AnyView> {
                hostingController.rootView = historyView
            } else {
                window.contentViewController = NSHostingController(rootView: historyView)
            }
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hostingController = NSHostingController(rootView: historyView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Versions history"
        window.setContentSize(NSSize(width: 640, height: 520))
        window.styleMask = [.titled, .closable, .resizable]
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self

        versionsHistoryWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    private func openWhatsNewWindow(for release: WhatsNewService.ReleaseNote) {
        NSApp.activate(ignoringOtherApps: true)

        let content = AnyView(
            WhatsNewWindowContent(
                appDelegate: self,
                release: release,
                onContinue: { [weak self] in
                    self?.dismissWhatsNew(savePreference: true)
                }
            )
        )

        if let window = whatsNewWindow {
            if let hostingController = window.contentViewController as? NSHostingController<AnyView> {
                hostingController.rootView = content
            } else {
                window.contentViewController = NSHostingController(rootView: content)
            }
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hostingController = NSHostingController(rootView: content)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "What's New"
        window.setContentSize(NSSize(width: 560, height: 420))
        window.styleMask = [.titled, .closable]
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self

        whatsNewWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    func openSettingsWindow(tab: SettingsTab) {
        NSApp.activate(ignoringOtherApps: true)
        let settingsView = makeSettingsRootView(tab: tab)
        
        // If window exists, just show it
        if let window = settingsWindow {
            if let hostingController = window.contentViewController as? NSHostingController<AnyView> {
                hostingController.rootView = settingsView
            } else {
                window.contentViewController = NSHostingController(rootView: settingsView)
            }
            window.makeKeyAndOrderFront(nil)
            return
        }
        
        // Create new settings window
        let hostingController = NSHostingController(rootView: settingsView)
        
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Settings"
        window.setContentSize(NSSize(width: 500, height: 400))
        window.styleMask = [.titled, .closable]
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self
        
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else {
            return
        }

        if closingWindow === settingsWindow {
            updateChecker.resetManualCheckState()
            return
        }

        if closingWindow === whatsNewWindow {
            // Closing via window controls should not change persisted preference.
            suppressWhatsNewForCurrentVersion = whatsNewService.isSuppressedForCurrentVersion(settings: .shared)
            return
        }
    }
    
    /// Handle application termination
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationPending { return .terminateLater }

        let action = TerminationPlan.decide(
            phase: phase,
            isSystemQuit: TerminationPlan.isSystemQuit(reasonCode: currentQuitReason(), powerOffNotified: powerOffNotified)
        )

        switch action {
        case .terminateNow:
            return .terminateNow
        case .confirmThenFinalize:
            // In compact mode no window of ours is visible and the app may be inactive (status menu quit):
            // bring it forward so the confirmation is not hidden behind the call app.
            if compactMode == .compact {
                NSApp.activate(ignoringOtherApps: true)
            }
            let alert = NSAlert()
            alert.messageText = "Recording in progress"
            alert.informativeText = "Stop recording and quit?"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Stop & Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else {
                return .terminateCancel
            }
        case .finalizeWithoutPrompt, .waitForFinalize:
            break
        }

        terminationPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.phase == .starting || self.phase == .recording {
                self.requestStop()
            }
            await self.waitForIdlePhase(timeout: TerminationPlan.timeout)
            if self.terminationReplied.fire() {
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    /// Waits until the recording phase is idle, or the timeout elapses.
    private func waitForIdlePhase(timeout: TimeInterval) async {
        guard phase != .idle else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor [weak self] in
                guard let self else { return }
                for await value in self.$phase.values where value == .idle { return }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// Reason of the quit Apple event (shutdown, restart, logout), nil for a plain quit.
    private func currentQuitReason() -> UInt32? {
        NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?
            .enumCodeValue
    }

    @objc private func handleWillPowerOff() {
        powerOffNotified = true
        // Another app may cancel the shutdown; do not let the flag outlive the attempt.
        powerOffResetTask?.cancel()
        powerOffResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self?.powerOffNotified = false
        }
    }

    @objc private func handleSystemWillSleep() {
        guard phase == .recording else { return }
        handleCaptureIssue(.willSleep(atElapsed: recordingElapsed()))
    }

    @objc private func handleSystemWake() {
        powerOffNotified = false
        transcriptionManager.recoverSleepInterruptedTranscriptions()
    }

    private func requestNotificationPermissionIfNeeded() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func isMicrophoneAuthorized() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    private func isScreenCaptureAuthorized() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    private func openPermissionSettings() {
        NSWorkspace.shared.open(RecordingStartFailure.SettingsPane.screenRecording.url)
        NSWorkspace.shared.open(RecordingStartFailure.SettingsPane.microphone.url)
    }

    private func requestPermissionsIfNeeded() {
        if !isMicrophoneAuthorized() {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.refreshPermissionStatus()
                }
            }
        }

        if !isScreenCaptureAuthorized() {
            screenAccessRequested = true
            Task {
                if #available(macOS 14.0, *) {
                    _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                } else {
                    _ = try? await SCShareableContent.current
                }
                await MainActor.run { self.refreshPermissionStatus() }
            }
        }

        refreshPermissionStatus()
    }

    private func deliverRecordingCompletedNotification() {
        deliverNotification(title: "Recording Complete", body: "Duration: \(formatDuration(recordingDuration))")
    }

    /// Local notification (no network). Skipped silently when notifications are not allowed.
    private func deliverNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false)
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }

    private func scheduleCleanupTimer() {
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 86400, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.cleanupOldMeetingsIfNeeded()
            }
        }
    }

    private func cleanupOldMeetingsIfNeeded() {
        let settings = AppSettings.shared
        let days = settings.autoDeleteAfterDays
        guard days > 0 else { return }

        if let last = settings.lastMeetingCleanupDate,
           Date().timeIntervalSince(last) < 86400 { return }

        guard let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else { return }

        var descriptor = FetchDescriptor<Meeting>(
            predicate: #Predicate { $0.date < cutoff }
        )
        descriptor.fetchLimit = 500

        guard let meetings = try? modelContainer.mainContext.fetch(descriptor) else { return }

        for meeting in meetings {
            deleteMeetingFilesFromDisk(meeting)
            modelContainer.mainContext.delete(meeting)
        }

        if !meetings.isEmpty {
            try? modelContainer.mainContext.save()
        }

        settings.lastMeetingCleanupDate = Date()
    }

    private func deleteMeetingFilesFromDisk(_ meeting: Meeting) {
        guard let audioURL = meeting.fullAudioPath else { return }
        let parentDirectory = audioURL.deletingLastPathComponent()
        let parentName = parentDirectory.lastPathComponent
        Task.detached {
            let fm = FileManager.default
            if parentName.hasPrefix("recording_") {
                if fm.fileExists(atPath: parentDirectory.path) {
                    try? fm.removeItem(at: parentDirectory)
                }
            } else if fm.fileExists(atPath: audioURL.path) {
                try? fm.removeItem(at: audioURL)
            }
        }
    }

    private func migrateTranscriptionSpeedFactorsIfNeeded() {
        let settings = AppSettings.shared
        guard !settings.isSpeedFactorsMigrated else { return }

        // Organic data already exists — historical migration is no longer relevant.
        if settings.hasAnySpeedFactorData {
            settings.isSpeedFactorsMigrated = true
            return
        }

        var descriptor = FetchDescriptor<Meeting>(
            predicate: #Predicate { $0.transcriptionStatus == "completed" }
        )
        descriptor.sortBy = [SortDescriptor(\.date, order: .forward)]

        // If fetch fails, do not mark migration as done — retry on next launch.
        guard let meetings = try? modelContainer.mainContext.fetch(descriptor) else { return }

        for meeting in meetings {
            guard let modelID = meeting.transcriptionModelUsedID,
                  let transcriptionDuration = meeting.transcriptionDuration,
                  meeting.duration >= 600 else { continue }
            settings.updateSpeedFactor(
                modelID: modelID,
                audioDuration: meeting.duration,
                transcriptionDuration: transcriptionDuration
            )
        }

        settings.isSpeedFactorsMigrated = true
    }

    private static func openOrRecoverStore(schema: Schema, at url: URL) -> (ModelContainer, Bool) {
        let config = ModelConfiguration(schema: schema, url: url)
        if let container = try? ModelContainer(for: schema, migrationPlan: MeetingMigrationPlan.self, configurations: [config]) {
            return (container, false)
        }
        print("⚠️ SwiftData store open failed, attempting recovery...")
        let timestamp = String(Int(Date().timeIntervalSince1970))
        for suffix in ["", "-shm", "-wal"] {
            let src = url.deletingLastPathComponent()
                .appending(path: "default.store\(suffix)", directoryHint: .notDirectory)
            guard FileManager.default.fileExists(atPath: src.path) else { continue }
            let dst = url.deletingLastPathComponent()
                .appending(path: "default.store\(suffix).corrupt_\(timestamp)", directoryHint: .notDirectory)
            do {
                try FileManager.default.moveItem(at: src, to: dst)
            } catch {
                // Backup failed (e.g. disk full) — delete the corrupt file so the
                // fresh ModelContainer can create a clean one at the same path.
                print("⚠️ Could not backup corrupt store\(suffix) (\(error)), removing")
                try? FileManager.default.removeItem(at: src)
            }
        }
        do {
            let freshConfig = ModelConfiguration(schema: schema, url: url)
            let container = try ModelContainer(for: schema, migrationPlan: MeetingMigrationPlan.self, configurations: [freshConfig])
            print("✅ SwiftData store recovered, corrupted backup retained")
            return (container, true)
        } catch {
            fatalError("SwiftData recovery failed: \(error)")
        }
    }

    private static func isMeetingStore(at url: URL) -> Bool {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return false }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = "SELECT name FROM sqlite_master WHERE type='table' AND name='ZMEETING'"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func makeRelativeAudioPath(from audioURL: URL) -> String {
        let storageURL = AppSettings.recordingsRootURL.standardizedFileURL
        let fileURL = audioURL.standardizedFileURL

        let storagePrefix = storageURL.path.hasSuffix("/") ? storageURL.path : storageURL.path + "/"
        if fileURL.path.hasPrefix(storagePrefix) {
            return String(fileURL.path.dropFirst(storagePrefix.count))
        }

        return fileURL.lastPathComponent
    }
}

private struct WhatsNewWindowContent: View {
    @ObservedObject var appDelegate: AppDelegate
    let release: WhatsNewService.ReleaseNote
    let onContinue: () -> Void

    var body: some View {
        WhatsNewSheet(
            release: release,
            dontShowAgain: $appDelegate.suppressWhatsNewForCurrentVersion,
            onContinue: onContinue
        )
    }
}
