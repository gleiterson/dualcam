# LUTs (decisões de 21/12/2026)

- **Ordem correta:** Log → conversão para Rec. 709 → LUT de estilo. O FlowTake grava em Rec. 709 (8 bits), então as LUTs aplicadas são as de Rec. 709; Log em 8 bits não será oferecido.
- **Salvar pergunta: substituir ou criar cópia** (pedido do usuário, 21/12/2026). Substituir usa a edição do Fotos: o original fica guardado e a receita (`ColorEdit`) também, então trocar a LUT parte do original em vez de empilhar. Cópia: `_corHHMMSS` no nome. Nos dois, 30% mais bits que o original e som sem recomprimir.
- **Vídeo editado tem vários arquivos no Fotos:** nome sempre por `PhotoLibrary.filename(of:)`; enviar e cortar usam a versão editada (`exportFile`).
- **LUTs do app:** 10, calculadas por fórmula (`Lut.builtIn`), sem arquivo no pacote e sem marca de terceiros no nome. Grátis: Filme, Quente e P&B. As demais e a importação entram no acesso vitalício.
- **Importação:** `.cube` 3D ou 1D. LUT feita para Log é aceita com aviso.
- **Um código só:** prévia, miniaturas, cópia e teste usam `LutFilter`.

## Etapas
1. Álbum: LUTs, importação e cópia. Compilada e com teste automático aprovado (21/12/2026); falta testar no aparelho.
2. "Preparar para Instagram" (1080×1920, até 25 Mbps): primeira versão de teste em Enviar › Para o Instagram, com a cor atual do vídeo e sem criar nada no álbum, H.264 a 16 Mbps (22 em 60 fps). Só vai para a loja se a comparação com o 4K no perfil do usuário mostrar ganho.
3. LUT ao vivo no visor, com "só visualizar" ou "gravar no vídeo". Medir calor e quadros perdidos.
4. Log 10 bits nos iPhones compatíveis (aparelho de teste: iPhone 17 Pro).
