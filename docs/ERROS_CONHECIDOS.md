# FlowTake — Erros conhecidos e comportamentos aprovados

Este arquivo existe para um erro corrigido **não voltar**. Antes de mexer numa tela, leia a seção dela.
Quando um erro for corrigido, ele entra aqui com a causa e a regra. Quando der para checar automaticamente,
a regra também entra em `nativo/scripts/regras.sh`, que roda antes de todo build (IPA de teste e App Store)
e **falha o build** se o erro voltar.

## Erros corrigidos

| # | Erro | Causa | Regra | Checado no build? |
|---|---|---|---|---|
| E1 | Botão de escolha "volta" para a opção anterior ao tocar (fps nos Ajustes; Antes/Depois na tesoura) | O `Picker` segmentado do sistema (`.pickerStyle(.segmented)`) não acompanha bem as mudanças da tela e devolve a escolha | Toda escolha em botões lado a lado usa `ChoiceBar` (Controls.swift). Nunca `Picker` segmentado | Sim (regras.sh) |
| E2 | Ajustes travando e devolvendo escolhas enquanto a câmera roda | A tela de Ajustes observava o motor da câmera, que publica mudanças várias vezes por segundo | `SettingsView` recebe o `engine` como `let`, nunca `@ObservedObject`. Com os Ajustes abertos, a câmera só é reconfigurada ao fechar | Sim (regras.sh) |
| E3 | Troca de câmera ficou mais lenta e com "travadinha" ao encurtar as esperas | Esperas menores fazem o quadro novo aparecer antes de a câmera estabilizar | Não reduzir as esperas da troca (0,25 s / 4 quadros / 0,4 s) sem medir antes com as linhas "Troca: … ms" do log Medido (dez/2026): sessão pronta em ~0,6–0,75 s, mas "imagem nova" só em ~2,5 s porque a Cinemática+ atrasa os quadros da gravação ~1,95 s (o visor não atrasa). Agora o desfoque sai 0,45 s depois da sessão pronta; os 4 quadros continuam valendo se chegarem antes. | Não |
| E4 | Build compilou o código antigo | O build foi disparado logo depois do push | Esperar alguns segundos depois do push antes de disparar o build e conferir o SHA da execução | Não (processo) |
| E6 | Gravando, os botões de foto e marca empurravam o botão de gravar para fora do centro | Barra de baixo com `Spacer`s: um lado mais largo desloca o centro | As barras de baixo usam três colunas iguais (`frame(maxWidth: .infinity)` nos lados); o botão de gravar fica sempre no centro exato | Não |
| E7 | Vídeos originais com ~2 s mudos no começo (os cortes não) | A estabilização entrega o vídeo com atraso; o arquivo começa no instante do 1º quadro, mas o áudio desse intervalo já tinha sido descartado | Guardar os últimos 4 s de áudio (cópia própria) e gravar no arquivo todo áudio desde o 1º quadro. Conferir no log: "Áudio recuperado do atraso do vídeo" | Não |
| E8 | AE/AF não ficava travado | Um toque de foco agenda "voltar ao contínuo" em 1,2 s, que desfazia a trava feita logo depois; e o toque longo no atalho não chegava (gestos do botão) | O retorno ao contínuo só roda se nada travou e se não houve outro toque (`lockedOnSession`/`sessionFocusGen`); a trava principal é o toque longo na imagem, como no iPhone | Não |
| E9 | Com Cinemática/Cinemática+, o arquivo começava ~2 s antes do toque em gravar, perdia os ~2 s finais, as marcas caíam ~2 s antes, a foto saía de ~2 s antes e a faixa arrastada à mão ficava adiantada | A estabilização entrega os quadros ~2 s atrasados; o visor (camada de prévia) não atrasa | Gravar, parar, foto e faixa levam a hora do relógio da câmera (`hostNow`); cada quadro usa o que valia no instante da captura (`requestedStart/Stop`, `photoRequestTime`, `panHistory`). Ao parar, a tela mostra parado e o arquivo fecha quando chega o quadro do instante do toque (limite 4 s). Nunca voltar a usar "o valor de agora" para o quadro que está chegando | Não |
| E10 | Vídeo da faixa tremido e sem nitidez quando ela segue a pessoa | O recorte andava de 2 em 2 px (`bandRect`) | O vídeo usa `videoBandRect` (fração de pixel) e a faixa recebe 1,8× mais bits (`bandBitrate`). Em teste no aparelho | Sim (regras.sh) |
| E12 | Com Cinemática/Cinemática+, a guia azul do visor vai para o lado contrário ou anda atrasada | Confirmado pelo usuário em 15/12/2026: em Padrão é normal, em Cinemática atrasa. A guia era calculada nos quadros do vídeo, que chegam até ~2 s atrasados; o visor não atrasa. (Celular deitado foi descartado como causa: o detector da Apple achou o rosto também sem a correção) | Com essas estabilizações, a guia do visor usa uma segunda saída da câmera, sem estabilização (`liveOutput`, "Guia ao vivo" no registro). O vídeo continua com o rastreio dos próprios quadros. Em teste no aparelho | Sim (teste do rastreio, só o movimento) |
| E13 | Rosto distorce no vídeo da faixa azul durante movimentos | Em aberto: continua com luz do dia. Falta analisar o vídeo azul e o amarelo do mesmo take | Não corrigir por hipótese: medir nos dois arquivos antes | Não |
| E11 | Troca de câmera: "imagem nova" antes de a sessão ficar pronta (desfoque saía cedo) | Com a estabilização, ainda chegam ~2 s de quadros antigos; eles contavam como "4 quadros novos", e sobrava contagem de uma troca anterior | Só contam quadros capturados depois do `commitConfiguration` (`freshFrameSince`); a contagem zera no início de cada troca | Não |
| E5 | Compilação: "multiple global actor attributes" | `@MainActor` repetido numa função já dentro de contexto `@MainActor` | Conferir os atributos ao inserir funções no CameraEngine | O próprio build |

## Comportamentos aprovados (não mudar sem combinar)

- **Regra geral:** o que já foi aprovado é a referência; ao corrigir outra coisa, não alterar junto, comparar com a versão aprovada e validar antes de publicar. Só dizer "voltou ao que era" depois de o IPA aprovado e o novo serem testados na mesma condição (em pé/deitado, câmera, estabilização). (regra do usuário, 15/12/2026, reforçada no mesmo dia — por quê: o rastreio aprovado piorou e o código igual não trouxe o comportamento de volta)

- **Cores:** amarelo = moldura, azul = faixa. Em pé, 9:16 amarelo e 16:9 azul; deitado, inverte (segue o visor). No álbum e na tesoura, a cor segue o arquivo (moldura ou faixa).
- **Tesoura:** Antes/Depois da marca sempre visível; a margem (3 s, 5 s ou 10 s, padrão 3 s, nos Ajustes) soma no lado oposto da escolha; "Dividir nas marcas" nunca usa margem; nenhum clipe com menos de 1 s.
- **Vídeo com marcas** abre 2 s antes da primeira marca.
- **Rastreio da faixa:** rosto no meio (0,48), com limite para não cortar a testa. Movimento (aprovado pelo usuário no aparelho em dez/2026, versão `a5ca36e`; não mexer junto com outra correção): filtro 1€ na detecção, mola criticamente amortecida (0,2 s, até 2,5 pan/s), zona de conforto com histerese (sai com 0,02, assenta com 0,004), passo pelo tempo de captura (PTS, nunca o relógio de chegada) e previsão de ~0,1 s na direção do movimento.
- **Faixa azul:** anda junto com o dedo (não pula para onde o dedo encostou).
- **Miniatura ao vivo:** removida nas câmeras do mesmo lado; volta só no modo frente + trás.
- **Botão de gravar:** sempre no centro exato da tela, gravando ou não (como na Câmera do iPhone).
- **Botões físicos (regra do iOS, igual à Câmera do iPhone):** volume −, botão de Ação e Controle da Câmera gravam/param (o iOS entrega os três como o mesmo botão "principal"); volume + também inicia, mas gravando marca o momento. No modo Foto, todos tiram foto. Não inverter: o app não consegue separar o volume − do Controle da Câmera.
- **Cadeado da faixa:** fica no canto direito da barra durante a gravação. Avaliado colocar na faixa (P6) e descartado: atrapalharia o toque de foco e o arrasto e poluiria o visor.
- **AE/AF (como na Câmera do iPhone):** segurar o dedo parado na imagem ~0,6 s foca, mede e trava naquele ponto (vibra, mostra "BLOQUEIO AE/AF" em amarelo e deixa o quadrado mais apagado no ponto travado enquanto durar); um toque na imagem destrava; o atalho AE/AF da direita liga/desliga a trava.
- **Revisão:** não abre durante uma gravação; aparece sozinha nos 3 primeiros takes.
