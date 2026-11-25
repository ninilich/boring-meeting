import XCTest
import AppKit
import Combine
@testable import BoringMeeting

@MainActor
final class CompactPanelControllerTests: XCTestCase {
    private let key = "NSWindow Frame BoringMeetingCompactPanel"

    private func makeController() -> CompactPanelController {
        CompactPanelController(state: .idle,
                               level: Empty<Float, Never>(completeImmediately: false).eraseToAnyPublisher(),
                               scale: 1.0, onPrimary: {}, onExpand: {})
    }

    private func findPanel() -> CompactPanel? { NSApp.windows.compactMap { $0 as? CompactPanel }.last }

    private func diag(_ p: NSWindow) -> String {
        "frame=\(p.frame) screen=\(String(describing: p.screen?.frame)) screens=\(NSScreen.screens.map { "\($0.frame)/visible \($0.visibleFrame)" }) alpha=\(p.alphaValue) level=\(p.level.rawValue) visible=\(p.isVisible)"
    }

    private func assertOnScreen(_ p: NSWindow, file: StaticString = #filePath, line: UInt = #line) {
        let d = diag(p)
        XCTAssertTrue(p.isVisible, d, file: file, line: line)
        XCTAssertGreaterThan(p.frame.width, 0, d, file: file, line: line)
        XCTAssertGreaterThan(p.frame.height, 0, d, file: file, line: line)
        XCTAssertEqual(p.alphaValue, 1, d, file: file, line: line)
        XCTAssertEqual(p.level, .floating, d, file: file, line: line)
        XCTAssertFalse(p.contentView?.subviews.isEmpty ?? true, d, file: file, line: line)
        let inside = NSScreen.screens.contains { $0.visibleFrame.insetBy(dx: -0.5, dy: -0.5).contains(p.frame) }
        XCTAssertTrue(inside, "not fully inside any screen visibleFrame: " + d, file: file, line: line)
    }

    func testShowHideShowAgain() {
        let c = makeController()
        addTeardownBlock { @MainActor in c.tearDown() }
        c.setVisible(true)
        guard let p = findPanel() else { return XCTFail("no CompactPanel in NSApp.windows: \(NSApp.windows)") }
        assertOnScreen(p)
        c.setVisible(false)
        XCTAssertFalse(p.isVisible, diag(p))
        c.setVisible(true)
        assertOnScreen(p)
    }

    func testOffScreenSavedFrameIsRecovered() {
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: key)
        addTeardownBlock {
            if let old { defaults.set(old, forKey: self.key) } else { defaults.removeObject(forKey: self.key) }
        }
        for saved in ["30000 30000 168 56 0 0 1440 900 ", "garbage", "-99999 -99999 0 0 0 0 0 0 "] {
            defaults.set(saved, forKey: key)
            let c = makeController()
            c.setVisible(true)
            guard let p = findPanel() else { return XCTFail("no panel for saved=\(saved)") }
            XCTContext.runActivity(named: "saved=\(saved)") { _ in assertOnScreen(p) }
            c.tearDown()
        }
    }
}
