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
# 2026.nov  mlabru  - cls.env (CLS_ENV_FILE, padrão ~/.config/cls/cls.env)
#                     carregado antes dos padrões; cls_common.sh vem de
#                     CLS_LIB, com o symlink ao lado do script como reserva
#                   - prefixo met -> cls (cls_log, cls_check_test_env,
#                     CLS_ENV, CLS_TST_ROOT)
#
# 2026.nov  mlabru  - sai G19_METRICS (.g19_metrics.txt): ninguém o lia, e o
#                     status JSON já publica o mesmo
#                   - alerta sobre a última animação: GS_ALERT_OVERLAY_TEXT,
#                     GS_ALERT_BAND_COLOR; GI_WATCHDOG_TIMEOUT_SEC 60 -> 90
#                     (o alerta agora recodifica as imagens) e
#                     GI_RUN_TIMEOUT_SEC 420 -> 390 para caber
#                   - estado em vez de evento: GS_LAST_EVENT_FILE dá lugar a
#                     GS_WATCHDOG_START_FILE (o watchdog mede a idade da
#                     imagem mais nova) e entra GS_ANIMATION_FRAMES_FILE
#                     (imagens da animação publicada, para regerar só
#                     quando mudam)
#                   - GI_TIMEOUT_MIN 15 -> 30: um único horário perdido pelo
#                     INPE já publicava o alerta
#                   - GI_DOWNLOAD_MAX_TIME_SEC/GI_DOWNLOAD_RETRY_MAX_TIME_SEC:
#                     uma imagem lenta consumia todo o GI_RUN_TIMEOUT_SEC
#                   - GI_WATCHDOG_TIMEOUT_SEC (o ffmpeg do alerta não tinha
#                     limite) e GI_RUN_TIMEOUT_SEC 480 -> 420 para caber
#                   - GS_REMOTE_NAME_PREFIX: só nomes do produto esperado
#                   - GS_ALERT_FONT_FILE, GS_ALERT_FONT_CANDIDATES e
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
#                   - G19_LOG_ERR, exigido pelo cls_log (cls_common.sh)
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

# < ambiente da instalação >-----------------------------------------------------------

# ambiente da instalação (cls.env: CLS_LIB e sobreposições), carregado
# antes dos padrões abaixo; "set -a" exporta para os programas Python.
# Precedência: ambiente do processo > cls.env > padrões deste arquivo (ver
# cls.common/etc/cls.env.example)
CLS_ENV_FILE="${CLS_ENV_FILE:-${HOME:-}/.config/cls/cls.env}"
if [ -r "${CLS_ENV_FILE}" ]; then set -a; source "${CLS_ENV_FILE}"; set +a; fi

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
# arquivos de estado e a trava de instância (todos ocultos, começam com ".g19")
G19_STATE="${G19_BASE}/state"
# sequência numerada frame_000.jpg, frame_001.jpg, ... que o ffmpeg lê
G19_TEMP="${G19_BASE}/temp"

# logs
G19_LOGS="${G19_PATH}/logs"
# log da aplicação
G19_LOG="${G19_LOGS}/goes1913.log"
# log de erros (exigido pelo cls_log; também rotacionado)
G19_LOG_ERR="${G19_LOGS}/goes1913.err"

# < arquivos de saída e de estado >----------------------------------------------------

# nome do GIF de saída (dentro de G19_OUT)
GOES1913_GIF="goes1913.gif"
# nome do MP4 de saída (dentro de G19_OUT)
GOES1913_MP4="goes1913.mp4"
# nome do status (JSON, dentro de G19_OUT), reescrito a cada execução: é por
# ele que o painel (ou g19_check.sh) sabe se o pipeline está vivo
GOES1913_STATUS="goes1913_status.json"

# epoch (segundos) da primeira execução do pipeline neste host.  O watchdog
# mede a idade da imagem válida mais nova de G19_RAW; este arquivo só vale
# quando não há imagem nenhuma (máquina nova, ou a retenção já apagou
# todas): dá à primeira execução sem imagem a carência de GI_TIMEOUT_MIN
GS_WATCHDOG_START_FILE="${G19_STATE}/.g19_watchdog_start"
# imagens (nomes, da mais antiga para a mais nova) da animação publicada.
# só existe quando MP4 e GIF publicados são exatamente estas imagens: a
# animação é regerada quando a lista atual de G19_RAW for diferente (ver
# is_animation_outdated).  Apagado ao publicar o alerta
GS_ANIMATION_FRAMES_FILE="${G19_STATE}/.g19_animation_frames"
# "1" enquanto o vídeo de alerta estiver publicado, "0" caso contrário.  é um
# arquivo (e não uma variável) para sobreviver entre execuções do cron: o
# alerta não é recodificado a cada execução
GS_ALERT_ACTIVE_FILE="${G19_STATE}/.g19.alert_active"

# trava de instância: impede que duas execuções do cron rodem ao mesmo tempo
# (uma rodada lenta ainda em andamento quando o cron dispara a próxima).
# como tudo numa execução é sequencial, esta é a única trava necessária
G19_CRON_LOCK="${G19_STATE}/.g19.cron.lock"

# < constantes >-----------------------------------------------------------------------

# extensão das imagens (local e remota)
GS_IMG_EXT="jpg"
# prefixo do nome das imagens do produto no índice remoto: só são baixados
# os nomes <prefixo><YYYYMMDDhhmm>.<ext>.  Garante também que a ordem
# alfabética dos nomes seja a cronológica
GS_REMOTE_NAME_PREFIX="S11161213_"

# quantidade máxima de imagens mantidas em G19_RAW e usadas na animação.
# é também quantas imagens mais recentes do índice remoto são conferidas a
# cada rodada: uma imagem que falhou numa rodada é baixada na seguinte, e
# uma mais antiga que essas seria apagada pela retenção de qualquer jeito
GI_MAX_FILES=10
# idade máxima de uma imagem em G19_RAW antes de ser apagada (minutos)
GI_MAX_AGE_MIN=120
# idade máxima (min) da imagem mais nova (pelo horário de CAPTURA) antes de
# publicar o vídeo de alerta.  Inclui o atraso de publicação do INPE (~3 a
# 8 min): com o cron a cada 10 min, 30 tolera um ou dois horários perdidos
# (comum: manobra, eclipse, atraso) -- com 15, um só já publicava o alerta
GI_TIMEOUT_MIN=30

# tamanho mínimo (bytes) de uma imagem válida.  de vez em quando o INPE
# publica uma imagem corrompida, sempre com menos de 100 KiB: abaixo deste
# tamanho o download é descartado e a imagem fica fora da animação
GI_MIN_IMAGE_BYTES=$((100 * 1024))

# timeout de conexão (s) de todo curl (índice remoto e imagens)
GI_CURL_CONNECT_TIMEOUT_SEC=10
# tempo máximo (s) para baixar o índice remoto.  Sem ele, um servidor que
# aceita a conexão e não responde prende a execução (e a trava) para sempre
GI_LIST_MAX_TIME_SEC=60
# tempo máximo (s) de UMA tentativa de download de imagem (~2,7 MB) e do
# total das tentativas (--retry-max-time do curl).  Sem o total, 4
# tentativas de 120 s consumiam o GI_RUN_TIMEOUT_SEC inteiro numa imagem só
GI_DOWNLOAD_MAX_TIME_SEC=60
GI_DOWNLOAD_RETRY_MAX_TIME_SEC=90

# tempo máximo (s) das etapas de trabalho (download, retenção, animação) e
# do watchdog (o ffmpeg do alerta) de uma execução.  Esgotado, a etapa é
# encerrada (SIGTERM, e SIGKILL GI_RUN_KILL_AFTER_SEC depois) e a execução
# segue: o watchdog roda mesmo se o trabalho travou, e o status sai mesmo
# se o watchdog travou.  A soma (390 + 30 + 90 + 30 = 540) tem de ficar
# abaixo do intervalo do cron (600 s).  O watchdog precisa de folga: o
# alerta recodifica as imagens da animação (~10 s com 10 imagens).  Podem
# ser sobrepostos pelo ambiente (testes)
GI_RUN_TIMEOUT_SEC="${GI_RUN_TIMEOUT_SEC:-390}"
GI_WATCHDOG_TIMEOUT_SEC="${GI_WATCHDOG_TIMEOUT_SEC:-90}"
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

# alerta "dados parados" com imagens: a última animação, com uma faixa de
# GS_ALERT_BAND_COLOR no topo (e uma moldura da mesma cor) com o texto
# "<GS_ALERT_OVERLAY_TEXT> DD/MM hh:mm UTC" (captura da imagem mais nova).
# Quem olha o painel vê que os dados estão parados e desde quando, sem
# perder as últimas imagens.  O texto não pode ter "'" nem "%"
GS_ALERT_OVERLAY_TEXT="SEM ATUALIZACAO - ULTIMA IMAGEM"
GS_ALERT_BAND_COLOR="darkred@0.9"

# alerta "sem dados" SEM imagens em G19_RAW (a retenção apagou todas, ou
# máquina nova), ou se o alerta sobre a animação falhar: texto, tamanho e
# duração (segundos) do vídeo de fundo sólido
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
