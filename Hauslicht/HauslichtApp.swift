import SwiftUI

@main
@MainActor
struct HauslichtApp: App {
    @StateObject private var store = LightStore.shared

    init() {
        RayAppShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
        }
    }
}
