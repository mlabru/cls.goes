# cls.goes

Animação das imagens do satélite **GOES-19** (canal 13, baixa resolução, recorte retangular da América do Sul) publicadas pelo INPE/CPTEC, para um painel de exibição.

A cada execução (cron, a cada 10 min) o pipeline:

1. baixa as imagens novas do INPE, descartando as corrompidas (pequenas demais ou JPEG incompleto);

2. mantém só as 10 mais recentes (no máximo 120 min);

3. se as imagens mudaram desde a animação publicada, gera 'goes1913.mp4' e 'goes1913.gif' (2 quadros/s, 1096 px de largura). Uma animação que falhou ou foi interrompida é refeita na execução seguinte, mesmo sem imagem nova;

4. se a imagem mais nova tiver mais de 30 min (horário de captura), troca os dois pela mesma animação com uma faixa vermelha no topo, "SEM ATUALIZACAO - ULTIMA IMAGEM DD/MM hh:mm UTC", e moldura. Sem imagem nenhuma (a retenção apagou todas), o alerta é uma tela preta "IMAGEM GOES-19 INDISPONIVEL";

5. publica 'goes1913_status.json', que permite detectar o próprio pipeline parado.

## Arquivos

g19_run.sh            - ponto de entrada (cron): a ordem das etapas 
 g19_common.sh	- toda a lógica, organizada pelas etapas acima 
 g19_cfg.sh             - só variáveis: caminhos, nomes de saída e constantes 
 g19_check.sh	    - verificação externa do status (códigos de saída no estilo Nagios) 
 cls_common.sh	- symlink para ../../cls.common/bash/cls_common.sh (log e rotação), compartilhado com outros projetos 
 

test/		- testes (pytest) 
 data/		- só 2 imagens de amostra; não é usado em produção 

## Dependências

'bash', coreutils (inclusive 'timeout'), 'curl', 'ffmpeg' e 'flock'. Para o texto do alerta, o ffmpeg precisa do filtro 'drawtext' (libfreetype) e de uma fonte: 'GS_ALERT_FONT_FILE' em 'g19_cfg.sh', ou a que o 'fc-match' achar, ou DejaVu/
Liberation nos caminhos comuns. Sem isso, o alerta sai sem texto, numa tela vermelho-escura.

Para os testes: Python 3 e pytest.

## Instalação

1. Copie 'g19_run.sh', 'g19_common.sh', 'g19_cfg.sh', 'g19_check.sh' e 'cls_common.sh' para '/home/<usuário>/Public/cls.goes/'. Copie o **destino** do symlink, não o link ('cp -L cls_common.sh ...').

2. Ajuste 'g19_cfg.sh' se preciso. Todos os caminhos derivam de 'G19_PATH'
   (padrão '/home/<usuário>/Public/cls.goes').

3. Crontab:

   3-59/10 * * * * /home/<usuário>/Public/cls.goes/g19_run.sh > /dev/null 2>&1

   O deslocamento de 3 min pega cada imagem no próprio ciclo (o INPE publica alguns minutos depois do horário nominal). O '> /dev/null' evita um e-mail do cron por execução; o log fica em '$G19_PATH/logs/goes1913.log'.

## Saídas ('$G19_PATH/data/goes19/13/output/')

- 'goes1913.mp4' e 'goes1913.gif': a animação, ou o vídeo de alerta;

- 'goes1913_status.json': reescrito a cada execução:

  > > > json
  > > > {
  > > >   "generated_utc": "2026-11-08T03:10:50Z",
  > > >   "generated_epoch": 1794107450,
  > > >   "newest_frame_utc": "2026-11-08T03:00:00Z",
  > > >   "newest_frame_epoch": 1794106800,
  > > >   "animation_newest_frame_utc": "2026-11-08T03:00:00Z",
  > > >   "animation_newest_frame_epoch": 1794106800,
  > > >   "idle_minutes": 10,
  > > >   "alert_active": false,
  > > >   "work_status": 0
  > > > }

  'idle_minutes' é a idade da imagem mais nova; 'animation_newest_frame_*' é a imagem mais nova da animação publicada ('null' com o alerta no lugar). Se 'generated_epoch' tiver mais de 25 min, o pipeline parou e a animação não é confiável (CRITICAL). Alerta publicado, dados parados sem alerta, etapas falhando ou animação atrás de 'newest_frame_epoch' dão WARNING. O painel deve aplicar essas regras, ou rodar 'g19_check.sh [arquivo-ou-URL]', que sai com 0 OK, 1 WARNING, 2 CRITICAL ou 3 UNKNOWN.

## Testes

> > > bash
> > > python3 -m pytest
> > > shellcheck -x g19_run.sh g19_check.sh

Para rodar de ponta a ponta sem tocar na produção, sirva um índice falso
('<dir>/<AAAA>/<MM>/S11161213_<AAAAMMDDhhmm UTC>.jpg') com 'python3 -m http.server 8765' e rode:

> > > bash
> > > G19_PATH=/tmp/g19 REMOTE_URL=http://127.0.0.1:8765 ./g19_run.sh
