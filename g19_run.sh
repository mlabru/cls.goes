#!/usr/bin/env bash
#
# Centro Logístico de Simulação Meteorológica
# Copyright (c) 1995-2026, Instituto de Controle do Espaço Aéreo
#
# g19_run.sh
# execução única (cron) do pipeline do GOES-19 (canal 13): mantém
# atualizada a animação (MP4 + GIF) das imagens mais recentes do INPE/CPTEC
# e publica um vídeo de alerta quando o INPE para de publicar.  É o único
# modo de execução (o antigo daemon systemd foi para .bkp/).
#
# workflow:
# - trava de instância (flock -n): se a execução anterior ainda estiver
#   rodando, sai sem fazer nada
# - num processo filho limitado a GI_RUN_TIMEOUT_SEC: baixa as imagens
#   novas do INPE, aplica a retenção e, só se chegou imagem nova, regera
#   MP4 e GIF
# - sempre, mesmo se o filho falhou ou travou: verifica se os dados pararam
#   e, se sim, publica o vídeo de alerta; depois publica o status
#   (goes1913_status.json) que o painel usa para detectar o pipeline parado
#   (ver g19_check.sh)
# toda a lógica de cada etapa está em g19_common.sh.
#
# crontab sugerido (o INPE publica a cada 10 min, alguns minutos depois do
# horário nominal da imagem: rodar em :03, :13, ... pega a imagem do ciclo
# corrente em vez da do anterior.  Ajuste o 3 ao atraso observado no log):
#   3-59/10 * * * * /home/<usuário>/Public/g19_run.sh > /dev/null 2>&1
#
# 2026.nov  mlabru  - o filho (--work) roda com stdin em /dev/null: rodado de
#                     um terminal, o ffmpeg lia o tty em segundo plano,
#                     parava (SIGTTIN) e a execução esgotava os 480 s
#                   - passo 5: write_status_file (status para o painel)
#                   - crontab sugerido defasado (3-59/10): com */10 cada
#                     imagem chegava ~10 min atrasada
#                   - corrigido: um curl/ffmpeg travado ou um erro sob
#                     "set -e" antes do fim impedia o watchdog, e o painel
#                     seguia com a animação velha sem alerta.  As etapas de
#                     trabalho rodam agora num filho sob "timeout"
#                     (run_work_stages_with_timeout) e o watchdog roda
#                     sempre no pai
#
# 2026.out  mlabru  - só cron (como o 23.blitz): g19_daemon.sh e
#                     g19_daemon.service foram para .bkp/; G19_CRON_LOCK
#                     foi para g19_cfg.sh
#                   - refatoração para legibilidade: download, retenção,
#                     encoder e watchdog foram para g19_common.sh (eram
#                     cópias dos de g19_daemon.sh); main dividido em
#                     funções; acquire_instance_lock
#                   - corrigido: o main usava STSC_LOGS, que não existe mais
#                     (o "set -u" abortava o script na partida)
#
# 2025.nov  mlabru  initial version (Linux/Bash)

# depends on: bash, coreutils (timeout), curl, ffmpeg, flock

set -euo pipefail

# < configuração >---------------------------------------------------------------------

# diretório do próprio script -- o cron não garante cwd == diretório do script
GS_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "${GS_SCRIPT_DIR}/g19_cfg.sh"
source "${GS_SCRIPT_DIR}/g19_common.sh"

# -------------------------------------------------------------------------------------
# obtém a trava de instância (G19_CRON_LOCK) ou encerra o script.  O fd 200
# fica aberto até o fim do processo, e com ele a trava: ela é liberada
# sozinha quando o script termina, de qualquer jeito que termine.
#
# uso: acquire_instance_lock
# retorno: volta só se obteve a trava; senão encerra o script com 0 (outra
#          execução em andamento não é um erro)
#
acquire_instance_lock()
{
    exec 200>"${G19_CRON_LOCK}"

    if ! flock --nonblock 200; then
        log "[info]: execução já em andamento -- encerrando."
        exit 0
    fi

} # acquire_instance_lock

# -------------------------------------------------------------------------------------
# etapas de trabalho de uma execução (roda no processo filho, ver
# run_work_stages_with_timeout):
#   1. limpa temporários de uma execução interrompida
#   2. baixa as imagens novas e aplica a retenção
#   3. se chegou imagem nova, regera MP4 e GIF
#
# uso: run_work_stages
#
run_work_stages()
{
    # 1. temporários
    remove_stale_temporary_files

    # 2. download + retenção
    download_new_files
    apply_retention_policy

    # 3. animação, só com imagem nova (sem ela, o resultado seria idêntico)
    if (( GI_NEW_FILE_COUNT > 0 )); then
        # a falha já foi registrada no log
        if ! encode_animation_from_newest_frames; then
            log "[warn]: animação não atualizada nesta execução."
        fi
    fi

    log "[info]: etapas de trabalho concluídas (novos arquivos: ${GI_NEW_FILE_COUNT})."

} # run_work_stages

# -------------------------------------------------------------------------------------
# roda run_work_stages num processo filho (este mesmo script com --work),
# limitado a GI_RUN_TIMEOUT_SEC.  Assim, nem um curl/ffmpeg travado nem um
# erro abortando o filho (set -e) impedem o watchdog, que roda no pai.  O
# timeout encerra o grupo de processos inteiro (curl e ffmpeg inclusive).
# o filho herda o fd 200 e, com ele, a trava do pai: não a obtém de novo.
# o timeout põe o filho num grupo de processos próprio, em segundo plano no
# terminal: quem ler o tty ali (o ffmpeg lê o teclado) para com SIGTTIN até
# o tempo esgotar.  Por isso o stdin do filho é /dev/null.
#
# uso: run_work_stages_with_timeout
# retorno: o status do filho (124/137 = tempo esgotado)
#
run_work_stages_with_timeout()
{
    local li_rc=0

    timeout --kill-after="${GI_RUN_KILL_AFTER_SEC}" "${GI_RUN_TIMEOUT_SEC}" \
            bash "${GS_SCRIPT_DIR}/g19_run.sh" --work < /dev/null || li_rc=$?

    if (( li_rc == 124 || li_rc == 137 )); then
        log "[error]: etapas de trabalho excederam ${GI_RUN_TIMEOUT_SEC} s e foram encerradas."
    elif (( li_rc != 0 )); then
        log "[error]: etapas de trabalho falharam (status ${li_rc})."
    fi

    return "${li_rc}"

} # run_work_stages_with_timeout

# -------------------------------------------------------------------------------------
# fluxo principal:
#   1. cria os diretórios (o log precisa de G19_LOGS)
#   2. obtém a trava de instância (ou sai)
#   3. etapas de trabalho, num filho com tempo limitado
#   4. SEMPRE: verifica se os dados pararam (e publica o alerta, se for o
#      caso), mesmo que as etapas de trabalho tenham falhado ou travado
#   5. SEMPRE: publica o status da execução (GOES1913_STATUS) para o painel
#
# com --work (uso interno, só por run_work_stages_with_timeout), roda só as
# etapas de trabalho, sob a trava já obtida pelo pai.
#
# uso: main [--work]
# retorno: 0 se as etapas de trabalho terminaram bem; senão o status delas
#
main()
{
    # processo filho: só as etapas de trabalho
    if [[ "${1:-}" == "--work" ]]; then
        run_work_stages
        return 0
    fi

    # 1. diretórios
    ensure_directories
    touch "${G19_LOG}" "${G19_METRICS}"

    log "-----------------------------------------------------------------"
    log "[info]: iniciando execução GOES-19 (cron, host=$(hostname))..."

    # 2. trava
    acquire_instance_lock

    # 3. etapas de trabalho (a falha já foi registrada no log)
    local li_rc=0
    run_work_stages_with_timeout || li_rc=$?

    # 4. watchdog
    check_data_staleness_and_alert

    # 5. status para o painel (por último: reflete o alerta desta execução)
    write_status_file "${li_rc}"

    log "[info]: execução GOES-19 concluída (status ${li_rc})."

    return "${li_rc}"

} # main

# < main >-----------------------------------------------------------------------------

# permite carregar as funções acima sem executar o main (testes)
[ "${G19_RUN_NO_MAIN:-false}" = true ] && return 0

main "$@"

# < the end >--------------------------------------------------------------------------
