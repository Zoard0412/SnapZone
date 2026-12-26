import AppKit
import ApplicationServices
import ServiceManagement

/// Háttérben futó app: nincs Dock-ikon és menüsor ikon sem. Ha futás közben újra megnyitod
/// (Alkalmazások mappa, Spotlight, Launchpad), megjelenik a beállítóablak.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let snapper = SnapController()
    private var settings: SettingsWindowController?
    private var permissionTimer: Timer?
    private var launchedAtLogin = false
    private let defaults = UserDefaults.standard

    private var isEnabled: Bool {
        get { defaults.object(forKey: "enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "enabled") }
    }

    // MARK: - Életciklus

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Bejelentkezéskori indításnál csendben maradunk, kézi indításnál megmutatjuk az ablakot.
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == kAEOpenApplication,
           event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem {
            launchedAtLogin = true
        }
        if ProcessInfo.processInfo.systemUptime < 180 { launchedAtLogin = true }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        enableLoginItemOnFirstLaunch()
        // Végig figyeljük (értesítés, nem polling): az engedélyt futás közben is megadhatják vagy elvehetik.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(accessibilityChanged),
                                                            name: NSNotification.Name("com.apple.accessibility.api"),
                                                            object: nil)
        snapper.onPermissionLost = { [weak self] in
            self?.waitForAccessibility()
            self?.refreshSettings()
        }

        if AXIsProcessTrusted() {
            startIfAllowed()
        } else {
            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            waitForAccessibility()
        }
        offerToDisableNativeTilingOnce()
        offerToDisableMissionControlDragOnce()
        if !launchedAtLogin || !AXIsProcessTrusted() { showSettings() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    /// Az ablak bezárása ne állítsa le az appot.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: - Kisegítő hozzáférés

    private func startIfAllowed() {
        guard isEnabled, AXIsProcessTrusted() else { return }
        if !snapper.start() { waitForAccessibility() }
    }

    /// Amíg nincs engedély, időnként ránézünk; utána az időzítő megszűnik (üresjáratban nincs polling).
    private func waitForAccessibility() {
        guard permissionTimer == nil else { return }
        let timer = Timer(timeInterval: 2, target: self, selector: #selector(checkAccessibility), userInfo: nil, repeats: true)
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    @objc private func accessibilityChanged() {
        // Az értesítés a jogosultság tényleges frissülése előtt jön.
        perform(#selector(checkAccessibility), with: nil, afterDelay: 0.5)
    }

    @objc private func checkAccessibility() {
        guard AXIsProcessTrusted() else {
            if snapper.isRunning {
                snapper.stop()
                waitForAccessibility()
                refreshSettings()
            }
            return
        }
        permissionTimer?.invalidate()
        permissionTimer = nil
        if !snapper.isRunning { startIfAllowed() }
        refreshSettings()
    }

    private func openAccessibilitySettings() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Indítás bejelentkezéskor

    private func enableLoginItemOnFirstLaunch() {
        guard !defaults.bool(forKey: "loginItemConfigured") else { return }
        defaults.set(true, forKey: "loginItemConfigured")
        try? SMAppService.mainApp.register()
    }

    private func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            showAlert(title: L("Nem sikerült módosítani az automatikus indítást", "Couldn’t change the login item"), text: error.localizedDescription)
        }
        refreshSettings()
    }

    // MARK: - A macOS saját csempézése

    private static let windowManagerDomain = "com.apple.WindowManager" as CFString
    private static let nativeTilingKeys = ["EnableTilingByEdgeDrag", "EnableTopTilingByEdgeDrag"]

    /// A macOS 15+ saját „szélre húzás” csempézése ütközik velünk (mindkettő igazítana).
    private var isNativeTilingOn: Bool {
        Self.nativeTilingKeys.contains { key in
            (CFPreferencesCopyAppValue(key as CFString, Self.windowManagerDomain) as? Bool) ?? true
        }
    }

    private func offerToDisableNativeTilingOnce() {
        guard isNativeTilingOn, !defaults.bool(forKey: "askedAboutNativeTiling") else { return }
        defaults.set(true, forKey: "askedAboutNativeTiling")

        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = L("Kikapcsoljam a macOS saját ablakcsempézését?", "Turn off macOS’s own window tiling?")
        alert.informativeText = L(
            "A macOS is igazítja az ablakokat, ha a képernyő szélére húzod őket. "
            + "Ha mindkettő be van kapcsolva, ütköznek. (Később a SnapZone ablakában is kikapcsolhatod, "
            + "vagy a Rendszerbeállítások › Asztal és Dock › Ablakok résznél.)",
            "macOS also tiles windows when you drag them to a screen edge, and the two conflict. "
            + "(You can also turn it off later in the SnapZone window, "
            + "or in System Settings › Desktop & Dock › Windows.)")
        alert.addButton(withTitle: L("Kikapcsolás", "Turn Off"))
        alert.addButton(withTitle: L("Most nem", "Not Now"))
        if alert.runModal() == .alertFirstButtonReturn { disableNativeTiling() }
    }

    private func disableNativeTiling() {
        for key in Self.nativeTilingKeys {
            CFPreferencesSetAppValue(key as CFString, kCFBooleanFalse, Self.windowManagerDomain)
        }
        CFPreferencesAppSynchronize(Self.windowManagerDomain)
        refreshSettings()
    }

    // MARK: - Mission Control felhúzásra

    private static let dockDomain = "com.apple.dock" as CFString
    private static let missionControlDragKey = "enterMissionControlByTopWindowDrag" as CFString

    /// Ablakot a képernyő tetejére húzva a macOS rövid idő után megnyitja a Mission Controlt –
    /// ez elveszi a teljes képernyőre igazítást és a notch-választót.
    private var isMissionControlDragOn: Bool {
        (CFPreferencesCopyAppValue(Self.missionControlDragKey, Self.dockDomain) as? Bool) ?? true
    }

    private func offerToDisableMissionControlDragOnce() {
        guard isMissionControlDragOn, !defaults.bool(forKey: "askedAboutMissionControlDrag") else { return }
        defaults.set(true, forKey: "askedAboutMissionControlDrag")

        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = L("Kikapcsoljam, hogy a felhúzott ablak megnyissa a Mission Controlt?",
                              "Stop windows dragged to the top from opening Mission Control?")
        alert.informativeText = L(
            "Ha az ablakot a képernyő tetejére húzod, a macOS kis idő múlva megnyitja a "
            + "Mission Controlt (asztalválasztó sáv), és ez megakasztja a teljes képernyőre igazítást. "
            + "A kikapcsoláshoz a Dock egy pillanatra újraindul. (Rendszerbeállítások › Asztal és Dock › "
            + "Mission Control résznél vissza tudod kapcsolni.)",
            "When you drag a window to the top of the screen, macOS opens Mission Control after a moment, "
            + "which interrupts snapping to full screen. The Dock restarts briefly to apply this. "
            + "(You can turn it back on in System Settings › Desktop & Dock › Mission Control.)")
        alert.addButton(withTitle: L("Kikapcsolás", "Turn Off"))
        alert.addButton(withTitle: L("Most nem", "Not Now"))
        if alert.runModal() == .alertFirstButtonReturn { disableMissionControlDrag() }
    }

    private func disableMissionControlDrag() {
        CFPreferencesSetAppValue(Self.missionControlDragKey, kCFBooleanFalse, Self.dockDomain)
        CFPreferencesAppSynchronize(Self.dockDomain)
        // A Dock csak induláskor olvassa be; a launchd azonnal újraindítja.
        let killall = Process()
        killall.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        killall.arguments = ["Dock"]
        try? killall.run()
        refreshSettings()
    }

    // MARK: - Beállítóablak

    private func showSettings() {
        if settings == nil {
            let controller = SettingsWindowController()
            controller.onToggleEnabled = { [weak self] in self?.toggleEnabled() }
            controller.onToggleLogin = { [weak self] in self?.toggleLoginItem() }
            controller.onOpenAccessibility = { [weak self] in self?.openAccessibilitySettings() }
            controller.onDisableNativeTiling = { [weak self] in self?.disableNativeTiling() }
            controller.onDisableMissionControlDrag = { [weak self] in self?.disableMissionControlDrag() }
            // Bezáráskor eldobjuk, hogy háttérben ne foglaljon memóriát.
            controller.onClose = { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.settings = nil } }
            }
            settings = controller
        }
        refreshSettings()
        settings?.present()
    }

    private func refreshSettings() {
        settings?.update(.init(trusted: AXIsProcessTrusted(),
                               enabled: isEnabled,
                               launchAtLogin: SMAppService.mainApp.status == .enabled,
                               nativeTilingOn: isNativeTilingOn,
                               missionControlDragOn: isMissionControlDragOn))
    }

    private func toggleEnabled() {
        isEnabled.toggle()
        if isEnabled { startIfAllowed() } else { snapper.stop() }
        refreshSettings()
    }

    private func showAlert(title: String, text: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}
