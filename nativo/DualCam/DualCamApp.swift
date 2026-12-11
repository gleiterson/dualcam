import SwiftUI

@main
struct DualCamApp: App {
    @StateObject private var purchases = Purchases()

    init() { PhotoLibrary.cleanTemporaryCopies() }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(purchases)
                .preferredColorScheme(.dark)
                .statusBarHidden()
        }
    }
}
