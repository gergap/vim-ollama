from pathlib import Path
import shutil
import subprocess

import pytest


@pytest.mark.skipif(not shutil.which("vim"), reason="requires Vim")
def test_vim_checker_paths(tmp_path):
    root = tmp_path / "workspace"
    (root / "src").mkdir(parents=True)
    (root / "src/example.py").touch()
    (root / "alias").symlink_to(root / "src", target_is_directory=True)
    (root / "file.py").symlink_to(root / "src/example.py")
    script = tmp_path / "check.vim"
    script.write_text(r"""
let sid = getscriptinfo({'name': 'autoload/ollama/edit.vim'})[0].sid
let Check = function('<SNR>' .. sid .. '_CheckerPath')
call assert_equal('./src/example.py', Check(getcwd(), 'src/example.py'))
for path in ['alias/example.py', 'file.py', 'src/../src/example.py', 'src', '/absolute']
    try
        call Check(getcwd(), path)
        call assert_report('accepted invalid path: ' .. path)
    catch /^checker path/
    endtry
endfor
if !empty(v:errors) | cquit | endif
qa!
""")
    edit = Path(__file__).resolve().parents[1] / "autoload/ollama/edit.vim"
    subprocess.run(["vim", "-Nu", "NONE", "-i", "NONE", "-n", "-es", "-V1",
                    "-S", str(edit), "-S", str(script)], cwd=root, check=True, timeout=10)
