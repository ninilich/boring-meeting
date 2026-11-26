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
/// Deliberately non-generic: a generic NSHostingView subclass crashes the Release optimizer (EarlyPerfInliner
/// on the deinit), so the root view is type-erased and any `View` is accepted through the convenience init.
final class CompactHostingView: NSHostingView<AnyView> {
    convenience init<V: View>(rootView: V) {
        self.init(rootView: AnyView(rootView))
    }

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
    /// `fill` is the resolved capsule fill for the current state (idle is faintly green, spec 2.7).
    func apply(size: CGSize, cornerRadius: CGFloat, appearance: CompactAppearance, fill: CompactCapsuleFill,
               increaseContrast: Bool, reduceMotion: Bool, backingScale: CGFloat) {
        let theme = Theme(scheme: isDarkAppearance ? .dark : .light, increaseContrast: increaseContrast)
        effectView.isHidden = !appearance.usesMaterial
        solidView.isHidden = appearance.usesMaterial
        tintView.isHidden = !appearance.usesMaterial
        effectView.maskImage = Self.capsuleMask(size: size, radius: cornerRadius)

        let borderWidth = appearance.borderPixels / max(backingScale, 1)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let tintColor: NSColor, solidColor: NSColor
            switch fill {
            case .materialTint(let token):
                tintColor = NSColor(theme.color(token))
                solidColor = .windowBackgroundColor
            case .opaqueToken(let token):
                tintColor = NSColor(theme.color(.tint))
                solidColor = NSColor(theme.color(token))
            case .opaqueSystem(let system):
                tintColor = NSColor(theme.color(.tint))
                solidColor = Theme.nsColor(system)
            }
            setBackground(tintColor.cgColor, of: tintView, animated: !reduceMotion)
            setBackground(solidColor.cgColor, of: solidView, animated: !reduceMotion)
            borderView.layer?.borderColor = NSColor(theme.color(.hairline)).cgColor
        }
        for v in [solidView, tintView, borderView] {
            v.layer?.cornerRadius = cornerRadius
            v.layer?.cornerCurve = .continuous
        }
        borderView.layer?.borderWidth = borderWidth
    }

    /// Sets a layer color; a changed color cross-fades over 0.2 s unless Reduce Motion is on (or the view is offscreen).
    private func setBackground(_ color: CGColor, of view: NSView, animated: Bool) {
        guard let layer = view.layer else { return }
        let old = layer.presentation()?.backgroundColor ?? layer.backgroundColor
        layer.backgroundColor = color
        guard animated, window != nil, !view.isHidden, let old, old != color else { return }
        let fade = CABasicAnimation(keyPath: "backgroundColor")
        fade.fromValue = old
        fade.toValue = color
        fade.duration = 0.2
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(fade, forKey: "capsuleFill")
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
