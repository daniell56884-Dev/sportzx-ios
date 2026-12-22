import SwiftUI

@main
struct SportzXApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(Theme.brand)
                .task { await model.load() }
        }
    }
}
