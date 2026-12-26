import AppKit

/// Elrendezésválasztó (mint a Windows 11 Snap Layouts). Két helyen jelenik meg:
/// - húzás közben a notch alól nyílik le;
/// - a zöld gombra jobb klikkelve, alatta egy sorral, amely megnyitja az app saját menüjét.
/// Az egeret nem kaphatja meg biztosan (húzáskor az ablaké, nyitott menünél a menüé),
/// ezért a kurzort és a kattintást mindig az event tap-ből kapja (`hover(at:)`, `hit(atQuartz:)`).
final class LayoutPicker {
    typealias Pick = (layout: Int, zone: Int)

    enum Hit: Equatable {
        case zone(layout: Int, zone: Int)
        /// Az „‹App› menüje” sor.
        case menuRow
    }

    private var panel: NSPanel?
    private var view: LayoutPickerView?
    private(set) var isShown = false
    /// A panel kerete Quartz-koordinátákban (találatvizsgálathoz).
    private(set) var quartzFrame: CGRect = .zero
    /// Az app menüjét megnyitó sor felirata; nil, ha nincs ilyen sor.
    private var menuRowTitle: String?

    static let thumb = CGSize(width: 92, height: 58)
    static let gap: CGFloat = 12
    static let pad: CGFloat = 14
    static let rowHeight: CGFloat = 24
    /// A csempék és a sor közti elválasztó sáv.
    static let separatorHeight: CGFloat = 11

    static var thumbsWidth: CGFloat {
        let count = CGFloat(SnapLayout.all.count)
        return count * thumb.width + (count - 1) * gap + 2 * pad
    }

    static func size(hasRow: Bool) -> CGSize {
        CGSize(width: thumbsWidth, height: thumb.height + 2 * pad + (hasRow ? separatorHeight + rowHeight + 6 : 0))
    }

    /// A menüsor helye a panel (bal felső origójú) koordinátáiban.
    static let rowRect = CGRect(x: pad - 6, y: thumb.height + 2 * pad + separatorHeight,
                                width: thumbsWidth - 2 * pad + 12, height: rowHeight)

    /// Húzás közben: a megadott kijelző notch-a alatt.
    func show(on screen: ScreenGeometry) {
        guard !isShown else { return }
        menuRowTitle = nil
        let centerX = screen.notch?.midX ?? screen.frame.midX
        present(at: CGPoint(x: centerX - Self.thumbsWidth / 2, y: screen.visible.minY + 8), in: screen,
                interactive: false, animated: true)
    }

    /// Menüként: a bal felső sarka a megadott pontra kerül, azonnal. A `menuRow` az app menüjét megnyitó sor.
    func showMenu(at origin: CGPoint, in screen: ScreenGeometry, menuRow: String?) {
        menuRowTitle = menuRow
        present(at: origin, in: screen, interactive: true, animated: false)
    }

    private func layout(origin: CGPoint, in screen: ScreenGeometry) {
        let size = Self.size(hasRow: menuRowTitle != nil)
        let v = screen.visible
        let x = min(max(origin.x.rounded(), v.minX + 8), v.maxX - size.width - 8)
        let y = min(max(origin.y.rounded(), v.minY + 8), v.maxY - size.height - 8)
        quartzFrame = CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func present(at origin: CGPoint, in screen: ScreenGeometry, interactive: Bool, animated: Bool) {
        isShown = true
        layout(origin: origin, in: screen)

        let panel = self.panel ?? makePanel()
        // Menüként elkapja a kattintást, hogy az ne menjen át az alatta lévő ablakba.
        panel.ignoresMouseEvents = !interactive
        view?.hovered = nil
        view?.menuRowTitle = menuRowTitle

        let target = ScreenGeometry.flip(quartzFrame)
        guard animated else {
            // Nulla hosszú animáció: felülírja az esetleg még futó elhalványítást (különben láthatatlan maradna).
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                panel.animator().alphaValue = 1
            }
            panel.setFrame(target, display: true)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            return
        }
        panel.setFrame(target.offsetBy(dx: 0, dy: 10), display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
    }

    func hide(animated: Bool = true) {
        guard isShown, let panel else { return }
        isShown = false
        view?.hovered = nil
        guard animated else { panel.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isShown else { return }
                self.panel?.orderOut(nil)
            }
        })
    }

    /// A kurzor (Quartz-koordináta) alatti zóna vagy menüpont, kiemeléssel.
    @discardableResult
    func hover(at p: CGPoint) -> Hit? {
        guard isShown, let view else { return nil }
        let found = hit(atQuartz: p)
        if view.hovered != found { view.hovered = found }
        return found
    }

    func hit(atQuartz p: CGPoint) -> Hit? {
        let local = CGPoint(x: p.x - quartzFrame.minX, y: p.y - quartzFrame.minY)
        for (i, layout) in SnapLayout.all.enumerated() {
            let thumb = Self.thumbRect(i)
            guard thumb.contains(local) else { continue }
            for (z, unit) in layout.zones.enumerated()
            where Self.zoneRect(unit, in: thumb).insetBy(dx: -1.5, dy: -1.5).contains(local) {
                return .zone(layout: i, zone: z)
            }
        }
        return menuRowTitle != nil && Self.rowRect.contains(local) ? .menuRow : nil
    }

    static func thumbRect(_ index: Int) -> CGRect {
        CGRect(x: pad + CGFloat(index) * (thumb.width + gap), y: pad, width: thumb.width, height: thumb.height)
    }

    static func zoneRect(_ unit: CGRect, in thumb: CGRect) -> CGRect {
        CGRect(x: thumb.minX + unit.minX * thumb.width, y: thumb.minY + unit.minY * thumb.height,
               width: unit.width * thumb.width, height: unit.height * thumb.height).insetBy(dx: 2, dy: 2)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.canHide = false   // „Többi elrejtése” (⌥⌘H) után is meg kell jelennie
        // A helyi menük fölé, hogy azokat eltakarja.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.animationBehavior = .none

        let view = LayoutPickerView()
        if #available(macOS 26.0, *) {
            // Liquid Glass: a Rendszerbeállítások › Megjelenés „Liquid Glass” (Átlátszó / Színezett)
            // beállítását automatikusan követi, mint a rendszer menüi.
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 18
            glass.contentView = view
            panel.contentView = glass
        } else {
            let blur = NSVisualEffectView()
            blur.material = .hudWindow
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = 14
            blur.layer?.cornerCurve = .continuous
            blur.layer?.masksToBounds = true
            view.translatesAutoresizingMaskIntoConstraints = false
            blur.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: blur.topAnchor),
                view.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            ])
            panel.contentView = blur
        }
        self.panel = panel
        self.view = view
        return panel
    }
}

private final class LayoutPickerView: NSView {
    var hovered: LayoutPicker.Hit? { didSet { needsDisplay = true } }
    var menuRowTitle: String? { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// A kattintást az event tap dolgozza fel; itt csak elnyeljük.
    override func mouseDown(with event: NSEvent) {}

    override func draw(_ dirtyRect: NSRect) {
        let accent = NSColor.controlAccentColor
        for (i, layout) in SnapLayout.all.enumerated() {
            let thumb = LayoutPicker.thumbRect(i)
            var hoveredZone: Int?
            if case .zone(let l, let z) = hovered, l == i { hoveredZone = z }
            NSColor.labelColor.withAlphaComponent(hoveredZone != nil ? 0.12 : 0.06).setFill()
            NSBezierPath(roundedRect: thumb, xRadius: 7, yRadius: 7).fill()

            for (z, unit) in layout.zones.enumerated() {
                let rect = LayoutPicker.zoneRect(unit, in: thumb)
                let path = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
                if hoveredZone == z {
                    accent.setFill()
                    path.fill()
                } else {
                    NSColor.labelColor.withAlphaComponent(0.22).setFill()
                    path.fill()
                    NSColor.labelColor.withAlphaComponent(0.35).setStroke()
                    path.lineWidth = 1
                    path.stroke()
                }
            }
        }
        guard let menuRowTitle else { return }

        // Elválasztó a csempék alatt.
        let top = LayoutPicker.thumb.height + 2 * LayoutPicker.pad
        NSColor.labelColor.withAlphaComponent(0.15).setFill()
        NSRect(x: LayoutPicker.pad, y: top, width: bounds.width - 2 * LayoutPicker.pad, height: 1).fill()

        let rect = LayoutPicker.rowRect
        let isHovered = hovered == .menuRow
        if isHovered {
            accent.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        }
        NSAttributedString(string: menuRowTitle, attributes: [
            .font: NSFont.menuFont(ofSize: 13),
            .foregroundColor: isHovered ? NSColor.white : NSColor.labelColor,
        ]).draw(at: CGPoint(x: rect.minX + 10, y: rect.minY + 3))
    }
}
