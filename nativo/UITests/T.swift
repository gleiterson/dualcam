import XCTest
final class T: XCTestCase {
    let app = XCUIApplication(), sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    var n = 0
    func shot(_ s: String) { n += 1; try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/shots/\(ProcessInfo.processInfo.environment["DEV"] ?? "x")-\(String(format: "%02d", n))-\(s).png")) }
    func sys(_ names: [String], _ t: TimeInterval = 90) {
        let end = Date().addingTimeInterval(t)
        while Date() < end { for a in [sb, app] { for x in names { let b = a.buttons[x].firstMatch; if b.exists && b.isHittable { b.tap(); print("SYS \(x)"); return } } }; sleep(1) }
        print("SYS nada \(names)"); shot("sem-aviso")
    }
    @discardableResult func tap(_ s: String, _ t: TimeInterval = 90) -> Bool {
        let b = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", s, s)).firstMatch
        guard b.waitForExistence(timeout: t) else { print("FALTOU \(s)"); shot("faltou"); XCTFail("faltou \(s)"); return false }
        b.tap(); return true
    }
    func testTudo() {
        continueAfterFailure = false
        app.launchEnvironment["SHOT"] = "1"; app.launch()
        sys(["Allow Full Access", "Permitir Acesso Total"], 400)
        _ = app.buttons["Foto 9:16"].waitForExistence(timeout: 240); shot("album")
        tap("Foto 9:16"); sleep(4); shot("foto-aberta")
        tap("Cor"); sleep(8); shot("foto-cor")
        tap("Teal"); sleep(3); shot("foto-teal")
        tap("Adicionar camada"); tap("Vintage"); sleep(3); shot("foto-2-camadas")
        app.sliders["Intensidade"].firstMatch.adjust(toNormalizedSliderPosition: 0.4); sleep(2); shot("foto-intensidade")
        app.staticTexts["Minhas"].firstMatch.tap(); sleep(2); shot("foto-minhas")
        app.scrollViews.firstMatch.swipeLeft(); app.scrollViews.firstMatch.swipeLeft(); sleep(1); shot("foto-minhas-fim")
        tap("Salvar"); sleep(2); shot("foto-salvar")
        tap("Substituir esta foto"); sys(["Modify", "Modificar"]); sleep(6); shot("foto-substituida")
        tap("Cor"); sleep(8); shot("foto-reaberta")
        tap("Salvar"); tap("Criar cópia"); sleep(8); shot("foto-copia"); tap("OK")
        tap("Fechar"); sleep(3); tap("Fechar"); sleep(4); shot("album-depois")
        tap("Vídeo 9:16"); sleep(5); tap("Cor"); sleep(8); shot("video-cor"); tap("Filme"); sleep(2)
        tap("Ver o vídeo grande"); sleep(2); shot("video-grande"); tap("Mostrar controles"); sleep(1)
        tap("Salvar"); tap("Substituir este vídeo"); sys(["Modify", "Modificar"], 120); sleep(6); shot("video-substituido")
        tap("Fechar"); sleep(3); tap("IrLuts"); sleep(6); shot("minhas-luts"); tap("Selecionar"); tap("Viagem 1"); tap("Viagem 2"); sleep(1); shot("minhas-sel")
        tap("Apagar 2"); sleep(2); shot("minhas-apagar")
        app.alerts.buttons["Apagar"].firstMatch.tap(); sleep(2); shot("minhas-depois")
    }
}
