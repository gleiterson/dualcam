# Referências da pesquisa (dez/2026)

## Apps concorrentes (todos pagos, com assinatura ou com marca d'água)
- iOS: Oneshot, DualFrame (US$ 3,99), Dual Creator Cam (US$ 5,99), Omnishot, DuoLens, Camio Studio (marca d'água; US$ 9,99), RatioRoll (open gate, LUTs), DualReel, ReFrame, Dualsy, FrameTwin.
- Android: pouquíssima opção (ex.: "Dual Camera Video Recorder", com.flap.camera).

## Duas técnicas
- A) Uma câmera e dois recortes do mesmo quadro (o DualCam v0.1 usa esta).
- B) Duas lentes ao mesmo tempo (grande-angular → 9:16, ultra-angular → 16:9) via AVCaptureMultiCamSession / CameraX concurrent camera.

## Código aberto útil
- dual_cameras (Flutter, MIT), pub.dev/packages/dual_cameras: pipeline GPU → encoder em iOS (Metal + AVAssetWriter) e Android (OpenGL + MediaCodec).
- Apple AVMultiCamPiP (sample code oficial): base para o modo de duas lentes; atenção ao `hardwareCost` (> 1.0 não roda).
- iglaweb/DuoCamera (Android): câmeras frontal e traseira simultâneas.
- CameraX 1.5: Dual Concurrent Camera com composição.

## Observações
- iPhone 17: câmera frontal com sensor quadrado (Center Stage), ideal para gravar 9:16 e 16:9 na selfie.
- PWA: viável só como protótipo; no iOS há bugs de MediaRecorder/captureStream e sem acesso a múltiplas lentes.
