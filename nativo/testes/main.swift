// Teste do rastreio com o detector real da Apple (roda no Mac do build, antes de gerar o IPA).
// Usa o mesmo AutoFrame.swift do app. Foto: Eileen Collins, NASA (domínio público).
import CoreImage
import CoreMedia
import Foundation
import ImageIO

let photo = CIImage(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))!
let faceInPhoto = CGPoint(x: 0.435, y: 0.215)     // centro do rosto na foto (0...1, topo à esquerda)
var failures = 0

func normalized(_ i: CIImage) -> CIImage {
    i.transformed(by: CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY))
}

/// Cena de pé (largura x altura) com o rosto em `face` (0...1, topo à esquerda).
func scene(_ w: CGFloat, _ h: CGFloat, face: CGPoint, size: CGFloat) -> CIImage {
    let k = size / photo.extent.width
    let x = face.x * w - faceInPhoto.x * size
    let yTop = face.y * h - faceInPhoto.y * size
    let p = photo.transformed(by: CGAffineTransform(scaleX: k, y: k))
        .transformed(by: CGAffineTransform(translationX: x, y: h - yTop - size))
    let area = CGRect(x: 0, y: 0, width: w, height: h)
    return p.composited(over: CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: area)).cropped(to: area)
}

/// Passa o quadro pelo rastreador do app e devolve o alvo (0 = topo do quadro em pé).
func detect(_ frame: CIImage, _ o: CGImagePropertyOrientation) -> (Double?, String) {
    let framer = AutoFramer()
    for i in 0..<4 {
        framer.submit(frame, at: CMTime(value: CMTimeValue(i * 10), timescale: 100), orientation: o)
        Thread.sleep(forTimeInterval: i == 0 ? 3 : 0.8)
    }
    let t = framer.currentTarget(at: CMTime(value: 30, timescale: 100)).map { Double($0.center) }
    return (t, framer.takeSummary())
}

func check(_ name: String, _ frame: CIImage, _ o: CGImagePropertyOrientation, expected: Double) {
    let (got, info) = detect(frame, o)
    let ok = got.map { abs($0 - expected) < 0.06 } ?? false
    if !ok { failures += 1 }
    print("\(ok ? "OK   " : "FALHA") \(name): esperado \(String(format: "%.2f", expected)) obtido \(got.map { String(format: "%.2f", $0) } ?? "nada") (\(info))")
}

for y in [0.3, 0.5, 0.7] {
    check("em pé, rosto a \(y) do topo", scene(1080, 1920, face: CGPoint(x: 0.5, y: y), size: 800), .up, expected: y)
}
for x in [0.25, 0.5, 0.75] {
    let upright = scene(1920, 1080, face: CGPoint(x: x, y: 0.4), size: 800)
    // O quadro chega em pé: a cena deitada aparece girada dentro dele.
    let a = normalized(upright.oriented(.left)), b = normalized(upright.oriented(.right))
    precondition(a.extent.height > a.extent.width && b.extent.height > b.extent.width)
    check("deitado A, pessoa a \(x) da esquerda", a, .right, expected: 1 - x)
    check("deitado B, pessoa a \(x) da esquerda", b, .left, expected: x)
    // Só informa: como era antes (sem dizer a orientação ao detector).
    for (n, f, e) in [("A", a, 1 - x), ("B", b, x)] {
        let (got, info) = detect(f, .up)
        print("      antes da correção, deitado \(n) a \(x): esperado \(String(format: "%.2f", e)) obtido \(got.map { String(format: "%.2f", $0) } ?? "nada") (\(info))")
    }
}
// Movimento da faixa: vai direto para o alvo, sem andar para o lado contrário.
// Ao assentar, a versão aprovada recua até ~0,001 (menos de 3 px em 4K): tolerado.
for goal in [0.1, 0.9] as [CGFloat] {
    var follower = BandFollower()
    var pan: CGFloat = 0.5
    let side: CGFloat = goal > 0.5 ? 1 : -1
    var farthest = pan * side, back: CGFloat = 0
    for i in 0..<45 {
        let next = follower.step(pan, goal: goal, at: CMTime(value: CMTimeValue(i), timescale: 30))
        pan = next
        farthest = max(farthest, pan * side)
        back = max(back, farthest - pan * side)
    }
    let ok = back < 0.002 && abs(pan - goal) < 0.01
    if !ok { failures += 1 }
    print("\(ok ? "OK   " : "FALHA") faixa de 0.50 para \(goal): chegou a \(String(format: "%.3f", Double(pan))) • recuo \(String(format: "%.4f", Double(back)))")
}
print(failures == 0 ? "Rastreio: OK" : "::error::Rastreio: \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
