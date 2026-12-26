import AppKit

/// Egy kijelző Quartz-koordinátákban (bal felső sarok az origó, a főkijelzőhöz mérve) –
/// ugyanabban a rendszerben, amit az egéresemények, a WindowServer és az Accessibility API használ.
struct ScreenGeometry {
    let frame: CGRect
    /// Menüsor és Dock nélküli terület.
    let visible: CGRect
    /// A kamera kivágás (notch) területe, ha van.
    let notch: CGRect?

    static func current() -> [ScreenGeometry] {
        let height = primaryHeight
        return NSScreen.screens.map { screen in
            ScreenGeometry(frame: flip(screen.frame, height), visible: flip(screen.visibleFrame, height),
                           notch: notchRect(of: screen, height))
        }
    }

    private static func notchRect(of screen: NSScreen, _ height: CGFloat) -> CGRect? {
        guard screen.safeAreaInsets.top > 0,
              var left = screen.auxiliaryTopLeftArea, var right = screen.auxiliaryTopRightArea else { return nil }
        // Ha a területek a kijelzőhöz képest relatívak, globálissá tesszük őket.
        if !screen.frame.insetBy(dx: -1, dy: -1).contains(left) {
            left = left.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
            right = right.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        }
        guard right.minX > left.maxX else { return nil }
        let notch = CGRect(x: left.maxX, y: left.minY, width: right.minX - left.maxX, height: left.height)
        return flip(notch, height)
    }

    /// A főkijelző (amelyiken a menüsor van) magassága; ehhez képest tükrözünk.
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    /// AppKit (bal alsó origó) ↔ Quartz (bal felső origó). Az átalakítás önmaga inverze.
    static func flip(_ r: CGRect, _ height: CGFloat = primaryHeight) -> CGRect {
        CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height)
    }
}

struct SnapTarget: Equatable {
    let name: String
    /// A cél ablakkeret, Quartz-koordinátákban.
    let frame: CGRect
    /// A kijelző hasznos területe, amelyre igazítunk.
    let visible: CGRect
}

/// Mit talált a kurzor a képernyő szélén.
enum EdgeHit {
    case target(SnapTarget)
    /// A notch alatt: az elrendezésválasztó jelenjen meg ezen a kijelzőn.
    case layoutPicker(ScreenGeometry)
}

enum SnapZoneDetector {
    /// Ennyi pixelen belül számít a kurzor a kijelző szélén lévőnek.
    static let edgeMargin: CGFloat = 6
    /// A sarkok „elkapási” tartománya a szél mentén.
    static let cornerReach: CGFloat = 100
    /// A notch két oldalán ennyivel szélesebb sávban is megjelenik a választó.
    static let notchPadding: CGFloat = 40

    static func screen(at p: CGPoint, in screens: [ScreenGeometry]) -> ScreenGeometry? {
        screens.first(where: { $0.frame.contains(p) })
            ?? screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(p) })
    }

    static func hit(at p: CGPoint, screens: [ScreenGeometry]) -> EdgeHit? {
        guard let screen = screen(at: p, in: screens) else { return nil }
        let f = screen.frame, v = screen.visible

        // A notch sávjában (a menüsor magasságáig) az elrendezésválasztó jön.
        if let notch = screen.notch, p.y <= notch.maxY,
           p.x >= notch.minX - notchPadding, p.x <= notch.maxX + notchPadding {
            return .layoutPicker(screen)
        }

        let atLeft = p.x <= f.minX + edgeMargin
        let atRight = p.x >= f.maxX - 1 - edgeMargin
        let atTop = p.y <= f.minY + edgeMargin
        let atBottom = p.y >= f.maxY - 1 - edgeMargin

        let nearTop = p.y <= v.minY + cornerReach
        let nearBottom = p.y >= v.maxY - cornerReach
        let nearLeft = p.x <= v.minX + cornerReach
        let nearRight = p.x >= v.maxX - cornerReach

        let unit: CGRect
        let name: String
        if atLeft {
            (name, unit) = nearTop ? ("bal felső negyed", .topLeft) : nearBottom ? ("bal alsó negyed", .bottomLeft) : ("bal fél", .leftHalf)
        } else if atRight {
            (name, unit) = nearTop ? ("jobb felső negyed", .topRight) : nearBottom ? ("jobb alsó negyed", .bottomRight) : ("jobb fél", .rightHalf)
        } else if atTop {
            (name, unit) = nearLeft ? ("bal felső negyed", .topLeft) : nearRight ? ("jobb felső negyed", .topRight) : ("teljes képernyő", .full)
        } else if atBottom, nearLeft || nearRight {
            // Az alsó szél közepe (Windows-on sem) nem csinál semmit, csak a sarkai.
            (name, unit) = nearLeft ? ("bal alsó negyed", .bottomLeft) : ("jobb alsó negyed", .bottomRight)
        } else {
            return nil
        }
        return .target(SnapTarget(name: name, frame: frame(unit, in: v), visible: v))
    }

    /// Egységnyi (0…1, bal felső origójú) téglalap leképezése a hasznos területre, egész pixelekre.
    static func frame(_ unit: CGRect, in v: CGRect) -> CGRect {
        let x0 = (v.minX + unit.minX * v.width).rounded(), x1 = (v.minX + unit.maxX * v.width).rounded()
        let y0 = (v.minY + unit.minY * v.height).rounded(), y1 = (v.minY + unit.maxY * v.height).rounded()
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

extension CGRect {
    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    static let leftHalf = CGRect(x: 0, y: 0, width: 0.5, height: 1)
    static let rightHalf = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
    static let topLeft = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
    static let topRight = CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
    static let bottomLeft = CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
    static let bottomRight = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
}

/// A notch alatti választó elrendezései (Windows 11 Snap Layouts mintára). Egységnyi, bal felső origójú zónák.
struct SnapLayout {
    let zones: [CGRect]

    static let all: [SnapLayout] = {
        let t: CGFloat = 1.0 / 3, tt: CGFloat = 2.0 / 3
        return [
            SnapLayout(zones: [.full]),                       // teljes képernyő
            SnapLayout(zones: [.leftHalf, .rightHalf]),
            SnapLayout(zones: [CGRect(x: 0, y: 0, width: tt, height: 1), CGRect(x: tt, y: 0, width: t, height: 1)]),
            SnapLayout(zones: [CGRect(x: 0, y: 0, width: t, height: 1), CGRect(x: t, y: 0, width: tt, height: 1)]),
            SnapLayout(zones: [CGRect(x: 0, y: 0, width: t, height: 1), CGRect(x: t, y: 0, width: t, height: 1),
                               CGRect(x: tt, y: 0, width: t, height: 1)]),
            SnapLayout(zones: [.leftHalf, .topRight, .bottomRight]),
            SnapLayout(zones: [.topLeft, .topRight, .bottomLeft, .bottomRight]),
        ]
    }()
}

/// Egy másik, már a kijelző széléhez igazított ablak – ha a célzóna mellette van, hozzá igazodunk.
struct NeighborFitter {
    /// A többi látható ablak kerete (elölről hátrafelé). Húzásonként egyszer kérdezzük le.
    let windows: [CGRect]

    static func snapshot(excluding id: CGWindowID?) -> NeighborFitter {
        let ownPID = Int(ProcessInfo.processInfo.processIdentifier)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let frames: [CGRect] = list.compactMap { info in
            guard (info["kCGWindowLayer"] as? Int) == 0,
                  (info["kCGWindowAlpha"] as? Double ?? 1) > 0.05,
                  (info["kCGWindowOwnerPID"] as? Int) != ownPID,
                  id == nil || (info["kCGWindowNumber"] as? CGWindowID) != id,
                  let dict = info["kCGWindowBounds"],
                  let rect = CGRect(dictionaryRepresentation: dict as! CFDictionary),
                  rect.width >= 120, rect.height >= 120 else { return nil }
            return rect
        }
        return NeighborFitter(windows: frames)
    }

    private static let tolerance: CGFloat = 4
    /// A szomszéd széle legfeljebb a kijelző ennyied részével lehet arrébb az alap osztásvonaltól.
    private static let maxShift: CGFloat = 0.3
    private static let minSize: CGFloat = 200

    /// A cél belső széleit (amelyek nem a kijelző szélén vannak) a szomszéd ablak széléhez igazítja,
    /// ha az a kijelző túloldali széléig ér és átfedi a célt.
    func fit(_ target: SnapTarget) -> SnapTarget {
        let v = target.visible, tol = Self.tolerance
        var r = target.frame
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= tol }
        func vOverlap(_ w: CGRect) -> Bool { min(w.maxY, r.maxY) - max(w.minY, r.minY) >= r.height * 0.5 }
        func hOverlap(_ w: CGRect) -> Bool { min(w.maxX, r.maxX) - max(w.minX, r.minX) >= r.width * 0.5 }

        if !near(r.maxX, v.maxX), let w = windows.first(where: {
            near($0.maxX, v.maxX) && vOverlap($0) && abs($0.minX - r.maxX) <= v.width * Self.maxShift
                && $0.minX - r.minX >= Self.minSize
        }) { r.size.width = w.minX - r.minX }

        if !near(r.minX, v.minX), let w = windows.first(where: {
            near($0.minX, v.minX) && vOverlap($0) && abs($0.maxX - r.minX) <= v.width * Self.maxShift
                && r.maxX - $0.maxX >= Self.minSize
        }) { r.size.width = r.maxX - w.maxX; r.origin.x = w.maxX }

        if !near(r.maxY, v.maxY), let w = windows.first(where: {
            near($0.maxY, v.maxY) && hOverlap($0) && abs($0.minY - r.maxY) <= v.height * Self.maxShift
                && $0.minY - r.minY >= Self.minSize
        }) { r.size.height = w.minY - r.minY }

        if !near(r.minY, v.minY), let w = windows.first(where: {
            near($0.minY, v.minY) && hOverlap($0) && abs($0.maxY - r.minY) <= v.height * Self.maxShift
                && r.maxY - $0.maxY >= Self.minSize
        }) { r.size.height = r.maxY - w.maxY; r.origin.y = w.maxY }

        return r == target.frame ? target : SnapTarget(name: target.name, frame: r, visible: v)
    }
}
