# FlowTake — Revisão de usabilidade e primeira impressão

Data: 10/12/2026 · Base: ramo `teste` (versão 1.1 em desenvolvimento)

Leitura do código feita por dois agentes (primeiro uso e tela da câmera; Ajustes, revisão, álbum, envio e cortes), consolidada aqui. **Nada foi alterado por esta revisão.** Os itens marcados "confirmar no aparelho" vieram só da leitura do código.

Caminhos relativos a `nativo/DualCam/`. Esforço e impacto: B = baixo, M = médio, A = alto.

---

## 1. Correções (bugs e inconsistências)

| # | Problema | Onde | Sugestão | Esf. | Imp. |
|---|---|---|---|---|---|
| C1 | Tirar foto durante a gravação abre a tela de revisão por cima da câmera, com o vídeo ainda gravando; o botão de volume deixa de parar a gravação | `CameraEngine.swift` `finish(...)`; `ContentView.swift` `mainAction` | Durante a gravação, só mostrar o aviso rápido; deixar a revisão para depois de parar | B | A |
| C2 | Teste grátis acabando no meio de uma gravação abre o paywall e muda a tela para "Só 9:16", enquanto o motor segue gravando em Dual | `ContentView.swift` `onChange(purchases.access)` e `checkAccess` | Adiar paywall e troca de modo para quando a gravação parar | B | A |
| C3 | Sem permissão de câmera: o aviso some no primeiro toque em qualquer botão, o visor fica preto, o botão de gravar continua ativo ("Nada foi gravado") e, ao voltar dos Ajustes do iPhone, a câmera não reinicia | `CameraEngine.swift` (start/statusMessage); `ContentView.swift` | Tela própria "O FlowTake precisa da câmera" com botão "Abrir Ajustes", gravar desativado, reiniciar ao voltar para o app (`scenePhase .active`) | M | A |
| C4 | Microfone negado: o app grava mudo sem avisar; o interruptor "Microfone" continua ligado | `CameraEngine.swift`; `SettingsView.swift` | Ícone de microfone cortado no visor + aviso "Sem microfone: vídeos sem som" + atalho para os Ajustes do iPhone | B | A |
| C5 | Sem acesso ao Fotos, os arquivos vão para uma pasta que o usuário não acha; mensagem "guardado(s)"; o botão "Fotos" abre um app onde os vídeos não estão; pasta "Gravacoes" sem cedilha | `CameraEngine.swift`; `GalleryView.swift`; `RecordingFiles` | Frase correta; botão "Abrir em Arquivos"; no álbum sem permissão, dizer onde estão as gravações; renomear para "Gravações" | B/M | A |
| C6 | Concordância: "Vídeo salvos ✓", "Foto salvos ✓", "2 fotos salvos" | `CameraEngine.swift` `finish(...)` | "Vídeo salvo", "2 vídeos salvos", "Foto salva", "2 fotos salvas" | B | A |
| C7 | "Qualidade: Baixo/Médio/Alto" (gênero errado) | `Settings.swift` `QualityChoice` | Mostrar "Baixa/Média/Alta" com um rótulo separado (o valor salvo não muda) | B | M |
| C8 | Quem inicia o teste continua no "Só 9:16": a primeira gravação do teste não mostra o Dual | `ContentView.swift` `checkAccess` | Ao liberar o acesso, voltar para Dual com aviso "Dual liberado: cada take gera 9:16 + 16:9" | B | A |
| C9 | Sem internet no primeiro uso, o botão "Testar grátis" não aparece; o preço fica fixo no texto | `Purchases.swift` `canStartTrial`; `PaywallView.swift` | Mostrar sempre o botão de teste para quem nunca testou; tentar carregar de novo ao tocar | B | M |
| C10 | O paywall pode surgir junto com os pedidos de câmera e microfone, antes de qualquer imagem (confirmar no aparelho) | `ContentView.swift` `onAppear`/`checkAccess` | Mostrar o paywall só depois da câmera ligar | B | M |
| C11 | Botão de volume pode começar a gravar com o paywall aberto (confirmar no aparelho) | `ContentView.swift` `mainAction` | Incluir `!showPaywall` na checagem | B | M |
| C12 | "Dividir nas marcas" anuncia N+1 partes, mas pode entregar menos (marcas muito perto do início/fim são ignoradas) ou até uma cópia do vídeo inteiro | `GalleryView.swift`; `Markers.swift` `ClipMaker.ranges` | Calcular as partes antes de mostrar o número; esconder a opção se sobrar 1 parte | B | M |
| C13 | Durante um corte, dá para arrastar o vídeo para baixo e fechar; o resultado nunca aparece; sem progresso nem cancelar | `GalleryView.swift` `AssetViewer` | Travar o fechamento enquanto corta; "Cortando 2 de 6…"; botão Cancelar | B/M | M |
| C14 | Só de abrir um vídeo, o original é copiado inteiro para uma pasta temporária que nunca é limpa (GBs em 4K); o botão de compartilhar vira um "carregando" sem explicação | `GalleryView.swift` `AssetViewer.task`; `PhotoLibrary.exportFile` | Copiar só ao tocar em Compartilhar; limpar "Enviar" e "Cortes" ao fechar o álbum ou abrir o app | B | M |
| C15 | No app Arquivos aparecem `dualcam-log.txt` (nome antigo) e `marcas.json`; se o usuário apagar o json, perde todas as marcas | `AppLog.swift`; `Markers.swift` | Mover os dois para uma pasta interna do app (Application Support) | B | M |
| C16 | Código morto: ajuste `liveMini` e `LiveMini.swift` sem uso (guardado para o modo frente + trás) | `Settings.swift`; `LiveMini.swift` | Remover o ajuste; manter o arquivo só se o modo frente + trás for entrar | B | B |

## 2. Primeira impressão e primeiro uso

| # | Problema | Sugestão | Esf. | Imp. |
|---|---|---|---|---|
| P1 | Não há introdução: nada explica que o **amarelo** é o vídeo vertical (Reels/TikTok), o **azul** é o horizontal (YouTube) e pode ser arrastado, e que cada take gera **2 arquivos** no álbum FlowTake | 2–3 telas curtas ou dicas sobre a câmera ao vivo antes do paywall; repetir em "Como funciona" nos Ajustes | M | A |
| P2 | O paywall aparece ~0,6 s depois de abrir, antes de qualquer gravação, e o botão em destaque é "pagar R$ 99" | Mostrar depois da introdução; quando o teste estiver disponível, destacar "Testar grátis por 3 dias" e deixar a compra como segunda opção | B | A |
| P3 | A revisão depois de gravar vem desligada: o usuário nunca vê os dois vídeos lado a lado | Mostrar a revisão nos 1–3 primeiros takes, mesmo com a opção desligada | B | A |
| P4 | A dica "Arraste a faixa azul" só aparece depois que a gravação começa (tarde demais), em toda gravação, e não gira com o celular deitado | Mostrar antes de gravar, só nas 2–3 primeiras vezes; girar com o aparelho | B | A |
| P5 | O pedido de acesso ao Fotos é "ler toda a biblioteca" e aparece no fim do primeiro take; muita gente nega | Pedir só "adicionar" para salvar e deixar o acesso total para o álbum do app; explicar antes do pedido (testar: o álbum FlowTake precisa de leitura) | M | M |
| P6 (descartado) | Diferenças em relação à Câmera do iPhone: durante a gravação, o cadeado da faixa fica onde normalmente está "virar câmera"; os modos não mudam deslizando; grafia dos modos diferente entre câmera ("SÓ 9:16") e paywall ("Só 9:16") | Levar o cadeado para perto da faixa; padronizar a grafia | M | M |
| P7 | Visor do álbum: sem título (formato/duração), sem alternar para o outro formato, sem apagar só um formato, sem deslizar para o próximo; álbum vazio sem chamada para ação | Título "9:16 · 0:42", alternância 9:16/16:9, menu com "Apagar este"; vazio com "Gravar meu primeiro take" | M | M |
| P8 | Mistura de "Enviar" e "Compartilhar" | Escolher um termo e usar em todo o app | B | B |

## 3. Usabilidade

| # | Problema | Sugestão | Esf. | Imp. |
|---|---|---|---|---|
| U1 | Arrastar em **qualquer lugar** do visor faz a faixa **pular para o dedo**, inclusive gravando: um toque de foco que escorrega vira um salto no vídeo | Mover a partir de onde a faixa está (pelo deslocamento do dedo); exigir que o arrasto comece na faixa; mais tolerância durante a gravação | M | A |
| U2 | "Enviar" manda sempre os dois formatos; quem posta no Reels/TikTok quer só o 9:16 (e alguns apps podem sumir da lista com dois vídeos — confirmar) | Menu "Enviar 9:16 / Enviar 16:9 / Enviar os dois" ou botão sob cada miniatura | B/M | A |
| U3 | A revisão não tem "Apagar take" (o caso mais comum: gravou errado); o botão grande é o "Fechar"; não dá para cortar a partir da revisão | Adicionar "Apagar take"; "Fechar" como botão secundário; tesoura também na revisão | M | A |
| U4 | Tesoura e marcas pouco visíveis: nada ensina o botão de marcar; o álbum não mostra quais takes têm marcas; a tesoura é um ícone pequeno sem texto | Selo "3 marcas" no take do álbum; botão "Cortar" com texto; dica na primeira gravação | M | A |
| U5 | Depois de cortar, só há "OK": o próximo passo natural (postar o clipe) exige achar o vídeo na lista, sem indicação de que é um clipe | Botões "Enviar" e "Ver no álbum" no resultado; etiqueta "Clipe/Parte/Trecho" na lista | M | A |
| U6 | Ajustes misturam o básico com o técnico (8 itens na primeira seção; rodapé cheio de números) | **Gravação**: resolução, qps (24/30/60), qualidade, estabilização, microfone · **Visor** · **Marcas e cortes** · **Depois de gravar** · **Avançado** (formato de vídeo, MP4/MOV, nitidez do recorte, 25/50 qps, controles manuais, espelhar frontal) · **Acesso** · **Ajuda** | M | A |
| U7 | "4K" confunde: em pé, o 16:9 sai em 1080p (o 9:16 é que sai em 4K), e isso só aparece num rodapé com números; a pílula mostra "4K" e a etiqueta "1080×1920" | Texto curto e sempre visível: "Em pé: 9:16 em 4K, 16:9 em 1080p"; "Nitidez do recorte" para Avançado, com prós e contras | B | M |
| U8 | Codec "HEVC/H.264" é jargão | "Alta eficiência (HEVC) / Mais compatível (H.264)", como no iPhone, com nota "use Mais compatível se não abrir no PC ou Android" | B | M |
| U9 | 25/50 qps não servem no Brasil (o próprio app diz isso) | Mostrar 24/30/60 e deixar 25/50 em Avançado | B | M |
| U10 | Perguntar o formato a cada corte é um passo extra; se tocar rápido, corta só um formato sem perguntar (a busca do par ainda não terminou) | Seletor fixo no topo da lista de cortes (9:16 · 16:9 · os dois); busca do par mais rápida | M | M |
| U11 | No modo Foto continuam aparecendo "4K | 30 | HEVC" e "min livres" | Esconder ou trocar por "Foto 9:16 + 16:9" | B | B |
| U12 | Atalhos da direita: "PRO / Básico" parece um interruptor, mas só abre o painel; "AE/AF" trava no primeiro toque, sem confirmação e onde o polegar encosta; abreviação "Trav." | "Manual" ou ícone de ajustes; AE/AF com toque longo (como no iPhone); "Travado" | B | M |
| U13 | Foto sem retorno visual (só vibra) | Piscar a tela por 0,1 s e animar a miniatura | B | M |
| U14 | Pílula de temperatura mostra "Normal" o tempo todo durante a gravação | Mostrar só quando não estiver normal | B | B |
| U15 | Textos: "Nível" → "Nível do horizonte"; "Etiquetas nas molduras" pode virar "Mostrar formato e resolução no visor"; "Painel PRO: Básico/Pro" → "Controles: Automático/Manual"; "EV e WB" → "exposição e cor"; "Logs" → "Registros de diagnóstico"; mensagens "veja os logs" → "toque em Ajustes › Reportar problema"; padronizar "marca" e "marcador" | — | B | M |

## 4. Acessibilidade

| # | Problema | Sugestão | Esf. | Imp. |
|---|---|---|---|---|
| A1 | Botões sem nome para o VoiceOver: lanterna, Ajustes, virar câmera, foto durante a gravação, cadeado da faixa; zoom ".5" é lido literalmente | Nomes como "Lanterna, desligada", "Virar câmera", "Travar faixa", "Zoom 0,5×" | B | A |
| A2 | Modo escolhido indicado só pela cor; cadeado dos modos sem explicação; avisos de espaço e temperatura só por cor | Marcar o modo ativo como "selecionado", sublinhado ou ponto sob o modo, ícone de alerta junto da cor | B | M |
| A3 | Textos com tamanho fixo (muitos de 9–11 pt) não crescem com a fonte do iPhone; branco a 75% sobre o vídeo tem pouco contraste | Estilos de texto do sistema, com limite na câmera; fundo nos textos sobre o vídeo | M | M |
| A4 | Áreas de toque menores que 44 pt (lanterna e engrenagem 40 pt, pílula 34 pt, "X" do Pro 30 pt) | Área de toque de 44 pt, mesmo mantendo o desenho | B | M |
| A5 | Barra de escolhas dos Ajustes com fonte fixa e sem nome do grupo para o VoiceOver; miniaturas do álbum e da revisão sem descrição; marcas lidas como "Ir para a marca em 0:12" | Fonte do sistema; nomes como "Resolução", "Vídeo 9:16, 0:42", "Marca 1, 12 segundos" | B | M |

**Situação (11/dez/2026):** feitos todos os itens (A3 em dez/2026: fonte que cresce fora da câmera, com limite no visor e na abertura; mais contraste nos textos sobre o vídeo), menos **P5** (pedir só "adicionar ao Fotos" — não fazer: o álbum do app precisa ler a biblioteca).

**Nota (dez/2026):** P6 avaliado e descartado — o cadeado na faixa atrapalharia o foco e o arrasto e poluiria o visor; o pulo da faixa já foi resolvido pelo U1. Ver docs/ERROS_CONHECIDOS.md.

## 5. Pontos em que a revisão discordou do que já foi validado

- **Abrir o vídeo no 0:00 em vez de pular para a 1ª marca.** Um agente sugeriu, mas o comportamento atual foi aprovado no teste. Sugestão: manter o pulo e mostrar um aviso curto "Pulando para a marca 1".
- **Cor pelo formato, não pela posição.** Hoje, com o celular deitado, o amarelo passa a ser o 16:9 e o azul o 9:16, enquanto no álbum amarelo é sempre 9:16. Pintar sempre 9:16 = amarelo e 16:9 = azul deixaria tudo coerente, mas muda o que já foi validado. **Decisão do Gleiterson.**

## 6. Plano sugerido

| Fase | Itens | Esforço |
|---|---|---|
| **1. Correções** | C1–C16 | Baixo |
| **2. Primeira impressão** | P1–P5, C8, C9, C10 | Médio |
| **3. Organização** | U2–U9, P7 | Médio |
| **4. Polimento** | U1, U10–U15, P6, P8, A1–A5 | Médio |

Recomendação: começar pela **Fase 1** (elimina o que pode fazer o usuário perder um take ou um arquivo) e emendar a **Fase 2** (é o que mais pesa na conversão do teste para a compra).

## 7. Pendências já combinadas (próximas etapas)

- **Troca de câmera frontal/traseira mais rápida** — hoje é mais lenta que a do concorrente e a do iPhone; investigar onde a troca perde tempo (reconfiguração completa da sessão, congelamento do quadro, espera de quadros novos).
- **Qualidade 4K** — no comparativo com o concorrente (4K, 30 qps, Cinemática+), o nosso pareceu mais "pixelado". Revisar taxa de bits, o caminho do recorte (a imagem é refeita antes de gravar), a nitidez e o formato de pixel, para chegar o mais perto do que o sensor entrega.
- **Linha do tempo de cortes tipo CapCut** — faixa de miniaturas com as marcas, arrastar para ver o quadro e escolher início e fim. Evolução da tesoura.
- **Modo frente + trás ao mesmo tempo** (1.2) — miniatura sempre em retrato e arrastável (código guardado em `LiveMini.swift`); sem as molduras amarela/azul; sugestão: escolher um formato e gerar um vídeo com a frontal dentro + opção de arquivos separados.
- **Marcas como capítulos no arquivo** — só aparecem em Final Cut/DaVinci; fica como ideia futura, já que CapCut e Fotos não leem.
- **Loja** — preço de lançamento, códigos de convidado de uso único (após a aprovação da 1.0), vídeo de prévia, nova foto para as imagens da loja.
