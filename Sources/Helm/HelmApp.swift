import SwiftUI
import HelmCore

@main
struct HelmApp: App {
    @State private var app = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(app)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
                .task {
                    Notifier.requestAuthorization()
                    await app.bootstrap()
                }
                .frame(minWidth: 1040, minHeight: 660)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Space…") {
                    NotificationCenter.default.post(name: .helmNewSpace, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Button("New Session") {
                    NotificationCenter.default.post(name: .helmNewSession, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
        }

        Settings {
            SettingsView()
                .environment(app)
        }
    }
}

extension Notification.Name {
    static let helmNewSpace = Notification.Name("helm.newSpace")
    static let helmNewSession = Notification.Name("helm.newSession")
}
