import Foundation
import UIKit

/// Links da loja, do suporte e o pedido de avaliação.
enum AppLinks {
    static let appID = "6845700365"
    static let supportEmail = "gleiterson@hotmail.com"
    static let storeURL = URL(string: "https://apps.apple.com/app/id\(appID)")!
    static let reviewURL = URL(string: "https://apps.apple.com/app/id\(appID)?action=write-review")!

    /// E-mail de suporte já preenchido com versão, aparelho e os últimos registros do app.
    static func reportURL() -> URL {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let device = UIDevice.current
        var body = "Descreva o problema aqui:\n\n\n"
        body += "----\nFlowTake \(version) (\(build)) · \(modelIdentifier()) · \(device.systemName) \(device.systemVersion)\n"
        let recent = AppLog.shared.lines.suffix(25).joined(separator: "\n")
        if !recent.isEmpty { body += "\nÚltimos registros:\n\(recent)\n" }
        if body.count > 3500 { body = String(body.prefix(3500)) }

        var c = URLComponents()
        c.scheme = "mailto"
        c.path = supportEmail
        c.queryItems = [URLQueryItem(name: "subject", value: "FlowTake \(version) - Problema"),
                        URLQueryItem(name: "body", value: body)]
        return c.url ?? URL(string: "mailto:\(supportEmail)")!
    }

    private static func modelIdentifier() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }
}

/// Pede avaliação depois de gravações bem-sucedidas (3ª, 15ª e 50ª).
/// O iOS ainda decide se mostra e limita a 3 vezes por ano.
enum ReviewPrompt {
    private static let key = "flowtake.savedTakes"

    /// Conta um take salvo; devolve true quando é hora de pedir avaliação.
    static func recordSuccess() -> Bool {
        let n = UserDefaults.standard.integer(forKey: key) + 1
        UserDefaults.standard.set(n, forKey: key)
        return [3, 15, 50].contains(n)
    }
}
