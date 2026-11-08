#!/usr/bin/env bash
#
# Centro Logístico de Simulação Meteorológica
# Copyright (c) 1995-2026, Instituto de Controle do Espaço Aéreo
#
# g19_check.sh
# verificação EXTERNA do pipeline do GOES-19: lê o status publicado por
# g19_run.sh (goes1913_status.json, ao lado do MP4/GIF) e diz se o painel
# pode confiar na animação.  Existe porque o watchdog do g19_run.sh roda
# dentro do próprio pipeline: se o cron parar ou o host cair, ninguém
# publica o alerta e a animação velha segue no painel como se fosse atual.
# Este script não depende do pipeline estar rodando -- só do status.
#
# workflow:
# - lê o status de um arquivo local (padrão: o de G19_OUT) ou de uma URL
#   (o painel o serve junto com os vídeos)
# - status ausente ou ilegível                     -> UNKNOWN  (3)
# - gerado há mais de GI_STATUS_MAX_AGE_MIN minutos -> CRITICAL (2): o
#   pipeline parou; o painel deve tratar a animação como indisponível
# - alerta publicado ou etapas de trabalho falhando -> WARNING  (1)
# - senão                                          -> OK       (0)
# códigos e saída de uma linha no formato dos plugins do Nagios.
#
# uso: g19_check.sh [arquivo-ou-URL do status]
#   ex.: */10 * * * * /home/<usuário>/Public/g19_check.sh || <notificar>
#
# 2026.nov  mlabru  initial version (Linux/Bash)

# depends on: bash, coreutils, curl (só para URL), g19_cfg.sh

set -euo pipefail

# < configuração >---------------------------------------------------------------------

GS_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "${GS_SCRIPT_DIR}/g19_cfg.sh"

# códigos de saída (convenção do Nagios)
readonly GI_EXIT_OK=0
readonly GI_EXIT_WARNING=1
readonly GI_EXIT_CRITICAL=2
readonly GI_EXIT_UNKNOWN=3

# -------------------------------------------------------------------------------------
# lê o conteúdo do status, de uma URL (http/https) ou de um arquivo local
#
# uso: read_status_source <arquivo ou URL>
# retorno: imprime o conteúdo e retorna 0; retorna 1 se não conseguiu ler
#
read_status_source()
{
    # parameters
    local ls_source="$1"

    if [[ "${ls_source}" =~ ^https?:// ]]; then
        curl -fsSL --connect-timeout 10 --max-time 30 "${ls_source}"
        return
    fi

    cat "${ls_source}" 2>/dev/null

} # read_status_source

# -------------------------------------------------------------------------------------
# extrai o valor de um campo do JSON do status (só os campos simples, de
# uma linha, que write_status_file grava: números, true/false, null)
#
# uso: extract_json_field <json> <campo>
# retorno: imprime o valor e retorna 0; retorna 1 se o campo não existe
#
extract_json_field()
{
    # parameters
    local ls_json="$1"
    local ls_field="$2"

    local ls_pattern="\"${ls_field}\"[[:space:]]*:[[:space:]]*([-0-9a-z]+)"

    [[ "${ls_json}" =~ ${ls_pattern} ]] || return 1

    echo "${BASH_REMATCH[1]}"

} # extract_json_field

# -------------------------------------------------------------------------------------
# fluxo principal (ver o cabeçalho)
#
# uso: main [arquivo-ou-URL do status]
# retorno: sai com GI_EXIT_OK/WARNING/CRITICAL/UNKNOWN
#
main()
{
    local ls_source="${1:-${G19_OUT}/${GOES1913_STATUS}}"

    local ls_json
    if ! ls_json="$(read_status_source "${ls_source}")"; then
        echo "UNKNOWN: status ilegível ou ausente (${ls_source})"
        exit "${GI_EXIT_UNKNOWN}"
    fi

    local li_generated_epoch ls_alert_active li_work_status li_idle_minutes
    if ! li_generated_epoch="$(extract_json_field "${ls_json}" generated_epoch)" || \
       ! ls_alert_active="$(extract_json_field "${ls_json}" alert_active)" || \
       ! li_work_status="$(extract_json_field "${ls_json}" work_status)" || \
       ! li_idle_minutes="$(extract_json_field "${ls_json}" idle_minutes)" || \
       [[ ! "${li_generated_epoch}" =~ ^[0-9]+$ ]]; then
        echo "UNKNOWN: status inválido (${ls_source})"
        exit "${GI_EXIT_UNKNOWN}"
    fi

    local li_age_minutes=$(( ($(date +%s) - li_generated_epoch) / 60 ))

    if (( li_age_minutes > GI_STATUS_MAX_AGE_MIN )); then
        echo "CRITICAL: pipeline parado -- última execução há ${li_age_minutes} min (máx ${GI_STATUS_MAX_AGE_MIN})"
        exit "${GI_EXIT_CRITICAL}"
    fi

    if [[ "${ls_alert_active}" == true ]]; then
        echo "WARNING: sem imagem nova do INPE há ${li_idle_minutes} min (alerta publicado)"
        exit "${GI_EXIT_WARNING}"
    fi

    if [[ "${li_work_status}" != 0 ]]; then
        echo "WARNING: etapas de trabalho falharam na última execução (status ${li_work_status})"
        exit "${GI_EXIT_WARNING}"
    fi

    echo "OK: última execução há ${li_age_minutes} min, sem imagem nova há ${li_idle_minutes} min"
    exit "${GI_EXIT_OK}"

} # main

# < main >-----------------------------------------------------------------------------

main "$@"

# < the end >--------------------------------------------------------------------------
