import SwiftUI
import Combine
import SwiftData
import StoreKit

/// Applies the system sidebar search (controls at the bottom) or nothing (controls at the top, own field is used).
private struct SidebarSearchModifier: ViewModifier {
    let useSystemSearch: Bool
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding

    @ViewBuilder
    func body(content: Content) -> some View {
        if useSystemSearch {
            content
                .searchable(text: $text, placement: .sidebar, prompt: "Search recordings")
                .searchFocused(isFocused)
        } else {
            content
                .background {
                    // The system field provides Cmd-F itself; with the own field we wire it explicitly.
                    Button("Search Recordings") { isFocused.wrappedValue = true }
                        .keyboardShortcut("f", modifiers: .command)
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
    }
}

/// Plain rounded search field styled with the shared surface fill.
private struct SidebarSearchField: View {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("", text: $text, prompt: Text("Search recordings"))
                .textFieldStyle(.plain)
                .focused(isFocused)
                .accessibilityLabel("Search recordings")
                .onKeyPress(.escape, phases: .down) { _ in
                    text = ""
                    isFocused.wrappedValue = false
                    return .handled
                }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .contentShape(Rectangle())
        .onTapGesture { isFocused.wrappedValue = true }
        .bmSurface(.chromeBlock)
    }
}

/// Main view showing list of all recorded meetings
struct MeetingListView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var appDelegate: AppDelegate
    @Query(sort: \Meeting.date, order: .reverse) private var meetings: [Meeting]
    @State private var planManager = PlanManager.shared
    
    @State private var selectedMeetingIDs: Set<UUID> = []
    @State private var showDeleteAlert = false
    @State private var pendingDeleteIDs: Set<UUID> = []
    @State private var showRenameAlert = false
    @State private var meetingToRename: Meeting?
    @State private var newName = ""
    @State private var permissionsRequested = false
    @ObservedObject private var settings = AppSettings.shared
    @EnvironmentObject private var transcriptionManager: TranscriptionManager
    @EnvironmentObject private var modelManager: AIModelManager
    @State private var batchModelID = AppSettings.shared.defaultTranscriptionModelID
    @Environment(\.requestReview) private var requestReview
    @State private var searchText = ""
    /// Debounced, normalized query actually applied to the list (nil = no filter).
    @State private var appliedQuery: String?
    /// IDs matching `appliedQuery`; nil when no filter is active.
    @State private var matchingIDs: Set<UUID>?
    @FocusState private var isSearchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorContrast

    private var theme: Theme { Theme(scheme: colorScheme, increaseContrast: colorContrast == .increased) }

    var body: some View {
        NavigationSplitView {
            // Sidebar - List of recordings
            sidebarContent
                .navigationSplitViewColumnWidth(min: 280, ideal: 280)
                .modifier(SidebarSearchModifier(
                    useSystemSearch: settings.recordingPanelPosition != .top,
                    text: $searchText,
                    isFocused: $isSearchFocused
                ))
        } detail: {
            // Detail view - Selected recording
            if selectedMeetingIDs.count > 1 {
                multiSelectionDetailView
            } else if let meeting = selectedMeeting {
                MeetingDetailView(meeting: meeting, isRecording: appDelegate.isRecording)
            } else {
                detailWelcomeView
            }
        }
        .alert(deleteAlertTitle, isPresented: $showDeleteAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) {
                deleteMeetings(withIDs: pendingDeleteIDs)
            }
        } message: {
            Text(deleteAlertMessage)
        }
        .alert("Rename Recording", isPresented: $showRenameAlert) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) { }
            Button("Rename") {
                if let meeting = meetingToRename, let title = MeetingTitle.normalized(newName) {
                    renameMeeting(meeting, to: title)
                }
            }
            .disabled(MeetingTitle.normalized(newName) == nil)
            .keyboardShortcut(.defaultAction)
        } message: {
            Text("Enter a new name for this recording")
        }
        .alert("Recording Stopped", isPresented: Binding(
            // In compact mode the notice is shown by the panel and, on expand, by AppDelegate's NSAlert.
            get: { appDelegate.showRecordingInterruptedAlert && appDelegate.compactMode == .full },
            set: { appDelegate.showRecordingInterruptedAlert = $0 }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(appDelegate.recordingInterruptedMessage)
        }
        .onAppear {
            appDelegate.refreshPermissionStatus()
        }
        .onDeleteCommand {
            requestDelete(ids: selectedMeetingIDs)
        }
        .onKeyPress(.escape, phases: .down) { _ in
            guard !isSearchFocused, !selectedMeetingIDs.isEmpty else { return .ignored }
            selectedMeetingIDs = []
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "\r\u{0003}"), phases: .down) { _ in
            guard !isSearchFocused, let meeting = selectedMeeting else { return .ignored }
            meetingToRename = meeting
            newName = meeting.title
            showRenameAlert = true
            return .handled
        }
        .onChange(of: meetings.map(\.id)) { _, currentIDs in
            selectedMeetingIDs = selectedMeetingIDs.intersection(Set(currentIDs))
        }
        .task(id: searchText) {
            let query = MeetingListFilter.normalizedQuery(searchText)
            if query != nil {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
            }
            appliedQuery = query
        }
        .onChange(of: appliedQuery) { recomputeMatches() }
        .onChange(of: searchSignature) { recomputeMatches() }
        .onChange(of: visibleMeetings.map(\.id)) { _, ids in
            selectedMeetingIDs = MeetingListFilter.prunedSelection(
                selection: selectedMeetingIDs, visibleIDs: Set(ids)
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestAppReview)) { _ in
            requestReview()
        }
    }
    
    // MARK: - Sidebar Content

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            if settings.recordingPanelPosition == .top {
                controlsBlock
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                sidebarSearchField
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                Divider()
                meetingsList
            } else {
                meetingsList
                Divider()
                controlsBlock
                    .padding(.top, 10)
                    .padding(.bottom, 8)
            }
        }
        .navigationTitle("Recordings")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    appDelegate.openSettings()
                } label: {
                    Image(systemName: "gearshape")
                }
                .help("Open Settings")
            }
            // Sidebar column toolbar region (top of the sidebar); the gear stays where it was.
            ToolbarItem(placement: .primaryAction) {
                Button {
                    appDelegate.enterCompactMode()
                } label: {
                    Image(systemName: "pip.enter")
                }
                .help("Compact Mode (Shift-Cmd-M)")
                .accessibilityLabel("Enter Compact Mode")
            }
        }
        .frame(minWidth: 290, maxHeight: .infinity, alignment: .top)
    }

    /// Own search field used when the controls sit at the top (the system sidebar search can only live above them).
    /// Shares `searchText` / `isSearchFocused` with the system field, so filtering is identical.
    private var sidebarSearchField: some View {
        SidebarSearchField(text: $searchText, isFocused: $isSearchFocused)
    }

    private var controlsBlock: some View {
        VStack(spacing: 10) {
            recordingPanel

            if !appDelegate.allPermissionsGranted {
                permissionsPanel
            }
        }
        .padding(.horizontal, 10)
    }

    private var meetingsList: some View {
        let queuedIDs = Set(transcriptionManager.batchQueue)
        let visible = visibleMeetings
        let visibleByID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let groups = MeetingDayGrouping.group(visible.map { (id: $0.id, date: $0.date) }, calendar: .current, now: Date())
        return Group {
            if meetings.isEmpty {
                emptyDetailView
            } else if visible.isEmpty, let appliedQuery {
                ContentUnavailableView.search(text: appliedQuery)
            } else {
                ScrollViewReader { proxy in
                    List(selection: $selectedMeetingIDs) {
                        ForEach(groups, id: \.day) { group in
                            daySeparator(for: group)
                            ForEach(group.ids.compactMap { visibleByID[$0] }) { meeting in
                                MeetingRow(meeting: meeting, isQueued: queuedIDs.contains(meeting.id))
                                    .id(meeting.id)
                                    .tag(meeting.id)
                                    .contextMenu {
                                        contextMenuButtons(for: meeting)
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button(role: .destructive) {
                                            requestDelete(ids: [meeting.id])
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                            }
                        }
                    }
                    .listStyle(.sidebar)
                    .onChange(of: visible.first?.id) { _, newTopID in
                        guard let newTopID else { return }
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(newTopID, anchor: .top)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var recordingPanel: some View {
        VStack(spacing: 4) {
            recordingControl
            if appDelegate.phase == .recording, let hint = appDelegate.sourceHint {
                Text(ReconnectHint.caption(hint, compact: false))
                    .font(.caption)
                    .foregroundStyle(theme.color(.caption))
            }
        }
    }

    private var recordingControl: some View {
        StartStopControl(
            state: CompactRecorderState(
                phase: appDelegate.phase,
                elapsed: appDelegate.recordingDuration,
                interruptedMessage: appDelegate.showRecordingInterruptedAlert
                    ? appDelegate.recordingInterruptedMessage : nil
            ),
            elapsed: appDelegate.recordingDuration,
            isActive: appDelegate.compactMode == .full,
            levelSource: { [appDelegate] in
                appDelegate.audioCaptureManager?.$inputLevel.eraseToAnyPublisher()
                    ?? Empty<Float, Never>(completeImmediately: false).eraseToAnyPublisher()
            },
            action: { appDelegate.toggleRecordingFromUI() }
        )
        .frame(height: RecordControlLayout.height)
    }

    private var permissionsPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(theme.color(.warning))
                Text("Permissions required")
            }
                .font(.headline)

            permissionRow(
                title: "Microphone",
                granted: appDelegate.microphoneAuthorized
            )

            permissionRow(
                title: "Screen Recording",
                granted: appDelegate.screenCaptureAuthorized
            )

            HStack(spacing: 8) {
                Button("Continue") {
                    permissionsRequested = true
                    appDelegate.requestPermissionsFromUI()
                }
                .buttonStyle(.borderedProminent)
                .frame(width: 76)
                Button("Open Settings") {
                    appDelegate.openPermissionSettingsFromUI()
                }
                .buttonStyle(.bordered)
                .frame(width: 110)
                .opacity(permissionsRequested ? 1 : 0)
                .allowsHitTesting(permissionsRequested)
                Button("Check") {
                    appDelegate.refreshPermissionStatus()
                }
                .buttonStyle(.bordered)
                .foregroundStyle(theme.color(.caption))
                .frame(width: 58)
            }
        }
        .padding(12)
        .bmSurface(.chromeBlock)
    }

    private func permissionRow(title: String, granted: Bool) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Spacer()
            Image(systemName: granted ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(theme.color(granted ? .success : .record))
                .accessibilityHidden(true)
            Text(granted ? "Granted" : "Missing")
                .foregroundStyle(theme.color(.text))
                .fontWeight(.medium)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
    
    // MARK: - Empty States

    private var emptyStateView: some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(onboardingSteps, id: \.title) { step in
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(stepColor(step).opacity(0.15))
                            .frame(width: 36, height: 36)
                        Image(systemName: step.icon)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(stepColor(step))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                        Text(step.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private enum Tone { case record, accent, success }

    private func stepColor(_ step: OnboardingStep) -> Color {
        switch step.tone {
        case .record: return theme.color(.record)
        case .accent: return Color.accentColor
        case .success: return theme.color(.success)
        }
    }

    private struct OnboardingStep {
        let icon: String
        let tone: Tone
        let title: String
        let description: String
    }

    private let onboardingSteps: [OnboardingStep] = [
        OnboardingStep(
            icon: "mic.fill",
            tone: .record,
            title: "Record",
            description: "Capture any meeting privately on your Mac"
        ),
        OnboardingStep(
            icon: "waveform",
            tone: .accent,
            title: "Transcribe",
            description: "Local AI — no data leaves your device"
        ),
        OnboardingStep(
            icon: "doc.text",
            tone: .success,
            title: "Read & Copy",
            description: "Full transcript ready in minutes"
        )
    ]

    private var detailWelcomeView: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 24) {
                ForEach(onboardingSteps, id: \.title) { step in
                    HStack(alignment: .top, spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(stepColor(step).opacity(0.15))
                                .frame(width: 36, height: 36)
                            Image(systemName: step.icon)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(stepColor(step))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(step.title)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Text(step.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .frame(width: 260)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyDetailView: some View {
        VStack(spacing: 8) {
            if let appIcon = NSImage(named: NSImage.applicationIconName) {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 72, height: 72)
            }
            Text("BoringMeeting")
                .font(.title2)
                .fontWeight(.bold)
            Text("your private meeting transcriber")
                .font(.body)
                .italic()
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var multiSelectionDetailView: some View {
        let selectedCount = selectedMeetings.count
        let totalDuration = selectedMeetings.reduce(0) { $0 + $1.duration }
        let totalSize = selectedMeetings.reduce(Int64(0)) { $0 + $1.fileSize }
        let eligibleMeetings = selectedMeetings.filter { $0.status == .notStarted || $0.status == .failed }
        let eligibleDuration = eligibleMeetings.reduce(0.0) { $0 + $1.duration }

        return VStack(spacing: 18) {
            ContentUnavailableView {
                Label("Multiple Recordings Selected", systemImage: "checklist")
            } description: {
                Text("Selected: \(selectedCount)")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Total duration: \(formatDuration(totalDuration))")
                Text("Total size: \(formatFileSize(totalSize))")
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            if !transcriptionManager.batchQueue.isEmpty {
                VStack(spacing: 10) {
                    if transcriptionManager.isCaptureBusy,
                       let currentID = transcriptionManager.batchQueue.first,
                       !transcriptionManager.isRunning(for: currentID) {
                        Text("Waiting for the recording to finish...")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Transcribing \(transcriptionManager.batchCompleted + 1) of \(transcriptionManager.batchTotal)...")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if let currentID = transcriptionManager.batchQueue.first {
                        ProgressView(value: transcriptionManager.progress(for: currentID))
                            .progressViewStyle(.linear)
                            .frame(maxWidth: 240)
                            .accessibilityLabel("Transcription progress for current meeting")
                    }
                    Button("Cancel Queue") {
                        transcriptionManager.cancelBatch()
                    }
                    .buttonStyle(.bordered)
                }
            } else if !eligibleMeetings.isEmpty {
                let count = eligibleMeetings.count
                let installedModels = modelManager.transcriptionModels.filter { modelManager.isInstalled($0.id) }
                let notInstalledModels = modelManager.transcriptionModels.filter { !modelManager.isInstalled($0.id) }
                VStack(spacing: 12) {
                    if installedModels.isEmpty {
                        HStack(spacing: 4) {
                            Text("No models installed.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Button("Open Settings") {
                                appDelegate.openSettingsWindow(tab: .transcription)
                            }
                            .font(.callout)
                        }
                    } else {
                        Picker("Model", selection: $batchModelID) {
                            ForEach(installedModels) { model in
                                Text(batchModelPickerTitle(for: model)).tag(model.id)
                            }
                            if !notInstalledModels.isEmpty {
                                Section("Not installed") {
                                    ForEach(notInstalledModels) { model in
                                        Text(batchModelPickerTitle(for: model)).tag(model.id)
                                    }
                                }
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: 320)

                        HStack(spacing: 4) {
                            Text("Language:")
                                .foregroundStyle(.secondary)
                            if let locked = modelManager.lockedLanguage(for: batchModelID) {
                                Label(locked.displayName, systemImage: "lock.fill")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(settings.transcriptionLanguage.displayName)
                            }
                        }
                        .font(.callout)

                        if let descriptor = modelManager.descriptor(for: batchModelID),
                           let resolved = AppSettings.shared.resolvedSpeedFactor(for: batchModelID, catalogFactor: descriptor.catalogSpeedFactor),
                           resolved.factor > 0,
                           eligibleDuration > 0 {
                            Text("Estimated time: ~\(formatTranscriptionDuration(eligibleDuration / resolved.factor))")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }

                        Button("Transcribe \(count) \(count == 1 ? "Meeting" : "Meetings")") {
                            transcriptionManager.enqueueTranscriptions(for: eligibleMeetings, modelID: batchModelID)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!modelManager.isInstalled(batchModelID) || transcriptionManager.isCaptureBusy)

                        if transcriptionManager.isCaptureBusy {
                            Text("Available after the recording ends.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                Button("Delete Selected", role: .destructive) {
                    requestDelete(ids: selectedMeetingIDs)
                }
                .buttonStyle(.bordered)
                .tint(.red)

                Button("Clear Selection") {
                    selectedMeetingIDs.removeAll()
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
        .onAppear {
            clampBatchModelID()
        }
        .onChange(of: modelManager.transcriptionModels.map(\.id)) {
            clampBatchModelID()
        }
    }

    private func clampBatchModelID() {
        guard !modelManager.transcriptionModels.contains(where: { $0.id == batchModelID }) else { return }
        if let first = modelManager.transcriptionModels.first(where: { modelManager.isInstalled($0.id) })?.id
            ?? modelManager.transcriptionModels.first?.id {
            batchModelID = first
        }
    }

    // MARK: - Context Menu
    
    @ViewBuilder
    private func contextMenuButtons(for meeting: Meeting) -> some View {
        Button {
            playRecording(meeting)
        } label: {
            Label("Play", systemImage: "play.fill")
        }
        
        Button {
            meetingToRename = meeting
            newName = meeting.title
            showRenameAlert = true
        } label: {
            Label("Rename...", systemImage: "pencil")
        }
        
        Divider()
        
        Button(role: .destructive) {
            requestDelete(ids: [meeting.id])
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }
    
    // MARK: - Actions
    
    private func newRecording() {
        appDelegate.startRecordingFromUI()
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private func formatTranscriptionDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let m = total / 60
        let s = total % 60
        if m > 0 { return s > 0 ? "\(m)m \(s)s" : "\(m)m" }
        return "\(s)s"
    }

    private func batchModelPickerTitle(for model: AIModelDescriptor) -> String {
        let speedText: String
        if let resolved = AppSettings.shared.resolvedSpeedFactor(for: model.id, catalogFactor: model.catalogSpeedFactor) {
            let label = "~\(Int(resolved.factor.rounded()))x"
            speedText = resolved.isMeasured ? label : "\(label)*"
        } else {
            speedText = "\(model.speedLabel)*"
        }
        let langSuffix = model.lockedLanguage.map { ", \($0.uppercased()) only" } ?? ""
        return "\(model.displayName) (\(model.qualityLabel), \(speedText)\(langSuffix))"
    }

    private func playRecording(_ meeting: Meeting) {
        selectedMeetingIDs = [meeting.id]
        // Audio player will auto-play when detail view appears
    }
    
    private func saveContext() {
        do { try modelContext.save() }
        catch { print("⚠️ save failed: \(error.localizedDescription)") }
    }

    // MARK: - Search and grouping

    /// Cheap change detector for title/transcript edits (avoids hashing whole transcripts).
    private var searchSignature: [SearchSignature] {
        meetings.map {
            SearchSignature(
                id: $0.id,
                title: $0.title,
                transcriptCount: $0.transcript.utf8.count,
                transcriptHead: String($0.transcript.prefix(32)),
                transcriptTail: String($0.transcript.suffix(32))
            )
        }
    }

    private struct SearchSignature: Hashable {
        let id: UUID
        let title: String
        let transcriptCount: Int
        let transcriptHead: String
        let transcriptTail: String
    }

    private var visibleMeetings: [Meeting] {
        guard let matchingIDs else { return meetings }
        return meetings.filter { matchingIDs.contains($0.id) }
    }

    private func recomputeMatches() {
        guard let appliedQuery else {
            matchingIDs = nil
            return
        }
        matchingIDs = Set(MeetingListFilter.apply(meetings, query: appliedQuery).map(\.id))
    }

    private func daySeparator(for group: MeetingDayGroup) -> some View {
        HStack(spacing: 6) {
            Text(MeetingDayGrouping.title(for: group, calendar: .current, now: Date()))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize()
            Rectangle()
                .fill(theme.color(BMRole.separator))
                .frame(height: 1)
        }
        .padding(.top, 4)
        .selectionDisabled()
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func renameMeeting(_ meeting: Meeting, to newName: String) {
        guard meeting.title != newName else { return }
        meeting.title = newName
        saveContext()
        recomputeMatches()
    }
    
    private func deleteMeetings(withIDs ids: Set<UUID>) {
        guard !ids.isEmpty else { return }

        let targets = meetings.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }

        if !Set(transcriptionManager.batchQueue).isDisjoint(with: ids) {
            transcriptionManager.cancelBatch()
        }

        for meeting in targets {
            deleteMeetingFilesFromDisk(meeting)
            modelContext.delete(meeting)
        }

        selectedMeetingIDs.subtract(ids)
        pendingDeleteIDs.removeAll()
        saveContext()
    }

    private func requestDelete(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        pendingDeleteIDs = ids
        showDeleteAlert = true
    }

    private var selectedMeeting: Meeting? {
        guard selectedMeetingIDs.count == 1,
              let id = selectedMeetingIDs.first else {
            return nil
        }
        return meetings.first(where: { $0.id == id })
    }

    private var selectedMeetings: [Meeting] {
        meetings.filter { selectedMeetingIDs.contains($0.id) }
    }

    private var deleteAlertTitle: String {
        pendingDeleteIDs.count > 1 ? "Delete Selected Recordings?" : "Delete Recording?"
    }

    private var deleteAlertMessage: String {
        if pendingDeleteIDs.count > 1 {
            return "This cannot be undone. \(pendingDeleteIDs.count) recordings and all related files on disk will be permanently deleted."
        }
        return "This cannot be undone. The recording and all related files on disk will be permanently deleted."
    }

    private func deleteMeetingFilesFromDisk(_ meeting: Meeting) {
        guard let audioURL = meeting.fullAudioPath else { return }

        let parentDirectory = audioURL.deletingLastPathComponent()
        let parentName = parentDirectory.lastPathComponent

        Task.detached {
            let fileManager = FileManager.default
            if parentName.hasPrefix("recording_") {
                if fileManager.fileExists(atPath: parentDirectory.path) {
                    try? fileManager.removeItem(at: parentDirectory)
                }
            } else if fileManager.fileExists(atPath: audioURL.path) {
                try? fileManager.removeItem(at: audioURL)
            }
        }
    }

    private func formatFileSize(_ bytes: Int64) -> String {
        let kb = Double(bytes) / 1024
        let mb = kb / 1024
        let gb = mb / 1024

        if gb >= 1 {
            return String(format: "%.1f GB", gb)
        } else if mb >= 1 {
            return String(format: "%.1f MB", mb)
        } else {
            return String(format: "%.1f KB", kb)
        }
    }
}


#Preview {
    let container = try! ModelContainer(for: Meeting.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let appDelegate = AppDelegate()
    
    // Add sample meetings
    let meeting1 = Meeting(
        date: Date(),
        duration: 1845,
        audioFilePath: "test1.m4a",
        title: "Recording 11.02.2026 11:30"
    )
    meeting1.fileSize = 5_242_880
    meeting1.status = .completed
    meeting1.transcript = "[Speaker 1, 00:15] Welcome to the meeting"
    
    let meeting2 = Meeting(
        date: Date().addingTimeInterval(-86400),
        duration: 525,
        audioFilePath: "test2.m4a",
        title: "Recording 10.02.2026 09:15"
    )
    meeting2.fileSize = 2_100_000
    meeting2.status = .notStarted
    
    container.mainContext.insert(meeting1)
    container.mainContext.insert(meeting2)
    
    return MeetingListView()
        .modelContainer(container)
        .environmentObject(appDelegate)
        .environmentObject(appDelegate.aiModelManager)
        .environmentObject(appDelegate.transcriptionManager)
        .frame(width: 900, height: 600)
}

/// Hosts `StartStopButton`: measures the control width and feeds the level bars only while recording.
private struct StartStopControl: View {
    let state: CompactRecorderState
    let elapsed: TimeInterval
    /// False while the window is not the active surface (compact mode): no level subscription then.
    let isActive: Bool
    let action: () -> Void
    @StateObject private var levelModel: CompactLevelModel

    /// `levelSource` is resolved when the subscription starts (`Deferred`), so it does not matter when the
    /// audio capture manager was created. Only the first closure is kept by the `StateObject`.
    init(state: CompactRecorderState, elapsed: TimeInterval, isActive: Bool,
         levelSource: @escaping () -> AnyPublisher<Float, Never>, action: @escaping () -> Void) {
        self.state = state
        self.elapsed = elapsed
        self.isActive = isActive
        self.action = action
        _levelModel = StateObject(wrappedValue: CompactLevelModel(
            source: Deferred(createPublisher: levelSource).eraseToAnyPublisher()))
    }

    private var isRecording: Bool {
        if case .recording = state { return isActive }
        return false
    }

    var body: some View {
        GeometryReader { geo in
            StartStopButton(state: state, elapsed: elapsed, level: levelModel.level,
                            controlWidth: geo.size.width, action: action)
        }
        .onAppear { levelModel.setActive(isRecording) }
        .onChange(of: isRecording) { _, active in levelModel.setActive(active) }
        .onDisappear { levelModel.setActive(false) }
    }
}
