import AppKit

/// A Windows-szerű félátlátszó előnézet, ami megmutatja, hova kerül az ablak elengedéskor.
/// Egyetlen ablak, lustán jön létre és újrahasznosítjuk.
final class SnapOverlay {
    private var window: NSWindow?
    private var isShown = false
    private var shownFrame: CGRect = .null

    func show(_ quartzFrame: CGRect) {
        // Egérmozgásonként hívnak: ugyanarra a helyre nem indítunk új animációt.
        guard !isShown || quartzFrame != shownFrame else { return }
        shownFrame = quartzFrame
        let target = ScreenGeometry.flip(quartzFrame).insetBy(dx: 6, dy: 6)
        let window = self.window ?? makeWindow()
        if !isShown {
            isShown = true
            window.setFrame(target.insetBy(dx: target.width * 0.05, dy: target.height * 0.05), display: false)
            window.alphaValue = 0
            window.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(target, display: true)
            window.animator().alphaValue = 1
        }
    }

    func hide(animated: Bool = true) {
        guard isShown, let window else { return }
        isShown = false
        guard animated else { window.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Ha közben újra megjelent, nem rejtjük el.
                guard let self, !self.isShown else { return }
                self.window?.orderOut(nil)
            }
        })
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.canHide = false   // „Többi elrejtése” (⌥⌘H) után is meg kell jelennie
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        window.animationBehavior = .none

        let accent = NSColor.controlAccentColor
        if #available(macOS 26.0, *) {
            // Liquid Glass, kiemelőszínnel árnyalva – a rendszer üveg-beállítását követi.
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 16
            glass.tintColor = accent.withAlphaComponent(0.35)
            window.contentView = glass
        } else {
            let view = NSView()
            view.wantsLayer = true
            if let layer = view.layer {
                layer.backgroundColor = accent.withAlphaComponent(0.18).cgColor
                layer.borderColor = accent.withAlphaComponent(0.75).cgColor
                layer.borderWidth = 2
                layer.cornerRadius = 12
                layer.cornerCurve = .continuous
            }
            window.contentView = view
        }
        self.window = window
        return window
    }
}
