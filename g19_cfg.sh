# Centro Logístico de Simulação Meteorológica
# Copyright (c) 1995-2026, Instituto de Controle do Espaço Aéreo
#
# g19_cfg.sh
# configuração do g19_run.sh (cron): caminhos, nomes dos arquivos de saída e
# as constantes de retenção, animação e timeout.
#
# sempre "source"ado, nunca executado -- não define "set -e": herda as opções
# de shell de quem importa.  Só define variáveis: nada roda no source.
#
# todo caminho deriva de G19_PATH, que pode ser sobreposto pelo ambiente
# (ex.: G19_PATH=/tmp/g19 bash g19_run.sh) para testar sem tocar na produção.
#
# 2026.nov  mlabru  - GS_ALERT_FONT_FILE, GS_ALERT_FONT_CANDIDATES e
#                     GS_ALERT_FALLBACK_COLOR: fonte explícita do alerta e
#                     alerta sem texto quando o drawtext falha
#                   - GOES1913_STATUS e GI_STATUS_MAX_AGE_MIN (status do
#                     pipeline para o painel / g19_check.sh)
#                   - GI_ANIMATION_WIDTH e GI_MP4_CRF: animação na metade
#                     da largura (saídas ~4x menores)
#                   - timeouts: GI_CURL_CONNECT_TIMEOUT_SEC,
#                     GI_LIST_MAX_TIME_SEC (índice remoto) e
#                     GI_RUN_TIMEOUT_SEC/GI_RUN_KILL_AFTER_SEC (etapas de
#                     trabalho de uma execução)
#                   - GI_MIN_IMAGE_BYTES: imagens corrompidas (< 100 KiB)
#                     ficam fora da animação
#
# 2026.out  mlabru  - só cron (como o 23.blitz): saem o modo systemd
#                     (g19_daemon.sh e g19_daemon.service foram para .bkp/),
#                     os locks de raw/ e das métricas (só existiam por
#                     causa dos jobs paralelos do daemon) e os intervalos
#                     do daemon (GI_DOWNLOAD_INTERVAL_SEC, GI_MIN_SLEEP_SEC,
#                     GI_WATCHDOG_INTERVAL_SEC)
#                   - ${USER} pode não estar exportado no cron: usa id -un
#                     para não quebrar sob 'set -u'
#                   - refatoração para legibilidade: números mágicos dos
#                     scripts viraram constantes nomeadas aqui (janela
#                     remota, intervalos, fps, texto/tamanho do alerta)
#                   - G19_LOG_ERR, exigido pelo met_log (cls_common.sh)
#                   - G19_PATH e REMOTE_URL aceitam sobreposição pelo
#                     ambiente (testes)
#                   - corrigido: a janela remota (15) era maior que a
#                     retenção (GI_MAX_FILES=10): a cada rodada 5 imagens
#                     velhas eram baixadas de novo, apagadas pela retenção e
#                     a animação era regerada sem imagem nova
#                   - HOST saiu daqui: só o main dos scripts o usa
#
# 2025.nov  mlabru  initial version (Linux/Bash)
#
# depends on: bash
# shellcheck shell=bash

# < origem dos dados >-----------------------------------------------------------------

# índice HTTP do INPE/CPTEC com as imagens do GOES-19, canal 13, baixa resolução.
# as imagens ficam em subdiretórios <ano>/<mês>/ (ver build_remote_month_url).
# pode ser sobreposta pelo ambiente (testes com um servidor HTTP local)
REMOTE_URL="${REMOTE_URL:-https://ftp.cptec.inpe.br/goes/goes19/goes19_web/ams_ret_ch13_baixa}"

# < caminhos >-------------------------------------------------------------------------

# ${USER} pode não estar exportado no cron: usa id -un para não quebrar sob
# 'set -u'

# raiz desta aplicação (GOES-19, canal 13)
G19_PATH="${G19_PATH:-/home/${USER:-$(id -un)}/Public/goes}"

# dados do GOES-19 (canal 13)
G19_BASE="${G19_PATH}/data/goes19/13"
# GIF/MP4 finais, lidos pelo painel de exibição
G19_OUT="${G19_BASE}/output"
# imagens brutas baixadas do INPE (uma por horário)
G19_RAW="${G19_BASE}/raw"
# arquivos de estado, locks e FIFO (todos ocultos, começam com ".g19")
G19_STATE="${G19_BASE}/state"
# sequência numerada frame_000.jpg, frame_001.jpg, ... que o ffmpeg lê
G19_TEMP="${G19_BASE}/temp"

# logs
G19_LOGS="${G19_PATH}/logs"
# log da aplicação
G19_LOG="${G19_LOGS}/goes1913.log"
# log de erros (exigido pelo met_log; também rotacionado)
G19_LOG_ERR="${G19_LOGS}/goes1913.err"

# < arquivos de saída e de estado >----------------------------------------------------

# nome do GIF de saída (dentro de G19_OUT)
GOES1913_GIF="goes1913.gif"
# nome do MP4 de saída (dentro de G19_OUT)
GOES1913_MP4="goes1913.mp4"
# nome do status (JSON, dentro de G19_OUT), reescrito a cada execução: é por
# ele que o painel (ou g19_check.sh) sabe se o pipeline está vivo
GOES1913_STATUS="goes1913_status.json"

# epoch (segundos) da última imagem nova baixada -- base do watchdog
GS_LAST_EVENT_FILE="${G19_STATE}/.g19_last_event"
# "1" enquanto o vídeo de alerta estiver publicado, "0" caso contrário.  é um
# arquivo (e não uma variável) para sobreviver entre execuções do cron: o
# alerta não é recodificado a cada execução
GS_ALERT_ACTIVE_FILE="${G19_STATE}/.g19.alert_active"
# métricas: arquivo de ESTADO "chave=valor" (no máximo uma linha por chave:
# frames=, last_update=, idle_minutes=), sempre reescrito inteiro via tmp+mv
G19_METRICS="${G19_STATE}/.g19_metrics.txt"

# trava de instância: impede que duas execuções do cron rodem ao mesmo tempo
# (uma rodada lenta ainda em andamento quando o cron dispara a próxima).
# como tudo numa execução é sequencial, esta é a única trava necessária
G19_CRON_LOCK="${G19_STATE}/.g19.cron.lock"

# < constantes >-----------------------------------------------------------------------

# extensão das imagens (local e remota)
GS_IMG_EXT="jpg"

# quantidade máxima de imagens mantidas em G19_RAW e usadas na animação.
# é também quantas imagens mais recentes do índice remoto são conferidas a
# cada rodada: uma imagem que falhou numa rodada é baixada na seguinte, e
# uma mais antiga que essas seria apagada pela retenção de qualquer jeito
GI_MAX_FILES=10
# idade máxima de uma imagem em G19_RAW antes de ser apagada (minutos)
GI_MAX_AGE_MIN=120
# tempo sem imagem nova antes de publicar o vídeo de alerta (minutos)
GI_TIMEOUT_MIN=15

# tamanho mínimo (bytes) de uma imagem válida.  de vez em quando o INPE
# publica uma imagem corrompida, sempre com menos de 100 KiB: abaixo deste
# tamanho o download é descartado e a imagem fica fora da animação
GI_MIN_IMAGE_BYTES=$((100 * 1024))

# timeout de conexão (s) de todo curl (índice remoto e imagens)
GI_CURL_CONNECT_TIMEOUT_SEC=10
# tempo máximo (s) para baixar o índice remoto.  Sem ele, um servidor que
# aceita a conexão e não responde prende a execução (e a trava) para sempre
GI_LIST_MAX_TIME_SEC=60

# tempo máximo (s) das etapas de trabalho (download, retenção, animação) de
# uma execução.  Esgotado, elas são encerradas (SIGTERM, e SIGKILL
# GI_RUN_KILL_AFTER_SEC depois) e o watchdog roda mesmo assim.  A soma tem de
# ficar abaixo do intervalo do cron (600 s).  Pode ser sobreposto pelo
# ambiente (testes)
GI_RUN_TIMEOUT_SEC="${GI_RUN_TIMEOUT_SEC:-480}"
GI_RUN_KILL_AFTER_SEC=30

# quadros por segundo da animação (GIF e MP4)
GI_ANIMATION_FPS=2

# largura (px, PAR: o yuv420p do MP4 exige) da animação publicada; a altura
# segue a proporção.  Nunca amplia: imagem mais estreita fica como está.  As
# imagens do INPE têm 2192x2320: na metade, o GIF de 10 quadros cai de ~33
# para ~9 MB e o MP4 de ~12 para ~3 MB
GI_ANIMATION_WIDTH=1096
# qualidade do MP4 (libx264 -crf): menor = melhor e maior; 23 é o padrão
GI_MP4_CRF=23

# idade máxima (min) do status (GOES1913_STATUS) para g19_check.sh considerar
# o pipeline vivo: duas rodadas do cron (20 min) e uma folga.  Pode ser
# sobreposto pelo ambiente
GI_STATUS_MAX_AGE_MIN="${GI_STATUS_MAX_AGE_MIN:-25}"

# texto, tamanho e duração (segundos) do vídeo de alerta "sem dados"
GS_ALERT_TEXT="IMAGEM GOES-19 INDISPONIVEL"
GS_ALERT_SIZE="800x600"
GI_ALERT_DURATION_SEC=10

# fonte (TTF/OTF) do texto do alerta.  Vazia: resolve_alert_font_file procura
# com o fc-match e depois em GS_ALERT_FONT_CANDIDATES.  Sem fonte explícita o
# drawtext depende do fontconfig do ffmpeg do host, e falha onde ele não
# existe.  Pode ser sobreposta pelo ambiente.  O caminho não pode ter "'"
GS_ALERT_FONT_FILE="${GS_ALERT_FONT_FILE:-}"
# caminhos comuns de fontes (separados por ":"), tentados em ordem quando o
# fc-match não acha nenhuma (Debian/Ubuntu, Fedora/RHEL, Arch)
GS_ALERT_FONT_CANDIDATES="/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf:/usr/share/fonts/dejavu-sans-fonts/DejaVuSans-Bold.ttf:/usr/share/fonts/TTF/DejaVuSans-Bold.ttf:/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf"
# cor de fundo do alerta SEM texto, publicado quando o drawtext falha mesmo
# assim (ffmpeg sem libfreetype, fonte ilegível): o painel ainda mostra algo
# claramente diferente da animação
GS_ALERT_FALLBACK_COLOR="darkred"

# < the end >--------------------------------------------------------------------------
