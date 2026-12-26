import AppKit
import ApplicationServices

/// Vékony réteg az Accessibility API fölött. Minden hívás szinkron IPC a cél-apphoz,
/// ezért csak húzás közben, a lehető legritkábban hívjuk őket.
enum AXWindow {
    static let systemWide: AXUIElement = {
        let element = AXUIElementCreateSystemWide()
        // Globális időkorlát: egy lefagyott app se tudja megakasztani a mi fő szálunkat.
        AXUIElementSetMessagingTimeout(element, 0.4)
        return element
    }()

    private static let ownPID = ProcessInfo.processInfo.processIdentifier

    /// A megadott pont alatti elemhez tartozó ablak.
    static func window(at p: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(p.x), Float(p.y), &hit) == .success,
              var element = hit else { return nil }
        for _ in 0..<12 {
            if string(element, "AXRole") == "AXWindow" { return element }
            if let window = child(element, "AXWindow") { return window }
            guard let parent = child(element, "AXParent") else { return nil }
            element = parent
        }
        return nil
    }

    /// Gyors előszűrő: a pont valamelyik ablak felső sarkának közelében van-e, ahol a zöld gomb lehet.
    /// A jobb klikkes tap aktív, vagyis a kattintás addig vár, amíg mi végzünk – ezért a rendszer összes
    /// többi jobb klikkjénél nem szólítjuk meg az appot, csak a WindowServert.
    private static func isNearWindowCorner(_ p: CGPoint) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return list.contains { info in
            guard let layer = info["kCGWindowLayer"] as? Int, (0..<20).contains(layer),
                  let dict = info["kCGWindowBounds"],
                  let b = CGRect(dictionaryRepresentation: dict as! CFDictionary), b.contains(p) else { return false }
            // Jobbról balra író rendszeren a gombok a jobb oldalon vannak.
            return p.y - b.minY <= 60 && min(p.x - b.minX, b.maxX - p.x) <= 130
        }
    }

    /// Ha a pont egy ablak zöld (nagyítás) gombja, visszaadja az ablakot és a gomb keretét.
    static func zoomButton(at p: CGPoint) -> (window: AXUIElement, button: CGRect)? {
        guard isNearWindowCorner(p) else { return nil }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(p.x), Float(p.y), &hit) == .success,
              let element = hit else { return nil }
        let role = string(element, "AXRole") ?? "-", subrole = string(element, "AXSubrole") ?? "-"

        // 1. A találat maga a zöld gomb.
        if subrole == "AXZoomButton", let window = child(element, "AXWindow") ?? child(element, "AXParent"),
           let frame = frame(of: element) {
            return isSnappable(window) ? (window, frame) : nil
        }
        // 2. Tartalék: egyes appoknál a találat a címsor/ablak – a gomb helyét az ablaktól kérjük el.
        if let window = (role == "AXWindow" ? element : nil) ?? self.window(at: p),
           let button = child(window, "AXZoomButton"), let frame = frame(of: button),
           frame.insetBy(dx: -3, dy: -3).contains(p) {
            return isSnappable(window) ? (window, frame) : nil
        }
        return nil
    }

    // MARK: - Az app helyi menüje

    static func pid(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    /// A zöld gombos jobb klikk menüje valójában az ablak eszközsorának menüje (pl. Safari
    /// „Eszközsor testreszabása…”). Eszközsor nélküli ablaknál (pl. Electron appok) nincs ilyen menü.
    static func hasToolbar(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement] else { return false }
        return children.contains { child in
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &role)
            return (role as? String) == (kAXToolbarRole as String)
        }
    }

    /// Nyitva van-e helyi menü a kattintásnál. Újabb macOS-en a menü nem mindig az app AX-fájában van,
    /// ezért a WindowServert is megkérdezzük – így mindegy, melyik folyamat rajzolja.
    static func isMenuOpen(pid: pid_t, near click: CGPoint) -> Bool {
        if let children = attribute(AXUIElementCreateApplication(pid), "AXChildren") as? [AXUIElement],
           children.contains(where: { string($0, "AXRole") == "AXMenu" }) { return true }

        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { info in
            guard let layer = info["kCGWindowLayer"] as? Int, (100..<1000).contains(layer),
                  let owner = info["kCGWindowOwnerPID"] as? pid_t, owner != ownPID,
                  let dict = info["kCGWindowBounds"],
                  let bounds = CGRect(dictionaryRepresentation: dict as! CFDictionary) else { return false }
            return bounds.width > 30 && bounds.height > 20 && bounds.insetBy(dx: -40, dy: -40).contains(click)
        }
    }

    /// Csak a mozgatható és átméretezhető, nem teljes képernyős, nem saját ablakok.
    static func isSnappable(_ window: AXUIElement) -> Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success, pid != ownPID else { return false }
        if let fullScreen = attribute(window, "AXFullScreen"), CFGetTypeID(fullScreen) == CFBooleanGetTypeID(),
           CFBooleanGetValue((fullScreen as! CFBoolean)) { return false }
        return isSettable(window, "AXSize") && isSettable(window, "AXPosition")
    }

    /// Pozíció és méret egyetlen IPC körben.
    static func frame(of window: AXUIElement) -> CGRect? {
        var values: CFArray?
        let names = ["AXPosition", "AXSize"] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(window, names, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let array = values as? [AnyObject], array.count == 2 else { return nil }
        let pos = array[0] as CFTypeRef, size = array[1] as CFTypeRef
        guard CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(pos as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    static func setPosition(_ window: AXUIElement, _ point: CGPoint) {
        var p = point
        if let value = AXValueCreate(.cgPoint, &p) {
            AXUIElementSetAttributeValue(window, "AXPosition" as CFString, value)
        }
    }

    static func setSize(_ window: AXUIElement, _ size: CGSize) {
        var s = size
        if let value = AXValueCreate(.cgSize, &s) {
            AXUIElementSetAttributeValue(window, "AXSize" as CFString, value)
        }
    }

    static func setFrame(_ window: AXUIElement, _ frame: CGRect) {
        // Az „AXEnhancedUserInterface” (pl. VoiceOver-kompatibilis módban) animálja és
        // lassítja az átméretezést – idejére kikapcsoljuk.
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        let app = AXUIElementCreateApplication(pid)
        let enhanced = bool(app, "AXEnhancedUserInterface")
        if enhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, false as CFBoolean) }

        // Méret → pozíció → méret: így kijelzők között és minimális méretnél is pontos lesz.
        setSize(window, frame.size)
        setPosition(window, frame.origin)
        setSize(window, frame.size)

        if enhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, true as CFBoolean) }
    }

    // MARK: - Segédek

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func child(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    private static func bool(_ element: AXUIElement, _ name: String) -> Bool {
        guard let value = attribute(element, name), CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return CFBooleanGetValue((value as! CFBoolean))
    }

    private static func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
    }
}

/// Privát, de évek óta stabil API: az AX ablak WindowServer-azonosítója (Rectangle, yabai is használja).
@_silgen_name("_AXUIElementGetWindow")
private nonisolated func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

extension AXWindow {
    static func windowID(of window: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(window, &id) == .success && id != 0 ? id : nil
    }

    /// Az ablak helye a WindowServer szerint. Húzás közben ez azonnal frissül, míg az
    /// AX-on keresztül az app gyakran csak késve (vagy csak elengedéskor) jelenti az új helyet.
    /// Egyetlen ablakra kérdezünk, ezért olcsó (néhány tíz µs), és nem kell hozzá képernyőfelvételi engedély.
    static func serverBounds(of id: CGWindowID) -> CGRect? {
        var ids: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: UInt(id))]
        guard let array = CFArrayCreate(kCFAllocatorDefault, &ids, 1, nil),
              let list = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]],
              let bounds = list.first?["kCGWindowBounds"] else { return nil }
        return CGRect(dictionaryRepresentation: bounds as! CFDictionary)
    }
}

/// AXUIElement mint szótárkulcs (CFEqual/CFHash alapján – ugyanazt az ablakot jelöli két külön lekérés is).
struct WindowKey: Hashable {
    let element: AXUIElement
    static func == (a: WindowKey, b: WindowKey) -> Bool { CFEqual(a.element, b.element) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
}
