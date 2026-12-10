import SwiftUI

@main
@MainActor
struct HauslichtApp: App {
    @StateObject private var store = LightStore()

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
        }
    }
}
