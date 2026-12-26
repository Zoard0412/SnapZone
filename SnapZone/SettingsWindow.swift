import AppKit

/// Kis beállítóablak. Akkor jelenik meg, ha a SnapZone-t futás közben újra megnyitod
/// (pl. az Alkalmazások mappából), mert menüsor ikonja nincs. Bezáráskor felszabadul.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    struct State {
        var trusted: Bool
        var enabled: Bool
        var launchAtLogin: Bool
        var nativeTilingOn: Bool
        var missionControlDragOn: Bool
    }

    var onToggleEnabled: (() -> Void)?
    var onToggleLogin: (() -> Void)?
    var onOpenAccessibility: (() -> Void)?
    var onDisableNativeTiling: (() -> Void)?
    var onDisableMissionControlDrag: (() -> Void)?
    var onClose: (() -> Void)?

    private let status = NSTextField(labelWithString: "")
    private let permissionButton = NSButton(title: "", target: nil, action: nil)
    private let enabledBox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let loginBox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let tilingButton = NSButton(title: "", target: nil, action: nil)
    private let missionControlButton = NSButton(title: "", target: nil, action: nil)
    private let languageLabel = NSTextField(labelWithString: "")
    private let languagePopup = NSPopUpButton()
    private let help = NSTextField(wrappingLabelWithString: "")
    private let quit = NSButton(title: "", target: NSApp, action: #selector(NSApplication.terminate(_:)))
    private var state: State?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 240),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "SnapZone"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildUI()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildUI() {
        permissionButton.target = self; permissionButton.action = #selector(permission)
        enabledBox.target = self; enabledBox.action = #selector(toggleEnabled)
        loginBox.target = self; loginBox.action = #selector(toggleLogin)
        tilingButton.target = self; tilingButton.action = #selector(disableTiling)
        missionControlButton.target = self; missionControlButton.action = #selector(disableMissionControl)

        languagePopup.target = self; languagePopup.action = #selector(changeLanguage)
        languagePopup.addItems(withTitles: Language.allCases.map(\.title))
        let language = NSStackView(views: [languageLabel, languagePopup])

        help.textColor = .secondaryLabelColor
        help.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let stack = NSStackView(views: [status, permissionButton, enabledBox, loginBox, language, tilingButton, missionControlButton, help, quit])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        stack.setCustomSpacing(16, after: missionControlButton)
        stack.setCustomSpacing(16, after: help)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 380),
        ])
        window?.contentView = content
        localize()
    }

    private func localize() {
        permissionButton.title = L("Engedély megadása…", "Grant Permission…")
        enabledBox.title = L("Ablakigazítás bekapcsolva", "Window snapping enabled")
        loginBox.title = L("Indítás bejelentkezéskor", "Launch at login")
        tilingButton.title = L("A macOS saját csempézésének kikapcsolása", "Turn off macOS’s own window tiling")
        missionControlButton.title = L("Felhúzott ablak ne nyissa meg a Mission Controlt",
                                       "Stop dragged windows opening Mission Control")
        languageLabel.stringValue = L("Nyelv:", "Language:")
        for (i, language) in Language.allCases.enumerated() { languagePopup.item(at: i)?.title = language.title }
        languagePopup.selectItem(at: Language.allCases.firstIndex(of: .selected) ?? 0)
        help.stringValue = L("""
            Húzd az ablakot a címsoránál fogva:
            • a képernyő tetejére → teljes képernyő
            • bal / jobb szélre → fél képernyő
            • sarokba → negyed képernyő
            • a notch alá → elrendezésválasztó
            • jobb klikk a zöld gombon → elrendezésválasztó (⌥: az app menüje)
            """, """
            Drag a window by its title bar:
            • to the top of the screen → full screen
            • to the left / right edge → half screen
            • to a corner → quarter screen
            • under the notch → layout picker
            • right-click the green button → layout picker (⌥: the app’s menu)
            """)
        quit.title = L("Kilépés a SnapZone-ból", "Quit SnapZone")
    }

    func update(_ s: State) {
        state = s
        if !s.trusted {
            status.stringValue = L("⚠︎ Kisegítő hozzáférés engedély szükséges", "⚠︎ Accessibility permission required")
            status.textColor = .systemOrange
        } else {
            status.stringValue = s.enabled ? L("✓ Fut a háttérben", "✓ Running in the background") : L("Szüneteltetve", "Paused")
            status.textColor = s.enabled ? .systemGreen : .secondaryLabelColor
        }
        permissionButton.isHidden = s.trusted
        enabledBox.state = s.enabled ? .on : .off
        loginBox.state = s.launchAtLogin ? .on : .off
        tilingButton.isHidden = !s.nativeTilingOn
        missionControlButton.isHidden = !s.missionControlDragOn
        window?.layoutIfNeeded()
    }

    func present() {
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func changeLanguage() {
        Language.selected = Language.allCases[languagePopup.indexOfSelectedItem]
        localize()
        if let state { update(state) }
    }

    @objc private func permission() { onOpenAccessibility?() }
    @objc private func toggleEnabled() { onToggleEnabled?() }
    @objc private func toggleLogin() { onToggleLogin?() }
    @objc private func disableTiling() { onDisableNativeTiling?() }
    @objc private func disableMissionControl() { onDisableMissionControlDrag?() }

    func windowWillClose(_ notification: Notification) { onClose?() }
}
