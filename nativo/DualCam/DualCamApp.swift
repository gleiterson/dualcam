import SwiftUI

@main
struct DualCamApp: App {
    @StateObject private var purchases = Purchases()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(purchases)
                .preferredColorScheme(.dark)
                .statusBarHidden()
        }
    }
}
