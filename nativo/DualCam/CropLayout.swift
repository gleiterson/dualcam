import CoreGraphics

/// Geometria dos recortes.
///
/// Desde a v0.3 o quadro chega da câmera já EM PÉ (retrato), igual ao que aparece na tela.
/// Há sempre dois recortes:
///  - "quadro" (frame): o maior 9:16 em pé que cabe no quadro — é a imagem inteira da tela;
///  - "faixa" (band): a faixa de largura total com proporção 16:9, que o usuário arrasta na vertical.
///
/// Com o celular EM PÉ: quadro = arquivo 9:16, faixa = arquivo 16:9.
/// Com o celular DEITADO: quadro = arquivo 16:9 (sensor inteiro, nítido), faixa = arquivo 9:16.
/// Os arquivos são gravados na orientação do quadro e recebem a rotação certa nos metadados.
struct CropLayout {
    /// Tamanho do quadro em pé (ex.: 2160x3840).
    let bufferSize: CGSize

    static func even(_ value: CGFloat) -> CGFloat {
        CGFloat(Int(value) & ~1)
    }

    /// Maior retângulo com a proporção `aspect` (largura/altura) que cabe em `size`.
    static func fit(aspect: CGFloat, in size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        if size.width / size.height > aspect {
            let h = size.height
            return CGSize(width: even(h * aspect), height: even(h))
        } else {
            let w = size.width
            return CGSize(width: even(w), height: even(w / aspect))
        }
    }

    /// Quadro 9:16 centralizado (coordenadas do buffer, origem no topo à esquerda).
    func frameRect() -> CGRect {
        let s = Self.fit(aspect: 9.0 / 16.0, in: bufferSize)
        return CGRect(x: Self.even((bufferSize.width - s.width) / 2),
                      y: Self.even((bufferSize.height - s.height) / 2),
                      width: s.width, height: s.height)
    }

    /// Faixa 16:9. `pan` de 0 (topo) a 1 (base).
    func bandRect(pan: CGFloat) -> CGRect {
        let s = Self.fit(aspect: 16.0 / 9.0, in: bufferSize)
        let p = min(max(pan, 0), 1)
        return CGRect(x: Self.even((bufferSize.width - s.width) / 2),
                      y: Self.even((bufferSize.height - s.height) * p),
                      width: s.width, height: s.height)
    }

    /// Faixa para o VÍDEO: mesma geometria, mas com a altura exata (fração de pixel).
    /// `bandRect` arredonda de 2 em 2 px; com a faixa em movimento isso virava tremor e perda de nitidez.
    func videoBandRect(pan: CGFloat) -> CGRect {
        var r = bandRect(pan: 0)
        r.origin.y = (bufferSize.height - r.height) * min(max(pan, 0), 1)
        return r
    }

    /// Retângulo do buffer em coordenadas normalizadas (0...1) da tela.
    func displayRect(for r: CGRect) -> CGRect {
        let W = bufferSize.width, H = bufferSize.height
        guard W > 0, H > 0 else { return .zero }
        return CGRect(x: r.minX / W, y: r.minY / H, width: r.width / W, height: r.height / H)
    }

    /// Proporção (largura/altura) do preview.
    var displayAspect: CGFloat {
        guard bufferSize.height > 0 else { return 9.0 / 16.0 }
        return bufferSize.width / bufferSize.height
    }

    /// `pan` que deixa o ponto `y` (0...1 da tela) na altura `anchor` da faixa (0 = topo, 1 = base).
    func pan(placing y: CGFloat, at anchor: CGFloat) -> CGFloat {
        let h = displayRect(for: bandRect(pan: 0.5)).height
        guard h < 0.999 else { return 0.5 }
        return min(max((y - anchor * h) / (1 - h), 0), 1)
    }

    /// Deslocamento vertical do dedo (fração da altura do preview) → quanto o `pan` anda.
    func panDelta(forDisplayDY dy: CGFloat) -> CGFloat {
        let h = displayRect(for: bandRect(pan: 0.5)).height
        guard h < 0.999 else { return 0 }
        return dy / (1 - h)
    }

    /// Posição vertical (0...1) do dedo no preview → `pan` da faixa.
    func pan(forDisplayCenterY y: CGFloat) -> CGFloat {
        let h = displayRect(for: bandRect(pan: 0.5)).height
        guard h < 0.999 else { return 0.5 }
        return min(max((y - h / 2) / (1 - h), 0), 1)
    }

    /// Tamanho gravado de cada recorte, sem inventar nitidez:
    /// o quadro usa a resolução escolhida; a faixa usa no máximo os pixels que realmente tem.
    func storedFrameSize(_ resolution: OutputResolution) -> CGSize {
        let r = frameRect()
        let short = CGFloat(Self.honestShortSide(real: r.width, wanted: resolution.shortSide))
        return CGSize(width: short, height: Self.even(short * 16 / 9))
    }

    func storedBandSize(_ resolution: OutputResolution) -> CGSize {
        let r = bandRect(pan: 0.5)
        let short = CGFloat(Self.honestShortSide(real: r.height, wanted: resolution.shortSide))
        return CGSize(width: Self.even(short * 16 / 9), height: short)
    }

    /// Maior entre 2160/1440/1080 que não passe do pedido nem (muito) dos pixels reais.
    static func honestShortSide(real: CGFloat, wanted: Int) -> Int {
        for candidate in [2160, 1440, 1080] where candidate <= wanted {
            if CGFloat(candidate) <= real * 1.05 { return candidate }
        }
        return 1080
    }

    /// Pixels reais (largura x altura em pé) de cada recorte.
    var frameSourceText: String {
        let r = frameRect()
        return "\(Int(r.width))×\(Int(r.height))"
    }

    var bandSourceText: String {
        let r = bandRect(pan: 0.5)
        return "\(Int(r.width))×\(Int(r.height))"
    }
}
