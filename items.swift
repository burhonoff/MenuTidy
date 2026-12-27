import AppKit
import ApplicationServices

/// Работа со значками других приложений через «Универсальный доступ».
enum MenuBarItems {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        // Запрос добавляет MenuTidy в список, но окно macOS показывает не всегда,
        // поэтому нужный раздел настроек открываем сами.
        if AXIsProcessTrustedWithOptions([key: true] as CFDictionary) { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Значки приложения в строке меню. Может ждать ответа приложения: вызывать не из главного потока.
    static func items(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var bar: CFTypeRef?, children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &bar) == .success,
              let bar, CFGetTypeID(bar) == AXUIElementGetTypeID(),
              AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &children) == .success
        else { return [] }
        return children as? [AXUIElement] ?? []
    }

    /// Нажимает первый значок. Пока меню открыто, приложение не отвечает, поэтому таймаут — тоже успех.
    static func press(_ pid: pid_t) -> Bool {
        guard let item = items(of: pid).first else { return false }
        AXUIElementSetMessagingTimeout(item, 1)
        let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
        return result == .success || result == .cannotComplete
    }
}
