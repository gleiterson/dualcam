# DualCam web (PWA)

Grava 9:16 e 16:9 ao mesmo tempo, direto no Safari do iPhone. Sem loja, sem Mac.

## Colocar no ar (GitHub Pages, grátis)

1. Crie um repositório no GitHub (ex.: `dualcam`) e envie o conteúdo desta pasta `pwa/` para a raiz dele
   (no site: *Add file → Upload files*, arraste tudo, inclusive a pasta `icons`).
2. No repositório: *Settings → Pages → Build and deployment → Source: Deploy from a branch*,
   branch `main`, pasta `/ (root)` → *Save*.
3. Em 1–2 minutos o endereço aparece ali, algo como `https://SEU-USUARIO.github.io/dualcam/`.

## Instalar no iPhone

1. Abra o endereço no **Safari**.
2. Toque em **Compartilhar → Adicionar à Tela de Início**.
3. Abra pelo ícone, toque em **Abrir câmera** e permita câmera, microfone e movimento (para o nível).

Amigos: é só mandar o mesmo link.

## Usar

- **DUAL** grava os dois formatos; **SÓ 9:16** / **SÓ 16:9** gravam um; **FOTO** tira as duas fotos.
- Arraste a faixa azul para escolher o que entra no 16:9 (dá para mexer durante a gravação; o cadeado trava).
- Ao parar, toque em **Salvar na galeria** → *Salvar vídeos* (aparece a folha de compartilhar do iOS).
- Tudo fica guardado também dentro do app (botão da miniatura), até você apagar.

## Limites do Safari (por que existe a versão nativa no plano)

- O Safari costuma entregar a câmera em 1080p. Nesse caso o 16:9 sai de uma faixa de ~1080×608 ampliada (menos nítido).
  Veja os pixels reais em *Ajustes*. Se o iPhone entregar 4K, os dois saem nítidos.
- ISO, obturador, balanço de branco e foco manual **não são liberados** pelo Safari no iPhone. O painel PRO mostra
  esses controles só se o navegador permitir; zebra, histograma, nível e grade funcionam sempre.
- Se o app for para segundo plano, a gravação é encerrada e salva.
- Em caso de problema: *Ajustes → Logs de diagnóstico → Copiar* e me mande o texto.

## Atualizar

Envie os arquivos novos ao repositório e aumente o número em `sw.js` (`CACHE = 'dualcam-v…'`).
Feche e abra o app duas vezes para pegar a versão nova.

## Estrutura do repositório

- Raiz: o app web (PWA) que o GitHub Pages publica.
- `nativo/`: o app nativo para iPhone (SwiftUI). O GitHub Actions compila um `.ipa` sem assinatura a cada mudança em `nativo/` (aba *Actions*).
- `docs/`: referências e pesquisa.
