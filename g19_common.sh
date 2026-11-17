# Centro Logístico de Simulação Meteorológica
# Copyright (c) 1995-2026, Instituto de Controle do Espaço Aéreo
#
# g19_common.sh
# funções do pipeline do GOES-19, usadas por g19_run.sh (cron).  TODA a
# lógica de negócio vive aqui; o g19_run.sh só decide a ORDEM das etapas.
# tudo roda em sequência, num único processo: a única trava é a de instância
# do g19_run.sh (G19_CRON_LOCK), que impede duas execuções simultâneas.
#
# etapas, na ordem em que acontecem:
# 1. download   -- download_new_files: baixa do INPE as imagens que faltam
# 2. retenção   -- apply_retention_policy: apaga imagens velhas/excedentes
# 3. animação   -- encode_animation_from_newest_frames: gera MP4 e GIF,
#                  quando as imagens mudaram (is_animation_outdated)
# 4. watchdog   -- check_data_staleness_and_alert: publica um vídeo de
#                  alerta se a imagem mais nova ficar velha demais
# 5. status     -- write_status_file: publica o status da execução (JSON)
#                  para o painel detectar o próprio pipeline parado
#
# sempre "source"ado (depois de g19_cfg.sh), nunca executado.  Só define
# funções: nada roda no source.
#
# 2026.nov  mlabru  CLS_LIB obrigatória (passo 2): sai o symlink cls_common.sh
#                   da raiz do repo; sem cls.env/CLS_LIB, erro explícito
#
# 2026.nov  mlabru  cls_common.sh vem de CLS_LIB (cls.env), com o symlink
#                   ao lado do script como reserva; met_log -> cls_log
#
# 2026.nov  mlabru  - alerta sobre a última animação
#                     (encode_overlay_alert_video_pair): as imagens de
#                     G19_RAW com uma faixa "SEM ATUALIZACAO - ULTIMA IMAGEM
#                     <hora>" e moldura, em vez da tela preta, que fica só
#                     como reserva (sem imagem, ou se a faixa falhar).  Os
#                     encoders da animação e do alerta compartilham
#                     encode_sequence_to_mp4/_gif (build_frame_filter); a
#                     publicação do par, publish_video_pair
#                   - saem write_animation_metrics e
#                     update_idle_minutes_in_metrics (G19_METRICS): ninguém
#                     lia o .g19_metrics.txt; o status JSON publica o mesmo
#                   - estado em vez de evento.  Antes, regerar a animação e o
#                     relógio do watchdog dependiam de "baixei algo nesta
#                     execução": um timeout no meio do download ou uma falha
#                     do ffmpeg deixavam a animação velha para sempre (e o
#                     alerta podia sair com imagens novas em G19_RAW).
#                     Agora: compute_idle_minutes mede a idade da imagem
#                     válida mais nova (find_newest_valid_frame_epoch); a
#                     animação é regerada quando a lista de imagens difere
#                     da publicada (is_animation_outdated,
#                     GS_ANIMATION_FRAMES_FILE); o status inclui
#                     animation_newest_frame_*.  Sai GS_LAST_EVENT_FILE
#                     (initialize_last_event_if_missing ->
#                     initialize_watchdog_start_if_missing)
#                   - virada do mês: nas primeiras GI_MAX_AGE_MIN do mês
#                     lista também o mês anterior (list_remote_month_urls)
#                   - list_remote_files só aceita <GS_REMOTE_NAME_PREFIX>
#                     <YYYYMMDDhhmm>.<ext>
#                   - download_one_file com tempo total limitado
#                     (GI_DOWNLOAD_RETRY_MAX_TIME_SEC)
#                   - write_file_atomically com temporário oculto (.tmp_*),
#                     limpo por remove_stale_temporary_files (inclusive em
#                     G19_STATE)
#                   - ffmpeg sempre com -nostdin: rodado de um terminal sob o
#                     timeout (grupo de processos em segundo plano), lia o
#                     tty, parava com SIGTTIN e a animação esgotava o tempo
#                   - alerta com fonte explícita (resolve_alert_font_file,
#                     build_alert_text_filter): o drawtext sem fontfile
#                     dependia do fontconfig do ffmpeg do host.  Se o
#                     drawtext falhar mesmo assim, publica o alerta sem
#                     texto (GS_ALERT_FALLBACK_COLOR) em vez de nenhum;
#                     MP4 + GIF gerados por encode_alert_video_pair
#                   - is_image_invalid: além do tamanho, exige JPEG completo
#                     (marcadores FF D8 no início e FF D9 no fim;
#                     is_jpeg_complete) -- pega download/imagem truncados
#                   - frames da animação por link simbólico em vez de cópia
#                     (link_frames_to_numbered_sequence, antes
#                     copy_frames_...; GI_LINKED_FRAME_COUNT, antes
#                     GI_COPIED_...), com falha tratada explicitamente (roda
#                     sob "if !", sem "set -e"); palette.png apagada depois
#                     do GIF
#                   - last_update= das métricas em UTC ISO 8601 (era a
#                     data local, no locale do sistema)
#                   - initialize_last_event_if_missing: a primeira execução
#                     não publica mais o alerta na hora
#                   - etapa 5, status: write_status_file publica
#                     GOES1913_STATUS (JSON) a cada execução, para o painel
#                     detectar o próprio pipeline parado
#                   - animação reduzida a GI_ANIMATION_WIDTH
#                     (build_scale_filter) e MP4 com -crf GI_MP4_CRF; o
#                     "scale=iw:-1" do GIF não reduzia nada
#                   - corrigido: o mês do diretório remoto era o da hora
#                     local; agora é o de UTC, como os nomes das imagens
#                   - timeouts no curl do índice remoto (um servidor mudo
#                     prendia a execução e a trava para sempre)
#                   - remove_stale_temporary_files: limpa os ".tmp_*" de
#                     uma execução interrompida
#                   - o alerta "sem dados" também substitui o GIF (antes só
#                     o MP4: o GIF seguia mostrando a animação velha)
#                   - corrigido: o watchdog zerava o flag do alerta ao ver
#                     dados recentes, mesmo com a animação falhando (o
#                     alerta seguia publicado com o flag em 0).  Agora só a
#                     animação o zera, ao publicar MP4 ou GIF
#                     (mark_alert_inactive)
#                   - imagens corrompidas (menores que GI_MIN_IMAGE_BYTES)
#                     são descartadas no download e ignoradas pela
#                     animação (is_image_too_small)
#
# 2026.out  mlabru  - só cron (como o 23.blitz; o daemon foi para .bkp/):
#                     saem os locks de G19_RAW e de G19_METRICS, que só
#                     protegiam os jobs paralelos do daemon
#                   - refatoração para legibilidade: download, retenção,
#                     encoder, métricas e watchdog (antes copiados quase
#                     linha a linha no daemon e no cron) vieram para cá,
#                     divididos em funções de uma responsabilidade só
#                   - nomes descritivos: get_state -> read_state_file_or_zero,
#                     safe_write -> write_file_atomically, remote_path ->
#                     build_remote_month_url, touch_from_filename ->
#                     set_mtime_from_filename_timestamp
#                   - log() por cima do cls_log (cls_common.sh): UTC,
#                     rotação e nível [error] (era [erro])
#
# 2025.nov  mlabru  initial version (Linux/Bash)
#
# depends on: bash, coreutils, curl, ffmpeg, cls_common.sh e as
#             variáveis de g19_cfg.sh
# shellcheck shell=bash

# check_log_size e cls_log (cls_common.sh, compartilhado pelos projetos cls)
# CLS_LIB (cls.env) é obrigatória: sem ela não há cls_common.sh -- falha
# aqui, com a causa, em vez de num "command not found" mais adiante
if [ ! -r "${CLS_LIB:-}/cls_common.sh" ]; then
    echo "[error]: CLS_LIB='${CLS_LIB:-}' sem cls_common.sh; defina-a no cls.env (${CLS_ENV_FILE:-~/.config/cls/cls.env})" >&2
    exit 1
fi
source "${CLS_LIB}/cls_common.sh"

# quantidade de imagens novas baixadas na última chamada de download_new_files.
# é global porque a função também escreve log, então não dá para "devolver"
# o número pelo stdout com $(download_new_files)
declare -gi GI_NEW_FILE_COUNT=0

# quantidade de frames ligados na última chamada de
# link_frames_to_numbered_sequence (mesmo motivo de GI_NEW_FILE_COUNT)
declare -gi GI_LINKED_FRAME_COUNT=0

# ═════════════════════════════════════════════════════════════════════════════════════
# utilitários gerais
# ═════════════════════════════════════════════════════════════════════════════════════

# -------------------------------------------------------------------------------------
# logger com timestamp UTC e rotação (cls_log): grava em G19_LOG, ecoando em
# stderr -- o nível ([info]/[warn]/[error]) vem no início da mensagem
#
# uso: log "[info]: mensagem"
#
log()
{
    cls_log "${G19_LOG}" "${G19_LOG_ERR}" "$@"

} # log

# -------------------------------------------------------------------------------------
# cria todos os diretórios da aplicação.  Tem de ser a primeira ação do main:
# log() escreve em G19_LOGS e a trava de instância fica em G19_STATE
#
# uso: ensure_directories
#
ensure_directories()
{
    mkdir -p "${G19_LOGS}" "${G19_OUT}" "${G19_RAW}" "${G19_STATE}" "${G19_TEMP}"

} # ensure_directories

# -------------------------------------------------------------------------------------
# lê o conteúdo de um arquivo de estado de uma linha só
#
# uso: read_state_file_or_zero <arquivo>
# retorno: imprime o conteúdo do arquivo, ou "0" se ele não existir
#
read_state_file_or_zero()
{
    # parameters
    local ls_state_file="$1"

    if [[ ! -f "${ls_state_file}" ]]; then
        echo 0
        return 0
    fi

    cat "${ls_state_file}"

} # read_state_file_or_zero

# -------------------------------------------------------------------------------------
# grava um conteúdo num arquivo de forma atômica: escreve num temporário
# oculto (".tmp_<nome>.<pid>") ao lado e renomeia (mv no mesmo filesystem é
# atômico).  Quem lê o arquivo vê sempre o conteúdo antigo inteiro ou o
# novo inteiro, nunca pela metade, e quem lista o diretório (o painel) não
# vê o temporário
#
# uso: write_file_atomically <arquivo> <conteúdo>
#
write_file_atomically()
{
    # parameters
    local ls_target_file="$1"
    local ls_content="$2"

    local ls_directory="."
    if [[ "${ls_target_file}" == */* ]]; then
        ls_directory="${ls_target_file%/*}"
    fi

    local ls_temporary_file="${ls_directory}/.tmp_${ls_target_file##*/}.$$"

    printf '%s\n' "${ls_content}" > "${ls_temporary_file}"
    mv "${ls_temporary_file}" "${ls_target_file}"

} # write_file_atomically

# -------------------------------------------------------------------------------------
# monta o caminho de um arquivo temporário em G19_OUT para o ffmpeg escrever
# antes do "mv" que publica o resultado.  O PID ($$) entra no nome para
# nunca reaproveitar o temporário de uma execução anterior que tenha sido
# interrompida.  A extensão é obrigatória: é por ela que o ffmpeg escolhe o
# formato.
#
# uso: build_temporary_output_path <rótulo> <extensão>
# retorno: imprime o caminho (o arquivo não é criado)
#
build_temporary_output_path()
{
    # parameters
    local ls_label="$1"
    local ls_extension="$2"

    echo "${G19_OUT}/.tmp_${ls_label}.$$.${ls_extension}"

} # build_temporary_output_path

# -------------------------------------------------------------------------------------
# apaga os temporários ocultos (".tmp_*") de G19_RAW, G19_OUT e G19_STATE
# deixados por uma execução interrompida (timeout, kill).  Os de G19_RAW
# nunca são apagados pela retenção (que os ignora), e os outros levam o PID
# no nome: sem esta limpeza, ficariam para sempre.  Só é seguro com a trava
# de instância obtida: nenhuma outra execução pode estar escrevendo neles
#
# uso: remove_stale_temporary_files
#
remove_stale_temporary_files()
{
    find "${G19_RAW}" "${G19_OUT}" "${G19_STATE}" -maxdepth 1 -type f -name '.tmp_*' -delete

} # remove_stale_temporary_files

# ═════════════════════════════════════════════════════════════════════════════════════
# timestamp no nome do arquivo -> data de modificação (mtime)
# ═════════════════════════════════════════════════════════════════════════════════════

# -------------------------------------------------------------------------------------
# extrai o timestamp YYYYMMDDhhmm (UTC) do nome de uma imagem do INPE: é o
# trecho depois do último "_", sem a extensão.
# exemplo: /x/S11161213_202604061750.jpg -> 202604061750
#
# uso: extract_timestamp_from_filename <arquivo>
# retorno: imprime o timestamp e retorna 0; retorna 1 se não forem
#          exatamente 12 dígitos
#
extract_timestamp_from_filename()
{
    # parameters
    local ls_file_path="$1"

    # "S11161213_202604061750.jpg" (sem diretório)
    local ls_file_name="${ls_file_path##*/}"
    # "S11161213_202604061750" (sem extensão)
    local ls_name_without_extension="${ls_file_name%.*}"
    # "202604061750" (depois do último "_")
    local ls_timestamp="${ls_name_without_extension##*_}"

    if [[ ! "${ls_timestamp}" =~ ^[0-9]{12}$ ]]; then
        return 1
    fi

    echo "${ls_timestamp}"

} # extract_timestamp_from_filename

# -------------------------------------------------------------------------------------
# reescreve um timestamp YYYYMMDDhhmm (UTC) num formato que o "date -d"
# entende: "202604061750" -> "2026-04-06 17:50 UTC"
#
# uso: build_readable_utc_date <YYYYMMDDhhmm>
# retorno: imprime a data
#
build_readable_utc_date()
{
    # parameters
    local ls_timestamp="$1"

    echo "${ls_timestamp:0:4}-${ls_timestamp:4:2}-${ls_timestamp:6:2} ${ls_timestamp:8:2}:${ls_timestamp:10:2} UTC"

} # build_readable_utc_date

# -------------------------------------------------------------------------------------
# converte um timestamp YYYYMMDDhhmm em UTC para o formato do "touch -t"
# (YYYYMMDDhhmm.ss) no fuso horário LOCAL, que é o que o touch espera.  O
# "date -d" também rejeita datas impossíveis (mês 13, 30 de fevereiro...)
#
# uso: convert_utc_timestamp_to_touch_format <YYYYMMDDhhmm>
# retorno: imprime a data no formato do touch e retorna 0; retorna 1 se a
#          data for inválida
#
convert_utc_timestamp_to_touch_format()
{
    # parameters
    local ls_timestamp="$1"

    date -d "$(build_readable_utc_date "${ls_timestamp}")" +"%Y%m%d%H%M.%S" 2>/dev/null

} # convert_utc_timestamp_to_touch_format

# -------------------------------------------------------------------------------------
# converte um timestamp YYYYMMDDhhmm em UTC para epoch (segundos)
#
# uso: convert_utc_timestamp_to_epoch <YYYYMMDDhhmm>
# retorno: imprime o epoch e retorna 0; retorna 1 se a data for inválida
#
convert_utc_timestamp_to_epoch()
{
    # parameters
    local ls_timestamp="$1"

    date -d "$(build_readable_utc_date "${ls_timestamp}")" +%s 2>/dev/null

} # convert_utc_timestamp_to_epoch

# -------------------------------------------------------------------------------------
# ajusta a data de modificação (mtime) de uma imagem para o horário de
# captura gravado no nome dela.  Assim, ordenar as imagens por mtime é o
# mesmo que ordená-las por horário de captura -- e é isso que a retenção e o
# encoder fazem.
#
# uso: set_mtime_from_filename_timestamp <arquivo>
# retorno: 0 se ajustou, 1 se o nome não tem um timestamp válido
#
set_mtime_from_filename_timestamp()
{
    # parameters
    local ls_file_path="$1"

    local ls_timestamp
    if ! ls_timestamp=$(extract_timestamp_from_filename "${ls_file_path}"); then
        log "[error]: nome sem timestamp YYYYMMDDhhmm válido: '${ls_file_path}'"
        return 1
    fi

    local ls_touch_date
    if ! ls_touch_date=$(convert_utc_timestamp_to_touch_format "${ls_timestamp}"); then
        log "[error]: timestamp com data impossível ('${ls_timestamp}') em '${ls_file_path}'"
        return 1
    fi

    touch -t "${ls_touch_date}" "${ls_file_path}"

} # set_mtime_from_filename_timestamp

# ═════════════════════════════════════════════════════════════════════════════════════
# etapa 1: download
# ═════════════════════════════════════════════════════════════════════════════════════

# -------------------------------------------------------------------------------------
# monta a URL do diretório remoto do mês corrente.  O INPE separa as imagens
# em <ano>/<mês>/; por isso a URL é recalculada a cada chamada, e não fixada
# como constante em g19_cfg.sh.  O mês é o de UTC, como os nomes das
# imagens: em hora local (-03), das 21:00 às 23:59 do último dia do mês o
# diretório listado seria o do mês anterior, sem nenhuma imagem nova
#
# uso: build_remote_month_url [epoch]
# retorno: imprime a URL do mês do epoch (padrão: agora), terminada em "/"
#
build_remote_month_url()
{
    # parameters
    local li_epoch="${1:-}"

    if [[ -z "${li_epoch}" ]]; then
        echo "${REMOTE_URL}/$(date -u +%Y/%m)/"
        return 0
    fi

    echo "${REMOTE_URL}/$(date -u -d "@${li_epoch}" +%Y/%m)/"

} # build_remote_month_url

# -------------------------------------------------------------------------------------
# lista as URLs dos diretórios remotos a conferir.  Normalmente só o do mês
# corrente; nas primeiras GI_MAX_AGE_MIN do mês, também o do mês anterior
# (antes): as últimas imagens do mês anterior, publicadas depois da virada,
# só estão lá.  Mais tarde que isso, a retenção as apagaria de qualquer jeito
#
# uso: list_remote_month_urls [epoch]
# retorno: imprime uma URL por linha (a do mês anterior primeiro)
#
list_remote_month_urls()
{
    # parameters
    local li_now_epoch="${1:-$(date +%s)}"

    # 00:00 UTC do dia 1 do mês corrente
    local li_month_start_epoch
    li_month_start_epoch="$(date -u -d "$(date -u -d "@${li_now_epoch}" +%Y-%m-01) 00:00 UTC" +%s)"

    if (( li_now_epoch - li_month_start_epoch < GI_MAX_AGE_MIN * 60 )); then
        # um segundo antes da virada: o último instante do mês anterior
        build_remote_month_url "$(( li_month_start_epoch - 1 ))"
    fi

    build_remote_month_url "${li_now_epoch}"

} # list_remote_month_urls

# -------------------------------------------------------------------------------------
# lista os nomes das imagens publicadas num diretório remoto, lendo os links
# href="....jpg" do índice HTML gerado pelo servidor do INPE.  Só passam os
# nomes do produto esperado (<GS_REMOTE_NAME_PREFIX><YYYYMMDDhhmm>.<ext>):
# lixo no índice, subdiretórios e caminhos absolutos ficam de fora
#
# uso: list_remote_files <url do diretório>
# retorno: imprime um nome por linha, em ordem alfabética (que, como todos
#          têm o mesmo prefixo, é também a ordem cronológica)
#
list_remote_files()
{
    # parameters
    local ls_directory_url="$1"

    # 1. baixa o índice HTML
    # 2. extrai os atributos href="<algo>.jpg"
    # 3. fica só com o valor entre aspas
    # 4. só os nomes do produto (sem "/", prefixo e timestamp certos)
    # os timeouts impedem que um servidor mudo prenda a execução
    curl -fsSL --connect-timeout "${GI_CURL_CONNECT_TIMEOUT_SEC}" \
               --max-time "${GI_LIST_MAX_TIME_SEC}" \
               "${ls_directory_url}" \
    | grep -oE 'href="[^"]+\.'"${GS_IMG_EXT}"'"' \
    | cut -d'"' -f2 \
    | grep -E "^${GS_REMOTE_NAME_PREFIX}[0-9]{12}\.${GS_IMG_EXT}\$" \
    | sort

} # list_remote_files

# -------------------------------------------------------------------------------------
# o INPE às vezes publica uma imagem corrompida, que vem sempre com menos de
# 100 KiB.  Uma imagem menor que GI_MIN_IMAGE_BYTES é tratada como corrompida
#
# uso: is_image_too_small <caminho da imagem>
# retorno: 0 se a imagem é menor que o mínimo (corrompida), 1 caso contrário
#
is_image_too_small()
{
    # parameters
    local ls_image_path="$1"

    local li_size
    li_size="$(stat -c %s "${ls_image_path}" 2>/dev/null)" || return 0

    (( li_size < GI_MIN_IMAGE_BYTES ))

} # is_image_too_small

# -------------------------------------------------------------------------------------
# imprime os <n> bytes do início ("head") ou do fim ("tail") de um arquivo,
# em hexadecimal minúsculo e sem espaços (ex.: "ffd8")
#
# uso: read_hex_bytes <head|tail> <n> <arquivo>
# retorno: imprime os bytes (vazio se o arquivo não existe)
#
read_hex_bytes()
{
    # parameters
    local ls_side="$1"
    local li_count="$2"
    local ls_file_path="$3"

    "${ls_side}" -c "${li_count}" "${ls_file_path}" 2>/dev/null | od -An -tx1 | tr -d ' \n'

} # read_hex_bytes

# -------------------------------------------------------------------------------------
# um JPEG completo começa com o marcador SOI (FF D8) e termina com o EOI
# (FF D9).  Um download truncado ou uma imagem cortada pelo INPE perde o
# EOI -- mesmo que ainda tenha mais que GI_MIN_IMAGE_BYTES
#
# uso: is_jpeg_complete <caminho da imagem>
# retorno: 0 se tem os dois marcadores, 1 caso contrário
#
is_jpeg_complete()
{
    # parameters
    local ls_image_path="$1"

    [[ "$(read_hex_bytes head 2 "${ls_image_path}")" == "ffd8" ]] && \
    [[ "$(read_hex_bytes tail 2 "${ls_image_path}")" == "ffd9" ]]

} # is_jpeg_complete

# -------------------------------------------------------------------------------------
# uma imagem é inválida (corrompida) se for pequena demais (ver
# is_image_too_small) ou não for um JPEG completo (ver is_jpeg_complete).
# É o critério usado no download e na escolha dos frames da animação
#
# uso: is_image_invalid <caminho da imagem>
# retorno: 0 se a imagem é inválida, 1 se é válida
#
is_image_invalid()
{
    # parameters
    local ls_image_path="$1"

    if is_image_too_small "${ls_image_path}"; then
        return 0
    fi

    ! is_jpeg_complete "${ls_image_path}"

} # is_image_invalid

# -------------------------------------------------------------------------------------
# baixa uma imagem para G19_RAW.  O download vai primeiro para um arquivo
# oculto ".tmp_<nome>" na MESMA pasta e só depois é renomeado: o rename é
# atômico, então nenhum leitor (o encoder, uma cópia manual) enxerga uma
# imagem pela metade, e um download interrompido não deixa lixo com nome
# de imagem válida.  Uma imagem corrompida (ver is_image_invalid) é
# descartada: como não fica em G19_RAW, é baixada de novo na rodada
# seguinte, caso o INPE a republique íntegra
#
# uso: download_one_file <url do diretório> <nome do arquivo>
# retorno: 0 se baixou, 1 se o download falhou
#
download_one_file()
{
    # parameters
    local ls_directory_url="$1"
    local ls_file_name="$2"

    local ls_temporary_path="${G19_RAW}/.tmp_${ls_file_name}"
    local ls_final_path="${G19_RAW}/${ls_file_name}"

    log "[info]: baixando: ${ls_file_name}"

    # --max-time limita cada tentativa; --retry-max-time, o início de novas
    # tentativas: uma imagem nunca leva mais que a soma dos dois
    if ! curl --fail --silent --show-error \
              --retry 3 --retry-delay 5 \
              --retry-max-time "${GI_DOWNLOAD_RETRY_MAX_TIME_SEC}" \
              --connect-timeout "${GI_CURL_CONNECT_TIMEOUT_SEC}" \
              --max-time "${GI_DOWNLOAD_MAX_TIME_SEC}" \
              "${ls_directory_url}${ls_file_name}" -o "${ls_temporary_path}"; then
        log "[error]: falha no download de ${ls_file_name}"
        rm -f "${ls_temporary_path}"
        return 1
    fi

    if is_image_invalid "${ls_temporary_path}"; then
        log "[warn]: ${ls_file_name} corrompida (menor que ${GI_MIN_IMAGE_BYTES} bytes ou JPEG incompleto), descartada"
        rm -f "${ls_temporary_path}"
        return 1
    fi

    # sem um mtime correto a imagem ainda serve, só fica fora de ordem: avisa
    # e segue em frente em vez de perder o download
    if ! set_mtime_from_filename_timestamp "${ls_temporary_path}"; then
        log "[warn]: ${ls_file_name} mantida com o mtime do download"
    fi

    mv "${ls_temporary_path}" "${ls_final_path}"

} # download_one_file

# -------------------------------------------------------------------------------------
# lista "<url do diretório> <nome>" das GI_MAX_FILES imagens mais recentes
# dos diretórios remotos a conferir (ver list_remote_month_urls)
#
# uso: list_newest_remote_entries
# retorno: imprime uma entrada por linha, da mais antiga para a mais nova
#
list_newest_remote_entries()
{
    local ls_directory_url ls_file_name

    # as URLs não têm espaço; o nome (o 2o campo) define a ordem
    while IFS= read -r ls_directory_url; do
        while IFS= read -r ls_file_name; do
            printf '%s %s\n' "${ls_directory_url}" "${ls_file_name}"
        done < <(list_remote_files "${ls_directory_url}")
    done < <(list_remote_month_urls) \
    | sort -t' ' -k2,2 \
    | tail -n "${GI_MAX_FILES}"

} # list_newest_remote_entries

# -------------------------------------------------------------------------------------
# confere as GI_MAX_FILES imagens mais recentes do índice remoto e baixa as
# que ainda não existem em G19_RAW.  Cada imagem baixada é publicada em
# G19_RAW na hora (ver download_one_file): se a execução for interrompida no
# meio, o que já chegou fica, e a animação da próxima execução o inclui
# (ver is_animation_outdated) -- nada aqui depende de a função terminar.
#
# uso: download_new_files
# retorno: 0 sempre (falhas individuais vão para o log); a quantidade de
#          imagens baixadas fica na global GI_NEW_FILE_COUNT (só para o log)
#
download_new_files()
{
    GI_NEW_FILE_COUNT=0

    log "[info]: verificando novos arquivos em $(list_remote_month_urls | tr '\n' ' ')..."

    # o diretório pode ter sido apagado à mão com o processo rodando
    mkdir -p "${G19_RAW}"

    # calculada uma vez só: a listagem e os downloads usam os mesmos
    # diretórios mesmo se a virada do mês acontecer no meio da rodada
    local larr_remote_entries=()
    mapfile -t larr_remote_entries < <(list_newest_remote_entries)

    if (( ${#larr_remote_entries[@]} == 0 )); then
        log "[warn]: nenhuma imagem encontrada no índice remoto (servidor fora do ar?)"
        return 0
    fi

    local ls_entry ls_directory_url ls_file_name
    for ls_entry in "${larr_remote_entries[@]}"; do
        ls_directory_url="${ls_entry%% *}"
        ls_file_name="${ls_entry#* }"

        # já baixada em uma rodada anterior ?
        if [[ -f "${G19_RAW}/${ls_file_name}" ]]; then
            continue
        fi

        if download_one_file "${ls_directory_url}" "${ls_file_name}"; then
            GI_NEW_FILE_COUNT+=1
        fi
    done

    log "[info]: ${GI_NEW_FILE_COUNT} imagem(ns) nova(s) baixada(s)."

} # download_new_files

# ═════════════════════════════════════════════════════════════════════════════════════
# etapa 2: retenção
# ═════════════════════════════════════════════════════════════════════════════════════

# -------------------------------------------------------------------------------------
# lista as imagens de G19_RAW da mais nova para a mais antiga (por mtime).
# o filtro "! -name '.tmp_*'" ignora downloads ainda em andamento (ver
# download_one_file): eles também terminam em ".jpg"
#
# uso: list_local_frames_newest_first
# retorno: imprime um caminho por linha
#
list_local_frames_newest_first()
{
    # "%T@ %p" = "<mtime em segundos> <caminho>"; ordena pelo mtime e
    # depois descarta essa primeira coluna
    find "${G19_RAW}" -type f -name "*.${GS_IMG_EXT}" ! -name '.tmp_*' -printf "%T@ %p\n" \
    | sort -nr \
    | cut -d' ' -f2-

} # list_local_frames_newest_first

# -------------------------------------------------------------------------------------
# apaga de G19_RAW as imagens com mais de GI_MAX_AGE_MIN minutos
#
# uso: delete_frames_older_than_max_age
#
delete_frames_older_than_max_age()
{
    log "[info]: aplicando retenção por tempo (${GI_MAX_AGE_MIN} min)..."

    find "${G19_RAW}" -type f -name "*.${GS_IMG_EXT}" ! -name '.tmp_*' \
         -mmin +"${GI_MAX_AGE_MIN}" -delete

} # delete_frames_older_than_max_age

# -------------------------------------------------------------------------------------
# mantém em G19_RAW só as GI_MAX_FILES imagens mais recentes; apaga o resto
#
# uso: delete_frames_beyond_max_count
#
delete_frames_beyond_max_count()
{
    log "[info]: aplicando retenção por quantidade (max ${GI_MAX_FILES})..."

    local larr_frames_newest_first=()
    mapfile -t larr_frames_newest_first < <(list_local_frames_newest_first)

    if (( ${#larr_frames_newest_first[@]} <= GI_MAX_FILES )); then
        return 0
    fi

    # tudo a partir da posição GI_MAX_FILES (contando de 0) é excedente
    local ls_frame_path
    for ls_frame_path in "${larr_frames_newest_first[@]:GI_MAX_FILES}"; do
        log "[warn]: removendo (excesso): ${ls_frame_path}"
        rm -f "${ls_frame_path}"
    done

} # delete_frames_beyond_max_count

# -------------------------------------------------------------------------------------
# aplica as duas regras de retenção em G19_RAW: primeiro por idade, depois
# por quantidade
#
# uso: apply_retention_policy
#
apply_retention_policy()
{
    delete_frames_older_than_max_age
    delete_frames_beyond_max_count

} # apply_retention_policy

# ═════════════════════════════════════════════════════════════════════════════════════
# etapa 3: animação (MP4 + GIF)
# ═════════════════════════════════════════════════════════════════════════════════════

# -------------------------------------------------------------------------------------
# lista as GI_MAX_FILES imagens mais recentes de G19_RAW, da mais ANTIGA para
# a mais nova (a ordem em que aparecem na animação).  Imagens corrompidas
# (ver is_image_invalid) ficam de fora
#
# uso: list_frames_for_animation
# retorno: imprime um caminho por linha
#
list_frames_for_animation()
{
    local ls_frame_path
    local larr_valid_frames=()

    # as N mais novas válidas...
    while IFS= read -r ls_frame_path; do
        if is_image_invalid "${ls_frame_path}"; then
            log "[warn]: ignorando imagem corrompida: ${ls_frame_path}"
            continue
        fi

        larr_valid_frames+=("${ls_frame_path}")
        (( ${#larr_valid_frames[@]} < GI_MAX_FILES )) || break
    done < <(list_local_frames_newest_first)

    (( ${#larr_valid_frames[@]} > 0 )) || return 0

    # ...depois invertidas (tac) para a ordem cronológica
    printf '%s\n' "${larr_valid_frames[@]}" | tac

} # list_frames_for_animation

# -------------------------------------------------------------------------------------
# imprime os nomes (sem diretório) dos caminhos recebidos na entrada, um por
# linha, na mesma ordem.  É a forma gravada em GS_ANIMATION_FRAMES_FILE
#
# uso: list_frames_for_animation | strip_directories
#
strip_directories()
{
    local ls_path
    while IFS= read -r ls_path; do
        echo "${ls_path##*/}"
    done

} # strip_directories

# -------------------------------------------------------------------------------------
# a animação publicada está desatualizada?  Compara a lista atual de imagens
# da animação (list_frames_for_animation) com a gravada em
# GS_ANIMATION_FRAMES_FILE quando MP4 e GIF foram publicados.  Converge
# sozinho: um encode que falhou, uma execução interrompida no meio do
# download ou o alerta (que apaga o arquivo) fazem a próxima execução
# regerar, haja imagem nova ou não
#
# uso: is_animation_outdated
# retorno: 0 se há imagens e a lista difere da publicada; 1 se está em dia
#          ou se não há imagem nenhuma (não há o que gerar)
#
is_animation_outdated()
{
    local ls_current_frames
    ls_current_frames="$(list_frames_for_animation | strip_directories)"

    if [[ -z "${ls_current_frames}" ]]; then
        return 1
    fi

    [[ "${ls_current_frames}" != "$(cat "${GS_ANIMATION_FRAMES_FILE}" 2>/dev/null || true)" ]]

} # is_animation_outdated

# -------------------------------------------------------------------------------------
# cria em G19_TEMP links simbólicos frame_000.jpg, frame_001.jpg, ... para
# as imagens recebidas -- o ffmpeg lê uma sequência numerada com o padrão
# "frame_%03d.jpg".  Link e não cópia: copiar ~2,7 MB por imagem a cada
# encode não serve para nada (tudo é sequencial: a retenção não apaga uma
# imagem durante o encode).  Os frames da animação anterior são apagados
# antes.  Uma falha é tratada aqui mesmo, sem contar com o "set -e": esta
# função roda dentro de um "if !" (onde o bash o desliga), e um link
# faltando no meio cortaria a sequência do ffmpeg sem aviso nenhum
#
# uso: link_frames_to_numbered_sequence <imagem> [imagem...]
# retorno: 0 se ligou todas as que existiam, 1 se algum link falhou; a
#          quantidade ligada fica na global GI_LINKED_FRAME_COUNT
#
link_frames_to_numbered_sequence()
{
    GI_LINKED_FRAME_COUNT=0

    rm -f "${G19_TEMP}"/*."${GS_IMG_EXT}"

    local ls_frame_path ls_frame_number
    for ls_frame_path in "$@"; do
        # a imagem pode ter sido apagada (à mão) depois da listagem
        if [[ ! -f "${ls_frame_path}" ]]; then
            continue
        fi

        # 0 -> "000", 1 -> "001", ...
        printf -v ls_frame_number "%03d" "${GI_LINKED_FRAME_COUNT}"

        if ! ln -sf "${ls_frame_path}" "${G19_TEMP}/frame_${ls_frame_number}.${GS_IMG_EXT}"; then
            log "[error]: falha ao ligar ${ls_frame_path} em ${G19_TEMP}"
            return 1
        fi

        GI_LINKED_FRAME_COUNT+=1
    done

} # link_frames_to_numbered_sequence

# -------------------------------------------------------------------------------------
# monta o filtro do ffmpeg que reduz os quadros a GI_ANIMATION_WIDTH de
# largura, sem nunca ampliar (min com a largura original).  h=-2: altura
# proporcional, arredondada para par (exigido pelo yuv420p do MP4)
#
# uso: build_scale_filter
# retorno: imprime o filtro
#
build_scale_filter()
{
    echo "scale=w='min(${GI_ANIMATION_WIDTH},iw)':h=-2:flags=lanczos"

} # build_scale_filter

# -------------------------------------------------------------------------------------
# monta o filtro de vídeo dos quadros: a redução (build_scale_filter) e,
# se houver, um filtro aplicado depois dela (ex.: a faixa do alerta, ver
# build_alert_overlay_filter)
#
# uso: build_frame_filter [filtro extra]
# retorno: imprime o filtro
#
build_frame_filter()
{
    # parameters
    local ls_extra_filter="${1:-}"

    echo "$(build_scale_filter)${ls_extra_filter:+,${ls_extra_filter}}"

} # build_frame_filter

# -------------------------------------------------------------------------------------
# gera um MP4 a partir da sequência numerada de G19_TEMP (ver
# link_frames_to_numbered_sequence).  Não publica: quem chama escreve num
# temporário (build_temporary_output_path) e decide o "mv"
#
# uso: encode_sequence_to_mp4 <arquivo de saída> [filtro extra]
# retorno: 0 se gerou; 1 se o ffmpeg falhou (a saída é apagada)
#
encode_sequence_to_mp4()
{
    # parameters
    local ls_output_path="$1"
    local ls_extra_filter="${2:-}"

    # filtro: reduz a GI_ANIMATION_WIDTH (+ o extra, ver build_frame_filter)
    # libx264 + yuv420p: compatível com qualquer navegador
    # -crf: qualidade (GI_MP4_CRF)
    # +faststart: o vídeo começa a tocar antes de baixar inteiro
    # -vsync cfr: taxa de quadros constante
    # -nostdin: o ffmpeg lê o teclado ("q" encerra); sob o timeout, rodado de
    # um terminal, isso o para com SIGTTIN até esgotar o tempo.  Vale para
    # todas as chamadas ao ffmpeg deste arquivo
    if ! ffmpeg -nostdin -y -loglevel error \
                -framerate "${GI_ANIMATION_FPS}" \
                -i "${G19_TEMP}/frame_%03d.${GS_IMG_EXT}" \
                -vf "$(build_frame_filter "${ls_extra_filter}")" \
                -c:v libx264 \
                -crf "${GI_MP4_CRF}" \
                -pix_fmt yuv420p \
                -movflags +faststart \
                -vsync cfr \
                "${ls_output_path}"; then
        log "[error]: ffmpeg falhou na geração do MP4"
        rm -f "${ls_output_path}"
        return 1
    fi

} # encode_sequence_to_mp4

# -------------------------------------------------------------------------------------
# gera um GIF a partir da sequência numerada de G19_TEMP.  São duas chamadas
# ao ffmpeg: a 1a calcula uma paleta de 256 cores sob medida para estes
# frames (palette.png) e a 2a converte usando essa paleta -- fica bem mais
# nítido do que a paleta genérica.  Não publica (ver encode_sequence_to_mp4)
#
# uso: encode_sequence_to_gif <arquivo de saída> [filtro extra]
# retorno: 0 se gerou; 1 se o ffmpeg falhou (a saída é apagada)
#
encode_sequence_to_gif()
{
    # parameters
    local ls_output_path="$1"
    local ls_extra_filter="${2:-}"

    local ls_palette_path="${G19_TEMP}/palette.png"
    local ls_frame_filter
    ls_frame_filter="$(build_frame_filter "${ls_extra_filter}")"

    # a paleta é calculada sobre os quadros JÁ filtrados, como serão usados
    if ! ffmpeg -nostdin -y -loglevel error \
                -framerate "${GI_ANIMATION_FPS}" \
                -i "${G19_TEMP}/frame_%03d.${GS_IMG_EXT}" \
                -vf "${ls_frame_filter},palettegen" \
                "${ls_palette_path}"; then
        log "[error]: ffmpeg falhou na geração da paleta do GIF"
        rm -f "${ls_output_path}" "${ls_palette_path}"
        return 1
    fi

    if ! ffmpeg -nostdin -y -loglevel error \
                -framerate "${GI_ANIMATION_FPS}" \
                -i "${G19_TEMP}/frame_%03d.${GS_IMG_EXT}" \
                -i "${ls_palette_path}" \
                -filter_complex "${ls_frame_filter}[x];[x][1:v]paletteuse" \
                "${ls_output_path}"; then
        log "[error]: ffmpeg falhou na geração do GIF"
        rm -f "${ls_output_path}" "${ls_palette_path}"
        return 1
    fi

    # a paleta só serve para este GIF
    rm -f "${ls_palette_path}"

} # encode_sequence_to_gif

# -------------------------------------------------------------------------------------
# gera o MP4 da animação e o publica em G19_OUT.  O ffmpeg escreve num
# temporário e só o "mv" final substitui o MP4 publicado: o painel nunca lê
# um vídeo pela metade, e um erro não apaga o anterior
#
# uso: encode_mp4_from_sequence
# retorno: 0 se publicou, 1 se o ffmpeg falhou
#
encode_mp4_from_sequence()
{
    local ls_temporary_mp4
    ls_temporary_mp4="$(build_temporary_output_path animation mp4)"

    encode_sequence_to_mp4 "${ls_temporary_mp4}" || return 1

    mv "${ls_temporary_mp4}" "${G19_OUT}/${GOES1913_MP4}"

} # encode_mp4_from_sequence

# -------------------------------------------------------------------------------------
# gera o GIF da animação e o publica em G19_OUT (temporário + mv, como o MP4)
#
# uso: encode_gif_from_sequence
# retorno: 0 se publicou, 1 se o ffmpeg falhou
#
encode_gif_from_sequence()
{
    local ls_temporary_gif
    ls_temporary_gif="$(build_temporary_output_path animation gif)"

    encode_sequence_to_gif "${ls_temporary_gif}" || return 1

    mv "${ls_temporary_gif}" "${G19_OUT}/${GOES1913_GIF}"

} # encode_gif_from_sequence

# -------------------------------------------------------------------------------------
# registra em GS_ALERT_ACTIVE_FILE que o vídeo de alerta NÃO está mais
# publicado.  Chamada só por quem de fato substituiu uma saída (a animação):
# o flag descreve o que está publicado, não se os dados estão em dia
#
# uso: mark_alert_inactive
#
mark_alert_inactive()
{
    write_file_atomically "${GS_ALERT_ACTIVE_FILE}" "0"

} # mark_alert_inactive

# -------------------------------------------------------------------------------------
# gera e publica a animação (MP4 + GIF) com as GI_MAX_FILES imagens mais
# recentes de G19_RAW.  Fluxo:
#   1. lista as imagens (ver list_frames_for_animation)
#   2. liga (link simbólico) na sequência numerada em G19_TEMP
#   3. apaga GS_ANIMATION_FRAMES_FILE: daqui em diante as saídas publicadas
#      podem deixar de corresponder à lista gravada
#   4. gera o MP4
#   5. gera o GIF (independente do MP4: uma falha não impede a outra)
#   6. só se os dois saíram, grava a lista em GS_ANIMATION_FRAMES_FILE;
#      senão a próxima execução tenta de novo (ver is_animation_outdated)
#
# uso: encode_animation_from_newest_frames
# retorno: 0 se publicou MP4 e GIF; 1 se não havia imagem ou algum falhou
#
encode_animation_from_newest_frames()
{
    log "[info]: gerando animação..."

    local larr_frames=()
    mapfile -t larr_frames < <(list_frames_for_animation)

    if (( ${#larr_frames[@]} == 0 )); then
        log "[warn]: nenhuma imagem em ${G19_RAW}; animação não gerada."
        return 1
    fi

    if ! link_frames_to_numbered_sequence "${larr_frames[@]}"; then
        log "[error]: sequência de frames incompleta; animação não gerada."
        return 1
    fi

    if (( GI_LINKED_FRAME_COUNT == 0 )); then
        log "[warn]: as imagens listadas sumiram antes da sequência; animação não gerada."
        return 1
    fi

    rm -f "${GS_ANIMATION_FRAMES_FILE}"

    local li_rc=0
    # alguma saída (MP4 ou GIF) foi substituída pela animação ?
    local ls_published=false

    if encode_mp4_from_sequence; then
        ls_published=true
    else
        li_rc=1
    fi

    if encode_gif_from_sequence; then
        ls_published=true
    else
        li_rc=1
    fi

    # o alerta deixou de estar publicado (inteiro) assim que uma das saídas foi
    # substituída; se as duas falharam, ele continua lá e o flag fica como está
    if [[ "${ls_published}" == true ]]; then
        mark_alert_inactive
    fi

    if (( li_rc == 0 )); then
        write_file_atomically "${GS_ANIMATION_FRAMES_FILE}" \
                              "$(printf '%s\n' "${larr_frames[@]}" | strip_directories)"
    fi

    log "[info]: animação concluída (${GI_LINKED_FRAME_COUNT} frames)."

    return "${li_rc}"

} # encode_animation_from_newest_frames

# ═════════════════════════════════════════════════════════════════════════════════════
# etapa 4: watchdog (dados parados)
# ═════════════════════════════════════════════════════════════════════════════════════

# -------------------------------------------------------------------------------------
# lê o epoch gravado em GS_WATCHDOG_START_FILE
#
# uso: read_watchdog_start_epoch
# retorno: imprime o epoch e retorna 0; retorna 1 se o arquivo não existe ou
#          não tem um número (ex.: ficou vazio com o disco cheio)
#
read_watchdog_start_epoch()
{
    local ls_epoch
    ls_epoch="$(cat "${GS_WATCHDOG_START_FILE}" 2>/dev/null)" || return 1

    [[ "${ls_epoch}" =~ ^[0-9]+$ ]] || return 1

    echo "${ls_epoch}"

} # read_watchdog_start_epoch

# -------------------------------------------------------------------------------------
# na primeira execução numa máquina nova (sem GS_WATCHDOG_START_FILE, ou
# com ele ilegível), grava "agora" como início da contagem.  Sem isso, uma
# máquina sem nenhuma imagem valeria como "última imagem em 1970" e o
# alerta sairia na hora, antes de o pipeline ter tido a chance de baixar
# qualquer coisa.  Se o feed estiver mesmo fora, o alerta sai depois de
# GI_TIMEOUT_MIN, como em qualquer parada.  Com o arquivo presente (mesmo
# antigo, ex.: máquina religada depois de horas), nada muda
#
# uso: initialize_watchdog_start_if_missing
#
initialize_watchdog_start_if_missing()
{
    if read_watchdog_start_epoch > /dev/null; then
        return 0
    fi

    log "[info]: primeira execução: contagem do watchdog começa agora."
    write_file_atomically "${GS_WATCHDOG_START_FILE}" "$(date +%s)"

} # initialize_watchdog_start_if_missing

# -------------------------------------------------------------------------------------
# horário de captura (mtime, ver set_mtime_from_filename_timestamp) da
# imagem VÁLIDA mais nova de G19_RAW -- a mesma que abriria a animação
#
# uso: find_newest_valid_frame_epoch
# retorno: imprime o epoch e retorna 0; retorna 1 se não há imagem válida
#
find_newest_valid_frame_epoch()
{
    local ls_frame_path
    while IFS= read -r ls_frame_path; do
        if is_image_invalid "${ls_frame_path}"; then
            continue
        fi

        stat -c %Y "${ls_frame_path}"
        return 0
    done < <(list_local_frames_newest_first)

    return 1

} # find_newest_valid_frame_epoch

# -------------------------------------------------------------------------------------
# calcula a idade, em minutos, dos dados disponíveis: desde a captura da
# imagem válida mais nova de G19_RAW.  É estado, não evento: não importa
# quando nem se a imagem foi baixada nesta execução.  Só sem imagem
# nenhuma (a retenção apagou todas, ou máquina nova) a referência é o início
# do watchdog (GS_WATCHDOG_START_FILE).  Com imagem, vale a idade dela mesmo
# na primeira execução: uma imagem velha (host religado depois de horas) é
# dado parado de verdade, e o download já rodou antes nesta execução
#
# uso: compute_idle_minutes
# retorno: imprime o número de minutos (inteiro, >= 0)
#
compute_idle_minutes()
{
    local li_now_epoch li_reference_epoch
    li_now_epoch="$(date +%s)"

    if ! li_reference_epoch="$(find_newest_valid_frame_epoch)"; then
        li_reference_epoch="$(read_watchdog_start_epoch || echo 0)"
    fi

    # imagem "do futuro" (relógio do host atrasado): idade 0
    local li_idle_minutes=$(( (li_now_epoch - li_reference_epoch) / 60 ))
    echo $(( li_idle_minutes < 0 ? 0 : li_idle_minutes ))

} # compute_idle_minutes

# -------------------------------------------------------------------------------------
# os dados estão parados (imagem mais nova com mais de GI_TIMEOUT_MIN)?
#
# uso: is_data_stale
# retorno: 0 se parados, 1 se em dia
#
is_data_stale()
{
    (( $(compute_idle_minutes) > GI_TIMEOUT_MIN ))

} # is_data_stale

# -------------------------------------------------------------------------------------
# acha o arquivo de fonte do texto do alerta, nesta ordem:
#   1. GS_ALERT_FONT_FILE, se definida e legível (se definida e ilegível,
#      avisa no log e segue procurando)
#   2. a fonte que o fc-match indicar para "DejaVu Sans:bold" (o fontconfig
#      devolve a mais parecida que existir), se o fc-match existir
#   3. o primeiro caminho legível de GS_ALERT_FONT_CANDIDATES
#
# uso: resolve_alert_font_file
# retorno: imprime o caminho e retorna 0; retorna 1 se não achou nenhuma
#
resolve_alert_font_file()
{
    # 1. configurada
    if [[ -n "${GS_ALERT_FONT_FILE}" ]]; then
        if [[ -r "${GS_ALERT_FONT_FILE}" ]]; then
            echo "${GS_ALERT_FONT_FILE}"
            return 0
        fi

        log "[warn]: fonte do alerta ilegível: '${GS_ALERT_FONT_FILE}'; procurando outra"
    fi

    # 2. fontconfig
    local ls_font_file=""
    if command -v fc-match > /dev/null; then
        ls_font_file="$(fc-match -f '%{file}' 'DejaVu Sans:bold' 2>/dev/null || true)"
    fi

    if [[ -n "${ls_font_file}" && -r "${ls_font_file}" ]]; then
        echo "${ls_font_file}"
        return 0
    fi

    # 3. caminhos comuns
    local larr_candidates=()
    IFS=':' read -r -a larr_candidates <<< "${GS_ALERT_FONT_CANDIDATES}"

    for ls_font_file in "${larr_candidates[@]}"; do
        if [[ -r "${ls_font_file}" ]]; then
            echo "${ls_font_file}"
            return 0
        fi
    done

    return 1

} # resolve_alert_font_file

# -------------------------------------------------------------------------------------
# opção de fonte do drawtext: "fontfile='<arquivo>':" ou vazia (sem fonte
# achada, o drawtext usa a padrão do fontconfig do ffmpeg -- se houver)
#
# uso: build_font_option <arquivo de fonte ou "">
# retorno: imprime a opção
#
build_font_option()
{
    # parameters
    local ls_font_file="$1"

    if [[ -n "${ls_font_file}" ]]; then
        echo "fontfile='${ls_font_file}':"
    fi

} # build_font_option

# -------------------------------------------------------------------------------------
# monta o filtro drawtext do alerta de fundo sólido: GS_ALERT_TEXT em
# branco, centralizado
#
# uso: build_alert_text_filter <arquivo de fonte ou "">
# retorno: imprime o filtro
#
build_alert_text_filter()
{
    # parameters
    local ls_font_file="$1"

    echo "drawtext=$(build_font_option "${ls_font_file}")text='${GS_ALERT_TEXT}':fontcolor=white:fontsize=40:x=(w-text_w)/2:y=(h-text_h)/2"

} # build_alert_text_filter

# -------------------------------------------------------------------------------------
# legenda da faixa do alerta sobre a animação:
# "<GS_ALERT_OVERLAY_TEXT> 14/11 21:00 UTC" (captura da imagem mais nova).
# O ":" sai escapado ("\:"): sem isso o ffmpeg o lê como separador de opções
#
# uso: build_alert_overlay_text <epoch da imagem mais nova>
# retorno: imprime o texto
#
build_alert_overlay_text()
{
    # parameters
    local li_newest_frame_epoch="$1"

    echo "${GS_ALERT_OVERLAY_TEXT} $(date -u -d "@${li_newest_frame_epoch}" '+%d/%m %H\:%M') UTC"

} # build_alert_overlay_text

# -------------------------------------------------------------------------------------
# monta o filtro do alerta sobre a animação, aplicado depois da redução:
#   1. faixa de GS_ALERT_BAND_COLOR no topo (1/10 da altura)
#   2. moldura da mesma cor em volta da imagem
#   3. a legenda em branco, centralizada na faixa.  A fonte é a maior que
#      cabe: na largura (~0,7 da altura da fonte por caractere, maiúsculas
#      em negrito, com folga de ~5%) e na faixa (metade da altura dela)
# tamanhos proporcionais à imagem: valem para qualquer GI_ANIMATION_WIDTH
#
# uso: build_alert_overlay_filter <arquivo de fonte ou ""> <legenda>
# retorno: imprime o filtro
#
build_alert_overlay_filter()
{
    # parameters
    local ls_font_file="$1"
    local ls_text="$2"

    # entre aspas: a "," do min() não separa filtros
    local ls_font_size="'min(h/20,w*1.35/${#ls_text})'"

    printf '%s,%s,%s\n' \
           "drawbox=x=0:y=0:w=iw:h=ih/10:color=${GS_ALERT_BAND_COLOR}:t=fill" \
           "drawbox=x=0:y=0:w=iw:h=ih:color=${GS_ALERT_BAND_COLOR}:t=ih/80" \
           "drawtext=$(build_font_option "${ls_font_file}")text='${ls_text}':fontcolor=white:fontsize=${ls_font_size}:x=(w-text_w)/2:y=(h/10-text_h)/2"

} # build_alert_overlay_filter

# -------------------------------------------------------------------------------------
# publica um par MP4 + GIF já gerado em temporários (ver
# build_temporary_output_path) no lugar da animação.  Só é chamada quando
# os DOIS foram gerados: o painel nunca vê o alerta num formato e a
# animação velha no outro
#
# uso: publish_video_pair <MP4 temporário> <GIF temporário>
#
publish_video_pair()
{
    # parameters
    local ls_temporary_mp4="$1"
    local ls_temporary_gif="$2"

    mv "${ls_temporary_mp4}" "${G19_OUT}/${GOES1913_MP4}"
    mv "${ls_temporary_gif}" "${G19_OUT}/${GOES1913_GIF}"

} # publish_video_pair

# -------------------------------------------------------------------------------------
# gera o alerta SOBRE a última animação: as mesmas imagens de G19_RAW (ver
# list_frames_for_animation), com a faixa de build_alert_overlay_filter e a
# hora da imagem mais nova.  Quem olha o painel continua vendo as últimas
# imagens, mas sabe que estão paradas e desde quando.  MP4 e GIF só são
# publicados se os dois saírem
#
# uso: encode_overlay_alert_video_pair <arquivo de fonte ou "">
# retorno: 0 se publicou os dois; 1 se não há imagem ou o ffmpeg falhou
#          (nada é publicado)
#
encode_overlay_alert_video_pair()
{
    # parameters
    local ls_font_file="$1"

    local larr_frames=()
    mapfile -t larr_frames < <(list_frames_for_animation)

    if (( ${#larr_frames[@]} == 0 )); then
        log "[info]: nenhuma imagem em ${G19_RAW} para o alerta sobre a animação."
        return 1
    fi

    if ! link_frames_to_numbered_sequence "${larr_frames[@]}" || (( GI_LINKED_FRAME_COUNT == 0 )); then
        log "[error]: sequência de frames do alerta incompleta."
        return 1
    fi

    # a última da lista é a mais nova (ordem cronológica); mtime = captura
    local li_newest_frame_epoch
    li_newest_frame_epoch="$(stat -c %Y "${larr_frames[-1]}")" || return 1

    local ls_overlay_filter
    ls_overlay_filter="$(build_alert_overlay_filter "${ls_font_file}" \
                         "$(build_alert_overlay_text "${li_newest_frame_epoch}")")"

    local ls_temporary_mp4 ls_temporary_gif
    ls_temporary_mp4="$(build_temporary_output_path alert mp4)"
    ls_temporary_gif="$(build_temporary_output_path alert gif)"

    encode_sequence_to_mp4 "${ls_temporary_mp4}" "${ls_overlay_filter}" || return 1

    if ! encode_sequence_to_gif "${ls_temporary_gif}" "${ls_overlay_filter}"; then
        rm -f "${ls_temporary_mp4}"
        return 1
    fi

    publish_video_pair "${ls_temporary_mp4}" "${ls_temporary_gif}"

} # encode_overlay_alert_video_pair

# -------------------------------------------------------------------------------------
# gera um MP4 e um GIF de alerta de FUNDO SÓLIDO (sem imagem: cor + filtro
# de vídeo) e os publica no lugar da animação, os dois ou nenhum (ver
# publish_video_pair).  Reserva para quando não há imagem em G19_RAW ou o
# alerta sobre a animação falha
#
# uso: encode_alert_video_pair <cor de fundo> <filtro de vídeo>
# retorno: 0 se publicou os dois, 1 se o ffmpeg falhou (nada é publicado)
#
encode_alert_video_pair()
{
    # parameters
    local ls_color="$1"
    local ls_video_filter="$2"

    # lavfi color: fundo gerado pelo próprio ffmpeg (sem imagem de entrada)
    local ls_background="color=c=${ls_color}:s=${GS_ALERT_SIZE}:d=${GI_ALERT_DURATION_SEC}"

    local ls_temporary_mp4 ls_temporary_gif
    ls_temporary_mp4="$(build_temporary_output_path alert mp4)"
    ls_temporary_gif="$(build_temporary_output_path alert gif)"

    if ! ffmpeg -nostdin -y -loglevel error \
                -f lavfi -i "${ls_background}" \
                -vf "${ls_video_filter}" \
                -c:v libx264 -pix_fmt yuv420p \
                "${ls_temporary_mp4}"; then
        log "[error]: ffmpeg falhou na geração do vídeo de alerta (MP4)"
        rm -f "${ls_temporary_mp4}"
        return 1
    fi

    # GIF a 1 quadro/s: a imagem é estática, mais quadros só aumentariam o arquivo
    if ! ffmpeg -nostdin -y -loglevel error \
                -f lavfi -i "${ls_background}:r=1" \
                -vf "${ls_video_filter}" \
                "${ls_temporary_gif}"; then
        log "[error]: ffmpeg falhou na geração do vídeo de alerta (GIF)"
        rm -f "${ls_temporary_mp4}" "${ls_temporary_gif}"
        return 1
    fi

    publish_video_pair "${ls_temporary_mp4}" "${ls_temporary_gif}"

} # encode_alert_video_pair

# -------------------------------------------------------------------------------------
# publica o alerta "dados parados" no lugar da animação (MP4 e GIF: o painel
# pode exibir qualquer um), tentando nesta ordem:
#   1. a última animação com a faixa "SEM ATUALIZACAO - ULTIMA IMAGEM
#      <hora>" (encode_overlay_alert_video_pair), na fonte de
#      resolve_alert_font_file (sem fonte achada, a padrão do ffmpeg)
#   2. sem imagem em G19_RAW (a retenção apagou todas) ou se 1 falhar:
#      fundo preto com o texto GS_ALERT_TEXT
#   3. se isso também falhar (ffmpeg sem drawtext/libfreetype, fonte
#      ilegível): fundo GS_ALERT_FALLBACK_COLOR SEM texto -- um alerta menos
#      claro, mas ainda bem diferente da animação -- melhor que nenhum
#
# uso: encode_unavailable_alert_video
# retorno: 0 se publicou algum dos três, 1 se nem o alerta sem texto saiu
#
encode_unavailable_alert_video()
{
    local ls_font_file
    if ! ls_font_file="$(resolve_alert_font_file)"; then
        log "[warn]: nenhuma fonte para o alerta; tentando a padrão do ffmpeg"
        ls_font_file=""
    fi

    # 1. sobre a última animação
    if encode_overlay_alert_video_pair "${ls_font_file}"; then
        log "[info]: alerta publicado sobre a última animação."
        return 0
    fi

    # 2. fundo sólido com texto
    log "[warn]: alerta sobre a animação indisponível; publicando alerta de fundo sólido"
    if encode_alert_video_pair black "$(build_alert_text_filter "${ls_font_file}")"; then
        return 0
    fi

    # 3. sem texto ("null" = filtro que não faz nada)
    log "[warn]: alerta com texto falhou (drawtext/fonte); publicando alerta sem texto (fundo ${GS_ALERT_FALLBACK_COLOR})"
    encode_alert_video_pair "${GS_ALERT_FALLBACK_COLOR}" null

} # encode_unavailable_alert_video

# -------------------------------------------------------------------------------------
# registra em GS_ALERT_ACTIVE_FILE que o vídeo de alerta está publicado e
# apaga GS_ANIMATION_FRAMES_FILE: MP4 e GIF não são mais a animação, e a
# próxima execução com dados em dia tem de regerá-la (ver
# is_animation_outdated)
#
# uso: mark_alert_active
#
mark_alert_active()
{
    write_file_atomically "${GS_ALERT_ACTIVE_FILE}" "1"
    rm -f "${GS_ANIMATION_FRAMES_FILE}"

} # mark_alert_active

# -------------------------------------------------------------------------------------
# uma verificação do watchdog:
#   0. primeira execução: começa a contar agora
#      (initialize_watchdog_start_if_missing)
#   1. calcula a idade da imagem mais nova
#   2. dados recentes -> termina
#   3. alerta já publicado -> termina (não recodifica a cada execução)
#   4. publica o vídeo de alerta e marca o alerta como ativo
# a próxima animação gerada substitui o vídeo de alerta e só ela marca o
# alerta como inativo (encode_animation_from_newest_frames).  O watchdog
# NÃO o desmarca ao ver dados recentes: se a animação falhou, o alerta
# continua publicado, e o flag tem de continuar dizendo isso -- senão a
# próxima parada não republicaria o alerta sobre uma saída velha.
#
# uso: check_data_staleness_and_alert
#
check_data_staleness_and_alert()
{
    initialize_watchdog_start_if_missing

    local li_idle_minutes
    li_idle_minutes="$(compute_idle_minutes)"

    if (( li_idle_minutes <= GI_TIMEOUT_MIN )); then
        return 0
    fi

    if [[ "$(read_state_file_or_zero "${GS_ALERT_ACTIVE_FILE}")" == "1" ]]; then
        return 0
    fi

    log "[warn]: imagem mais nova com ${li_idle_minutes} min -> publicando vídeo de alerta."

    if encode_unavailable_alert_video; then
        mark_alert_active
    fi

} # check_data_staleness_and_alert

# ═════════════════════════════════════════════════════════════════════════════════════
# etapa 5: status (para o painel)
# ═════════════════════════════════════════════════════════════════════════════════════

# -------------------------------------------------------------------------------------
# converte um epoch em data UTC ISO 8601 (2026-11-08T02:30:00Z)
#
# uso: format_epoch_as_utc_iso <epoch>
# retorno: imprime a data
#
format_epoch_as_utc_iso()
{
    # parameters
    local li_epoch="$1"

    date -u -d "@${li_epoch}" +%Y-%m-%dT%H:%M:%SZ

} # format_epoch_as_utc_iso

# -------------------------------------------------------------------------------------
# horário de captura da imagem mais nova da animação publicada: a última
# linha de GS_ANIMATION_FRAMES_FILE, convertida pelo timestamp do nome (a
# imagem em si pode já ter sido apagada pela retenção)
#
# uso: find_animation_newest_frame_epoch
# retorno: imprime o epoch e retorna 0; retorna 1 se não há animação
#          publicada (alerta no lugar, falha parcial, primeira execução)
#
find_animation_newest_frame_epoch()
{
    local ls_newest_frame ls_timestamp
    ls_newest_frame="$(tail -n 1 "${GS_ANIMATION_FRAMES_FILE}" 2>/dev/null)" || return 1
    ls_timestamp="$(extract_timestamp_from_filename "${ls_newest_frame}")" || return 1

    convert_utc_timestamp_to_epoch "${ls_timestamp}"

} # find_animation_newest_frame_epoch

# -------------------------------------------------------------------------------------
# imprime um epoch como os dois valores JSON "<campo>_utc" e "<campo>_epoch"
# do status: '"2026-11-08T02:30:00Z" 1794105000', ou 'null null' sem epoch
#
# uso: format_epoch_as_json_pair [epoch]
# retorno: imprime os dois valores separados por espaço
#
format_epoch_as_json_pair()
{
    # parameters
    local li_epoch="${1:-}"

    if [[ -z "${li_epoch}" ]]; then
        echo "null null"
        return 0
    fi

    echo "\"$(format_epoch_as_utc_iso "${li_epoch}")\" ${li_epoch}"

} # format_epoch_as_json_pair

# -------------------------------------------------------------------------------------
# publica em G19_OUT o status desta execução (GOES1913_STATUS), em JSON, ao
# lado do MP4 e do GIF.  É reescrito a CADA execução, haja imagem nova ou
# não: se "generated_epoch" envelhecer, o próprio pipeline parou (cron fora,
# host desligado, trava presa) -- situação que o watchdog, rodando dentro do
# pipeline, não tem como alertar.  Quem decide é o leitor (painel,
# g19_check.sh).  Campos:
#   generated_utc/_epoch     -- quando esta execução terminou
#   newest_frame_utc/_epoch  -- captura da imagem válida mais nova em G19_RAW
#                               (null se não há nenhuma)
#   animation_newest_frame_utc/_epoch
#                            -- captura da imagem mais nova da animação
#                               publicada (null: alerta no lugar ou animação
#                               incompleta).  Atrás de newest_frame_*: a
#                               animação não acompanhou os dados
#   idle_minutes             -- idade da imagem mais nova (ver watchdog)
#   alert_active             -- o vídeo de alerta está publicado
#   work_status              -- status das etapas de trabalho (0 = ok,
#                               124/137 = tempo esgotado)
#
# uso: write_status_file <status das etapas de trabalho>
#
write_status_file()
{
    # parameters
    local li_work_status="$1"

    local li_now_epoch
    li_now_epoch="$(date +%s)"

    # imagem mais nova em G19_RAW e na animação publicada ("|| true": sem
    # imagem, fica vazio e vira null)
    local ls_newest_frame_utc ls_newest_frame_epoch
    read -r ls_newest_frame_utc ls_newest_frame_epoch \
         <<< "$(format_epoch_as_json_pair "$(find_newest_valid_frame_epoch || true)")"

    local ls_animation_frame_utc ls_animation_frame_epoch
    read -r ls_animation_frame_utc ls_animation_frame_epoch \
         <<< "$(format_epoch_as_json_pair "$(find_animation_newest_frame_epoch || true)")"

    local ls_alert_active=false
    if [[ "$(read_state_file_or_zero "${GS_ALERT_ACTIVE_FILE}")" == "1" ]]; then
        ls_alert_active=true
    fi

    local li_idle_minutes
    li_idle_minutes="$(compute_idle_minutes)"

    write_file_atomically "${G19_OUT}/${GOES1913_STATUS}" "$(printf '{
  "generated_utc": "%s",
  "generated_epoch": %s,
  "newest_frame_utc": %s,
  "newest_frame_epoch": %s,
  "animation_newest_frame_utc": %s,
  "animation_newest_frame_epoch": %s,
  "idle_minutes": %s,
  "alert_active": %s,
  "work_status": %s
}' "$(format_epoch_as_utc_iso "${li_now_epoch}")" "${li_now_epoch}" \
   "${ls_newest_frame_utc}" "${ls_newest_frame_epoch}" \
   "${ls_animation_frame_utc}" "${ls_animation_frame_epoch}" \
   "${li_idle_minutes}" "${ls_alert_active}" "${li_work_status}")"

} # write_status_file

# < the end >--------------------------------------------------------------------------
