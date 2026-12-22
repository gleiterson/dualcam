# LUTs (decisões de 21/12/2026)

- **Ordem correta:** Log → conversão para Rec. 709 → LUT de estilo. O FlowTake grava em Rec. 709 (8 bits), então as LUTs aplicadas são as de Rec. 709; Log em 8 bits não será oferecido.
- **O original nunca muda:** a cor sai numa cópia (`_corHHMMSS` no nome), com 30% mais bits que o original e o som copiado sem recomprimir.
- **LUTs do app:** 10, calculadas por fórmula (`Lut.builtIn`), sem arquivo no pacote e sem marca de terceiros no nome. Grátis: Filme, Quente e P&B. As demais e a importação entram no acesso vitalício.
- **Importação:** `.cube` 3D ou 1D. LUT feita para Log é aceita com aviso.
- **Um código só:** prévia, miniaturas, cópia e teste usam `LutFilter`.

## Etapas
1. Álbum: LUTs, importação e cópia. Compilada e com teste automático aprovado (21/12/2026); falta testar no aparelho.
2. "Preparar para Instagram" (1080×1920, até 25 Mbps): só depois de comparar 4K e 1080p no perfil do usuário.
3. LUT ao vivo no visor, com "só visualizar" ou "gravar no vídeo". Medir calor e quadros perdidos.
4. Log 10 bits nos iPhones compatíveis (aparelho de teste: iPhone 17 Pro).
