import SwiftUI
import SwiftData

/// Main application window showing meeting history
struct ContentView: View {
    @EnvironmentObject private var appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MeetingListView()
            .frame(minWidth: 920, minHeight: 500)
            .background(MainWindowAccessor { appDelegate.registerMainWindow($0) })
            .onAppear {
                appDelegate.openMainWindowAction = { openWindow(id: "main") }
            }
    }
}

/// Reports the hosting NSWindow as soon as the view is attached to it.
struct MainWindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = WindowReportingView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? WindowReportingView)?.onWindow = onWindow
    }

    private final class WindowReportingView: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
