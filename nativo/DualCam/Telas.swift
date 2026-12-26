import SwiftUI
import Photos
struct Telas: View {
    @StateObject private var purchases = Purchases()
    @State private var ready = false
    @State private var luts = false
    var body: some View {
        Group {
            if !ready { ProgressView() }
            else if luts { NavigationStack { LutsView(purchases: purchases).toolbar { ToolbarItem(placement: .topBarLeading) { Button("Voltar") { luts = false } } } }.tint(Color.dcAmber) }
            else { VStack { GalleryView {}; Button("IrLuts") { luts = true } }.environmentObject(purchases) }
        }
        .preferredColorScheme(.dark)
        .task {
            _ = await PhotoLibrary.requestAccess()
            if PhotoLibrary.fetchAssets().isEmpty {
                for (stamp, ext, back) in [("20261226_090000", "mp4", 3600.0), ("20261226_100000", "jpg", 0.0)] {
                    let urls = (Bundle.main.urls(forResourcesWithExtension: ext, subdirectory: nil) ?? []).filter { $0.lastPathComponent.contains(stamp) }
                    try? await PhotoLibrary.save(urls.map { ReviewItem(url: $0, isVideo: ext == "mp4", format: $0.lastPathComponent.contains("9x16") ? "9:16" : "16:9") }, date: Date().addingTimeInterval(-back))
                }
                for (i, lut) in Lut.builtIn.enumerated() where i > 2 && i < 8 {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Viagem \(i - 2).cube")
                    var t = "LUT_3D_SIZE 33\n"
                    for k in 0..<(33 * 33 * 33) { t += "\(lut.cube.values[k * 3]) \(lut.cube.values[k * 3 + 1]) \(lut.cube.values[k * 3 + 2])\n" }
                    try? t.write(to: url, atomically: true, encoding: .utf8)
                    _ = await LutLibrary.add([url])
                }
            }
            ready = true
        }
    }
}
