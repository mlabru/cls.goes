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
import os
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
MBY_VALID_IMAGE = b"x" * (100 * 1024)
MBY_CORRUPTED_IMAGE = b"x" * (100 * 1024 - 1)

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
    assert llst_lines[1].startswith("last_update=")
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

    # sem GS_LAST_EVENT_FILE: nunca chegou imagem -> dados parados
    lproc = _run_bash(tmp_path, 'check_data_staleness_and_alert; cat "${GS_ALERT_ACTIVE_FILE}"')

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

    # e a trava foi liberada: a execução seguinte não sai com "já em andamento"
    lproc = subprocess.run(["bash", str(MPTH_ROOT / "g19_run.sh")], env=ldct_env,
                           capture_output=True, text=True, check=False, timeout=60)

    assert "já em andamento" not in lproc.stderr

# < the end >──────────────────────────────────────────────────────────────────────────
