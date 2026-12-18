import XCTest
import SwiftUI
import AppKit
@testable import BoringMeeting

@MainActor
final class CompactPanelLayoutTests: XCTestCase {

    private func assertFill(_ shell: NSView, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThan(shell.bounds.width, 0, "\(label): shell width", file: file, line: line)
        XCTAssertGreaterThan(shell.bounds.height, 0, "\(label): shell height", file: file, line: line)
        XCTAssertFalse(shell.subviews.isEmpty, file: file, line: line)
        for (i, v) in shell.subviews.enumerated() {
            let name = "\(label): subview[\(i)] \(type(of: v)) frame=\(v.frame) shellBounds=\(shell.bounds)"
            XCTAssertFalse(v.frame.isEmpty, name, file: file, line: line)
            XCTAssertEqual(v.frame.origin.x, shell.bounds.origin.x, accuracy: 0.5, name, file: file, line: line)
            XCTAssertEqual(v.frame.origin.y, shell.bounds.origin.y, accuracy: 0.5, name, file: file, line: line)
            XCTAssertEqual(v.frame.width, shell.bounds.width, accuracy: 0.5, name, file: file, line: line)
            XCTAssertEqual(v.frame.height, shell.bounds.height, accuracy: 0.5, name, file: file, line: line)
        }
    }

    func testSubviewsFillShellAfterBecomingContentViewAndAfterResize() {
        let panel = CompactPanel(contentSize: CGSize(width: 168, height: 56))
        let hosting = CompactHostingView(rootView: EmptyView())
        let shell = CompactShellView(hostingView: hosting)
        panel.contentView = shell
        shell.layoutSubtreeIfNeeded()
        panel.contentView?.layoutSubtreeIfNeeded()

        let size = panel.contentView?.bounds.size ?? .zero
        XCTAssertGreaterThan(size.width, 0)
        XCTAssertGreaterThan(size.height, 0)
        XCTAssertEqual(size, panel.frame.size, "contentView bounds vs panel frame")
        assertFill(shell, "initial")

        panel.setFrame(CGRect(x: 100, y: 100, width: 336, height: 112), display: false)
        shell.layoutSubtreeIfNeeded()
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.contentView?.bounds.size ?? .zero, panel.frame.size, "after resize")
        assertFill(shell, "after 2x resize")
    }
}
