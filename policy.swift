import Foundation

/// Обёртка над недокументированной политикой строки меню macOS 27 (MenuBarClientCore).
/// Пока «заявка» жива, MenuBarAgent показывает только разрешённые приложения.
/// Если MenuTidy завершится, система сама вернёт все иконки.
@MainActor
final class MenuBarPolicy {
    private static let path = "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore"
    private static let configure = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")
    private static let activate = NSSelectorFromString("activateWithConfiguration:completionHandler:")
    private static let invalidate = NSSelectorFromString("invalidate")

    private let configurationClass: NSObject.Type
    private let assertionClass: NSObject.Type
    private var assertion: NSObject?

    init?() {
        guard dlopen(Self.path, RTLD_NOW) != nil,
              let configuration = NSClassFromString("MBAssessmentModeConfiguration") as? NSObject.Type,
              let assertion = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type,
              configuration.instancesRespond(to: Self.configure),
              assertion.instancesRespond(to: Self.activate),
              assertion.instancesRespond(to: Self.invalidate) else { return nil }
        configurationClass = configuration
        assertionClass = assertion
    }

    func apply(allowed: Set<String>, onError: @escaping @MainActor (String) -> Void) {
        // Системные значки (часы, батарея, Пункт управления) остаются всегда.
        let system = (0...63).map { NSNumber(value: $0) } as NSArray
        guard let blank = configurationClass.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
              let configuration = blank.perform(Self.configure, with: system,
                                                with: allowed.sorted() as NSArray)?.takeRetainedValue()
        else { return onError("Система не приняла настройки.") }

        let old = assertion
        let new = assertionClass.init()
        assertion = new
        let done: @convention(block) (AnyObject?) -> Void = { error in
            let message = error.map { ($0 as? NSError)?.localizedDescription ?? "\($0)" }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Старую заявку снимаем после новой, чтобы иконки не мигали.
                    _ = old?.perform(Self.invalidate)
                    if let message, self.assertion === new { onError(message) }
                }
            }
        }
        _ = new.perform(Self.activate, with: configuration, with: done)
    }

    func release() {
        _ = assertion?.perform(Self.invalidate)
        assertion = nil
    }
}
