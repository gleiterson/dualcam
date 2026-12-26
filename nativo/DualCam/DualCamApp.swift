import SwiftUI

@main
struct DualCamApp: App {
    @StateObject private var purchases = Purchases()

    init() { PhotoLibrary.cleanTemporaryCopies() }

    var body: some Scene {
        WindowGroup {
            Group { if ProcessInfo.processInfo.environment["SHOT"] != nil { Telas() } else { ContentView() } }
                .environmentObject(purchases)
                .preferredColorScheme(.dark)
                .statusBarHidden()
        }
    }
}
