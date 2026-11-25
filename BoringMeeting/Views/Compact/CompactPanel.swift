import AppKit
import SwiftUI

/// Floating, non-activating panel of the compact recorder (spec 3.4). It never becomes key or main and never
/// activates the app. `sharingType` is intentionally left at the AppKit default (decision D2).
final class CompactPanel: NSPanel {
    init(contentSize: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: contentSize),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .utilityWindow
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A click on a non-key panel must reach the SwiftUI buttons on the first mouse-down.
final class CompactHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Decoration that must not take clicks.
private final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Content of the panel: material (or an opaque capsule with Reduce Transparency), tint, hosted SwiftUI view and
/// the hairline border (spec 4.3). Everything is a sibling layer so the capsule mask only has to clip the blur.
final class CompactShellView: NSView {
    private let effectView = NSVisualEffectView()
    private let solidView = PassthroughView()
    private let tintView = PassthroughView()
    private let borderView = PassthroughView()
    let hostingView: NSView

    /// Called when the effective appearance or the backing scale changed, so the owner can re-apply colors.
    var onEnvironmentChange: (() -> Void)?

    init(hostingView: NSView) {
        self.hostingView = hostingView
        super.init(frame: .zero)
        wantsLayer = true
        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        for v in [effectView, solidView, tintView, hostingView, borderView] {
            v.frame = bounds
            v.autoresizingMask = [.width, .height]
            if v !== effectView && v !== hostingView { v.wantsLayer = true }
            addSubview(v)
        }
        solidView.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEnvironmentChange?()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        onEnvironmentChange?()
    }

    var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// Re-applies shape, material and colors. Call after every size, scale, appearance or setting change.
    func apply(size: CGSize, cornerRadius: CGFloat, appearance: CompactAppearance, increaseContrast: Bool,
               backingScale: CGFloat) {
        let theme = CompactTheme(scheme: isDarkAppearance ? .dark : .light, increaseContrast: increaseContrast)
        effectView.isHidden = !appearance.usesMaterial
        solidView.isHidden = appearance.usesMaterial
        tintView.isHidden = !appearance.usesMaterial
        effectView.maskImage = Self.capsuleMask(size: size, radius: cornerRadius)

        let borderWidth = appearance.borderPixels / max(backingScale, 1)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            solidView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            tintView.layer?.backgroundColor = NSColor(theme.tint).cgColor
            borderView.layer?.borderColor = NSColor(theme.border).cgColor
        }
        for v in [solidView, tintView, borderView] {
            v.layer?.cornerRadius = cornerRadius
            v.layer?.cornerCurve = .continuous
        }
        borderView.layer?.borderWidth = borderWidth
    }

    /// Stretchable capsule: the caps stay round, the middle stretches.
    static func capsuleMask(size: CGSize, radius: CGFloat) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
