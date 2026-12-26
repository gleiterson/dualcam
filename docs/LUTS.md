# LUTs (decisões de 21/12/2026)

- **Ordem correta:** Log → conversão para Rec. 709 → LUT de estilo. O FlowTake grava em Rec. 709 (8 bits), então as LUTs aplicadas são as de Rec. 709; Log em 8 bits não será oferecido.
- **Salvar pergunta: substituir ou criar cópia** (pedido do usuário, 21/12/2026). Substituir usa a edição do Fotos: o original fica guardado e a receita (`ColorEdit`) também, então mudar a cor parte sempre do original. Cópia: `_corHHMMSS` no nome. Nos dois, 30% mais bits que o original e som sem recomprimir.
- **Vídeo editado tem vários arquivos no Fotos:** nome sempre por `PhotoLibrary.filename(of:)`; enviar e cortar usam a versão editada (`exportFile`).
- **LUTs do app:** 10, calculadas por fórmula (`Lut.builtIn`), sem arquivo no pacote e sem marca de terceiros no nome. Grátis: Filme, Quente e P&B. As demais e a importação entram no acesso vitalício.
- **Importação:** `.cube` 3D ou 1D. LUT feita para Log é aceita com aviso.
- **Camadas (pedido do usuário, 21/12/2026):** até 5 LUTs numa edição só, cada uma com sua intensidade, na ordem da barra; quem decide se ficou bom é a pessoa. São calculadas juntas numa tabela só (`LutCube.stack`): o vídeo é comprimido uma vez e 5 camadas pesam o mesmo que 1. No Substituir, a receita guarda as camadas e dá para mudar depois; na cópia a cor já faz parte da imagem, então a tela abre sem LUT marcada e o que for escolhido entra por cima. Mais de uma camada faz parte do vitalício.
- **Um código só:** prévia, miniaturas, cópia e teste usam `LutFilter`.

## Etapas
1. Álbum: LUTs, importação e cópia. Compilada e com teste automático aprovado (21/12/2026); falta testar no aparelho.
2. "Preparar para Instagram" (1080×1920, até 25 Mbps): primeira versão de teste no botão Instagram da barra do vídeo, com a cor atual do vídeo e sem criar nada no álbum, H.264 a 16 Mbps (22 em 60 fps). Só vai para a loja se a comparação com o 4K no perfil do usuário mostrar ganho. **Botão Instagram x Enviar (usuário, 22/12/2026):** o mesmo vídeo fica com o preto levemente cinza no Stories pelo botão Instagram e normal pelo Enviar; o arquivo está certo (teste das sombras). O usuário decidiu manter o botão como está enquanto outras pessoas testam. Se mudar: tentar abrir direto a extensão do Instagram, ou o caminho oficial da Meta. **Fora da tela desde 21/12/2026:** o botão Instagram abre o app direto (`instagram://library`, endereço não documentado pela Meta) com o vídeo do álbum, sem preparar em 1080p, porque o endereço só aceita vídeo que já está no Fotos. `InstagramVideo.swift` ficou guardado, sem uso, até o teste no aparelho.
3. LUT ao vivo no visor, com "só visualizar" ou "gravar no vídeo". Medir calor e quadros perdidos.
4. Log 10 bits nos iPhones compatíveis (aparelho de teste: iPhone 17 Pro).

## Tela do vídeo e da cor (aprovado pelo usuário em 21/12/2026)
- Barra embaixo do vídeo: Cor, Cortar (só com marcas), Enviar e Instagram em destaque. No ⋯ fica só o que é raro.
- ~~Barra das camadas só com número e intensidade~~: saiu em 26/12/2026 (veja abaixo).
- Player próprio (`PlayerControls.swift`): play no meio quando parado, toque na imagem toca ou para, linha do tempo sempre visível. O do iPhone esconde os controles.
- Setinha recolhe os controles e toca o vídeo grande, com a cor aplicada (como no CapCut).
- Cor abre com a última cor salva (todas as camadas), só em vídeo sem cor; a escolha "os dois formatos" existe, mas começa sempre em só um (às vezes a pessoa quer editar só um).

## Importar e gerenciar LUTs (aprovado pelo usuário em 26/12/2026)
- **Motivo:** nem o dono do app achou a importação, que era um ícone sem nome no topo da tela Cor.
- **Tela Cor:** no lugar da barra das camadas entram as abas "Do app" (abre primeiro) e "Minhas"; "+ Importar" é o último quadro de "Minhas". Descartado: importar no começo da fileira (atrapalha a tela logo de cara).
- **Camadas na própria miniatura:** o número 1 a 5 fica na LUT. Tocar numa LUT em uso escolhe de qual é a intensidade; tocar de novo na ativa tira. Tocar numa LUT nova troca a ativa (para experimentar várias sem somar); "+ Camada" faz a próxima entrar por cima.
- **Ajustes › Minhas LUTs:** tela separada, porque Ajustes já é longa. Prévia (segurar mostra o original), importar várias, renomear, apagar uma ou várias. As LUTs do app não aparecem.
- **Apagar uma LUT usada em "Substituir":** o vídeo continua com a cor e abre como está; pelo FlowTake ela não pode mais ser ajustada. O original continua no Fotos.
- **Foto da prévia:** "Surf Town", de Frank McKenna (Unsplash, 2017), CC0, sem exigência de crédito: https://commons.wikimedia.org/wiki/File:Surf_Town_(Unsplash).jpg
- **Pacotes de LUT comprados não entram no app nem no repositório:** a licença não permite redistribuir ou não é conhecida.

## Cor nas fotos (pedido do usuário, 26/12/2026)
- Mesma tela, LUTs, camadas e intensidade dos vídeos, com "substituir ou criar cópia" e os dois formatos de uma vez. Sem play nem linha do tempo.
- A foto aberta no álbum ganhou a barra com Cor e Enviar. O atalho do Instagram continua só no vídeo: não foi testado com foto.
- Sai em JPEG (qualidade 95), no tamanho e com os dados da original (`LutPhoto`). O teste exige a mesma cor do vídeo.

## Radar
- Abrir um `.cube` direto do WhatsApp ou do Arquivos (Compartilhar › FlowTake).
- LUT ao vivo na câmera (etapa 3).
- Cortar sem marcas (aparar começo e fim): estudar e combinar a tela antes de codar.
