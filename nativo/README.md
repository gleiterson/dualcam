# DualCam

App de iPhone que grava **9:16 (vertical) e 16:9 (horizontal) ao mesmo tempo**, numa única tomada, gerando dois arquivos MP4 sincronizados e com o mesmo áudio.

Status: **v0.1 (MVP para teste)**, ainda não testado em aparelho.

## Como funciona

1. Uma única câmera (traseira grande-angular) entrega imagens em alta resolução (4K 16:9 por padrão).
2. Cada quadro é recortado duas vezes na GPU (Core Image):
   - **9:16**: celular em pé. No modo 4K usa o quadro inteiro (2160×3840 px reais) e grava em 1080×1920.
   - **16:9**: faixa horizontal do mesmo quadro (2160×1214 px reais), gravada em 1920×1080. Dá para **arrastar a moldura azul para cima/baixo**, inclusive durante a gravação.
3. Dois `AVAssetWriter` gravam em paralelo e recebem o mesmo áudio do microfone.
4. No fim, os dois vídeos vão para a galeria e também ficam no app **Arquivos > No meu iPhone > DualCam > Gravacoes**.

O modo **"4:3 (sensor inteiro)"**, nas configurações (engrenagem), usa a área inteira do sensor. Com isso, as duas versões têm mais pixels reais, se o aparelho oferecer esse formato a 30 fps. Os logs mostram quais formatos existem.

## Estrutura

```
project.yml                  → definição do projeto (XcodeGen gera o .xcodeproj no Mac da nuvem)
DualCam/
  DualCamApp.swift           → ponto de entrada
  ContentView.swift          → tela principal (preview, botão gravar, menu)
  CameraPreview.swift        → preview ao vivo da câmera
  FrameOverlay.swift         → molduras 9:16 / 16:9, arrastar e tocar para focar
  CameraEngine.swift         → câmera, formatos, gravação dupla, salvar na galeria
  TrackWriter.swift          → um arquivo de saída (AVAssetWriter)
  CropLayout.swift           → toda a matemática dos recortes
  AppLog.swift / LogView.swift → logs de diagnóstico (substituem o debugger do Xcode)
ci/build-ipa.yml             → compila o app num Mac do GitHub e gera o .ipa (mover para .github/workflows/)
```

## Testar no iPhone sem Mac (grátis)

### 1. Subir o código para o GitHub (uma vez)
1. Crie um repositório no GitHub (ex.: `dualcam`). **Público** é o mais simples: não gasta a cota grátis de minutos. Num repositório privado, os Macs da nuvem consomem a cota bem mais rápido.
2. Envie esta pasta para lá (o GitHub Desktop é o jeito mais fácil no Windows).
3. **Ative a compilação automática:** mova o arquivo `ci/build-ipa.yml` para `.github/workflows/build-ipa.yml`. Ele ficou em `ci/` porque a pasta `.github` é protegida contra escrita remota. Outra opção: no site do GitHub, use **Add file → Create new file**, digite o nome `.github/workflows/build-ipa.yml` e cole o conteúdo.

### 2. Gerar o .ipa
1. No repositório, abra a aba **Actions → "Gerar IPA (sem assinatura)"**. Ela roda sozinha a cada envio para a `main`, ou manualmente em **Run workflow**.
2. Espere ficar verde (uns 5 a 10 min) e baixe o artefato **DualCam-ipa** (vem num .zip; dentro está o `DualCam.ipa`).
3. Se ficar vermelho, baixe o artefato **xcodebuild-log** e me mande.

### 3. Instalar com o Sideloadly (Windows)
1. Instale o **iTunes** (versão do site da Apple, não a da Microsoft Store) e o **Sideloadly** (sideloadly.io).
2. Conecte o iPhone por cabo e toque em "Confiar neste computador".
3. Arraste o `DualCam.ipa` para o Sideloadly, coloque seu Apple ID e clique em **Start**. Você digita a senha no próprio Sideloadly.
4. No iPhone:
   - **Ajustes > Privacidade e Segurança > Modo de Desenvolvedor**: ative (o iPhone reinicia).
   - **Ajustes > Geral > VPN e Gerenciamento de Dispositivos**: toque no seu Apple ID e em **Confiar**.
5. Com Apple ID grátis, o app **expira em 7 dias**. É só reinstalar pelo Sideloadly.

## Roteiro do primeiro teste

1. Abrir o app e permitir câmera, microfone e galeria.
2. Ver se o preview aparece em pé e se as molduras amarela (9:16) e azul (16:9) aparecem.
3. Gravar uns 15 s, arrastando a moldura azul durante a gravação.
4. Conferir na galeria: um vídeo em pé e um deitado, com som, e o deitado seguindo o arrasto.
5. Gravar 3 min para testar aquecimento e quadros perdidos.
6. Abrir **Logs** (ícone da lupa) e compartilhar o arquivo, principalmente se algo der errado.

## Próximas versões

- Câmera frontal: o sensor quadrado do iPhone 17 é ideal para isso.
- 4K na saída, 60 fps, trava de foco/exposição, zoom.
- Modo com duas lentes (grande-angular + ultra-angular) via `AVCaptureMultiCamSession`.
- Galeria interna e escolha de onde salvar.
- Android (Kotlin + CameraX) depois que o iOS estiver redondo.
