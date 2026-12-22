#!/bin/bash
# Regras do projeto: falham o build se um erro já corrigido voltar.
# Cada regra aponta para a explicação em docs/ERROS_CONHECIDOS.md.
cd "$(dirname "$0")/.." || exit 1
falhou=0

# E1: Picker segmentado do sistema "volta" a escolha nas telas do app. Usar ChoiceBar.
if grep -rn "pickerStyle(.segmented)\|SegmentedPickerStyle" DualCam --include=*.swift; then
  echo "::error::E1 — Picker segmentado encontrado. Use ChoiceBar (docs/ERROS_CONHECIDOS.md)."
  falhou=1
fi

# E2: o motor da câmera não pode ser observado pela tela de Ajustes (cada quadro redesenhava a tela).
if grep -n "@ObservedObject var engine\|@StateObject var engine" DualCam/SettingsView.swift; then
  echo "::error::E2 — SettingsView não pode observar o CameraEngine (docs/ERROS_CONHECIDOS.md)."
  falhou=1
fi

# E10: o vídeo da faixa precisa do recorte com fração de pixel (o arredondado treme em movimento).
if ! grep -q "let band = layout.videoBandRect" DualCam/CameraEngine.swift; then
  echo "::error::E10 — o vídeo da faixa deve usar videoBandRect (docs/ERROS_CONHECIDOS.md)."
  falhou=1
fi

# E14: sem blocos, um app fechado no meio da gravação deixa um arquivo que não abre.
if ! grep -q "movieFragmentInterval = " DualCam/TrackWriter.swift; then
  echo "::error::E14 — a gravação precisa ser em blocos (docs/ERROS_CONHECIDOS.md)."
  falhou=1
fi

# E15: BGRA no gravador ou redução sem Lanczos tiram nitidez da faixa.
if grep -n "32BGRA" DualCam/TrackWriter.swift || ! grep -q "lanczosScaleTransform" DualCam/FrameRenderer.swift; then
  echo "::error::E15 — a faixa usa Lanczos e o gravador recebe YCbCr (docs/ERROS_CONHECIDOS.md)."
  falhou=1
fi

# E16: a caixa do confirmationDialog flutua, transparente, por cima dos botões. Usar .alert (meio da tela).
if grep -rn "confirmationDialog" DualCam --include=*.swift; then
  echo "::error::E16 — pergunta de decisão usa .alert, não confirmationDialog (docs/ERROS_CONHECIDOS.md)."
  falhou=1
fi

# E19: o que muda várias vezes por segundo, publicado no motor ou no MotionLevel, redesenha a tela inteira.
if grep -nE "@Published.* var (audioLevel|zebraImage|level|angle)\b" DualCam/CameraEngine.swift DualCam/Orientation.swift \
  | grep -vE "@Published var level: Float|fileprivate\(set\) var angle"; then
  echo "::error::E19 — use um objeto próprio, como AudioFeed e LevelFeed (docs/ERROS_CONHECIDOS.md)."
  falhou=1
fi

[ $falhou -eq 0 ] && echo "Regras do projeto: OK"
exit $falhou
