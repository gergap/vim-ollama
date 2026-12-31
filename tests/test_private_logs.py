import os
from pathlib import Path
import stat
import sys

import pytest

sys.path.insert(0, str(Path(__file__).parents[1] / "python"))
from OllamaLogger import OllamaLogger


@pytest.mark.skipif(os.name != "posix", reason="Unix permissions")
def test_private_logs_after_rotation(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    logger = OllamaLogger(log_level=OllamaLogger.DEBUG)
    path = tmp_path / ".cache/vim-ollama/logs/ollama.log"
    try:
        logger.debug("before")
        logger.fh.doRollover()
        logger.debug("after")
        assert stat.S_IMODE(path.parent.stat().st_mode) == 0o700
        for file in (path, Path(str(path) + ".1")):
            assert stat.S_IMODE(file.stat().st_mode) == 0o600
        logger.setLevel(0)
        logger.debug("disabled")
        assert "disabled" not in path.read_text()
    finally:
        logger.fh.close()


@pytest.mark.skipif(os.name != "posix", reason="Unix permissions")
def test_shared_log_directory_is_not_used(tmp_path):
    shared = tmp_path / "logs"
    shared.mkdir()
    shared.chmod(0o755)
    assert OllamaLogger(shared).fh is None
    assert not list(shared.iterdir())
