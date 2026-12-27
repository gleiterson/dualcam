# Publicação na App Store

FlowTake na loja: https://apps.apple.com/br/app/flowtake/id6845700365 (versão atual: https://itunes.apple.com/lookup?bundleId=com.gleiterson.flowtake&country=br)

| Versão | Build | Enviada para revisão | Situação |
|---|---|---|---|
| 1.0 | 5 | 11/12/2026 | Publicada em 11/12/2026, depois da resposta à recusa 2.1 |
| 1.1.0 | 7 | 11/12/2026 | Revisão concluída |
| 1.2.0 | 8 | 19/12/2026 | Publicada em 20/12/2026 |
| 1.3.0 | 11 | 26/12/2026, 17:34 | Retirada da fila em 26/12/2026, antes da revisão, e trocada pela 1.3.1 |
| 1.3.1 | 12 | 26/12/2026, 22:49 | Aguardando revisão; lançamento automático após a aprovação. 1.3.0 + Cor nas fotos. Ramo `luts`. Enviada sem o teste de salvar foto no aparelho |

## Como enviar
1. Subir `MARKETING_VERSION` em `nativo/project.yml`.
2. Actions › "Enviar para App Store (TestFlight)" › Run workflow, no ramo da versão. Leva uns 6 min, mais uns 5 min de processamento na Apple.
3. App Store Connect: criar a versão, escrever as novidades, escolher a compilação e enviar para revisão.

## Fila do GitHub
Em 26/12/2026 os Macs `macos-26` e `macos-15` não tinham vaga e o GitHub cancelou os envios depois de 15 min na fila ("not acquired by Runner"). Não é erro do app. O `macos-15-intel` atendeu na hora: escolher essa opção no Run workflow.

## Prazo
A partir de abril de 2027 a Apple exige o SDK do iOS 27. O `macos-15-intel` usou o Xcode 26.3 (SDK 26.2): conferir antes de usar depois dessa data.
