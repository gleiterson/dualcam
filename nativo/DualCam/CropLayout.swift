import CoreGraphics

/// Geometria dos recortes.
///
/// O buffer do sensor chega sempre "deitado" (landscape: largura >= altura).
/// Com o celular EM PÉ (o app é travado em retrato):
///  - o eixo X do buffer corresponde ao eixo VERTICAL da cena (x = 0 é o topo da tela);
///  - o eixo Y do buffer corresponde ao eixo HORIZONTAL da cena (y = 0 é a direita da tela).
///
/// Por isso:
///  - vídeo 9:16 (em pé) na cena  = retângulo 16:9 no buffer;
///  - vídeo 16:9 (deitado) na cena = retângulo 9:16 no buffer.
///
/// Os arquivos são gravados na orientação do sensor e recebem uma rotação de 90°
/// nos metadados (transform), então os players mostram na orientação certa.
struct CropLayout {
    let bufferSize: CGSize

    /// Tamanho gravado (orientação do sensor) de cada arquivo.
    /// O 9:16 é gravado "deitado" (ex.: 1920x1080) e aparece em pé (1080x1920) por causa da rotação.
    static func storedSize(vertical: Bool, resolution: OutputResolution) -> CGSize {
        let long = CGFloat(resolution.longSide), short = CGFloat(resolution.shortSide)
        return vertical ? CGSize(width: long, height: short) : CGSize(width: short, height: long)
    }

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

    /// Recorte do vídeo 9:16 (no buffer: 16:9), centralizado.
    func verticalRect() -> CGRect {
        let s = Self.fit(aspect: 16.0 / 9.0, in: bufferSize)
        return CGRect(x: Self.even((bufferSize.width - s.width) / 2),
                      y: Self.even((bufferSize.height - s.height) / 2),
                      width: s.width, height: s.height)
    }

    /// Recorte do vídeo 16:9 (no buffer: 9:16). `pan` de 0 (topo da tela) a 1 (base da tela).
    func horizontalRect(pan: CGFloat) -> CGRect {
        let s = Self.fit(aspect: 9.0 / 16.0, in: bufferSize)
        let p = min(max(pan, 0), 1)
        return CGRect(x: Self.even((bufferSize.width - s.width) * p),
                      y: Self.even((bufferSize.height - s.height) / 2),
                      width: s.width, height: s.height)
    }

    /// Converte um retângulo do buffer para coordenadas normalizadas (0...1) da tela em pé.
    func displayRect(for r: CGRect) -> CGRect {
        let W = bufferSize.width, H = bufferSize.height
        guard W > 0, H > 0 else { return .zero }
        return CGRect(x: 1 - r.maxY / H,
                      y: r.minX / W,
                      width: r.height / H,
                      height: r.width / W)
    }

    /// Proporção (largura/altura) do preview com o celular em pé.
    var displayAspect: CGFloat {
        guard bufferSize.width > 0 else { return 9.0 / 16.0 }
        return bufferSize.height / bufferSize.width
    }

    /// Converte a posição vertical (0...1) do dedo no preview em `pan` do recorte 16:9.
    func pan(forDisplayCenterY y: CGFloat) -> CGFloat {
        let h = displayRect(for: horizontalRect(pan: 0.5)).height
        guard h < 0.999 else { return 0.5 }
        return min(max((y - h / 2) / (1 - h), 0), 1)
    }

    /// Converte um toque na tela (0...1) em ponto de interesse da câmera (espaço do sensor).
    func devicePoint(forDisplayPoint p: CGPoint, mirrored: Bool = false) -> CGPoint {
        let x = mirrored ? 1 - p.x : p.x
        return CGPoint(x: p.y, y: 1 - x)
    }

    /// Pixels reais do sensor usados em cada recorte, na orientação da cena (largura x altura).
    var verticalSourceText: String {
        let r = verticalRect()
        return "\(Int(r.height))×\(Int(r.width))"
    }

    var horizontalSourceText: String {
        let r = horizontalRect(pan: 0.5)
        return "\(Int(r.height))×\(Int(r.width))"
    }
}
