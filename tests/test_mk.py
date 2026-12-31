import os
from pathlib import Path
import shutil
import subprocess

import pytest


ROOT = Path(__file__).resolve().parents[1]
MK = ROOT / "scripts" / "mk"


def executable(path, script):
    path.write_text("#!/bin/sh\n" + script)
    path.chmod(0o755)
    return path


@pytest.fixture
def mk(tmp_path):
    tools = tmp_path / "bin"
    tools.mkdir()
    executable(tools / "bwrap", "printf '%s\\n' \"$@\"\n")
    for tool in ("cargo", "cmake", "make", "ninja"):
        executable(tools / tool, "exit 0\n")
    home = tmp_path / "home"
    home.mkdir()

    def run(cwd, *args, **settings):
        env = {
            "PATH": f"{tools}{os.pathsep}{os.defpath}",
            "HOME": str(home),
            "VIM_OLLAMA_MK_INFO": "1",
            **settings,
        }
        return subprocess.run(
            [MK, *args], cwd=cwd, env=env, text=True, capture_output=True
        )

    return run


def test_native_make_from_subdirectory_takes_precedence_over_cargo(tmp_path, mk):
    project = tmp_path / "project"
    child = project / "src" / "nested"
    child.mkdir(parents=True)
    (project / "Makefile").touch()
    (project / "Cargo.toml").touch()

    result = mk(child, "all")

    assert result.returncode == 0, result.stderr
    args = result.stdout.splitlines()
    assert args[0] == f"vim-ollama-mk: build: {project}"
    assert args[args.index("--chdir") + 1] == str(project)
    assert Path(args[args.index("--") + 1]).name == "make"


def test_cpu_topology_is_available_read_only(tmp_path, mk):
    (tmp_path / "Makefile").touch()

    result = mk(tmp_path)

    assert result.returncode == 0, result.stderr
    args = result.stdout.splitlines()
    mounts = {
        tuple(args[i + 1 : i + 3]) for i, arg in enumerate(args) if arg == "--ro-bind"
    }
    for path in ("/sys/devices/system/cpu", "/sys/devices/system/node"):
        assert ((path, path) in mounts) == Path(path).is_dir()
    assert ("/sys", "/sys") not in mounts


def test_cargo_ignores_stale_bld_and_mounts_only_target_writable(tmp_path, mk):
    project = tmp_path / "project"
    child = project / "src"
    child.mkdir(parents=True)
    (project / "Cargo.toml").touch()
    (project / "bld").mkdir()

    result = mk(
        child, "all", "--offline", "--package", "all", MK_INSTALL_PREFIX=str(project)
    )

    assert result.returncode == 0, result.stderr
    args = result.stdout.splitlines()
    assert args[0] == f"vim-ollama-mk: cargo: {project}"
    assert args[args.index("--chdir") + 1] == str(project)
    assert args[args.index("--") + 2 :] == ["build", "--offline", "--package", "all"]
    assert [args[i + 1] for i, arg in enumerate(args) if arg == "--bind"] == [
        str(project / "target")
    ]


def test_cmake_configures_from_subdirectory_and_reuses_build_tree(tmp_path, mk):
    project = tmp_path / "project"
    child = project / "src"
    child.mkdir(parents=True)
    (project / "CMakeLists.txt").touch()
    (child / "CMakeLists.txt").touch()
    build = project / "bld"

    result = mk(child, "cmake")

    assert result.returncode == 0, result.stderr
    args = result.stdout.splitlines()
    assert args[0] == f"vim-ollama-mk: build: {build}"
    assert args[args.index("-S") + 1] == str(project)
    assert args[args.index("-B") + 1] == str(build)
    assert f"-DCMAKE_INSTALL_PREFIX={build / 'install'}" in args

    (build / "CMakeCache.txt").write_text(f"CMAKE_HOME_DIRECTORY:INTERNAL={project}\n")
    (build / "compile_commands.json").touch()
    (build / "Makefile").touch()
    build_child = build / "src"
    build_child.mkdir()
    (build_child / "Makefile").touch()

    result = mk(build_child)

    assert result.returncode == 0, result.stderr
    args = result.stdout.splitlines()
    assert args[args.index("--chdir") + 1] == str(build)
    assert Path(args[args.index("--") + 1]).name == "make"


def test_cmake_reuses_a_sibling_build_only_if_it_matches_the_source(tmp_path, mk):
    source = tmp_path / "source"
    child = source / "src"
    child.mkdir(parents=True)
    (source / "CMakeLists.txt").touch()
    build = tmp_path / "bld"
    build.mkdir()
    cache = build / "CMakeCache.txt"
    cache.write_text(f"CMAKE_HOME_DIRECTORY:INTERNAL={source}\n")
    (build / "compile_commands.json").touch()
    (build / "build.ninja").touch()

    result = mk(child)
    assert result.returncode == 0, result.stderr
    assert result.stdout.splitlines()[0] == f"vim-ollama-mk: build: {build}"

    cache.write_text("CMAKE_HOME_DIRECTORY:INTERNAL=/another-project\n")
    result = mk(child, "cmake")
    assert result.returncode == 0, result.stderr
    assert result.stdout.splitlines()[0] == f"vim-ollama-mk: build: {source / 'bld'}"


@pytest.mark.parametrize("layout", ["src", "output/src"])
def test_cmake_preserves_git_source_layout(tmp_path, mk, layout):
    source = tmp_path / layout
    child = source / "nested"
    child.mkdir(parents=True)
    (tmp_path / ".git").touch()
    (source / "CMakeLists.txt").touch()

    result = mk(child, "cmake")

    assert result.returncode == 0, result.stderr
    args = result.stdout.splitlines()
    assert args[args.index("-S") + 1] == str(source)
    assert args[args.index("-B") + 1] == str(source.parent / "bld")


@pytest.mark.parametrize(
    "name, artifact", [("Cargo.toml", "target"), ("CMakeLists.txt", "bld")]
)
def test_build_directory_cannot_redirect_into_sources(tmp_path, mk, name, artifact):
    (tmp_path / name).touch()
    sources = tmp_path / "src"
    sources.mkdir()
    (tmp_path / artifact).symlink_to(sources, target_is_directory=True)

    result = mk(tmp_path)

    assert result.returncode != 0
    assert "must not redirect through a symlink" in result.stderr


@pytest.mark.skipif(shutil.which("vim") is None, reason="requires Vim")
def test_vim_build_preserves_exit_status_options_and_diagnostic_paths(tmp_path):
    project = tmp_path / "project with spaces"
    child = project / "src"
    child.mkdir(parents=True)
    (child / "main.rs").touch()
    (project / "main.c").touch()
    executable(child / "rust-build", """\
printf 'vim-ollama-mk: cargo: %s\\n' "$(cd .. && pwd -P)"
printf '%s\\n' 'error[E0308]: mismatched types' ' --> src/main.rs:1:26' >&2
exit 101
""")
    executable(child / "failed-build", """\
printf 'vim-ollama-mk: cargo: %s\\n' "$(cd .. && pwd -P)"
printf '%s\\n' 'bwrap: launch failed' >&2
exit 12
""")
    executable(child / "native-build", """\
printf 'vim-ollama-mk: build: %s\\n' "$(cd .. && pwd -P)"
printf '%s\\n' 'main.c:4:2: error: expected expression' >&2
exit 2
""")
    plugin = (ROOT / "plugin" / "ollama.vim").read_text()
    cargo_default = plugin.split("if !exists('g:ollama_cargo_errorformat')", 1)[1]
    cargo_default = cargo_default.split("\nendif", 1)[0]
    check = tmp_path / "check.vim"
    check.write_text(cargo_default + r"""
execute 'source ' . fnameescape($OLLAMA_TEST_ROOT . '/autoload/ollama/edit.vim')
let script_entry = filter(split(execute('scriptnames'), "\n"), 'stridx(v:val, "/autoload/ollama/edit.vim") >= 0')[0]
let prefix = '<SNR>' . str2nr(script_entry) . '_'
let Run = function(prefix . 'RunInitialMake')
let &l:errorformat = '%f:%l:%c: %m'
let global_efm = &g:errorformat
let &shellpipe = '2>&1| tee'
let g:ollama_edit_cwd = '/not-the-current-project'

setlocal makeprg=./rust-build
let result = Run()
call assert_equal(101, result.status)
call assert_equal('main.rs', result.diagnostics[0].filename)
call assert_equal(26, result.diagnostics[0].col)
call assert_equal('%f:%l:%c: %m', &l:errorformat)
call assert_equal(global_efm, &g:errorformat)

setlocal makeprg=./failed-build
let result = Run()
call assert_equal(12, result.status)
call assert_equal([], result.diagnostics)
call assert_equal('bwrap: launch failed', result.output)

setlocal makeprg=./native-build
let result = Run()
call assert_equal(2, result.status)
call assert_equal(fnamemodify('../main.c', ':p'), result.diagnostics[0].filename)
call assert_equal(2, result.diagnostics[0].col)

function! ollama#edit#SubmitMakeResult(request_id, result) abort
    let g:async_result = a:result
endfunction
let state = {'cwd': getcwd(), 'errorformat': &errorformat, 'output': [], 'target': '[default]'}
let job = job_start(['./rust-build'], {
            \ 'err_io': 'out',
            \ 'out_cb': function(prefix . 'CollectMakeOutput', [state]),
            \ 'exit_cb': function(prefix . 'MakeExited', ['test', state]),
            \ 'close_cb': function(prefix . 'MakeClosed', ['test', state]),
            \ })
let started = reltime()
while !exists('g:async_result') && reltimefloat(reltime(started)) < 3
    sleep 10m
endwhile
call assert_false(get(g:, 'async_result', {'ok': 1}).ok)
call assert_equal('main.rs', g:async_result.diagnostics[0].filename)
call assert_equal(26, g:async_result.diagnostics[0].col)

call writefile(v:errors, $OLLAMA_TEST_ERRORS)
if !empty(v:errors)
    cquit
endif
qa!
""")
    errors = tmp_path / "errors"
    log = tmp_path / "vim.log"
    result = subprocess.run(
        ["vim", "-Nu", "NONE", "-i", "NONE", "-n", "-es", f"-V1{log}", "-S", check],
        cwd=child,
        env={
            **os.environ,
            "OLLAMA_TEST_ROOT": str(ROOT),
            "OLLAMA_TEST_ERRORS": str(errors),
        },
        text=True,
        capture_output=True,
        timeout=10,
    )
    assert result.returncode == 0, result.stderr + (
        errors.read_text() if errors.exists() else ""
    )
