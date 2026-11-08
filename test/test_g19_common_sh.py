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
import subprocess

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
def _run_bash(fpth_app_root: pathlib.Path, fs_commands: str) -> subprocess.CompletedProcess:
    """
    executa comandos bash depois de carregar g19_cfg.sh e g19_common.sh

    :param fpth_app_root: G19_PATH do teste (diretório temporário)
    :param fs_commands: comandos a executar (ex.: "ensure_directories")

    :returns: o processo concluído (returncode, stdout, stderr)
    """
    ldct_env = dict(os.environ)
    ldct_env["G19_PATH"] = str(fpth_app_root)

    ls_script = (f'set -euo pipefail; '
                 f'source "{MPTH_ROOT}/g19_cfg.sh"; '
                 f'source "{MPTH_ROOT}/g19_common.sh"; '
                 f'ensure_directories; '
                 f'{fs_commands}')

    return subprocess.run(["bash", "-c", ls_script], env=ldct_env,
                          capture_output=True, text=True, check=False)

# ─────────────────────────────────────────────────────────────────────────────────────
def _raw_dir(fpth_app_root: pathlib.Path) -> pathlib.Path:
    """
    G19_RAW correspondente a um G19_PATH de teste
    """
    return fpth_app_root / "data" / "goes19" / "13" / "raw"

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

# < the end >──────────────────────────────────────────────────────────────────────────
