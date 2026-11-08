# -*- coding: utf-8 -*-
"""
Centro Logístico de Simulação Meteorológica
Copyright (c) 1995-2026, Instituto de Controle do Espaço Aéreo

test_g19_common_sh
testes das funções bash de g19_common.sh, chamadas via subprocess: carrega
g19_cfg.sh + g19_common.sh com G19_PATH apontando para um diretório
temporário (nada toca a produção) e executa uma função.

2026.out  mlabru  initial version (Linux/Python)
"""
# < imports >──────────────────────────────────────────────────────────────────────────

# python library
import datetime
import functools
import http.server
import json
import os
import re
import threading
import pathlib
import shutil
import socket
import subprocess
import time

# pytest
import pytest

# < constants >────────────────────────────────────────────────────────────────────────

# raiz do repositório (onde estão os .sh)
MPTH_ROOT = pathlib.Path(__file__).resolve().parent.parent

# sem bash/flock não há o que testar
# conteúdo de uma imagem "válida" (>= GI_MIN_IMAGE_BYTES) e de uma corrompida
# (um JPEG "completo" para is_jpeg_complete: FF D8 no início, FF D9 no fim)
MBY_VALID_IMAGE = b"\xff\xd8" + b"x" * (100 * 1024 - 4) + b"\xff\xd9"
MBY_CORRUPTED_IMAGE = b"\xff\xd8" + b"x" * (100 * 1024 - 5) + b"\xff\xd9"
# do tamanho certo, mas truncado: sem o marcador final FF D9
MBY_TRUNCATED_IMAGE = b"\xff\xd8" + b"x" * (200 * 1024)

pytestmark = pytest.mark.skipif(shutil.which("bash") is None or shutil.which("flock") is None,
                                reason="bash/flock indisponíveis")

# ─────────────────────────────────────────────────────────────────────────────────────
def _run_bash(fpth_app_root: pathlib.Path, fs_commands: str,
              fdct_env: dict | None = None) -> subprocess.CompletedProcess:
    """
    executa comandos bash depois de carregar g19_cfg.sh e g19_common.sh

    :param fpth_app_root: G19_PATH do teste (diretório temporário)
    :param fs_commands: comandos a executar (ex.: "ensure_directories")
    :param fdct_env: variáveis de ambiente extras (ex.: TZ)

    :returns: o processo concluído (returncode, stdout, stderr)
    """
    ldct_env = dict(os.environ)
    ldct_env["G19_PATH"] = str(fpth_app_root)
    ldct_env.update(fdct_env or {})

    ls_script = (f'set -euo pipefail; '
                 f'source "{MPTH_ROOT}/g19_cfg.sh"; '
                 f'source "{MPTH_ROOT}/g19_common.sh"; '
                 f'ensure_directories; '
                 f'{fs_commands}')

    # o timeout faz um teste de travamento falhar em vez de travar o pytest
    return subprocess.run(["bash", "-c", ls_script], env=ldct_env,
                          capture_output=True, text=True, check=False, timeout=60)

# ─────────────────────────────────────────────────────────────────────────────────────
def _raw_dir(fpth_app_root: pathlib.Path) -> pathlib.Path:
    """
    G19_RAW correspondente a um G19_PATH de teste
    """
    return fpth_app_root / "data" / "goes19" / "13" / "raw"

# ─────────────────────────────────────────────────────────────────────────────────────
def _base_dir(fpth_app_root: pathlib.Path) -> pathlib.Path:
    """
    G19_BASE correspondente a um G19_PATH de teste
    """
    return fpth_app_root / "data" / "goes19" / "13"

# ─────────────────────────────────────────────────────────────────────────────────────
@pytest.fixture
def silent_server_url():
    """
    servidor HTTP "mudo": o kernel aceita a conexão (listen), mas ninguém
    chama accept nem responde -- o curl fica esperando a resposta para sempre

    :returns: a URL do servidor
    """
    lsock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    lsock.bind(("127.0.0.1", 0))
    lsock.listen(16)

    yield f"http://127.0.0.1:{lsock.getsockname()[1]}"

    lsock.close()

# ─────────────────────────────────────────────────────────────────────────────────────
def _serve_directory(fpth_directory: pathlib.Path) -> http.server.ThreadingHTTPServer:
    """
    serve um diretório por HTTP numa porta livre, numa thread (o chamador
    encerra com shutdown())

    :returns: o servidor (porta em server_address[1])
    """
    lcls_handler = functools.partial(http.server.SimpleHTTPRequestHandler,
                                     directory=str(fpth_directory))
    lsrv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), lcls_handler)
    threading.Thread(target=lsrv.serve_forever, daemon=True).start()
    return lsrv

# sem ffmpeg (com drawtext) não há como gerar o vídeo de alerta
needs_ffmpeg = pytest.mark.skipif(shutil.which("ffmpeg") is None, reason="ffmpeg indisponível")

# < tests >────────────────────────────────────────────────────────────────────────────

def test_write_file_atomically_e_read_state_file_or_zero(tmp_path):
    lpth_state = tmp_path / "estado"

    lproc = _run_bash(tmp_path, f'read_state_file_or_zero "{lpth_state}"; '
                                f'write_file_atomically "{lpth_state}" 42; '
                                f'read_state_file_or_zero "{lpth_state}"')

    assert 0 == lproc.returncode, lproc.stderr
    assert ["0", "42"] == lproc.stdout.split()
    assert not (tmp_path / "estado.tmp").exists()

def test_set_mtime_from_filename_timestamp_usa_horario_utc_do_nome(tmp_path):
    lpth_frame = tmp_path / "S11161213_202604061750.jpg"
    lpth_frame.write_bytes(b"x")

    lproc = _run_bash(tmp_path, f'set_mtime_from_filename_timestamp "{lpth_frame}"')

    assert 0 == lproc.returncode, lproc.stderr

    ldt_expected = datetime.datetime(2026, 4, 6, 17, 50, tzinfo=datetime.timezone.utc)
    assert ldt_expected.timestamp() == lpth_frame.stat().st_mtime

@pytest.mark.parametrize("fs_file_name", ["sem_timestamp.jpg",          # sem dígitos
                                          "S11161213_2026040617.jpg",   # 10 dígitos
                                          "S11161213_202602301750.jpg"])  # 30/fev
def test_set_mtime_from_filename_timestamp_rejeita_nome_invalido(tmp_path, fs_file_name):
    lpth_frame = tmp_path / fs_file_name
    lpth_frame.write_bytes(b"x")

    lproc = _run_bash(tmp_path, f'set_mtime_from_filename_timestamp "{lpth_frame}"')

    assert 1 == lproc.returncode
    assert "[error]" in lproc.stderr

def test_delete_frames_beyond_max_count_mantem_as_mais_recentes(tmp_path):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)

    # 12 imagens, uma por minuto: frame_00 é a mais antiga
    for li_index in range(12):
        lpth_frame = lpth_raw / f"frame_{li_index:02d}.jpg"
        lpth_frame.write_bytes(b"x")
        os.utime(lpth_frame, (1_000_000 + li_index * 60, 1_000_000 + li_index * 60))

    # um download em andamento nunca é apagado nem contado
    (lpth_raw / ".tmp_frame_99.jpg").write_bytes(b"x")

    lproc = _run_bash(tmp_path, "delete_frames_beyond_max_count")

    assert 0 == lproc.returncode, lproc.stderr

    llst_remaining = sorted(lpth.name for lpth in lpth_raw.iterdir())
    assert [".tmp_frame_99.jpg"] + [f"frame_{li:02d}.jpg" for li in range(2, 12)] == llst_remaining

def test_list_frames_for_animation_ordem_cronologica(tmp_path):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)

    # mtimes fora da ordem alfabética: a ordem deve seguir o mtime
    for ls_name, li_mtime in [("b.jpg", 300), ("a.jpg", 200), ("c.jpg", 100)]:
        lpth_frame = lpth_raw / ls_name
        lpth_frame.write_bytes(MBY_VALID_IMAGE)
        os.utime(lpth_frame, (li_mtime, li_mtime))

    lproc = _run_bash(tmp_path, "list_frames_for_animation")

    assert 0 == lproc.returncode, lproc.stderr
    assert ["c.jpg", "a.jpg", "b.jpg"] == [pathlib.Path(ls).name for ls in lproc.stdout.split()]

def test_list_frames_for_animation_ignora_imagens_corrompidas(tmp_path):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)

    # 12 imagens (mtime = índice); as 3 mais novas e uma do meio corrompidas
    for li in range(12):
        lpth_frame = lpth_raw / f"frame_{li:02d}.jpg"
        lby_content = MBY_CORRUPTED_IMAGE if li in (5, 9, 10, 11) else MBY_VALID_IMAGE
        lpth_frame.write_bytes(lby_content)
        os.utime(lpth_frame, (li * 100, li * 100))

    lproc = _run_bash(tmp_path, "list_frames_for_animation")

    assert 0 == lproc.returncode, lproc.stderr
    # as GI_MAX_FILES (10) mais novas VÁLIDAS, em ordem cronológica: só há 8
    assert [f"frame_{li:02d}.jpg" for li in (0, 1, 2, 3, 4, 6, 7, 8)] == \
           [pathlib.Path(ls).name for ls in lproc.stdout.split()]

def test_list_frames_for_animation_so_corrompidas_lista_vazia(tmp_path):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)
    (lpth_raw / "a.jpg").write_bytes(MBY_CORRUPTED_IMAGE)

    lproc = _run_bash(tmp_path, "list_frames_for_animation")

    assert 0 == lproc.returncode, lproc.stderr
    assert "" == lproc.stdout.strip()

def test_update_idle_minutes_in_metrics_preserva_as_outras_chaves(tmp_path):
    lproc = _run_bash(tmp_path, 'write_animation_metrics 7; '
                                'update_idle_minutes_in_metrics 3; '
                                'update_idle_minutes_in_metrics 5; '
                                'cat "${G19_METRICS}"')

    assert 0 == lproc.returncode, lproc.stderr

    llst_lines = lproc.stdout.splitlines()
    assert "frames=7" == llst_lines[0]
    # last_update em UTC ISO 8601, legível por programa
    lmatch = re.fullmatch(r"last_update=(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ)", llst_lines[1])
    assert lmatch, llst_lines[1]
    ldt_update = datetime.datetime.strptime(lmatch[1], "%Y-%m-%dT%H:%M:%SZ") \
                         .replace(tzinfo=datetime.timezone.utc)
    assert abs(time.time() - ldt_update.timestamp()) < 60
    assert "idle_minutes=5" == llst_lines[2]
    assert 3 == len(llst_lines)

def test_build_remote_month_url_usa_mes_utc(tmp_path):
    # 2026-12-01 00:30 UTC = 2026-11-30 21:30 em -03: o mês certo é 12
    li_epoch = int(datetime.datetime(2026, 12, 1, 0, 30, tzinfo=datetime.timezone.utc).timestamp())

    # "date" falso: o date real, congelado nesse instante
    lproc = _run_bash(tmp_path,
                      f'date() {{ command date -d "@{li_epoch}" "$@"; }}; '
                      f'REMOTE_URL=http://x; build_remote_month_url',
                      {"TZ": "<-03>3"})

    assert 0 == lproc.returncode, lproc.stderr
    assert "http://x/2026/12/" == lproc.stdout.strip()

def test_list_remote_files_nao_trava_com_servidor_mudo(tmp_path, silent_server_url):
    lf_start = time.monotonic()

    lproc = _run_bash(tmp_path, f'GI_LIST_MAX_TIME_SEC=2; '
                                f'list_remote_files "{silent_server_url}/"')

    # o curl desiste (falha) em vez de esperar para sempre
    assert 0 != lproc.returncode
    assert "" == lproc.stdout.strip()
    assert time.monotonic() - lf_start < 15

def test_remove_stale_temporary_files_apaga_so_os_temporarios(tmp_path):
    lproc = _run_bash(tmp_path, 'touch "${G19_RAW}/.tmp_a.jpg" "${G19_RAW}/a.jpg" '
                                '      "${G19_OUT}/.tmp_animation.123.mp4" "${G19_OUT}/goes1913.mp4"; '
                                'remove_stale_temporary_files')

    assert 0 == lproc.returncode, lproc.stderr

    lpth_base = _base_dir(tmp_path)
    assert ["a.jpg"] == sorted(lpth.name for lpth in (lpth_base / "raw").iterdir())
    assert ["goes1913.mp4"] == sorted(lpth.name for lpth in (lpth_base / "output").iterdir())

@needs_ffmpeg
def test_alerta_substitui_mp4_e_gif_uma_vez_so(tmp_path):
    lpth_out = _base_dir(tmp_path) / "output"
    lpth_out.mkdir(parents=True)
    lpth_mp4 = lpth_out / "goes1913.mp4"
    lpth_gif = lpth_out / "goes1913.gif"

    # animação "velha" publicada
    lpth_mp4.write_bytes(b"animacao velha")
    lpth_gif.write_bytes(b"animacao velha")

    # última imagem em 1970 -> dados parados
    lproc = _run_bash(tmp_path, 'echo 0 > "${GS_LAST_EVENT_FILE}"; '
                                'check_data_staleness_and_alert; cat "${GS_ALERT_ACTIVE_FILE}"')

    assert 0 == lproc.returncode, lproc.stderr
    assert "1" == lproc.stdout.strip()
    assert b"ftyp" in lpth_mp4.read_bytes()[:16]
    assert lpth_gif.read_bytes().startswith(b"GIF8")
    assert ["goes1913.gif", "goes1913.mp4"] == sorted(lpth.name for lpth in lpth_out.iterdir())

    # alerta já ativo: a 2a verificação não recodifica nada
    lf_mp4_mtime, lf_gif_mtime = lpth_mp4.stat().st_mtime_ns, lpth_gif.stat().st_mtime_ns

    lproc = _run_bash(tmp_path, 'check_data_staleness_and_alert')

    assert 0 == lproc.returncode, lproc.stderr
    assert lf_mp4_mtime == lpth_mp4.stat().st_mtime_ns
    assert lf_gif_mtime == lpth_gif.stat().st_mtime_ns

# ffmpeg falso: cria o arquivo de saída (o último argumento) e retorna 0, ou
# falha (retorna 1) quando a saída termina num dos sufixos de FAIL_ON
_FAKE_FFMPEG = ('ffmpeg() { local ls_out="${@: -1}" ls_sfx; '
                'for ls_sfx in ${FAIL_ON:-}; do [[ "${ls_out}" == *"${ls_sfx}" ]] && return 1; done; '
                ': > "${ls_out}"; }; ')

@pytest.mark.parametrize("fs_fail_on, fs_expected_flag",
                         [("", "0"),            # MP4 e GIF publicados: alerta saiu
                          (".gif", "0"),        # só o MP4: o alerta não está mais inteiro
                          (".mp4 .png", "1")])  # nada publicado: o alerta continua lá
def test_flag_do_alerta_so_zera_quando_a_animacao_publica(tmp_path, fs_fail_on, fs_expected_flag):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)
    (lpth_raw / "S11161213_202611080100.jpg").write_bytes(MBY_VALID_IMAGE)

    # alerta publicado e dados recentes (chegou imagem agora)
    lproc = _run_bash(tmp_path, _FAKE_FFMPEG +
                                'echo 1 > "${GS_ALERT_ACTIVE_FILE}"; '
                                'date +%s > "${GS_LAST_EVENT_FILE}"; '
                                'encode_animation_from_newest_frames || true; '
                                'check_data_staleness_and_alert; '
                                'cat "${GS_ALERT_ACTIVE_FILE}"',
                      {"FAIL_ON": fs_fail_on})

    assert 0 == lproc.returncode, lproc.stderr
    assert fs_expected_flag == lproc.stdout.strip()

def test_alerta_republicado_se_dados_param_depois_de_publicacao_parcial(tmp_path):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)
    (lpth_raw / "S11161213_202611080100.jpg").write_bytes(MBY_VALID_IMAGE)

    # alerta ativo; a animação publica só o MP4; depois os dados param:
    # o alerta tem de ser publicado de novo (antes, com o flag ainda em 1, não era)
    lproc = _run_bash(tmp_path, _FAKE_FFMPEG +
                                'echo 1 > "${GS_ALERT_ACTIVE_FILE}"; '
                                'FAIL_ON=.gif; encode_animation_from_newest_frames || true; '
                                'FAIL_ON=; echo 0 > "${GS_LAST_EVENT_FILE}"; '
                                'check_data_staleness_and_alert; '
                                'cat "${GS_ALERT_ACTIVE_FILE}"')

    assert 0 == lproc.returncode, lproc.stderr
    assert "publicando vídeo de alerta" in lproc.stderr
    assert "1" == lproc.stdout.strip()

@needs_ffmpeg
def test_g19_run_com_servidor_mudo_encerra_e_ainda_publica_alerta(tmp_path, silent_server_url):
    ldct_env = dict(os.environ)
    ldct_env.update({"G19_PATH": str(tmp_path),
                     "REMOTE_URL": silent_server_url,
                     "GI_RUN_TIMEOUT_SEC": "2"})

    # última imagem há muito tempo (sem o arquivo, a 1a execução daria carência)
    lpth_state = _base_dir(tmp_path) / "state"
    lpth_state.mkdir(parents=True)
    (lpth_state / ".g19_last_event").write_text("0\n")

    lf_start = time.monotonic()

    lproc = subprocess.run(["bash", str(MPTH_ROOT / "g19_run.sh")], env=ldct_env,
                           capture_output=True, text=True, check=False, timeout=60)

    # o filho travado no curl foi encerrado pelo timeout (124)...
    assert 124 == lproc.returncode, lproc.stderr
    assert time.monotonic() - lf_start < 30
    assert "excederam 2 s" in lproc.stderr

    # ...e o watchdog rodou mesmo assim: alerta publicado em MP4 e GIF
    lpth_base = _base_dir(tmp_path)
    assert "1" == (lpth_base / "state" / ".g19.alert_active").read_text().strip()
    assert (lpth_base / "output" / "goes1913.mp4").is_file()
    assert (lpth_base / "output" / "goes1913.gif").is_file()

    # ...e o status para o painel registra o timeout e o alerta
    ldct_status = json.loads((lpth_base / "output" / "goes1913_status.json").read_text())
    assert 124 == ldct_status["work_status"]
    assert ldct_status["alert_active"] is True
    assert ldct_status["newest_frame_epoch"] is None

    # e a trava foi liberada: a execução seguinte não sai com "já em andamento"
    lproc = subprocess.run(["bash", str(MPTH_ROOT / "g19_run.sh")], env=ldct_env,
                           capture_output=True, text=True, check=False, timeout=60)

    assert "já em andamento" not in lproc.stderr

def test_todas_as_chamadas_ao_ffmpeg_usam_nostdin(tmp_path):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)
    (lpth_raw / "S11161213_202611080100.jpg").write_bytes(MBY_VALID_IMAGE)

    # ffmpeg falso que falha sem -nostdin: animação (MP4, paleta, GIF) e
    # alerta (MP4, GIF) só publicam se todas as 5 chamadas o passarem
    lproc = _run_bash(tmp_path,
                      'ffmpeg() { [[ " $* " == *" -nostdin "* ]] || return 1; : > "${@: -1}"; }; '
                      'encode_animation_from_newest_frames; '
                      'echo 0 > "${GS_LAST_EVENT_FILE}"; '
                      'check_data_staleness_and_alert; '
                      'cat "${GS_ALERT_ACTIVE_FILE}"')

    assert 0 == lproc.returncode, lproc.stderr
    assert "1" == lproc.stdout.strip()
    assert "sem texto" not in lproc.stderr

@pytest.mark.skipif(shutil.which("script") is None, reason="script (util-linux) indisponível")
def test_g19_run_de_um_terminal_nao_trava_no_ffmpeg(tmp_path):
    # índice remoto falso com uma imagem do horário corrente (fora da retenção
    # por idade nenhuma)
    ldt_now = datetime.datetime.now(datetime.timezone.utc)
    lpth_month = tmp_path / "remote" / ldt_now.strftime("%Y/%m")
    lpth_month.mkdir(parents=True)
    (lpth_month / f"S11161213_{ldt_now:%Y%m%d%H%M}.jpg").write_bytes(MBY_VALID_IMAGE)

    # ffmpeg falso que lê o stdin, como o real lê o teclado: rodado de um
    # terminal no grupo de processos do timeout (segundo plano), para com
    # SIGTTIN e a execução esgota o tempo
    lpth_bin = tmp_path / "bin"
    lpth_bin.mkdir()
    lpth_ffmpeg = lpth_bin / "ffmpeg"
    lpth_ffmpeg.write_text('#!/bin/bash\nread -r -t 20 _ || true\n: > "${@: -1}"\n')
    lpth_ffmpeg.chmod(0o755)

    lsrv = _serve_directory(tmp_path / "remote")

    ldct_env = dict(os.environ)
    ldct_env.update({"G19_PATH": str(tmp_path / "app"),
                     "REMOTE_URL": f"http://127.0.0.1:{lsrv.server_address[1]}",
                     "GI_RUN_TIMEOUT_SEC": "10",
                     "PATH": f"{lpth_bin}:{os.environ['PATH']}"})

    # script: roda g19_run.sh com um pseudo-terminal como terminal de controle
    try:
        lproc = subprocess.run(["script", "-qec", f"bash {MPTH_ROOT / 'g19_run.sh'}", "/dev/null"],
                               env=ldct_env, stdin=subprocess.DEVNULL,
                               capture_output=True, text=True, check=False, timeout=60)
    finally:
        lsrv.shutdown()

    assert 0 == lproc.returncode, lproc.stdout
    assert "excederam" not in lproc.stdout
    assert 0 == _read_status(tmp_path / "app")["work_status"]
    assert (_base_dir(tmp_path / "app") / "output" / "goes1913.mp4").is_file()

# ─────────────────────────────────────────────────────────────────────────────────────
# etapa 5: status para o painel
# ─────────────────────────────────────────────────────────────────────────────────────

def _read_status(fpth_app_root: pathlib.Path) -> dict:
    """
    lê o goes1913_status.json de um G19_PATH de teste
    """
    return json.loads((_base_dir(fpth_app_root) / "output" / "goes1913_status.json").read_text())

def test_write_status_file_com_imagem_e_alerta(tmp_path):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)

    # duas imagens: a mais nova (pelo mtime = captura) é a de 02:30 UTC
    li_newest = int(datetime.datetime(2026, 11, 8, 2, 30, tzinfo=datetime.timezone.utc).timestamp())
    for ls_name, li_mtime in [("S11161213_202611080220.jpg", li_newest - 600),
                              ("S11161213_202611080230.jpg", li_newest)]:
        lpth_frame = lpth_raw / ls_name
        lpth_frame.write_bytes(b"x")
        os.utime(lpth_frame, (li_mtime, li_mtime))

    lf_before = time.time()
    lproc = _run_bash(tmp_path, 'echo 1 > "${GS_ALERT_ACTIVE_FILE}"; '
                                'echo $(( $(date +%s) - 1800 )) > "${GS_LAST_EVENT_FILE}"; '
                                'write_status_file 0')

    assert 0 == lproc.returncode, lproc.stderr

    ldct_status = _read_status(tmp_path)
    assert lf_before - 2 <= ldct_status["generated_epoch"] <= time.time() + 2
    assert ldct_status["generated_utc"].endswith("Z")
    assert "2026-11-08T02:30:00Z" == ldct_status["newest_frame_utc"]
    assert li_newest == ldct_status["newest_frame_epoch"]
    assert 30 == ldct_status["idle_minutes"]
    assert ldct_status["alert_active"] is True
    assert 0 == ldct_status["work_status"]

def test_write_status_file_sem_imagens_usa_null(tmp_path):
    lproc = _run_bash(tmp_path, 'write_status_file 124')

    assert 0 == lproc.returncode, lproc.stderr

    ldct_status = _read_status(tmp_path)
    assert ldct_status["newest_frame_utc"] is None
    assert ldct_status["newest_frame_epoch"] is None
    assert ldct_status["alert_active"] is False
    assert 124 == ldct_status["work_status"]

# ─────────────────────────────────────────────────────────────────────────────────────
# g19_check.sh
# ─────────────────────────────────────────────────────────────────────────────────────

def _run_check(fpth_app_root: pathlib.Path, *fargs: str) -> subprocess.CompletedProcess:
    """
    executa g19_check.sh com G19_PATH apontando para o diretório de teste
    """
    ldct_env = dict(os.environ)
    ldct_env["G19_PATH"] = str(fpth_app_root)

    return subprocess.run(["bash", str(MPTH_ROOT / "g19_check.sh"), *fargs], env=ldct_env,
                          capture_output=True, text=True, check=False, timeout=60)

def _write_status(fpth_app_root: pathlib.Path, *, fi_age_min: int = 0, fv_alert: bool = False,
                  fi_work_status: int = 0) -> pathlib.Path:
    """
    grava um goes1913_status.json de teste (como o write_status_file)

    :returns: o caminho do arquivo
    """
    lpth_out = _base_dir(fpth_app_root) / "output"
    lpth_out.mkdir(parents=True, exist_ok=True)

    lpth_status = lpth_out / "goes1913_status.json"
    lpth_status.write_text(json.dumps({"generated_utc": "x",
                                       "generated_epoch": int(time.time()) - fi_age_min * 60,
                                       "newest_frame_utc": None,
                                       "newest_frame_epoch": None,
                                       "idle_minutes": 7,
                                       "alert_active": fv_alert,
                                       "work_status": fi_work_status}, indent=2))
    return lpth_status

@pytest.mark.parametrize("fdct_status, fi_expected_rc, fs_expected_prefix",
                         [({}, 0, "OK"),
                          ({"fv_alert": True}, 1, "WARNING"),
                          ({"fi_work_status": 124}, 1, "WARNING"),
                          ({"fi_age_min": 24}, 0, "OK"),           # dentro de GI_STATUS_MAX_AGE_MIN
                          ({"fi_age_min": 40}, 2, "CRITICAL"),     # pipeline parado
                          ({"fi_age_min": 40, "fv_alert": True}, 2, "CRITICAL")])
def test_g19_check_classifica_o_status(tmp_path, fdct_status, fi_expected_rc, fs_expected_prefix):
    _write_status(tmp_path, **fdct_status)

    lproc = _run_check(tmp_path)

    assert fi_expected_rc == lproc.returncode, lproc.stdout + lproc.stderr
    assert lproc.stdout.startswith(fs_expected_prefix)

def test_g19_check_status_ausente_ou_invalido_e_unknown(tmp_path):
    # ausente
    lproc = _run_check(tmp_path)

    assert 3 == lproc.returncode
    assert lproc.stdout.startswith("UNKNOWN")

    # inválido (ex.: cortado no meio)
    lpth_status = _write_status(tmp_path)
    lpth_status.write_text('{"generated_epoch": ')

    lproc = _run_check(tmp_path)

    assert 3 == lproc.returncode
    assert lproc.stdout.startswith("UNKNOWN")

def test_g19_check_le_status_por_url(tmp_path):
    lpth_status = _write_status(tmp_path, fv_alert=True)

    # serve o diretório de saída por HTTP, como o painel faria
    lsrv = _serve_directory(lpth_status.parent)

    try:
        ls_url = f"http://127.0.0.1:{lsrv.server_address[1]}"

        lproc = _run_check(tmp_path, f"{ls_url}/goes1913_status.json")
        assert 1 == lproc.returncode, lproc.stdout + lproc.stderr
        assert lproc.stdout.startswith("WARNING")

        # URL inexistente (404)
        lproc = _run_check(tmp_path, f"{ls_url}/nada.json")
        assert 3 == lproc.returncode

    finally:
        lsrv.shutdown()

# ─────────────────────────────────────────────────────────────────────────────────────
# tamanho da animação
# ─────────────────────────────────────────────────────────────────────────────────────

def _probe_size(fpth_video: pathlib.Path) -> tuple[int, int]:
    """
    largura e altura do 1o stream de vídeo (ffprobe)
    """
    ls_out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0",
                             "-show_entries", "stream=width,height", "-of", "csv=p=0",
                             str(fpth_video)],
                            capture_output=True, text=True, check=True).stdout
    li_width, li_height = ls_out.strip().split(",")
    return int(li_width), int(li_height)

@needs_ffmpeg
@pytest.mark.parametrize("fi_width, ftpl_expected",
                         [(200, (200, 152)),    # reduz; altura proporcional e PAR (151 -> 152)
                          (800, (400, 302))])   # nunca amplia
def test_animacao_reduzida_a_gi_animation_width(tmp_path, fi_width, ftpl_expected):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)

    # 3 quadros sintéticos 400x302
    for li in range(3):
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi",
                        "-i", "testsrc=size=400x302:rate=1", "-frames:v", "1",
                        str(lpth_raw / f"S11161213_20261108020{li}.jpg")], check=True)

    # quadros sintéticos são pequenos: desliga o filtro de imagens corrompidas
    lproc = _run_bash(tmp_path, f'GI_MIN_IMAGE_BYTES=0; GI_ANIMATION_WIDTH={fi_width}; '
                                f'encode_animation_from_newest_frames')

    assert 0 == lproc.returncode, lproc.stderr

    lpth_out = _base_dir(tmp_path) / "output"
    assert ftpl_expected == _probe_size(lpth_out / "goes1913.mp4")
    assert ftpl_expected == _probe_size(lpth_out / "goes1913.gif")


# ─────────────────────────────────────────────────────────────────────────────────────
# pendências menores: JPEG completo, links, primeira execução
# ─────────────────────────────────────────────────────────────────────────────────────

@pytest.mark.parametrize("fby_content, fv_invalid",
                         [(MBY_VALID_IMAGE, False),
                          (MBY_CORRUPTED_IMAGE, True),                    # pequena demais
                          (MBY_TRUNCATED_IMAGE, True),                    # sem FF D9 no fim
                          (b"x" * 2 + MBY_VALID_IMAGE[2:], True),         # sem FF D8 no início
                          (None, True)],                                  # não existe
                         ids=["valida", "pequena", "truncada", "sem_soi", "ausente"])
def test_is_image_invalid(tmp_path, fby_content, fv_invalid):
    lpth_image = tmp_path / "S11161213_202611080100.jpg"
    if fby_content is not None:
        lpth_image.write_bytes(fby_content)

    lproc = _run_bash(tmp_path, f'is_image_invalid "{lpth_image}" && echo invalida || echo valida')

    assert 0 == lproc.returncode, lproc.stderr
    assert ("invalida" if fv_invalid else "valida") == lproc.stdout.strip()

def test_list_frames_for_animation_ignora_jpeg_truncado(tmp_path):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)

    for ls_name, lby_content, li_mtime in [("a.jpg", MBY_VALID_IMAGE, 100),
                                           ("b.jpg", MBY_TRUNCATED_IMAGE, 200)]:
        lpth_frame = lpth_raw / ls_name
        lpth_frame.write_bytes(lby_content)
        os.utime(lpth_frame, (li_mtime, li_mtime))

    lproc = _run_bash(tmp_path, "list_frames_for_animation")

    assert 0 == lproc.returncode, lproc.stderr
    assert ["a.jpg"] == [pathlib.Path(ls).name for ls in lproc.stdout.split()]

def test_download_new_files_descarta_jpeg_truncado(tmp_path):
    # índice remoto falso no mês corrente (UTC), com uma imagem boa e uma truncada
    lpth_remote = tmp_path / "remote"
    lpth_month = lpth_remote / datetime.datetime.now(datetime.timezone.utc).strftime("%Y/%m")
    lpth_month.mkdir(parents=True)
    (lpth_month / "S11161213_202611080100.jpg").write_bytes(MBY_VALID_IMAGE)
    (lpth_month / "S11161213_202611080110.jpg").write_bytes(MBY_TRUNCATED_IMAGE)

    lsrv = _serve_directory(lpth_remote)

    try:
        lproc = _run_bash(tmp_path / "app",
                          f'REMOTE_URL=http://127.0.0.1:{lsrv.server_address[1]}; '
                          f'download_new_files; echo "novas=${{GI_NEW_FILE_COUNT}}"')
    finally:
        lsrv.shutdown()

    assert 0 == lproc.returncode, lproc.stderr
    assert "novas=1" == lproc.stdout.strip().splitlines()[-1]
    assert "JPEG incompleto" in lproc.stderr

    # só a boa chegou a raw/ (sem sobra do download descartado)
    assert ["S11161213_202611080100.jpg"] == \
           sorted(lpth.name for lpth in _raw_dir(tmp_path / "app").iterdir())

def test_link_frames_to_numbered_sequence_cria_links(tmp_path):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)
    larr_frames = []
    for li in range(3):
        lpth_frame = lpth_raw / f"S11161213_20261108010{li}.jpg"
        lpth_frame.write_bytes(MBY_VALID_IMAGE)
        larr_frames.append(str(lpth_frame))

    # o primeiro some antes da sequência: os outros fecham a numeração
    lproc = _run_bash(tmp_path, f'touch "${{G19_TEMP}}/frame_009.jpg"; '
                                f'rm "{larr_frames[0]}"; '
                                f'link_frames_to_numbered_sequence ' + " ".join(f'"{ls}"' for ls in larr_frames) +
                                '; echo "ligados=${GI_LINKED_FRAME_COUNT}"')

    assert 0 == lproc.returncode, lproc.stderr
    assert "ligados=2" == lproc.stdout.strip()

    lpth_temp = _base_dir(tmp_path) / "temp"
    # a sequência anterior (frame_009) foi apagada
    assert ["frame_000.jpg", "frame_001.jpg"] == sorted(lpth.name for lpth in lpth_temp.iterdir())
    for li, lpth_link in enumerate(sorted(lpth_temp.iterdir())):
        assert lpth_link.is_symlink()
        assert larr_frames[li + 1] == os.readlink(lpth_link)

def test_falha_no_link_aborta_a_animacao_sem_chamar_o_ffmpeg(tmp_path):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)
    (lpth_raw / "S11161213_202611080100.jpg").write_bytes(MBY_VALID_IMAGE)

    # "ln" falha; o "if !" do chamador desliga o set -e, como em produção
    lproc = _run_bash(tmp_path, 'ln() { return 1; }; '
                                'ffmpeg() { echo ffmpeg-chamado; }; '
                                'if ! encode_animation_from_newest_frames; then echo falhou; fi')

    assert 0 == lproc.returncode, lproc.stderr
    assert "falhou" == lproc.stdout.strip()
    assert "sequência de frames incompleta" in lproc.stderr

@needs_ffmpeg
def test_gif_nao_deixa_a_paleta_em_temp(tmp_path):
    lpth_raw = _raw_dir(tmp_path)
    lpth_raw.mkdir(parents=True)
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi",
                    "-i", "testsrc=size=64x48:rate=1", "-frames:v", "1",
                    str(lpth_raw / "S11161213_202611080100.jpg")], check=True)

    lproc = _run_bash(tmp_path, 'GI_MIN_IMAGE_BYTES=0; encode_animation_from_newest_frames')

    assert 0 == lproc.returncode, lproc.stderr
    assert not (_base_dir(tmp_path) / "temp" / "palette.png").exists()
    assert (_base_dir(tmp_path) / "output" / "goes1913.gif").is_file()

def test_primeira_execucao_nao_publica_alerta(tmp_path):
    # sem GS_LAST_EVENT_FILE (máquina nova): a contagem começa agora
    lproc = _run_bash(tmp_path, 'ffmpeg() { echo ffmpeg-chamado; return 1; }; '
                                'check_data_staleness_and_alert; '
                                'cat "${GS_LAST_EVENT_FILE}"; '
                                'read_state_file_or_zero "${GS_ALERT_ACTIVE_FILE}"')

    assert 0 == lproc.returncode, lproc.stderr
    assert "primeira execução" in lproc.stderr

    llst_lines = lproc.stdout.split()
    assert "ffmpeg-chamado" not in llst_lines
    assert abs(time.time() - int(llst_lines[0])) < 60
    assert "0" == llst_lines[1]

# ─────────────────────────────────────────────────────────────────────────────────────
# fonte do alerta e alerta sem texto
# ─────────────────────────────────────────────────────────────────────────────────────

def test_resolve_alert_font_file_usa_a_configurada(tmp_path):
    lpth_font = tmp_path / "minha.ttf"
    lpth_font.write_bytes(b"x")

    lproc = _run_bash(tmp_path, 'fc-match() { echo /nao/use.ttf; }; resolve_alert_font_file',
                      {"GS_ALERT_FONT_FILE": str(lpth_font)})

    assert 0 == lproc.returncode, lproc.stderr
    assert str(lpth_font) == lproc.stdout.strip()

def test_resolve_alert_font_file_configurada_ilegivel_cai_no_fc_match(tmp_path):
    lpth_font = tmp_path / "do_fontconfig.ttf"
    lpth_font.write_bytes(b"x")

    lproc = _run_bash(tmp_path, f'fc-match() {{ printf %s "{lpth_font}"; }}; resolve_alert_font_file',
                      {"GS_ALERT_FONT_FILE": "/nao/existe.ttf"})

    assert 0 == lproc.returncode, lproc.stderr
    assert str(lpth_font) == lproc.stdout.strip()
    assert "fonte do alerta ilegível" in lproc.stderr

def test_resolve_alert_font_file_sem_fc_match_usa_os_candidatos(tmp_path):
    lpth_font = tmp_path / "candidata.ttf"
    lpth_font.write_bytes(b"x")

    # fc-match não acha nada; o 1o candidato não existe, o 2o sim
    lproc = _run_bash(tmp_path, f'fc-match() {{ return 1; }}; '
                                f'GS_ALERT_FONT_CANDIDATES="/nao/existe.ttf:{lpth_font}"; '
                                f'resolve_alert_font_file')

    assert 0 == lproc.returncode, lproc.stderr
    assert str(lpth_font) == lproc.stdout.strip()

def test_resolve_alert_font_file_sem_nenhuma_fonte(tmp_path):
    lproc = _run_bash(tmp_path, 'fc-match() { return 1; }; '
                                'GS_ALERT_FONT_CANDIDATES="/nao/existe.ttf"; '
                                'resolve_alert_font_file || echo "rc=$?"')

    assert 0 == lproc.returncode, lproc.stderr
    assert "rc=1" == lproc.stdout.strip()

@pytest.mark.parametrize("fs_font_file, fv_has_fontfile", [("/f/x.ttf", True), ("", False)],
                         ids=["com_fonte", "sem_fonte"])
def test_build_alert_text_filter(tmp_path, fs_font_file, fv_has_fontfile):
    lproc = _run_bash(tmp_path, f'build_alert_text_filter "{fs_font_file}"')

    assert 0 == lproc.returncode, lproc.stderr

    ls_filter = lproc.stdout.strip()
    assert ls_filter.startswith("drawtext=")
    assert "text='IMAGEM GOES-19 INDISPONIVEL'" in ls_filter
    assert ("fontfile='/f/x.ttf':" in ls_filter) == fv_has_fontfile

def test_alerta_sem_texto_quando_o_drawtext_falha(tmp_path):
    lpth_out = _base_dir(tmp_path) / "output"

    # ffmpeg "sem libfreetype": falha com drawtext, funciona sem; registra o fundo usado
    lproc = _run_bash(tmp_path, 'ffmpeg() { local ls_out="${@: -1}"; '
                                '  [[ "$*" == *drawtext* ]] && return 1; '
                                '  echo "$*" > "${ls_out}"; }; '
                                'echo 0 > "${GS_LAST_EVENT_FILE}"; '
                                'check_data_staleness_and_alert; '
                                'cat "${GS_ALERT_ACTIVE_FILE}"')

    assert 0 == lproc.returncode, lproc.stderr
    assert "alerta sem texto" in lproc.stderr
    # alerta publicado (MP4 e GIF) e registrado como ativo
    assert "1" == lproc.stdout.strip()
    assert "c=darkred" in (lpth_out / "goes1913.mp4").read_text()
    assert "c=darkred" in (lpth_out / "goes1913.gif").read_text()
    assert ["goes1913.gif", "goes1913.mp4"] == sorted(lpth.name for lpth in lpth_out.iterdir())

def test_alerta_nem_sem_texto_nao_marca_o_flag(tmp_path):
    lproc = _run_bash(tmp_path, 'ffmpeg() { return 1; }; '
                                'echo 0 > "${GS_LAST_EVENT_FILE}"; '
                                'check_data_staleness_and_alert; '
                                'read_state_file_or_zero "${GS_ALERT_ACTIVE_FILE}"')

    assert 0 == lproc.returncode, lproc.stderr
    # nada publicado: o flag fica em 0 e a próxima execução tenta de novo
    assert "0" == lproc.stdout.strip()
    assert not (_base_dir(tmp_path) / "output" / "goes1913.mp4").exists()

@needs_ffmpeg
def test_alerta_com_fonte_resolvida_no_ffmpeg_real(tmp_path):
    lproc = _run_bash(tmp_path, 'ls_font="$(resolve_alert_font_file)" || '
                                '  { echo sem-fonte; exit 0; }; '
                                'echo "$ls_font"; '
                                'encode_alert_video_pair black "$(build_alert_text_filter "$ls_font")" && echo ok')

    assert 0 == lproc.returncode, lproc.stderr
    if lproc.stdout.strip() == "sem-fonte":
        pytest.skip("nenhuma fonte instalada neste host")

    assert "ok" == lproc.stdout.split()[-1], lproc.stderr
    assert (_base_dir(tmp_path) / "output" / "goes1913.gif").read_bytes().startswith(b"GIF8")

# < the end >──────────────────────────────────────────────────────────────────────────
