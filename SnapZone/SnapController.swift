import AppKit
import ApplicationServices
import os

let log = Logger(subsystem: "com.zoard.SnapZone", category: "snap")

/// Figyeli az ablakhúzást és elengedéskor a kijelző megfelelő részére igazítja az ablakot.
///
/// Fogyasztás: a bal egérgombot csak hallgatózó módban figyeljük (nem késleltetjük), egérmozgást nem.
/// A jobb klikket külön, aktív tap kapja meg, gyors előszűréssel. Húzás elején
/// egyszer kérdezzük le az ablakot az Accessibility API-n, utána a WindowServertől olvassuk a helyét
/// (olcsó). Üresjáratban nincs időzítő, nincs polling – a folyamat alszik.
final class SnapController {
    private enum DragState {
        case idle
        /// Lenyomva, de még nem mozdult eleget.
        case pending(start: CGPoint)
        /// Megvan az ablak, figyeljük, hogy mozog-e (és nem átméreteződik).
        case tracking(window: AXUIElement, id: CGWindowID?, frame: CGRect, checks: Int)
        /// Ablakmozgatás folyik.
        case moving(window: AXUIElement, id: CGWindowID?, originalSize: CGSize)
        /// Nem ablakmozgatás (szövegkijelölés, átméretezés stb.) – felengedésig nem foglalkozunk vele.
        case ignored
    }

    /// Az igazított ablak eredeti mérete – ha elhúzzák, visszakapja (mint Windows-on).
    private struct SnapRecord {
        let originalSize: CGSize
        let snappedSizes: [CGSize]
    }

    private var tap: CFMachPort?
    private var state: DragState = .idle
    private var screens: [ScreenGeometry] = []
    private let overlay = SnapOverlay()
    private let picker = LayoutPicker()
    private var pickerScreen: ScreenGeometry?
    /// A zóna a szomszédhoz igazítás előtt – csak akkor számolunk újra, ha ez változik.
    private var rawTarget: SnapTarget?
    private var activeTarget: SnapTarget?
    private var fitter: NeighborFitter?
    private var snapped: [WindowKey: SnapRecord] = [:]

    /// Jobb klikk a zöld gombon: ehhez az ablakhoz nyílt meg a kattintható választó.
    private struct MenuContext {
        let window: AXUIElement
        let pid: pid_t
        let screen: ScreenGeometry
        let fitter: NeighborFitter
        let originalSize: CGSize
        /// Ahol a jobb klikk történt – itt nyitjuk újra az app menüjét, ha egy pontját választják.
        let click: CGPoint
        let bundleID: String?
    }
    private var rightTap: CFMachPort?
    /// Csak amíg a menüs választó nyitva van: egérmozgás a kiemeléshez (a nyitott helyi menü
    /// elveszi az egeret a paneltől). Egyébként ki van kapcsolva, nem ébreszt.
    private var moveTap: CFMachPort?
    private var menu: MenuContext?
    /// Amíg a menüs választó nyitva van: billentyű, app- vagy asztalváltás bezárja (mint a rendszer menüit).
    private var keyMonitor: Any?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var swallowRightMouseUp = false
    /// A „‹App› menüje” sorra kattintottak: felengedéskor nyitjuk meg az app menüjét
    /// (ha lenyomáskor nyitnánk, a felengedés rögtön bezárná).
    private var nativeMenuOnMouseUp = false

    /// Appok (bundle ID), amelyeknek nincs saját menüjük a zöld gombon – náluk nem kínáljuk fel a sort.
    private var appsWithoutMenu: Set<String> = {
        // Régi verziók maradéka (az előző tévesen jegyzett meg appokat).
        for key in ["menuCache", "appsWithoutZoomMenu"] { UserDefaults.standard.removeObject(forKey: key) }
        return Set(UserDefaults.standard.stringArray(forKey: "appsWithoutZoomMenu2") ?? [])
    }() {
        didSet { UserDefaults.standard.set(Array(appsWithoutMenu), forKey: "appsWithoutZoomMenu2") }
    }

    private(set) var isRunning = false
    /// Futás közben elvették a Kisegítő hozzáférést.
    var onPermissionLost: (() -> Void)?

    // MARK: - Indítás / leállítás

    @discardableResult
    func start() -> Bool {
        if let tap, CFMachPortIsValid(tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            if let rightTap { CGEvent.tapEnable(tap: rightTap, enable: true) } else { startRightClickTap() }
            isRunning = true
            return true
        }
        let mask: CGEventMask = (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .tailAppendEventTap,
                                          options: .listenOnly,
                                          eventsOfInterest: mask,
                                          callback: snapEventCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            log.error("Az event tap létrehozása nem sikerült")
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        startRightClickTap()
        isRunning = true
        log.notice("Elindult")
        return true
    }

    /// Külön, aktív tap csak a jobb klikkre: a zöld gombon elnyeljük, így az app menüje nem nyílik meg magától.
    /// A bal gombos tap marad hallgatózó, így azt sosem késleltetjük.
    private func startRightClickTap() {
        let mask: CGEventMask = (1 << CGEventType.rightMouseDown.rawValue) | (1 << CGEventType.rightMouseUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .headInsertEventTap,
                                          options: .defaultTap,
                                          eventsOfInterest: mask,
                                          callback: rightClickCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            log.error("A jobb klikkes event tap létrehozása nem sikerült")
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        rightTap = tap
        log.notice("Jobb klikkes tap elindult")
    }

    private func setMoveTracking(_ on: Bool) {
        if on && moveTap == nil {
            let mask: CGEventMask = (1 << CGEventType.mouseMoved.rawValue) | (1 << CGEventType.rightMouseDragged.rawValue)
            guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                              eventsOfInterest: mask, callback: snapEventCallback,
                                              userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
            moveTap = tap
        }
        if let moveTap { CGEvent.tapEnable(tap: moveTap, enable: on) }
    }

    func stop() {
        isRunning = false
        // Teljesen lebontjuk: engedély nélkül egy bent maradt aktív tap akadályozná a jobb klikkeket.
        for port in [tap, rightTap, moveTap].compactMap({ $0 }) {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        closeMenu(animated: false)
        tap = nil
        rightTap = nil
        moveTap = nil
        swallowRightMouseUp = false
        reset()
        snapped.removeAll()
        log.notice("Leállítva")
    }

    /// A rendszer lekapcsolhatja a tapeket (időtúllépés). Ha van még engedélyünk, visszakapcsoljuk;
    /// ha elvették, leállunk – különben a lekapcsolás és a visszakapcsolás körbe-körbe menne.
    private func tapWasDisabled() {
        guard isRunning else { return }
        // A saját lekapcsolásunkról (moveTap a választó zárásakor) is jön jelzés – azzal nincs teendő.
        let stopped = [tap, rightTap, menu != nil ? moveTap : nil].compactMap { $0 }.filter { !CGEvent.tapIsEnabled(tap: $0) }
        guard !stopped.isEmpty else { return }
        guard AXIsProcessTrusted() else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isRunning else { return }
                    self.stop()
                    self.onPermissionLost?()
                }
            }
            return
        }
        log.notice("Az event tapet a rendszer lekapcsolta – visszakapcsolás")
        stopped.forEach { CGEvent.tapEnable(tap: $0, enable: true) }
    }

    // MARK: - Események

    fileprivate func handle(_ type: CGEventType, at location: CGPoint) {
        switch type {
        case .leftMouseDown:
            if menu != nil {
                // A választóra kattintás itt dől el (a panel nem kapja meg, ha az app menüje nyitva van).
                if picker.isShown, picker.quartzFrame.contains(location) {
                    switch picker.hit(atQuartz: location) {
                    case .zone(let layout, let zone)?: applyMenuPick(layout: layout, zone: zone)
                    case .menuRow?: nativeMenuOnMouseUp = true
                    case nil: break
                    }
                    return
                }
                closeMenu()
            }
            reset()
            state = .pending(start: location)
        case .leftMouseDragged:
            dragged(to: location)
        case .leftMouseUp:
            if menu != nil, case .idle = state {
                if nativeMenuOnMouseUp {
                    nativeMenuOnMouseUp = false
                    // Ha közben lehúzták róla a kurzort, meggondolták magukat.
                    if picker.hit(atQuartz: location) == .menuRow { openNativeMenu() }
                }
                return
            }
            // Egy gyors rántásnál a mozgás csak az utolsó esemény után látszik: elengedéskor még egyszer ránézünk.
            if case .tracking = state { dragged(to: location, final: true) }
            finish()
        case .mouseMoved, .rightMouseDragged:
            menuHover(at: location)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            tapWasDisabled()
        default:
            break
        }
    }

    // MARK: - Jobb klikk a zöld gombon

    /// Igazat ad, ha az eseményt elnyeltük.
    fileprivate func handleRightClick(_ type: CGEventType, at p: CGPoint, option: Bool) -> Bool {
        switch type {
        case .rightMouseDown:
            if menu != nil { closeMenu() }
            // ⌥ + jobb klikk: csak az app saját menüje.
            guard !option, let (window, button) = AXWindow.zoomButton(at: p) else { return false }
            let swallow = openMenu(for: window, button: button, click: p)
            swallowRightMouseUp = swallow
            return swallow
        case .rightMouseUp:
            defer { swallowRightMouseUp = false }
            return swallowRightMouseUp
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            tapWasDisabled()
            return false
        default:
            return false
        }
    }

    /// Igazat ad, ha a jobb klikket elnyeltük (a választó jelenik meg az app menüje helyett).
    private func openMenu(for window: AXUIElement, button: CGRect, click: CGPoint) -> Bool {
        guard let frame = AXWindow.frame(of: window), let pid = AXWindow.pid(of: window) else { return false }
        screens = ScreenGeometry.current()
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard let screen = SnapZoneDetector.screen(at: center, in: screens)
                ?? SnapZoneDetector.screen(at: click, in: screens) else { return false }

        // Ha már igazítva van, az eredeti méretét visszük tovább (elhúzáskor azt kapja vissza).
        var originalSize = frame.size
        if let record = snapped[WindowKey(element: window)],
           record.snappedSizes.contains(where: { abs($0.width - frame.width) <= 2 && abs($0.height - frame.height) <= 2 }) {
            originalSize = record.originalSize
        }
        let app = NSRunningApplication(processIdentifier: pid)
        let context = MenuContext(window: window, pid: pid, screen: screen,
                                  fitter: NeighborFitter.snapshot(excluding: AXWindow.windowID(of: window)),
                                  originalSize: originalSize, click: click, bundleID: app?.bundleIdentifier)
        menu = context

        let toolbar = AXWindow.hasToolbar(window)
        let offersMenu = toolbar && !appsWithoutMenu.contains(app?.bundleIdentifier ?? "")
        picker.showMenu(at: CGPoint(x: button.minX - 8, y: button.maxY + 6), in: screen,
                        menuRow: offersMenu ? app?.localizedName.map { L("\($0) menüje", "\($0) menu") } ?? L("Az app menüje", "App menu") : nil)
        log.notice("Választó: \(app?.bundleIdentifier ?? "?", privacy: .public), eszközsor: \(toolbar)")
        setMoveTracking(true)
        setDismissTracking(true)
        return true
    }

    private func setDismissTracking(_ on: Bool) {
        let center = NSWorkspace.shared.notificationCenter
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        workspaceObservers.forEach(center.removeObserver)
        workspaceObservers = []
        guard on else { return }

        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeMenu() }
        }
        workspaceObservers = [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification].map {
            center.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.closeMenu() }
            }
        }
    }

    /// „‹App› menüje”: a választó bezárul, és megnyílik az app saját menüje a zöld gombnál –
    /// pont úgy, mintha SnapZone nélkül kattintottál volna jobb gombbal; onnan te választasz.
    private func openNativeMenu() {
        guard let menu else { return }
        closeMenu(animated: false)
        log.notice("Az app saját menüje")
        let cursor = CGEvent(source: nil)?.location
        Self.replayRightClick(at: menu.click)
        if let cursor { CGWarpMouseCursorPosition(cursor) }
        if let bundleID = menu.bundleID { checkNativeMenu(pid: menu.pid, click: menu.click, bundleID: bundleID, attempt: 0) }
    }

    /// Megjegyezzük, ha az appnak nincs menüje a zöld gombon, hogy legközelebb ne kínáljuk fel.
    private func checkNativeMenu(pid: pid_t, click: CGPoint, bundleID: String, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if AXWindow.isMenuOpen(pid: pid, near: click) {
                    self.appsWithoutMenu.remove(bundleID)
                } else if attempt < 20 {              // ~1 s: lassú appot ne könyveljünk el tévesen
                    self.checkNativeMenu(pid: pid, click: click, bundleID: bundleID, attempt: attempt + 1)
                } else {
                    log.notice("Az appnak nincs menüje a zöld gombon")
                    self.appsWithoutMenu.insert(bundleID)
                }
            }
        }
    }

    private func menuHover(at p: CGPoint) {
        guard menu != nil, picker.isShown else { return }
        if case .zone(let layout, let zone)? = picker.hover(at: p), let target = menuTarget(layout: layout, zone: zone) {
            overlay.show(target.frame)
        } else {
            overlay.hide()
        }
    }

    private func applyMenuPick(layout: Int, zone: Int) {
        guard let menu, let target = menuTarget(layout: layout, zone: zone) else { return }
        closeMenu()
        log.notice("Igazítás (menü): \(target.name, privacy: .public)")
        snap(menu.window, to: target, originalSize: menu.originalSize)
    }

    /// A saját újraküldött jobb klikkjeinket így ismerjük fel (a tap átengedi, nem nyit új választót).
    nonisolated static let replayMarker: Int64 = 0x534E_5A01

    private static func replayRightClick(at p: CGPoint) {
        let source = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.rightMouseDown, .rightMouseUp] {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p,
                                      mouseButton: .right) else { continue }
            event.setIntegerValueField(.eventSourceUserData, value: replayMarker)
            event.post(tap: .cghidEventTap)
        }
    }

    private func menuTarget(layout: Int, zone: Int) -> SnapTarget? {
        guard let menu else { return nil }
        let v = menu.screen.visible
        let unit = SnapLayout.all[layout].zones[zone]
        return menu.fitter.fit(SnapTarget(name: "elrendezés \(layout + 1)/\(zone + 1)",
                                          frame: SnapZoneDetector.frame(unit, in: v), visible: v))
    }

    private func closeMenu(animated: Bool = true) {
        menu = nil
        nativeMenuOnMouseUp = false
        setMoveTracking(false)
        setDismissTracking(false)
        picker.hide(animated: animated)
        overlay.hide()
    }

    // MARK: - Húzás

    private func dragged(to p: CGPoint, final: Bool = false) {
        switch state {
        case .pending(let start):
            guard hypot(p.x - start.x, p.y - start.y) >= 3 else { return }
            // Lendületes húzásnál az ablak már elmozdult a kiindulópontról – de a kurzor alatt biztosan ott van.
            guard let window = AXWindow.window(at: p) ?? AXWindow.window(at: start), AXWindow.isSnappable(window) else {
                state = .ignored
                return
            }
            let id = AXWindow.windowID(of: window)
            guard let frame = id.flatMap(AXWindow.serverBounds) ?? AXWindow.frame(of: window) else {
                state = .ignored
                return
            }
            state = .tracking(window: window, id: id, frame: frame, checks: 0)

        case .tracking(let window, let id, let start, let checks):
            // Hosszú, nem ablakmozgató húzásnál (pl. szövegkijelölés) ritkítunk.
            if !final && checks > 30 && checks % 4 != 0 {
                state = .tracking(window: window, id: id, frame: start, checks: checks + 1)
                return
            }
            guard let frame = id.flatMap(AXWindow.serverBounds) ?? AXWindow.frame(of: window) else {
                state = .ignored
                return
            }
            if abs(frame.width - start.width) > 1 || abs(frame.height - start.height) > 1 {
                state = .ignored                      // átméretezés, nem mozgatás
            } else if frame.origin != start.origin {
                log.notice("Ablakmozgatás felismerve (\(checks + 1). eseménynél)")
                beginMoving(window, id: id, frame: frame, cursor: p)
                updateTarget(for: p)
            } else if id == nil && checks >= 40 {
                // AX-szal drága lenne végig figyelni; a WindowServer-lekérdezésnél nincs korlát.
                state = .ignored
            } else {
                state = .tracking(window: window, id: id, frame: start, checks: checks + 1)
            }

        case .moving:
            updateTarget(for: p)

        case .idle, .ignored:
            break
        }
    }

    private func beginMoving(_ window: AXUIElement, id: CGWindowID?, frame: CGRect, cursor: CGPoint) {
        // Húzásonként egyszer frissítjük (Dock elrejtés, kijelző csere is benne van).
        screens = ScreenGeometry.current()
        fitter = nil
        var size = frame.size

        if let record = snapped.removeValue(forKey: WindowKey(element: window)),
           record.snappedSizes.contains(where: { abs($0.width - frame.width) <= 2 && abs($0.height - frame.height) <= 2 }) {
            // Igazított ablakot húznak el: visszakapja az eredeti méretét, a kurzor
            // arányosan ugyanott marad a címsoron.
            let ratio = frame.width > 0 ? (cursor.x - frame.minX) / frame.width : 0.5
            size = record.originalSize
            AXWindow.setSize(window, size)
            AXWindow.setPosition(window, CGPoint(x: (cursor.x - ratio * size.width).rounded(), y: frame.minY))
        }
        state = .moving(window: window, id: id, originalSize: size)
    }

    private func updateTarget(for p: CGPoint) {
        let hit = SnapZoneDetector.hit(at: p, screens: screens)

        // Nyitott választó: amíg a kurzor rajta vagy a notch sávjában van, ő dönt.
        if picker.isShown, let screen = pickerScreen {
            let onPicker = picker.quartzFrame.insetBy(dx: -24, dy: -24).contains(p)
            if case .layoutPicker = hit {} else if !onPicker {
                picker.hide()
                pickerScreen = nil
            }
            if picker.isShown {
                var target: SnapTarget?
                if case .zone(let layout, let zone)? = picker.hover(at: p) {
                    target = SnapTarget(name: "elrendezés \(layout + 1)/\(zone + 1)",
                                        frame: SnapZoneDetector.frame(SnapLayout.all[layout].zones[zone], in: screen.visible),
                                        visible: screen.visible)
                }
                setTarget(target)
                return
            }
        }

        switch hit {
        case .layoutPicker(let screen):
            pickerScreen = screen
            picker.show(on: screen)
            setTarget(nil)
        case .target(let target):
            setTarget(target)
        case nil:
            setTarget(nil)
        }
    }

    /// Új cél: a szomszéd ablakokhoz igazítjuk, és frissítjük az előnézetet.
    private func setTarget(_ raw: SnapTarget?) {
        guard raw != rawTarget else { return }
        rawTarget = raw
        var target = raw
        if let raw {
            if fitter == nil {
                guard case .moving(_, let id, _) = state else { return }
                fitter = NeighborFitter.snapshot(excluding: id)   // húzásonként egyszer
            }
            target = fitter?.fit(raw)
        }
        activeTarget = target
        if let target { overlay.show(target.frame) } else { overlay.hide() }
    }

    private func finish() {
        if case .moving(let window, _, let originalSize) = state {
            if let target = activeTarget {
                log.notice("Igazítás: \(target.name, privacy: .public) \(target.frame.debugDescription, privacy: .public)")
                snap(window, to: target, originalSize: originalSize)
            } else {
                log.notice("Elengedve zónán kívül")
            }
        }
        reset()
    }

    /// Kicsit később igazítunk, hogy a rendszer és az app befejezhesse a saját húzását
    /// (különben az app a húzás végén felülírhatja a mi keretünket), majd egyszer ellenőrizzük.
    private func snap(_ window: AXUIElement, to target: SnapTarget, originalSize: CGSize) {
        let key = WindowKey(element: window)
        snapped[key] = SnapRecord(originalSize: originalSize, snappedSizes: [target.frame.size])

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated { self?.apply(target, to: key, retry: true) }
        }
    }

    private func apply(_ target: SnapTarget, to key: WindowKey, retry: Bool) {
        // Ha közben újra megfogták (a bejegyzés törlődött) vagy máshova igazították, nem rántjuk vissza.
        guard snapped[key]?.snappedSizes.first == target.frame.size else { return }
        AXWindow.setFrame(key.element, target.frame)
        if let actual = AXWindow.frame(of: key.element), let record = snapped[key] {
            snapped[key] = SnapRecord(originalSize: record.originalSize,
                                      snappedSizes: [target.frame.size, actual.size])
        }
        pruneSnapRecordsIfNeeded()
        guard retry else { return }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.snapped[key]?.snappedSizes.first == target.frame.size,
                      let frame = AXWindow.frame(of: key.element) else { return }
                let off = abs(frame.minX - target.frame.minX) + abs(frame.minY - target.frame.minY)
                    + abs(frame.width - target.frame.width) + abs(frame.height - target.frame.height)
                if off > 8 {
                    log.notice("Az app felülírta a keretet (\(Int(off)) px) – újra igazítás")
                    self.apply(target, to: key, retry: false)
                }
            }
        }
    }

    /// Bezárt ablakok bejegyzéseit időnként kidobjuk, hogy a szótár ne nőjön korlátlanul.
    private func pruneSnapRecordsIfNeeded() {
        guard snapped.count > 40 else { return }
        snapped = snapped.filter { AXWindow.frame(of: $0.key.element) != nil }
    }

    private func reset() {
        activeTarget = nil
        rawTarget = nil
        fitter = nil
        state = .idle
        pickerScreen = nil
        // A zöld gombról nyitott választót csak a saját kattintása vagy egy külső kattintás zárja.
        guard menu == nil else { return }
        overlay.hide()
        picker.hide()
    }
}

/// C callback a jobb klikkes tap-hez.
private nonisolated func rightClickCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                            refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon, event.getIntegerValueField(.eventSourceUserData) != SnapController.replayMarker else {
        return Unmanaged.passUnretained(event)
    }
    let location = event.location
    let option = event.flags.contains(.maskAlternate)
    let address = UInt(bitPattern: refcon)
    let swallow = MainActor.assumeIsolated { () -> Bool in
        guard let pointer = UnsafeRawPointer(bitPattern: address) else { return false }
        return Unmanaged<SnapController>.fromOpaque(pointer).takeUnretainedValue().handleRightClick(type, at: location, option: option)
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// C callback az event tap-hez. A tap a fő run loopon fut, így a fő szálon vagyunk.
private nonisolated func snapEventCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                           refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        let location = event.location
        let address = UInt(bitPattern: refcon)
        MainActor.assumeIsolated {
            guard let pointer = UnsafeRawPointer(bitPattern: address) else { return }
            Unmanaged<SnapController>.fromOpaque(pointer).takeUnretainedValue().handle(type, at: location)
        }
    }
    return Unmanaged.passUnretained(event)
}
