import AppKit
import Combine
import SwiftUI
import os

private let compactLog = Logger(subsystem: "org.ninil.boringmeeting", category: "compact")

/// What the hosted SwiftUI view renders. Mutated by the controller only.
@MainActor
final class CompactPanelModel: ObservableObject {
    @Published var state: CompactRecorderState
    @Published var metrics: CompactMetrics
    @Published var flags: CompactAccessibilityFlags
    @Published var isReconnecting = false

    init(state: CompactRecorderState, metrics: CompactMetrics, flags: CompactAccessibilityFlags) {
        self.state = state
        self.metrics = metrics
        self.flags = flags
    }
}

private struct CompactPanelRoot: View {
    @ObservedObject var model: CompactPanelModel
    @ObservedObject var level: CompactLevelModel
    let onPrimary: () -> Void
    let onExpand: () -> Void

    var body: some View {
        CompactRecorderView(state: model.state, level: level.level, metrics: model.metrics,
                            accessibilityOverride: model.flags, showsChrome: false,
                            isReconnecting: model.isReconnecting,
                            onPrimary: onPrimary, onExpand: onExpand)
    }
}

/// Owns the compact panel. Driven by plain inputs and closures: it knows nothing about AppDelegate or the
/// recording managers (spec 3.4, 3.7). The owner keeps it for the app lifetime and calls `tearDown()` on
/// termination; after that every input is a no-op.
@MainActor
final class CompactPanelController {
    static let autosaveName = "BoringMeetingCompactPanel"

    private let onPrimary: () -> Void
    private let onExpand: () -> Void
    private let panel: CompactPanel
    private let shell: CompactShellView
    private let model: CompactPanelModel
    private let levelModel: CompactLevelModel

    private var requestedScale: Double
    private(set) var metrics: CompactMetrics
    private(set) var isVisible = false
    private var isTornDown = false

    // Drag vs click.
    private var eventMonitor: Any?
    private var downMouse: CGPoint?
    private var didDrag = false
    private var pendingRelayout = false

    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    init(state: CompactRecorderState,
         level: AnyPublisher<Float, Never>,
         scale: Double,
         onPrimary: @escaping () -> Void,
         onExpand: @escaping () -> Void) {
        self.onPrimary = onPrimary
        self.onExpand = onExpand
        requestedScale = CompactScale.sanitized(scale)
        let initialMetrics = CompactMetrics(scale: requestedScale)
        metrics = initialMetrics
        levelModel = CompactLevelModel(source: level)
        model = CompactPanelModel(state: state, metrics: initialMetrics, flags: Self.systemFlags())
        panel = CompactPanel(contentSize: initialMetrics.panelSize)

        // Placeholder root: the real root captures `self`, which is only usable after all properties are set.
        let hosting = CompactHostingView(rootView: AnyView(EmptyView()))
        hosting.sizingOptions = []
        shell = CompactShellView(hostingView: hosting)
        hosting.rootView = AnyView(CompactPanelRoot(model: model, level: levelModel,
                                                    onPrimary: { [weak self] in self?.guardedClick { self?.onPrimary() } },
                                                    onExpand: { [weak self] in self?.guardedClick { self?.onExpand() } }))
        panel.contentView = shell
        shell.onEnvironmentChange = { [weak self] in self?.refreshChrome() }

        restoreFrame()
        refreshChrome()
        installMonitor()
        installObservers()
    }

    // MARK: Inputs

    /// "Reconnecting..." caption while a source is being re-attached (only shown in the recording state).
    func setReconnecting(_ reconnecting: Bool) {
        guard !isTornDown, model.isReconnecting != reconnecting else { return }
        model.isReconnecting = reconnecting
    }

    func setState(_ newState: CompactRecorderState) {
        guard !isTornDown else { return }
        let old = model.state
        guard newState != old else { return }
        model.state = newState
        refreshChrome()
        updateLevelSubscription()
        if isVisible, case .interrupted = newState {
            if case .interrupted = old {} else { announceInterruption() }
        }
    }

    func setVisible(_ visible: Bool) {
        compactLog.debug("setVisible requested=\(visible, privacy: .public) isVisibleFlag=\(self.isVisible, privacy: .public) tornDown=\(self.isTornDown, privacy: .public) frame=\(NSStringFromRect(self.panel.frame), privacy: .public) screen=\(self.panel.screen?.localizedName ?? "nil", privacy: .public) screenVisible=\(NSStringFromRect(self.currentVisible), privacy: .public)")
        guard !isTornDown, visible != isVisible else { return }
        isVisible = visible
        if visible {
            relayout()   // screens may have changed while hidden
            panel.orderFrontRegardless()
            compactLog.debug("setVisible after orderFront panel.isVisible=\(self.panel.isVisible, privacy: .public) number=\(self.panel.windowNumber, privacy: .public) level=\(self.panel.level.rawValue, privacy: .public) alpha=\(self.panel.alphaValue, privacy: .public) frame=\(NSStringFromRect(self.panel.frame), privacy: .public)")
        } else {
            panel.orderOut(nil)
        }
        updateLevelSubscription()
    }

    /// Live resize keeping the anchor corner (spec 6.4). Deferred while a drag is in progress.
    func applyScale(_ scale: Double) {
        guard !isTornDown else { return }
        requestedScale = CompactScale.sanitized(scale)
        relayout()
    }

    func reclampToScreens() {
        guard !isTornDown else { return }
        relayout()
    }

    func tearDown() {
        isTornDown = true
        downMouse = nil
        didDrag = false
        pendingRelayout = false
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        for o in observers { o.center.removeObserver(o.token) }
        observers.removeAll()
        levelModel.setActive(false)
        panel.orderOut(nil)
        isVisible = false
    }

    // MARK: Layout

    private static let fallbackVisible = CGRect(x: 0, y: 0, width: 1440, height: 900)

    private var visibleFrames: [CGRect] {
        let frames = NSScreen.screens.map(\.visibleFrame)
        return frames.isEmpty ? [Self.fallbackVisible] : frames
    }

    /// The panel's screen; while it has none (hidden), the screen containing or nearest the frame center.
    private var currentScreen: NSScreen? {
        if let screen = panel.screen { return screen }
        let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        func distance(_ r: CGRect) -> CGFloat {
            let dx = max(r.minX - center.x, 0, center.x - r.maxX)
            let dy = max(r.minY - center.y, 0, center.y - r.maxY)
            return dx * dx + dy * dy
        }
        return NSScreen.screens.min { distance($0.frame) < distance($1.frame) } ?? NSScreen.screens.first
    }

    private var currentVisible: CGRect { currentScreen?.visibleFrame ?? Self.fallbackVisible }

    private var backingScale: CGFloat { currentScreen?.backingScaleFactor ?? 2 }

    private func snappedSize(_ m: CompactMetrics) -> CGSize {
        let row = m.snappedRow(backingScale: backingScale)
        return CGSize(width: row.panelWidth,
                      height: CompactMetrics.snapped(m.panelSize.height, backingScale: backingScale))
    }

    /// Steps 1-5 of spec 6.4: effective scale for the current screen, resize around the anchor corner, clamp.
    private func relayout() {
        guard downMouse == nil else { pendingRelayout = true; return }
        pendingRelayout = false
        let visible = currentVisible
        let effective = CompactScale.effective(requested: requestedScale, fitting: visible.size)
        metrics = CompactMetrics(scale: effective)
        let size = snappedSize(metrics)
        let corner = CompactPanelPlacement.anchorCorner(of: panel.frame, in: visible)
        let frame = CompactPanelPlacement.clamped(
            CompactPanelPlacement.resized(panel.frame, to: size, keeping: corner),
            visibleFrames: visibleFrames)
        model.metrics = metrics
        refreshChrome()
        panel.setFrame(frame, display: true, animate: false)
        panel.invalidateShadow()
        compactLog.debug("relayout final frame=\(NSStringFromRect(self.panel.frame), privacy: .public)")
    }

    private func restoreFrame() {
        let size = snappedSize(metrics)
        let hasSaved = UserDefaults.standard.object(forKey: "NSWindow Frame \(Self.autosaveName)") != nil
        panel.setFrameAutosaveName(Self.autosaveName)
        if hasSaved {
            // The saved size may come from another scale: force the current one, keep the anchor corner.
            let visible = currentVisible
            let corner = CompactPanelPlacement.anchorCorner(of: panel.frame, in: visible)
            let frame = CompactPanelPlacement.clamped(
                CompactPanelPlacement.resized(panel.frame, to: size, keeping: corner),
                visibleFrames: visibleFrames)
            panel.setFrame(frame, display: false)
        } else {
            let main = visibleFrames[0]
            panel.setFrame(CompactPanelPlacement.defaultFrame(size: size, in: main), display: false)
        }
        // Screen is known now; fit the scale to it and clamp.
        relayout()
        compactLog.debug("restoreFrame hasSaved=\(hasSaved, privacy: .public) frame=\(NSStringFromRect(self.panel.frame), privacy: .public)")
    }

    // MARK: Chrome and accessibility

    private static func systemFlags() -> CompactAccessibilityFlags {
        let ws = NSWorkspace.shared
        return CompactAccessibilityFlags(reduceMotion: ws.accessibilityDisplayShouldReduceMotion,
                                         reduceTransparency: ws.accessibilityDisplayShouldReduceTransparency,
                                         increaseContrast: ws.accessibilityDisplayShouldIncreaseContrast)
    }

    /// Re-reads the system display options and re-applies material, tint and border.
    private func refreshChrome() {
        let flags = Self.systemFlags()
        if flags != model.flags { model.flags = flags }
        let appearance = CompactAppearance.resolve(model.state, reduceMotion: flags.reduceMotion,
                                                   reduceTransparency: flags.reduceTransparency,
                                                   increaseContrast: flags.increaseContrast)
        let fill = CompactCapsuleFill.resolve(state: model.state, reduceTransparency: flags.reduceTransparency,
                                              increaseContrast: flags.increaseContrast)
        shell.apply(size: snappedSize(metrics), cornerRadius: snappedSize(metrics).height / 2,
                    appearance: appearance, fill: fill, increaseContrast: flags.increaseContrast,
                    reduceMotion: flags.reduceMotion, backingScale: backingScale)
        panel.invalidateShadow()
    }

    private func announceInterruption() {
        NSAccessibility.post(element: panel, notification: .announcementRequested,
                             userInfo: [.announcement: "Recording stopped",
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func updateLevelSubscription() {
        levelModel.setActive(isVisible && model.state.showsLevel)
    }

    // MARK: Drag vs click

    /// Runs a button action unless it is the click of a mouse gesture that became (or just was) a panel drag.
    /// `didDrag` is cleared right after the gesture, so accessibility actions are never dropped.
    private func guardedClick(_ action: () -> Void) {
        guard !didDrag else { return }
        action()
    }

    private func installMonitor() {
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
            [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handle(event) }
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .leftMouseDown:
            guard event.window === panel else { return event }
            downMouse = NSEvent.mouseLocation
            didDrag = false
            return event
        case .leftMouseDragged:
            guard downMouse != nil, event.window === panel else { return event }
            if PanelDrag.moved(downMouse, NSEvent.mouseLocation) {
                didDrag = true
                panel.performDrag(with: event)   // runs until mouse-up
                endGesture()
                return nil
            }
            return event
        case .leftMouseUp:
            if downMouse != nil { endGesture() }
            return event
        default:
            return event
        }
    }

    private func endGesture() {
        downMouse = nil
        // The pointer may have ended on another screen (other backing scale / size): re-fit, outside the monitor.
        let refit = didDrag || pendingRelayout
        pendingRelayout = false
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isTornDown else { return }
            // Cleared late so a stray mouse-up after performDrag still hits guardedClick.
            if self.downMouse == nil { self.didDrag = false }
            if refit { self.relayout() }
        }
    }

    private func cancelGesture() {
        let hadPending = pendingRelayout
        downMouse = nil
        didDrag = false
        if hadPending { relayout() }
    }

    // MARK: Observers

    private func installObservers() {
        func add(_ center: NotificationCenter, _ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler() }
            }
            observers.append((center, token))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        add(.default, NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.reclampToScreens() }
        add(.default, NSApplication.didResignActiveNotification) { [weak self] in self?.cancelGesture() }
        add(workspace, NSWorkspace.didWakeNotification) { [weak self] in self?.reclampToScreens() }
        add(workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { [weak self] in
            self?.refreshChrome()
        }
    }
}
