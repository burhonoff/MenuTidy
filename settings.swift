import AppKit
import Combine
import ServiceManagement
import SwiftUI

struct AppRow: Identifiable {
    let id: String
    let name: String
    let icon: NSImage?
    let hidden: Bool
    /// macOS скрывает его в любом случае: запущен не из «Программ».
    let forced: Bool
}

@MainActor
final class SettingsModel: ObservableObject {
    unowned let app: AppDelegate
    @Published var rows: [AppRow] = []
    @Published var trusted = false
    @Published var loginItem = SMAppService.mainApp.status == .enabled
    @Published var loginError: String?

    init(app: AppDelegate) { self.app = app }

    func setLogin(_ on: Bool) {
        loginError = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { loginError = error.localizedDescription }
        loginItem = SMAppService.mainApp.status == .enabled
    }

    func refresh() {
        trusted = MenuBarItems.isTrusted
        app.scanItems()
        rows = app.rows()
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                ForEach(model.rows) { row in
                    HStack {
                        if let icon = row.icon { Image(nsImage: icon).resizable().frame(width: 18, height: 18) }
                        VStack(alignment: .leading) {
                            Text(row.name)
                            if row.forced {
                                Text("Скрывается всегда: запущено не из «Программ»").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Toggle("Скрывать \(row.name)", isOn: Binding(
                            get: { row.hidden || row.forced },
                            set: { model.app.setHidden(row.id, name: row.name, $0); model.refresh() }))
                            .labelsHidden()
                            .disabled(row.forced)
                    }
                }
            } header: {
                Text("Скрывать из строки меню")
            } footer: {
                Text("Скрытые приложения открываются из списка под стрелкой или по ⌃⌥B.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if !model.trusted {
                Section {
                    Text("Чтобы открывать меню приложения прямо из списка, нужен «Универсальный доступ». Без него значок на несколько секунд появится в строке меню.")
                    Button("Разрешить…") { MenuBarItems.requestAccess() }
                }
            }

            Section {
                Toggle("Запускать при входе", isOn: Binding(get: { model.loginItem }, set: { model.setLogin($0) }))
                if let error = model.loginError { Text(error).foregroundStyle(.red) }
            } footer: {
                Text("Пока что-то скрыто, macOS прячет и значки фокусирования и камеры.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420, height: 520)
        .onAppear { model.refresh() }
        .onReceive(timer) { _ in if model.app.settingsVisible { model.refresh() } }
    }
}
