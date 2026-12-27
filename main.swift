import AppKit
import Carbon.HIToolbox
import SwiftUI

private enum Key {
    static let seenHelp = "seenHelp"
    static let hiddenApps = "hiddenApps"   // [bundle id: название]
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// Почему скрытие сейчас ослаблено.
    private enum Reveal: Equatable {
        case none
        case app(String)   // открываем меню одного приложения
        case clock         // курсор у часов: иначе macOS не откроет Центр уведомлений
        case all           // «Показать все» из меню
    }

    private let defaults = UserDefaults.standard
    private let policy = MenuBarPolicy()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let ownID = Bundle.main.bundleIdentifier ?? "local.menutidy"
    private var hotKey: EventHotKeyRef?
    private var appsObserver: NSKeyValueObservation?
    private var refreshPending = false
    private var settingsWindow: NSWindow?
    private lazy var model = SettingsModel(app: self)

    private var reveal = Reveal.none
    private var revealTimer: Timer?
    private var notificationCenterOpen = false
    /// Есть ли у приложения значок в строке меню. Пусто, пока не проверено или нет доступа.
    private var hasItem: [String: Bool] = [:]
    private var scanning = false

    private var hiddenApps: [String: String] {
        get { defaults.dictionary(forKey: Key.hiddenApps) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Key.hiddenApps) }
    }

    // MARK: Запуск

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Настройки прежних версий.
        for key in ["collapsed", "hideMode", "hoverReveal", "leftApps", "rightApps", "autoHideSeconds"] {
            defaults.removeObject(forKey: key)
        }

        statusItem.autosaveName = "MenuTidyToggle"
        let image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Скрытые приложения")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = "Скрытые приложения (⌃⌥B)"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        registerHotKey()
        watchClock()
        scanItems()

        // KVO, а не didLaunchApplication: оно не приходит для приложений, живущих только в строке меню.
        appsObserver = NSWorkspace.shared.observe(\.runningApplications) { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.appsChanged() } }
        }

        update()
        if !defaults.bool(forKey: Key.seenHelp) {
            defaults.set(true, forKey: Key.seenHelp)
            showSettings()
        }
    }

    func applicationWillTerminate(_ notification: Notification) { policy?.release() }

    // Повторный запуск из «Программ» открывает настройки.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            switch url.host {
            case "list": openList()
            case "settings": showSettings()
            default: break
            }
        }
    }

    // MARK: Список под стрелкой

    func openList() { statusItem.button?.performClick(nil) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let apps = hiddenRunningApps()
        if apps.isEmpty {
            menu.addItem(withTitle: "Скрытых приложений нет", action: nil, keyEquivalent: "")
        }
        for app in apps {
            let item = menu.addItem(withTitle: app.localizedName ?? app.bundleIdentifier ?? "",
                                    action: #selector(openFromList(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app.bundleIdentifier
            if let icon = app.icon?.copy() as? NSImage {
                icon.size = NSSize(width: 18, height: 18)
                item.image = icon
            }
        }
        menu.addItem(.separator())
        if !apps.isEmpty {
            menu.addItem(withTitle: "Показать все на 10 секунд", action: #selector(showAll), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "Настройки…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Завершить MenuTidy", action: #selector(quit), keyEquivalent: "q").target = self
    }

    private func hiddenRunningApps() -> [NSRunningApplication] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.filter {
            guard let id = $0.bundleIdentifier, hiddenApps[id] != nil, hasItem[id] != false else { return false }
            return seen.insert(id).inserted
        }.sorted { ($0.localizedName ?? "").localizedCompare($1.localizedName ?? "") == .orderedAscending }
    }

    @objc private func openFromList(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { openItem(id) }
    }

    /// Возвращает в строку один значок, нажимает его и прячет, когда меню закроется.
    private func openItem(_ id: String) {
        guard hiddenApps[id] != nil,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { return }
        let pid = app.processIdentifier
        setReveal(.app(id))
        guard MenuBarItems.isTrusted else { return finishReveal(.app(id), after: 8) { false } }

        // Окна, что были до нажатия (например, постоянная панель), открытым меню не считаем.
        let before = overlayWindows(of: pid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard self.reveal == .app(id) else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let pressed = MenuBarItems.press(pid)
                // Не нажалось — оставляем значок подольше, чтобы его можно было нажать самому.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.finishReveal(.app(id), after: pressed ? 1 : 8) {
                            !self.overlayWindows(of: pid).subtracting(before).isEmpty
                        }
                    }
                }
            }
        }
    }

    private func overlayWindows(of pid: pid_t) -> Set<Int> {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(windows.filter {
            ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int ?? 0) > 0
        }.compactMap { $0[kCGWindowNumber as String] as? Int })
    }

    @objc private func showAll() {
        setReveal(.all)
        finishReveal(.all, after: 10) { self.mouseInMenuBar }
    }

    // MARK: Скрытие

    func setHidden(_ id: String, name: String, _ hidden: Bool) {
        hiddenApps[id] = hidden ? name : nil
        setReveal(.none)
    }

    private func setReveal(_ new: Reveal) {
        revealTimer?.invalidate()
        reveal = new
        update()
    }

    /// Снова прячет значки через `seconds`, но не раньше, чем `busy` вернёт false.
    private func finishReveal(_ which: Reveal, after seconds: TimeInterval, busy: @escaping @MainActor () -> Bool) {
        guard reveal == which else { return }
        let earliest = Date().addingTimeInterval(seconds)
        revealTimer?.invalidate()
        revealTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in
            MainActor.assumeIsolated {
                if Date() >= earliest, NSEvent.pressedMouseButtons == 0, !busy() { self.setReveal(.none) }
            }
        }
    }

    /// Система принимает список разрешённых, поэтому разрешаем всё запущенное, кроме скрытого.
    private func update() {
        var hide = Set(hiddenApps.keys)
        if case .app(let id) = reveal { hide.remove(id) }
        if reveal == .all || reveal == .clock || hiddenApps.isEmpty { policy?.release(); return }

        guard let policy else {
            return showAlert("Эта версия macOS не поддерживается",
                             "MenuTidy не нашёл нужный системный интерфейс. Он есть в macOS 27.")
        }
        guard Self.canStayVisible(Bundle.main.bundleURL) else {
            return showAlert("Переместите MenuTidy в «Программы»",
                             "macOS оставляет в строке меню только приложения из папки /Applications. Из другого места исчезла бы и сама стрелка.")
        }
        var allowed = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        allowed.subtract(hide)
        allowed.insert(ownID)
        policy.apply(allowed: allowed) { message in
            policy.release()
            self.showAlert("macOS не разрешила скрыть иконки",
                           "Возможно, обновление macOS закрыло этот способ (так сделано в бете 27.4).\n\n\(message)")
        }
    }

    /// Проверено на macOS 27.3: во время скрытия список разрешённых действует
    /// только для приложений из /Applications (и системных), ~/Applications не подходит.
    private static func canStayVisible(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        return path.hasPrefix("/Applications/") || path.hasPrefix("/System/")
    }

    /// Новое приложение надо добавить в разрешённые, иначе его иконка не появится.
    private func appsChanged() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.refreshPending = false
            self.update()
            self.scanItems()
        }
    }

    // MARK: Часы

    private func watchClock() {
        let handler: (NSEvent) -> Void = { event in
            MainActor.assumeIsolated { event.type == .mouseMoved ? self.mouseMoved() : self.mouseClicked() }
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown]
        NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler)
        NSEvent.addLocalMonitorForEvents(matching: mask) { handler($0); return $0 }
    }

    private func mouseMoved() {
        guard reveal == .none, !hiddenApps.isEmpty, mouseOverClock else { return }
        notificationCenterOpen = false
        setReveal(.clock)
        finishReveal(.clock, after: 0.5) { self.mouseOverClock || self.notificationCenterOpen }
    }

    private func mouseClicked() {
        guard reveal == .clock else { return }
        if mouseOverClock {
            notificationCenterOpen.toggle()
        } else if let screen = mouseScreen, NSEvent.mouseLocation.x < screen.frame.maxX - 420 {
            notificationCenterOpen = false
        }
    }

    private var mouseScreen: NSScreen? {
        NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
    }
    private var mouseInMenuBar: Bool {
        guard let screen = mouseScreen else { return false }
        return NSEvent.mouseLocation.y >= screen.frame.maxY - max(24, screen.safeAreaInsets.top)
    }
    private var mouseOverClock: Bool {
        guard mouseInMenuBar, let screen = mouseScreen else { return false }
        return NSEvent.mouseLocation.x >= screen.frame.maxX - 170
    }

    // MARK: Окно настроек

    var settingsVisible: Bool { settingsWindow?.isVisible == true }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            window.title = "MenuTidy"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Приложения, у которых может быть значок в строке меню.
    private func candidates() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy != .prohibited, let id = app.bundleIdentifier, id != ownID,
                  let path = app.bundleURL?.path else { return false }
            return !path.hasPrefix("/System/") && !path.hasPrefix("/Library/Apple/") && !path.contains(".framework/")
                // Вспомогательные процессы внутри других приложений.
                && !app.bundleURL!.deletingLastPathComponent().path.contains(".app/")
        }
    }

    /// Выясняет в фоне, у кого есть значок: приложение может отвечать не сразу.
    func scanItems() {
        guard MenuBarItems.isTrusted, !scanning else { return }
        scanning = true
        let apps = candidates().map { ($0.bundleIdentifier!, $0.processIdentifier) }
        DispatchQueue.global(qos: .utility).async {
            var found: [String: Bool] = [:]
            for (id, pid) in apps { found[id] = found[id] == true || !MenuBarItems.items(of: pid).isEmpty }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.scanning = false
                    self.hasItem = found
                }
            }
        }
    }

    func rows() -> [AppRow] {
        var names = hiddenApps
        var icons: [String: NSImage] = [:]
        var forced = Set<String>()
        for app in candidates() {
            guard let id = app.bundleIdentifier, let url = app.bundleURL else { continue }
            icons[id] = app.icon
            if hasItem[id] != false { names[id] = app.localizedName ?? id }
            if !Self.canStayVisible(url) { forced.insert(id) }
        }
        return names.sorted { $0.value.localizedCompare($1.value) == .orderedAscending }.map {
            AppRow(id: $0.key, name: $0.value, icon: icons[$0.key],
                   hidden: hiddenApps[$0.key] != nil, forced: forced.contains($0.key))
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func showAlert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate()
        alert.runModal()
    }

    // MARK: Глобальная клавиша (Carbon не требует доступа к Универсальному доступу)

    private func registerHotKey() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.openList() }
            return noErr
        }, 1, &type, nil, nil)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_B), UInt32(controlKey | optionKey),
                                         EventHotKeyID(signature: 0x4D544459, id: 1),
                                         GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr { NSLog("MenuTidy: сочетание ⌃⌥B занято (%d)", status) }
    }
}

let delegate = MainActor.assumeIsolated { AppDelegate() }
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
