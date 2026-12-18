import CoreGraphics

/// O que importa de um formato da câmera para escolher o melhor (sem AVFoundation: dá para testar no build).
struct FormatFacts {
    let width: Int
    let height: Int
    let stabilizes: Bool      // aceita a estabilização pedida
    let binned: Bool          // junta pixels do sensor: menos detalhe
    let nativeZoom: Bool      // tem 2× com pixels reais

    var pixels: Int { width * height }
    var ratio: Double { Double(width) / Double(max(height, 1)) }
}

enum FormatPicker {
    /// Índice do melhor formato 16:9 até 4K, ou nil se não houver.
    static func best16x9(_ formats: [FormatFacts]) -> Int? {
        best(formats) { abs($0.ratio - 16.0 / 9.0) < 0.02 && $0.width <= 3840 }
    }

    /// Índice do melhor formato 4:3 (sensor inteiro) até 4032 de largura, ou nil se não houver.
    static func best4x3(_ formats: [FormatFacts]) -> Int? {
        best(formats) { abs($0.ratio - 4.0 / 3.0) < 0.02 && $0.width <= 4032 }
    }

    /// Último recurso: o maior que couber, de qualquer proporção.
    static func largest(_ formats: [FormatFacts]) -> Int? {
        best(formats) { $0.width <= 4032 }
    }

    /// Resolução primeiro; entre iguais, estabilização, sensor completo e 2× nativo, nessa ordem.
    /// Empate: o primeiro da lista da Apple (como era antes).
    private static func best(_ formats: [FormatFacts], where fits: (FormatFacts) -> Bool) -> Int? {
        var winner: Int?
        for i in formats.indices where fits(formats[i]) {
            if let w = winner, !isBetter(formats[i], than: formats[w]) { continue }
            winner = i
        }
        return winner
    }

    private static func isBetter(_ a: FormatFacts, than b: FormatFacts) -> Bool {
        if a.pixels != b.pixels { return a.pixels > b.pixels }
        if a.stabilizes != b.stabilizes { return a.stabilizes }
        if a.binned != b.binned { return !a.binned }
        return a.nativeZoom && !b.nativeZoom
    }
}
