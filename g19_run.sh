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
# - baixa as imagens novas do INPE e aplica a retenção
# - só se chegou imagem nova: regera MP4 e GIF
# - sempre: verifica se os dados pararam e, se sim, publica o vídeo de alerta
# toda a lógica de cada etapa está em g19_common.sh.
#
# crontab sugerido (o INPE publica a cada 10 min):
#   */10 * * * * /home/<usuário>/Public/g19_run.sh > /dev/null 2>&1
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

# depends on: bash, coreutils, curl, ffmpeg, flock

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
# fluxo principal:
#   1. cria os diretórios (o log precisa de G19_LOGS)
#   2. obtém a trava de instância (ou sai)
#   3. baixa as imagens novas e aplica a retenção
#   4. se chegou imagem nova, regera MP4 e GIF
#   5. verifica se os dados pararam (e publica o alerta, se for o caso)
#
# uso: main
#
main()
{
    # 1. diretórios
    ensure_directories
    touch "${G19_LOG}" "${G19_METRICS}"

    log "-----------------------------------------------------------------"
    log "[info]: iniciando execução GOES-19 (cron, host=$(hostname))..."

    # 2. trava
    acquire_instance_lock

    # 3. download + retenção
    download_new_files
    apply_retention_policy

    # 4. animação, só com imagem nova (sem ela, o resultado seria idêntico)
    if (( GI_NEW_FILE_COUNT > 0 )); then
        # a falha já foi registrada no log; o watchdog roda mesmo assim
        if ! encode_animation_from_newest_frames; then
            log "[warn]: animação não atualizada nesta execução."
        fi
    fi

    # 5. watchdog
    check_data_staleness_and_alert

    log "[info]: execução GOES-19 concluída (novos arquivos: ${GI_NEW_FILE_COUNT})."

} # main

# < main >-----------------------------------------------------------------------------

# permite carregar as funções acima sem executar o main (testes)
[ "${G19_RUN_NO_MAIN:-false}" = true ] && return 0

main

# < the end >--------------------------------------------------------------------------
