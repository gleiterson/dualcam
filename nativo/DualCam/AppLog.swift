import Foundation
import Combine

/// Log simples: aparece na tela de Logs do app e é gravado em Documents/dualcam-log.txt.
/// Como não temos Mac para depurar ao vivo, é por aqui que descobrimos o que deu errado.
final class AppLog: ObservableObject {
    static let shared = AppLog()

    @Published private(set) var lines: [String] = []
    let fileURL: URL

    private let fileQueue = DispatchQueue(label: "dualcam.log")
    private let formatter: DateFormatter

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = docs.appendingPathComponent("dualcam-log.txt")
        formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
    }

    func log(_ message: String) {
        let line = "[\(formatter.string(from: Date()))] \(message)"
        print(line)
        let url = fileURL
        fileQueue.async {
            guard let data = (line + "\n").data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
        DispatchQueue.main.async {
            self.lines.append(line)
            if self.lines.count > 800 {
                self.lines.removeFirst(self.lines.count - 800)
            }
        }
    }

    func clear() {
        let url = fileURL
        fileQueue.async { try? FileManager.default.removeItem(at: url) }
        DispatchQueue.main.async { self.lines.removeAll() }
    }
}

func log(_ message: String) {
    AppLog.shared.log(message)
}
