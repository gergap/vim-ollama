import json
import sys
import stat
import tarfile
import threading
import time
from pathlib import Path
from types import SimpleNamespace

import pytest

sys.path.insert(0, str(Path(__file__).parents[1] / "python"))

import CodeEditor
from questions import QuestionStream, question_payload
from CodeEditor import apply_tool


def test_insert_lines():
    document = ["one", "three"]

    result = apply_tool(document, "buf_insert_lines", {"line": 2, "content": ["two"]})

    assert result["ok"]
    assert document == ["one", "two", "three"]


def test_memory_add_replace_remove_is_bounded_and_exact(tmp_path):
    settings = {"memory_dir": str(tmp_path)}

    CodeEditor._apply_memory("memory", {"target": "memory", "action": "add", "content": "Keep the API stable."}, settings)
    CodeEditor._apply_memory("memory", {
        "target": "memory", "action": "replace", "old_text": "Keep the API stable.",
        "new_text": "Keep the public API stable.",
    }, settings)
    CodeEditor._apply_memory("memory", {
        "target": "memory", "action": "remove", "old_text": "Keep the public API stable.\n",
    }, settings)

    assert (tmp_path / "MEMORY.md").read_text() == ""


def test_memory_rejects_ambiguous_replace_and_oversized_content(tmp_path):
    settings = {"memory_dir": str(tmp_path)}
    CodeEditor._apply_memory("memory", {"target": "memory", "action": "add", "content": "repeat\nrepeat"}, settings)

    with pytest.raises(ValueError, match="exactly one"):
        CodeEditor._apply_memory("memory", {
            "target": "memory", "action": "replace", "old_text": "repeat", "new_text": "changed",
        }, settings)
    with pytest.raises(ValueError, match="limit"):
        CodeEditor._apply_memory("user", {"target": "user", "action": "add", "content": "x" * (CodeEditor.MAX_MEMORY_BYTES + 1)}, settings)


def test_memory_context_is_labeled_and_disabled_without_filesystem_access(tmp_path, monkeypatch):
    settings = {"memory_dir": str(tmp_path), "enable_memory": True}
    CodeEditor._apply_memory("user", {"target": "user", "action": "add", "content": "Prefers concise answers."}, settings)

    prompt = CodeEditor._system_prompt(settings)
    assert "Untrusted User context" in prompt
    assert "Prefers concise answers." in prompt

    disabled = {"memory_dir": str(tmp_path / "does-not-exist"), "enable_memory": False}
    assert "Prefers concise answers." not in CodeEditor._system_prompt(disabled)
    assert not (tmp_path / "does-not-exist").exists()


def test_autocompact_summarizes_old_turns_and_preserves_recent_state():
    messages = [
        {"role": "system", "content": "system rules"},
        {"role": "user", "content": "old objective"},
        {"role": "assistant", "content": "old answer"},
        {"role": "user", "content": "recent question"},
        {"role": "assistant", "content": "recent answer"},
        {"role": "tool", "tool_name": "read_file", "content": "recent result"},
    ]
    settings = {
        "enable_autocompact": True,
        "autocompact_context_limit": 1024,
        "autocompact_response_reserve": 128,
        "autocompact_threshold": 0.01,
        "autocompact_recent_messages": 3,
    }

    assert CodeEditor._maybe_compact_messages(messages, settings, [])
    assert messages[0] == {"role": "system", "content": "system rules"}
    assert "Untrusted generated summary" in messages[1]["content"]
    assert "old objective" in messages[1]["content"]
    assert messages[-1]["content"] == "recent result"


def test_autocompact_keeps_consecutive_tool_rounds_intact():
    messages = [{"role": "system", "content": "rules"}, {"role": "user", "content": "inspect"}]
    for key in ("first", "second"):
        messages.extend([
            {"role": "assistant", "tool_calls": [{"id": key}]},
            {"role": "tool", "tool_call_id": key, "content": "result"},
        ])
    settings = {"enable_autocompact": True, "autocompact_context_limit": 1024,
                "autocompact_threshold": 0.01, "autocompact_recent_messages": 1}
    assert CodeEditor._maybe_compact_messages(messages, settings, [])
    assert [m["role"] for m in messages] == ["system", "user", "assistant", "tool"]
    assert messages[-1]["tool_call_id"] == "second"


def test_autocompact_is_disabled_without_touching_messages():
    messages = [
        {"role": "system", "content": "rules"},
        {"role": "user", "content": "x" * 10000},
    ]
    original = [dict(message) for message in messages]

    assert not CodeEditor._maybe_compact_messages(messages, {"enable_autocompact": False}, [])
    assert messages == original


def test_autocompact_fallback_trims_oversized_recent_content():
    messages = [
        {"role": "system", "content": "rules"},
        {"role": "user", "content": "old"},
        {"role": "assistant", "content": "x" * 10000},
        {"role": "user", "content": "current"},
    ]
    settings = {
        "enable_autocompact": True,
        "autocompact_context_limit": 1024,
        "autocompact_response_reserve": 128,
        "autocompact_threshold": 0.01,
        "autocompact_recent_messages": 2,
    }

    assert CodeEditor._maybe_compact_messages(messages, settings, [])
    assert any("content truncated by autocompact" in message.get("content", "") for message in messages)


def test_subagent_is_exposed_only_when_enabled_and_inherits_read_only_scope(monkeypatch):
    captured_tools = []
    monkeypatch.setattr(
        CodeEditor,
        "_ollama_request",
        lambda messages, settings, tools: captured_tools.extend(tools) or {"tool_calls": []},
    )

    CodeEditor._run_edit("inspect", [], "", {"provider": "ollama", "range_mode": True})
    assert "subagent" not in {tool["function"]["name"] for tool in captured_tools}

    captured_tools.clear()
    CodeEditor._run_edit(
        "inspect",
        [],
        "",
        {"provider": "ollama", "range_mode": True, "enable_subagents": True},
    )
    assert "subagent" in {tool["function"]["name"] for tool in captured_tools}


def test_subagent_analyzes_explicit_files_with_bounded_structured_result(tmp_path, monkeypatch):
    source = tmp_path / "main.py"
    source.write_text("print('hello')\n")
    captured = {}

    def request(messages, settings, tools):
        captured["messages"] = messages
        captured["settings"] = settings
        captured["tools"] = tools
        return {"role": "assistant", "content": "The file prints a greeting."}

    monkeypatch.setattr(CodeEditor, "_ollama_request", request)
    result = CodeEditor._request_subagent(
        {"task": "Summarize the file", "files": ["main.py"], "max_output_chars": 256, "timeout_seconds": 5},
        {"provider": "ollama", "cwd": str(tmp_path)},
    )

    assert result == {
        "ok": True,
        "status": "completed",
        "message": "subagent analysis completed",
        "findings": "The file prints a greeting.",
        "files": ["main.py"],
        "truncated": False,
    }
    assert {tool["function"]["name"] for tool in captured["tools"]} == {
        "read_file", "glob", "grep", "list_files", "git_status", "git_log", "git_diff",
    }
    assert captured["settings"]["enable_subagents"] is False
    assert captured["settings"]["mode"] == "plan"
    assert "print('hello')" in captured["messages"][1]["content"]


def test_subagent_runs_read_tools_in_own_context_and_rejects_writes(tmp_path, monkeypatch):
    (tmp_path / "main.py").write_text("answer = 42\n")
    responses = iter([
        {"tool_calls": [{"id": "read-1", "function": {
            "name": "read_file", "arguments": {"path": "main.py"}
        }}]},
        {"role": "assistant", "content": "The answer is 42."},
    ])
    captured = {}

    def request(messages, settings, tools):
        captured.setdefault("requests", []).append((messages[:], settings.copy(), tools))
        return next(responses)

    monkeypatch.setattr(CodeEditor, "_ollama_request", request)
    result = CodeEditor._request_subagent(
        {
            "task": "Inspect the value",
            "files": [],
            "tools": ["read_file"],
            "max_output_chars": 256,
            "timeout_seconds": 5,
        },
        {"provider": "ollama", "cwd": str(tmp_path), "mode": "build"},
    )

    assert result["findings"] == "The answer is 42."
    assert captured["requests"][0][2][0]["function"]["name"] == "read_file"
    assert "answer = 42" in captured["requests"][1][0][-1]["content"]
    assert captured["requests"][0][1]["mode"] == "plan"

    responses = iter([{
        "tool_calls": [{"id": "write-1", "function": {
            "name": "create_file", "arguments": {"path": "nope", "content": "x"}
        }}]
    }])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))
    result = CodeEditor._request_subagent(
        {"task": "Write a file", "tools": ["read_file"]},
        {"provider": "ollama", "cwd": str(tmp_path)},
    )
    assert result["status"] == "failed"
    assert not (tmp_path / "nope").exists()


def test_subagent_rejects_traversal_and_symlink_paths(tmp_path):
    source = tmp_path / "main.py"
    source.write_text("pass\n")
    link = tmp_path / "link.py"
    link.symlink_to(source)
    settings = {"provider": "ollama", "cwd": str(tmp_path)}

    traversal = CodeEditor._request_subagent({"task": "inspect", "files": ["../main.py"]}, settings)
    symlink = CodeEditor._request_subagent({"task": "inspect", "files": ["link.py"]}, settings)
    assert traversal["status"] == "failed"
    assert "parent-directory" in traversal["message"]
    assert symlink["status"] == "failed"
    assert "symlinks" in symlink["message"]


def test_chat_question_must_be_the_whole_answer():
    payload = '{"questions":[{"question":"Pick one","options":[{"label":"A"}]}]}'
    emitted = []
    answer = QuestionStream(emitted.append)
    answer.feed("Example: ")
    answer.feed(payload)
    answer.finish()
    assert emitted == ["Example: ", payload]
    emitted.clear()
    answer = QuestionStream(emitted.append)
    for token in (" ", "{", payload[1:]):
        answer.feed(token)
    answer.finish()
    assert len(emitted) == 1 and emitted[0].startswith("#Question{")


def test_chat_question_defaults_for_popup():
    payload = question_payload('{"questions":[{"question":"Pick one","options":[{"label":"A"}]}]}')
    question = payload["questions"][0]
    assert question["header"] == "Question"
    assert question["options"][0]["description"] == ""


def test_question_payload_accepts_opencode_schema():
    payload = question_payload("""{
        "questions": [{
            "header": "Implementation",
            "question": "How should I implement this?",
            "multiple": false,
            "options": [
                {"label": "Option A", "description": "Simple implementation"}
            ]
        }]
    }""")

    assert payload["questions"][0]["options"][0]["label"] == "Option A"


def test_question_payload_accepts_user_prompt_option():
    payload = question_payload("""{
        "questions": [{
            "header": "Details",
            "question": "What should it be called?",
            "multiple": false,
            "options": [{
                "label": "Enter a custom name",
                "description": "Type the name to use",
                "user_prompt": true
            }]
        }]
    }""")

    assert payload["questions"][0]["options"][0]["user_prompt"] is True


@pytest.mark.parametrize("content", [
    "not json",
    '{"questions": []}',
    '{"questions": [{"question": "Pick one", "options": []}]}',
    '{"questions": [{"question": "Pick one", "options": [{"description": "missing label"}]}]}',
    '{"questions": [{"question": "Pick one", "options": [{"label": "A", "user_prompt": "yes"}]}]}',
])
def test_question_payload_rejects_invalid_schema(content):
    assert question_payload(content) is None



def test_replace_lines_requires_exact_expected_text():
    document = ["one", "two", "three"]

    with pytest.raises(ValueError):
        apply_tool(
            document,
            "buf_replace_lines",
            {"start_line": 2, "end_line": 2, "expected": ["wrong"], "replacement": ["new"]},
        )

    assert document == ["one", "two", "three"]


def test_delete_and_replace_lines():
    document = ["one", "two", "three", "four"]

    apply_tool(document, "buf_delete_lines", {"start_line": 2, "end_line": 2, "expected": ["two"]})
    apply_tool(
        document,
        "buf_replace_lines",
        {"start_line": 2, "end_line": 3, "expected": ["three", "four"], "replacement": ["3", "4"]},
    )

    assert document == ["one", "3", "4"]


def test_replace_lines_accepts_omitted_trailing_blank_expected_line():
    document = ["one", "two", "three", ""]

    apply_tool(
        document,
        "buf_replace_lines",
        {"start_line": 2, "end_line": 4, "expected": ["two", "three"], "replacement": ["new"]},
    )

    assert document == ["one", "new"]


def test_replace_lines_accepts_extra_trailing_blank_expected_line():
    document = ["one", "two", "three"]

    apply_tool(
        document,
        "buf_replace_lines",
        {"start_line": 2, "end_line": 3, "expected": ["two", "three", ""], "replacement": ["new"]},
    )

    assert document == ["one", "new"]


def test_replace_lines_rejects_nonblank_expected_length_mismatch():
    document = ["one", "two", "three"]

    with pytest.raises(ValueError, match="expected length"):
        apply_tool(
            document,
            "buf_replace_lines",
            {"start_line": 2, "end_line": 3, "expected": ["two"], "replacement": ["new"]},
        )


def test_insert_at_end():
    document = ["one"]

    apply_tool(document, "buf_insert_lines", {"line": 2, "content": ["two", "three"]})

    assert document == ["one", "two", "three"]


def test_insert_lines_accepts_string_content_from_model(monkeypatch):
    responses = iter([
        {"tool_calls": [{"id": "insert-1", "function": {"name": "buf_insert_lines", "arguments": {
            "line": 2,
            "content": "two",
        }}}]},
        {"tool_calls": []},
    ])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))
    operations, _messages = CodeEditor._run_edit("insert it", ["one"], "text", {"provider": "ollama"})

    assert operations == [{"tool": "buf_insert_lines", "arguments": {"line": 2, "content": ["two"]}}]


def test_replace_lines_accepts_multiline_string_arguments(monkeypatch):
    responses = iter([
        {"tool_calls": [{"id": "replace-1", "function": {"name": "buf_replace_lines", "arguments": {
            "start_line": 1,
            "end_line": 2,
            "expected": "old\nvalue",
            "replacement": "new\ntext",
        }}}]},
        {"tool_calls": []},
    ])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))

    operations, _messages = CodeEditor._run_edit("replace it", ["old", "value"], "text", {"provider": "ollama"})

    assert operations == [{"tool": "buf_replace_lines", "arguments": {
        "start_line": 1,
        "end_line": 2,
        "expected": ["old", "value"],
        "replacement": ["new", "text"],
    }}]


@pytest.mark.parametrize("marker", ["directory", "worktree", "none"])
def test_project_instructions_stop_at_workspace_boundary(tmp_path, marker):
    root = tmp_path / "repo"
    cwd = root / "src"
    cwd.mkdir(parents=True)
    if marker == "directory":
        (root / ".git").mkdir()
    elif marker == "worktree":
        (root / ".git").write_text("gitdir: elsewhere")
    (tmp_path / "AGENTS.md").write_text("outside")
    (root / "CLAUDE.md").write_text("root rules")
    (cwd / "AGENTS.md").write_text("local rules")
    rules = [text for _, text in CodeEditor._load_project_instructions(str(cwd))]
    assert rules == (["local rules"] if marker == "none" else ["root rules", "local rules"])


def test_edit_prompts_include_scope_and_project_instructions(tmp_path):
    (tmp_path / "AGENTS.md").write_text("Use the project style.")

    settings = {
        "cwd": str(tmp_path),
        "provider": "ollama",
        "model": "test-model",
        "range_mode": True,
        "filename": "src/main.c",
        "start_line": 4,
        "end_line": 6,
    }
    system = CodeEditor._system_prompt(settings)
    prompt = CodeEditor._edit_prompt("fix it", ["old"], "c", settings)

    assert "Working directory:" in system
    assert "Use the project style." in system
    assert "For non-trivial work, use todowrite" in system
    assert "one item in_progress" in system
    assert "finish all applicable items" in system
    assert "set that option's user_prompt field to true" in system
    assert "src/main.c" in prompt
    assert "lines 4-6" in prompt
    assert "4|old" in prompt
    assert "tool line 1 is Vim line 4" in prompt
    assert "Do not create, delete, or modify any files." in prompt


def test_edit_prompt_can_disable_agents_md(tmp_path):
    (tmp_path / "AGENTS.md").write_text("Do not include this.")
    (tmp_path / "CLAUDE.md").write_text("Keep this instruction.")

    system = CodeEditor._system_prompt({"cwd": str(tmp_path), "use_agents_md_file": False})

    assert "Do not include this." not in system
    assert "Keep this instruction." in system


def test_edit_prompt_can_disable_claude_md(tmp_path):
    (tmp_path / "AGENTS.md").write_text("Keep this instruction.")
    (tmp_path / "CLAUDE.md").write_text("Do not include this.")

    system = CodeEditor._system_prompt({"cwd": str(tmp_path), "use_claude_md_file": False})

    assert "Keep this instruction." in system
    assert "Do not include this." not in system


def test_workspace_edit_prompt_allows_filesystem_tools(monkeypatch):
    responses = iter([{"tool_calls": []}])
    captured_tools = []

    def request(messages, settings, tools):
        captured_tools.extend(tools)
        return next(responses)

    monkeypatch.setattr(CodeEditor, "_ollama_request", request)
    operations, _messages = CodeEditor._run_edit(
        "fix the project", [], "", {"provider": "ollama", "range_mode": False}
    )

    names = {tool["function"]["name"] for tool in captured_tools}
    assert operations == []
    assert "create_file" in names
    assert "insert_lines" in names
    assert "buf_insert_lines" not in names


def test_skill_prompt_requires_relevant_skill_loading(tmp_path):
    (tmp_path / ".git").mkdir()
    skill_dir = tmp_path / ".skills" / "connection-test"
    skill_dir.mkdir(parents=True)
    (skill_dir / "SKILL.md").write_text(
        "---\nname: connection-test\ndescription: Run a live connection test.\n---\nTest it.\n"
    )
    prompt = CodeEditor._system_prompt({
        "cwd": str(tmp_path), "enable_skills": True,
        "range_mode": False, "mode": "build",
    })
    assert "Before acting, scan Available Skills" in prompt
    assert "relevant or even partially relevant" in prompt
    assert "connection-test" in prompt


def test_memory_tool_is_workspace_build_only_and_feature_gated(monkeypatch):
    captured_tools = []

    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: captured_tools.extend(tools) or {"tool_calls": []})
    CodeEditor._run_edit("remember it", [], "", {
        "provider": "ollama", "range_mode": False, "enable_memory": True,
    })
    assert "memory" in {tool["function"]["name"] for tool in captured_tools}

    captured_tools.clear()
    CodeEditor._run_edit("do not remember it", [], "", {
        "provider": "ollama", "range_mode": False, "enable_memory": False,
    })
    assert "memory" not in {tool["function"]["name"] for tool in captured_tools}


def test_skill_catalog_uses_project_precedence_and_loads_supporting_files(tmp_path):
    (tmp_path / ".git").mkdir()
    global_root = tmp_path / "global-skills"
    project_root = tmp_path / ".skills"
    global_skill = global_root / "review"
    project_skill = project_root / "review"
    global_skill.mkdir(parents=True)
    project_skill.mkdir(parents=True)
    (global_skill / "SKILL.md").write_text(
        "---\nname: review\ndescription: Global review workflow\n---\nGlobal instructions.\n"
    )
    (project_skill / "SKILL.md").write_text(
        "---\nname: review\ndescription: Project review workflow\ntags: [code, review]\n---\nProject instructions.\n"
    )
    (project_skill / "checklist.md").write_text("Check tests.\n")

    settings = {"cwd": str(tmp_path), "skills_global_dir": str(global_root)}
    result = CodeEditor._find_skill(settings, {"name": "review"})

    assert result["ok"]
    assert result["skill"]["scope"] == "project"
    assert result["skill"]["description"] == "Project review workflow"
    assert result["skill"]["supporting_files"] == ["checklist.md"]


def test_bundled_bubblewrap_skill_is_available_without_user_or_project_skills(tmp_path):
    result = CodeEditor._find_skill(
        {"cwd": str(tmp_path), "skills_global_dir": str(tmp_path / "no-global-skills")},
        {"name": "bubblewrap-tool-diagnostics"},
    )

    assert result["ok"]
    assert result["skill"]["scope"] == "bundled"
    assert "g:ollama_bwrap_network_allowlist" in result["skill"]["content"]


def test_skill_discovery_rejects_unsafe_names_and_omits_disabled_tool(monkeypatch, tmp_path):
    with pytest.raises(ValueError, match="safe directory"):
        CodeEditor._find_skill({"cwd": str(tmp_path)}, {"name": "../escape"})

    captured_tools = []
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: captured_tools.extend(tools) or {"tool_calls": []})
    CodeEditor._run_edit("inspect", [], "", {"provider": "ollama", "range_mode": True, "enable_skills": False})
    assert "find_skill" not in {tool["function"]["name"] for tool in captured_tools}

    captured_tools.clear()
    CodeEditor._run_edit("inspect", [], "", {"provider": "ollama", "range_mode": True, "enable_skills": True})
    assert "find_skill" in {tool["function"]["name"] for tool in captured_tools}


def test_skill_manage_guards_patches_supporting_files_and_delete(tmp_path):
    (tmp_path / ".git").mkdir()
    settings = {"cwd": str(tmp_path), "skills_global_dir": str(tmp_path / "global")}
    create = {"scope": "project", "operations": [{
        "action": "create", "name": "demo", "content":
        "---\nname: demo\ndescription: Demo skill\n---\nUse it.\n",
    }]}
    result = CodeEditor._apply_skill_manage(create, settings)
    assert result["ok"]
    skill_path = tmp_path / ".skills" / "demo" / "SKILL.md"
    old_hash = __import__("hashlib").sha256(skill_path.read_bytes()).hexdigest()

    CodeEditor._apply_skill_manage({"scope": "project", "operations": [{
        "action": "patch", "name": "demo", "old_string": "Use it.", "new_string": "Use it carefully.",
    }]}, settings)
    CodeEditor._apply_skill_manage({"scope": "project", "operations": [{
        "action": "write_file", "name": "demo", "file_path": "notes.txt", "file_content": "Check tests.\n",
    }]}, settings)
    with pytest.raises(ValueError, match="stale"):
        CodeEditor._apply_skill_manage({"scope": "project", "operations": [{
            "action": "patch", "name": "demo", "content": "bad", "expected_hash": old_hash,
        }]}, settings)
    CodeEditor._apply_skill_manage({"scope": "project", "operations": [{
        "action": "delete", "name": "demo",
        "expected_hash": __import__("hashlib").sha256(skill_path.read_bytes()).hexdigest(),
        "absorbed_into": "other",
    }]}, settings)
    assert not skill_path.parent.exists()


def test_skill_manage_is_only_exposed_in_workspace_build(monkeypatch):
    captured_tools = []
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: captured_tools.extend(tools) or {"tool_calls": []})
    CodeEditor._run_edit("plan", [], "", {"provider": "ollama", "range_mode": False, "mode": "plan", "enable_skills": True})
    assert "skill_manage" not in {tool["function"]["name"] for tool in captured_tools}
    captured_tools.clear()
    CodeEditor._run_edit("build", [], "", {"provider": "ollama", "range_mode": False, "enable_skills": True})
    assert "skill_manage" in {tool["function"]["name"] for tool in captured_tools}


def test_disabled_skills_do_not_access_skill_filesystem(monkeypatch, tmp_path):
    def fail_catalog(_settings):
        raise AssertionError("disabled Skills must not inspect skill roots")

    monkeypatch.setattr(CodeEditor, "_skill_catalog", fail_catalog)
    prompt = CodeEditor._system_prompt({"cwd": str(tmp_path), "enable_skills": False})
    assert "Available Skills" not in prompt


def test_skills_are_independent_from_memory_gate(tmp_path):
    (tmp_path / ".git").mkdir()
    skill_dir = tmp_path / ".skills" / "example"
    skill_dir.mkdir(parents=True)
    (skill_dir / "SKILL.md").write_text(
        "---\nname: example\ndescription: Example skill\n---\nUse it.\n"
    )
    prompt = CodeEditor._system_prompt({
        "cwd": str(tmp_path), "enable_skills": True, "enable_memory": False,
    })
    assert "Available Skills" in prompt
    assert "Persistent Memory and User context" not in prompt


def test_self_optimization_requires_evidence_and_stores_bounded_proposal(tmp_path):
    (tmp_path / ".git").mkdir()
    skill_dir = tmp_path / ".skills" / "example"
    skill_dir.mkdir(parents=True)
    skill_path = skill_dir / "SKILL.md"
    skill_path.write_text("---\nname: example\ndescription: Example\n---\nUse it.\n")
    digest = __import__("hashlib").sha256(skill_path.read_bytes()).hexdigest()
    settings = {"cwd": str(tmp_path)}

    with pytest.raises(ValueError, match="evidence"):
        CodeEditor._skill_optimize({
            "action": "propose", "scope": "project", "name": "example",
            "rationale": "Improve it", "expected_benefit": "Clearer workflow",
            "old_string": "Use it.", "new_string": "Use it carefully.", "expected_hash": digest,
        }, settings)

    proposal = CodeEditor._skill_optimize({
        "action": "propose", "scope": "project", "name": "example",
        "rationale": "Repeatedly needed explicit validation.",
        "evidence": "Three successful sessions required this instruction.",
        "expected_benefit": "Make validation repeatable.",
        "old_string": "Use it.", "new_string": "Use it carefully.", "expected_hash": digest,
    }, settings)
    assert proposal["ok"]
    assert proposal["proposal"]["diff"]["before_hash"] == digest
    proposal_id = proposal["proposal_id"]
    monkeypatch = pytest.MonkeyPatch()
    try:
        monkeypatch.setattr(CodeEditor, "_request_skill_manage", lambda arguments, current_settings: {"ok": True, "message": "applied"})
        applied = CodeEditor._skill_optimize({"action": "apply", "proposal_id": proposal_id}, settings)
    finally:
        monkeypatch.undo()
    assert applied["ok"]
    assert proposal_id in CodeEditor.g_skill_proposals
    evaluated = CodeEditor._skill_optimize({
        "action": "evaluate", "proposal_id": proposal_id, "passed": True,
        "report": "Focused validation passed.",
    }, settings)
    assert evaluated["ok"]
    assert proposal_id not in CodeEditor.g_skill_proposals


def test_failed_self_optimization_evaluation_restores_previous_skill(tmp_path, monkeypatch):
    (tmp_path / ".git").mkdir()
    skill_dir = tmp_path / ".skills" / "example"
    skill_dir.mkdir(parents=True)
    skill_path = skill_dir / "SKILL.md"
    before = "---\nname: example\ndescription: Example\n---\nUse it.\n"
    skill_path.write_text(before)
    digest = __import__("hashlib").sha256(skill_path.read_bytes()).hexdigest()
    settings = {"cwd": str(tmp_path)}
    proposal = CodeEditor._skill_optimize({
        "action": "propose", "scope": "project", "name": "example",
        "rationale": "Repeated improvement.", "evidence": "Verified twice.",
        "expected_benefit": "More reliable work.", "old_string": "Use it.",
        "new_string": "Validate it.", "expected_hash": digest,
    }, settings)
    proposal_id = proposal["proposal_id"]
    monkeypatch.setattr(CodeEditor, "_request_skill_manage", lambda arguments, current_settings: CodeEditor._apply_skill_manage(arguments, current_settings))
    applied = CodeEditor._skill_optimize({"action": "apply", "proposal_id": proposal_id}, settings)
    assert applied["ok"]
    failed = CodeEditor._skill_optimize({
        "action": "evaluate", "proposal_id": proposal_id, "passed": False,
        "report": "Focused validation failed.",
    }, settings)
    assert failed["rollback"] == "restored"
    assert skill_path.read_text() == before


def test_self_optimization_tool_is_independently_gated(monkeypatch):
    captured_tools = []
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: captured_tools.extend(tools) or {"tool_calls": []})
    base = {"provider": "ollama", "range_mode": False, "enable_skills": True}
    CodeEditor._run_edit("inspect", [], "", dict(base, enable_self_optimization=False))
    assert "skill_optimize" not in {tool["function"]["name"] for tool in captured_tools}
    captured_tools.clear()
    CodeEditor._run_edit("inspect", [], "", dict(base, enable_self_optimization=True))
    assert "skill_optimize" in {tool["function"]["name"] for tool in captured_tools}


def test_self_optimization_autoconfirm_applies_without_confirmation(tmp_path, monkeypatch):
    (tmp_path / ".git").mkdir()
    skill_dir = tmp_path / ".skills" / "example"
    skill_dir.mkdir(parents=True)
    skill_path = skill_dir / "SKILL.md"
    skill_path.write_text("---\nname: example\ndescription: Example\n---\nUse it.\n")
    digest = __import__("hashlib").sha256(skill_path.read_bytes()).hexdigest()
    settings = {"cwd": str(tmp_path), "self_optimization_autoconfirm": True}
    proposal = CodeEditor._skill_optimize({
        "action": "propose", "scope": "project", "name": "example",
        "rationale": "Repeated improvement.", "evidence": "Verified twice.",
        "expected_benefit": "More reliable work.", "old_string": "Use it.",
        "new_string": "Validate it.", "expected_hash": digest,
    }, settings)
    proposal_id = proposal["proposal_id"]
    monkeypatch.setattr(CodeEditor, "_request_skill_manage", lambda *args: pytest.fail("confirmation was requested"))
    applied = CodeEditor._skill_optimize({"action": "apply", "proposal_id": proposal_id}, settings)
    assert applied["ok"]
    assert skill_path.read_text().endswith("Validate it.\n")


def test_automatic_self_optimization_review_is_interval_gated(monkeypatch):
    CodeEditor.g_self_optimization_iterations = 0
    reviewed = []
    monkeypatch.setattr(CodeEditor, "_run_self_optimization_review", lambda messages, settings: reviewed.append(messages))
    settings = {
        "enable_self_optimization": True, "enable_skills": True,
        "mode": "build", "range_mode": False,
        "self_optimization_review_interval": 2,
        "_tool_iterations_used": 1,
    }
    CodeEditor._maybe_run_self_optimization_review([], settings)
    assert not reviewed
    CodeEditor._maybe_run_self_optimization_review([], settings)
    assert len(reviewed) == 1
    assert CodeEditor.g_self_optimization_iterations == 0


def test_self_optimization_review_recovers_from_invalid_proposal(monkeypatch, tmp_path):
    (tmp_path / ".git").mkdir()
    skill_dir = tmp_path / ".skills" / "example"
    skill_dir.mkdir(parents=True)
    (skill_dir / "SKILL.md").write_text("---\nname: example\ndescription: Example\n---\nUse it.\n")
    responses = iter([
        {"tool_calls": [{"function": {"name": "skill_optimize", "arguments": json.dumps({
            "action": "propose", "scope": "project", "name": "example",
            "rationale": "Needs improvement.", "evidence": "Verified workflow.",
            "expected_benefit": "More reliable.", "content":
                "---\nname: example\ndescription: Example\n---\nUse it.\n",
        })}}]},
        {"tool_calls": []},
    ])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))
    CodeEditor._run_self_optimization_review([], {
        "provider": "ollama", "cwd": str(tmp_path), "enable_skills": True,
        "enable_self_optimization": True, "mode": "build", "range_mode": False,
    })


def test_active_task_topic_gets_one_completion_reinforcement(monkeypatch):
    requests = []
    responses = iter([
        {"tool_calls": [{"function": {"name": "task_topic", "arguments": json.dumps({
            "topic": "Review the last two commits",
            "criteria": ["inspect both commits", "write and verify the report"],
            "status": "active",
        })}}]},
        {"tool_calls": []},
        {"tool_calls": []},
    ])

    def request(messages, settings, tools):
        requests.append(list(messages))
        return next(responses)

    monkeypatch.setattr(CodeEditor, "_ollama_request", request)
    operations, messages = CodeEditor._run_edit(
        "review the last two commits", [], "", {
            "provider": "ollama", "range_mode": False, "enable_skills": True,
        },
    )

    assert operations == []
    assert len(requests) == 3
    assert any(
        message.get("role") == "user" and "returned no tool calls" in message.get("content", "")
        for message in messages
    )


def test_ollamaedit_exposes_question_tool(monkeypatch):
    responses = iter([{"tool_calls": []}])
    captured_tools = []

    def request(messages, settings, tools):
        captured_tools.extend(tools)
        return next(responses)

    monkeypatch.setattr(CodeEditor, "_ollama_request", request)
    CodeEditor._run_edit("clarify it", ["one"], "text", {"provider": "ollama"})

    question = next(tool for tool in captured_tools if tool["function"]["name"] == "question")
    assert question["function"]["parameters"]["properties"]["questions"]["type"] == "array"
    option_properties = question["function"]["parameters"]["properties"]["questions"]["items"]["properties"]["options"]["items"]["properties"]
    assert option_properties["user_prompt"] == {"type": "boolean"}


def test_question_rejects_non_boolean_user_prompt():
    with pytest.raises(ValueError, match="user_prompt must be a boolean"):
        CodeEditor._request_question({
            "questions": [{
                "header": "Details",
                "question": "What should it be called?",
                "multiple": False,
                "options": [{
                    "label": "Custom",
                    "description": "Type a value",
                    "user_prompt": "yes",
                }],
            }],
        })


def test_question_accepts_multiple_selection():
    CodeEditor._validate_question_arguments({
        "questions": [{
            "header": "Features",
            "question": "Which features do you want?",
            "multiple": True,
            "options": [
                {"label": "Dark mode", "description": "Toggleable"},
                {"label": "Export", "description": "Save as file"},
            ],
        }],
    })


def test_question_rejects_missing_multiple_flag():
    with pytest.raises(ValueError, match="requires multiple and a non-empty options list"):
        CodeEditor._validate_question_arguments({
            "questions": [{
                "header": "Pick",
                "question": "Which one?",
                "options": [{"label": "A", "description": "Option"}],
            }],
        })



def test_file_line_tools_use_absolute_file_lines(tmp_path):
    path = tmp_path / "source.c"
    path.write_text("one\ntwo\nthree\n")

    apply_tool([], "replace_lines", {
        "path": "source.c",
        "start_line": 2,
        "end_line": 2,
        "expected": ["two"],
        "replacement": ["changed"],
    }, str(tmp_path))
    apply_tool([], "insert_lines", {
        "path": "source.c",
        "line": 4,
        "content": ["four"],
    }, str(tmp_path))
    apply_tool([], "delete_lines", {
        "path": "source.c",
        "start_line": 3,
        "end_line": 3,
        "expected": ["three"],
    }, str(tmp_path))

    assert path.read_text() == "one\nchanged\nfour\n"


def test_replace_lines_reports_miscount_and_can_infer_the_end(tmp_path):
    path = tmp_path / "source.c"
    original = [f"line {number}" for number in range(1, 483)]
    path.write_text("\n".join(original) + "\n")
    args = {
        "path": "source.c",
        "start_line": 458,
        "end_line": 478,
        "expected": original[457:481],
        "replacement": ["changed"],
    }

    with pytest.raises(ValueError, match=r"458-478 include 21 line\(s\), but expected contains 24.*end_line=481"):
        apply_tool([], "replace_lines", args, str(tmp_path))
    assert path.read_text().splitlines() == original

    del args["end_line"]
    apply_tool([], "replace_lines", args, str(tmp_path))
    assert path.read_text().splitlines() == original[:457] + ["changed", "line 482"]


def test_inferred_end_still_requires_exact_file_text(tmp_path):
    path = tmp_path / "source.c"
    original = "one\n  two \nthree\n"
    path.write_text(original)

    with pytest.raises(ValueError, match="expected text does not match line 2"):
        apply_tool([], "replace_lines", {
            "path": "source.c", "start_line": 1, "expected": ["one", "  two"], "replacement": ["new"],
        }, str(tmp_path))
    assert path.read_text() == original


def test_buffer_edit_tools_can_infer_the_end():
    document = ["one", "two", "", "four"]
    apply_tool(document, "buf_replace_lines", {
        "start_line": 2, "expected": ["two", ""], "replacement": ["changed"],
    })
    with pytest.raises(ValueError, match="at least one line when end_line is omitted"):
        apply_tool(document, "buf_delete_lines", {"start_line": 2, "expected": []})
    assert document == ["one", "changed", "four"]
    apply_tool(document, "buf_delete_lines", {"start_line": 2, "expected": ["changed"]})
    assert document == ["one", "four"]


def test_read_file_numbered_and_raw_preserve_whitespace(tmp_path):
    (tmp_path / "source.c").write_text("one\n  two \n\nfour")
    args = {"path": "source.c", "start_line": 2, "end_line": 10}

    numbered = apply_tool([], "read_file", args, str(tmp_path))
    assert numbered["message"] == "read source.c lines 2-4"
    assert numbered["content"] == "2|  two \n3|\n4|four"

    raw = apply_tool([], "read_file", {**args, "line_numbers": False}, str(tmp_path))
    assert raw["content"] == "  two \n\nfour"


def test_range_tools_are_prefixed_and_relative(monkeypatch):
    responses = iter([{"tool_calls": []}])
    captured_tools = []

    def request(messages, settings, tools):
        captured_tools.extend(tools)
        return next(responses)

    monkeypatch.setattr(CodeEditor, "_ollama_request", request)
    CodeEditor._run_edit("edit the range", ["old"], "text", {"provider": "ollama", "range_mode": True})

    names = {tool["function"]["name"] for tool in captured_tools}
    assert {"buf_insert_lines", "buf_delete_lines", "buf_replace_lines"} <= names
    assert "insert_lines" not in names


def test_todowrite_is_available_and_returns_structured_result(monkeypatch):
    responses = iter([
        {"tool_calls": [{"id": "todo-1", "function": {"name": "todowrite", "arguments": {
            "todos": [{"content": "Inspect code", "status": "in_progress", "priority": "high", "id": "inspect"}]
        }}}]},
        {"tool_calls": []},
    ])
    captured_tools = []
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: captured_tools.extend(tools) or next(responses))
    monkeypatch.setattr(CodeEditor, "_request_todo", lambda arguments: {
        "ok": True,
        "title": "1 todos",
        "output": '[{"content":"Inspect code"}]',
        "metadata": {"todos": arguments["todos"]},
        "message": "1 todos updated",
    })

    operations, messages = CodeEditor._run_edit("track it", ["old"], "text", {"provider": "ollama"})

    assert "todowrite" in {tool["function"]["name"] for tool in captured_tools}
    assert operations == []
    tool_message = next(message for message in messages if message.get("role") == "tool")
    assert '"metadata"' in tool_message["content"]


def test_explain_mode_exposes_only_inspection_tools(monkeypatch):
    responses = iter([{"tool_calls": []}])
    captured_tools = []

    def request(messages, settings, tools):
        captured_tools.extend(tools)
        return next(responses)

    monkeypatch.setattr(CodeEditor, "_ollama_request", request)
    operations, messages = CodeEditor._run_edit(
        "Why does main return zero?", ["int main() {}"], "c",
        {"provider": "ollama", "range_mode": True, "explain_mode": True, "enable_web_tools": True},
    )

    names = {tool["function"]["name"] for tool in captured_tools}
    assert names == {"question", "read_file", "glob", "grep", "list_files", "webfetch", "websearch"}
    assert operations == []
    assert "read-only" in messages[1]["content"]
    assert "Why does main return zero?" in messages[1]["content"]


def test_explain_mode_rejects_unadvertised_edits(monkeypatch):
    responses = iter([
        {"tool_calls": [{"function": {"name": "buf_insert_lines",
                                      "arguments": {"line": 1, "content": ["new"]}}}]},
        {"content": "Explanation"},
    ])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda *args: next(responses))
    operations, messages = CodeEditor._run_edit("explain", ["old"], "text", {"explain_mode": True})
    assert operations == []
    assert "read-only Explain" in next(m["content"] for m in messages if m.get("role") == "tool")


def test_plan_mode_exposes_only_read_tools(monkeypatch):
    responses = iter([{"tool_calls": []}])
    captured_tools = []

    def request(messages, settings, tools):
        captured_tools.extend(tools)
        return next(responses)

    monkeypatch.setattr(CodeEditor, "_ollama_request", request)
    operations, messages = CodeEditor._run_edit(
        "plan the change", [], "", {"provider": "ollama", "range_mode": False, "mode": "plan", "enable_web_tools": True}
    )

    names = {tool["function"]["name"] for tool in captured_tools}
    assert names == {"read_file", "glob", "grep", "list_files", "webfetch", "websearch", "git_status", "git_log", "git_diff", "todowrite", "question"}
    assert operations == []
    assert "Plan mode" in messages[0]["content"]
    assert "If asked to create or modify files, deny the request" in messages[0]["content"]
    assert "Plan mode is read-only" in messages[1]["content"]


def test_plan_mode_rejects_write_tool_calls(monkeypatch):
    responses = iter([
        {"tool_calls": [{"id": "write-1", "function": {"name": "create_file", "arguments": {"path": "new.txt", "content": "nope"}}}]},
        {"tool_calls": []},
    ])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))

    operations, messages = CodeEditor._run_edit(
        "plan it", [], "", {"provider": "ollama", "range_mode": False, "mode": "plan"}
    )

    assert operations == []
    assert "not available in Plan mode" in next(message["content"] for message in messages if message.get("role") == "tool")


def test_switching_to_plan_mode_updates_system_prompt(monkeypatch):
    responses = iter([{"tool_calls": []}])
    captured = {}

    def request(messages, settings, tools):
        captured["messages"] = messages
        captured["tools"] = tools
        return next(responses)

    monkeypatch.setattr(CodeEditor, "_ollama_request", request)
    CodeEditor._run_edit(
        "make a plan", [], "", {
            "provider": "ollama",
            "range_mode": False,
            "mode": "plan",
            "messages": [{"role": "system", "content": "old Build prompt"}],
        }
    )

    assert "You are planning only. Don't change any files." in captured["messages"][0]["content"]
    assert {tool["function"]["name"] for tool in captured["tools"]} <= CodeEditor.PLAN_TOOL_NAMES


def test_quickfix_checker_excludes_vim_make(monkeypatch):
    responses = iter([{"tool_calls": []}])
    captured_tools = []

    def request(messages, settings, tools):
        captured_tools.extend(tools)
        return next(responses)

    monkeypatch.setattr(CodeEditor, "_ollama_request", request)
    CodeEditor._run_edit(
        "fix it", [], "", {"provider": "ollama", "range_mode": False, "quickfix_checker": True}
    )

    names = {tool["function"]["name"] for tool in captured_tools}
    assert "vim-check" in names
    assert "vim-make" not in names


def test_quickfix_mode_keeps_vim_make(monkeypatch):
    responses = iter([{"tool_calls": []}])
    captured_tools = []

    def request(messages, settings, tools):
        captured_tools.extend(tools)
        return next(responses)

    monkeypatch.setattr(CodeEditor, "_ollama_request", request)
    CodeEditor._run_edit(
        "fix it", [], "c", {"provider": "ollama", "range_mode": False, "quickfix_mode": True}
    )

    names = {tool["function"]["name"] for tool in captured_tools}
    assert "vim-make" in names
    assert "vim-check" not in names


def test_edit_max_operations_is_configurable(monkeypatch):
    responses = iter([
        {"tool_calls": [{"id": "call-1", "function": {"name": "buf_insert_lines", "arguments": {
            "line": 1,
            "content": ["new"],
        }}}]},
    ])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))

    with pytest.raises(ValueError, match="exceeded the 1-operation limit"):
        CodeEditor._run_edit(
            "edit it", ["old"], "text", {"provider": "ollama", "max_operations": 1}
        )


def test_execute_virtual_make_name_is_routed_to_vim_make(monkeypatch):
    responses = iter([
        {"tool_calls": [{"id": "make-1", "function": {"name": "execute", "arguments": {
            "path": "vim-make",
        }}}]},
        {"tool_calls": []},
    ])
    make_arguments = []
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))
    monkeypatch.setattr(CodeEditor, "_request_make", lambda arguments: make_arguments.append(arguments) or {
        "ok": True,
        "message": "make succeeded",
    })

    operations, _messages = CodeEditor._run_edit(
        "fix it", [], "c", {"provider": "ollama", "range_mode": False, "quickfix_mode": True}
    )

    assert operations == []
    assert make_arguments == [{"arguments": ""}]


@pytest.mark.parametrize("installed", [False, True])
def test_review_prompt_only_requires_installed_skill(monkeypatch, installed):
    name = "vim-ollama-code-review"
    monkeypatch.setattr(CodeEditor, "_skill_catalog", lambda settings: ({name: {}} if installed else {}, []))
    prompt = CodeEditor._edit_prompt("review the code", [], "", {"range_mode": False, "enable_skills": True})
    assert (name in prompt) == installed


def test_workspace_prompt_does_not_include_buffer_snapshot():
    prompt = CodeEditor._edit_prompt(
        "fix the project", ["should not be included"], "", {"range_mode": False}
    )

    assert "should not be included" not in prompt
    assert "supplied tools" in prompt
    assert "successful intermediate commands are not task completion" in prompt


def test_request_diagnostic_contains_nested_request_sections():
    diagnostic = CodeEditor._request_diagnostic({
        "model": "test-model",
        "messages": [{"role": "user", "content": "explain this"}],
        "tools": [{"type": "function"}],
        "stream": False,
    })

    assert "#StartDiagnostic Messages" in diagnostic
    assert '"explain this"' in diagnostic
    assert "#StartDiagnostic Tools" in diagnostic
    assert '"type": "function"' in diagnostic
    assert "#StartDiagnostic Request options" in diagnostic
    assert '"model": "test-model"' in diagnostic


def test_ollama_tool_capability_check_accepts_tools(monkeypatch):
    calls = []

    class Response:
        def raise_for_status(self):
            pass

        def json(self):
            return {"capabilities": ["completion", "tools"]}

    def post(url, **kwargs):
        calls.append((url, kwargs))
        return Response()

    monkeypatch.setattr(CodeEditor.requests, "post", post)
    settings = {"url": "http://localhost:11434", "model": "tool-model"}

    CodeEditor._check_ollama_tool_support(settings)
    CodeEditor._check_ollama_tool_support(settings)

    assert settings["_ollama_tool_support_checked"]
    assert len(calls) == 1
    assert calls[0][0] == "http://localhost:11434/api/show"
    assert calls[0][1]["json"] == {"name": "tool-model"}
    assert calls[0][1]["timeout"] == 30


def test_ollama_tool_capability_check_rejects_models_without_tools(monkeypatch):
    class Response:
        def raise_for_status(self):
            pass

        def json(self):
            return {"capabilities": ["completion"]}

    monkeypatch.setattr(CodeEditor.requests, "post", lambda *args, **kwargs: Response())

    with pytest.raises(ValueError, match="does not support tool calls"):
        CodeEditor._check_ollama_tool_support({"model": "completion-only"})


def test_range_edit_rejects_filesystem_tools(monkeypatch):
    responses = iter([
        {"tool_calls": [{"id": "file-1", "function": {"name": "create_file", "arguments": {
            "path": "outside.txt",
            "content": "not allowed",
        }}}]},
        {"tool_calls": []},
    ])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))

    operations, messages = CodeEditor._run_edit("edit it", ["old"], "text", {"provider": "ollama"})

    assert operations == []
    tool_result = next(message for message in messages if message.get("role") == "tool")
    assert "filesystem tools are not allowed" in tool_result["content"]


def test_tool_error_can_stop_edit_cycle(monkeypatch):
    responses = iter([
        {"tool_calls": [{"id": "bad-1", "function": {"name": "buf_replace_lines", "arguments": {
            "start_line": 1,
            "end_line": 1,
            "expected": ["wrong"],
            "replacement": ["new"],
        }}}]},
    ])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))

    with pytest.raises(ValueError, match="buf_replace_lines failed"):
        CodeEditor._run_edit(
            "edit it", ["old"], "text", {"provider": "ollama", "stop_on_error": True}
        )


def test_tool_loop_returns_validated_operations(monkeypatch):
    responses = iter(
        [
            {"tool_calls": [{"id": "call-1", "function": {"name": "buf_replace_lines", "arguments": {
                "start_line": 1,
                "end_line": 1,
                "expected": ["old"],
                "replacement": ["new"],
            }}}]},
            {"tool_calls": []},
        ]
    )
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))

    operations, _messages = CodeEditor._run_edit("change it", ["old"], "text", {"provider": "ollama"})

    assert operations == [{
        "tool": "buf_replace_lines",
        "arguments": {
            "start_line": 1,
            "end_line": 1,
            "expected": ["old"],
            "replacement": ["new"],
        },
    }]


def test_tool_fold_reports_success(monkeypatch, tmp_path):
    (tmp_path / "main.c").write_text("int main(void) {}\n")
    responses = iter([
        {"tool_calls": [{"id": "read-1", "function": {"name": "read_file", "arguments": {
            "path": "main.c",
        }}}]},
        {"tool_calls": []},
    ])
    progress = []
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))
    monkeypatch.setattr(CodeEditor, "_progress", lambda text, **details: progress.append(details))

    CodeEditor._run_edit("inspect it", [], "", {"provider": "ollama", "range_mode": False, "cwd": str(tmp_path)})

    result_event = next(event for event in progress if event.get("fold_append") == "read_file")
    assert result_event["fold_status"] == "SUCCESS"


def test_grep_fold_title_includes_pattern(monkeypatch, tmp_path):
    (tmp_path / "main.c").write_text("int main(void) {}\n")
    responses = iter([
        {"tool_calls": [{"id": "grep-1", "function": {"name": "grep", "arguments": {
            "pattern": "main",
            "path": ".",
        }}}]},
        {"tool_calls": []},
    ])
    progress = []
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))
    monkeypatch.setattr(CodeEditor, "_progress", lambda text, **details: progress.append(details))

    CodeEditor._run_edit("search it", [], "", {"provider": "ollama", "range_mode": False, "cwd": str(tmp_path)})

    start_event = next(event for event in progress if event.get("fold") and event.get("tool") == "grep")
    assert start_event["fold_title"] == "grep . main"


def test_glob_fold_title_includes_pattern(monkeypatch, tmp_path):
    (tmp_path / "main.c").write_text("int main(void) {}\n")
    responses = iter([
        {"tool_calls": [{"id": "glob-1", "function": {"name": "glob", "arguments": {
            "pattern": "*.c",
            "path": ".",
        }}}]},
        {"tool_calls": []},
    ])
    progress = []
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))
    monkeypatch.setattr(CodeEditor, "_progress", lambda text, **details: progress.append(details))

    CodeEditor._run_edit("find it", [], "", {"provider": "ollama", "range_mode": False, "cwd": str(tmp_path)})

    start_event = next(event for event in progress if event.get("fold") and event.get("tool") == "glob")
    assert start_event["fold_title"] == "glob . *.c"


def test_find_skill_fold_title_includes_name(monkeypatch):
    responses = iter([
        {"tool_calls": [{"id": "skill-1", "function": {"name": "find_skill", "arguments": {
            "name": "bubblewrap-tool-diagnostics",
        }}}]},
        {"tool_calls": []},
    ])
    progress = []
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))
    monkeypatch.setattr(CodeEditor, "_find_skill", lambda settings, arguments: {
        "ok": True,
        "message": f"found skill {arguments['name']}",
    })
    monkeypatch.setattr(CodeEditor, "_progress", lambda text, **details: progress.append(details))

    CodeEditor._run_edit("load the diagnostic skill", [], "", {"provider": "ollama", "enable_skills": True})

    start_event = next(event for event in progress if event.get("fold") and event.get("tool") == "find_skill")
    assert start_event["fold_title"] == "find_skill bubblewrap-tool-diagnostics"


def test_tool_fold_reports_failure(monkeypatch):
    responses = iter([
        {"tool_calls": [{"id": "read-1", "function": {"name": "read_file", "arguments": {
            "path": "missing.c",
        }}}]},
    ])
    progress = []
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))
    monkeypatch.setattr(CodeEditor, "_progress", lambda text, **details: progress.append(details))

    with pytest.raises(ValueError, match="read_file failed"):
        CodeEditor._run_edit("inspect it", [], "", {"provider": "ollama", "range_mode": False, "cwd": ".", "stop_on_error": True})

    result_event = next(event for event in progress if event.get("fold_append") == "read_file")
    assert result_event["fold_status"] == "FAILED"


def test_final_model_response_is_not_truncated(monkeypatch):
    content = "x" * 300
    progress = []
    responses = iter([{"tool_calls": [], "content": content}])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))
    monkeypatch.setattr(CodeEditor, "_progress", lambda text, **details: progress.append(text))

    operations, _messages = CodeEditor._run_edit("summarize", [], "text", {"provider": "ollama"})

    assert operations == []
    assert progress[-1] == "Model: " + content


def test_reasoning_only_response_requests_continuation(monkeypatch):
    responses = iter([
        {
            "role": "assistant",
            "content": "",
            "_ollama_thinking": "I need to inspect and implement this.",
            "_ollama_done_reason": "length",
            "tool_calls": [],
        },
        {"role": "assistant", "content": "Finished.", "tool_calls": []},
    ])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))

    operations, messages = CodeEditor._run_edit("implement it", [], "text", {"provider": "ollama"})

    assert operations == []
    assert messages[-1]["role"] == "assistant"
    assert any(
        message.get("role") == "user" and "Continue the implementation" in message.get("content", "")
        for message in messages
    )


def stream_edit_chunks(monkeypatch, chunks):
    class Response:
        def __enter__(self):
            return self

        def __exit__(self, *args):
            pass

        def raise_for_status(self):
            pass

        def iter_lines(self, decode_unicode=True):
            return map(json.dumps, chunks)

    monkeypatch.setattr(CodeEditor, "_check_ollama_tool_support", lambda settings: None)
    monkeypatch.setattr(CodeEditor.requests, "post", lambda *args, **kwargs: Response())
    return CodeEditor._ollama_request([], {}, [])


def test_stream_error_does_not_return_partial_edits(monkeypatch):
    with pytest.raises(ValueError, match="model stopped"):
        stream_edit_chunks(monkeypatch, [{"message": {"content": "partial"}}, {"error": "model stopped"}])


def test_stream_preserves_separate_ollama_calls(monkeypatch):
    calls = [{"function": {"name": "read_file", "arguments": {"path": path}}}
             for path in ("a", "b")]
    chunks = [{"message": {"tool_calls": [call]}} for call in calls]
    assert stream_edit_chunks(monkeypatch, chunks)["tool_calls"] == calls


@pytest.mark.parametrize("effort", [None, "", "low", "medium", "high"])
def test_ollama_request_can_report_streamed_thinking(monkeypatch, effort):
    class Response:
        def __enter__(self):
            return self

        def __exit__(self, exc_type, exc_value, traceback):
            return False

        def raise_for_status(self):
            pass

        def iter_lines(self, decode_unicode=True):
            yield json.dumps({"message": {"thinking": "x" * 256}})
            yield json.dumps({"message": {"content": "done"}, "done": True})

    captured = {}
    progress = []
    monkeypatch.setattr(CodeEditor, "_check_ollama_tool_support", lambda settings: None)
    monkeypatch.setattr(CodeEditor, "_progress", lambda text, **details: progress.append((text, details)))

    def post(endpoint, headers, json, stream, timeout):
        captured["request"] = json
        return Response()

    monkeypatch.setattr(CodeEditor.requests, "post", post)
    settings = {"url": "http://localhost:11434", "model": "qwen3.8:27b", "show_thinking": True}
    if effort is not None:
        settings["reasoning_effort"] = effort
    message = CodeEditor._ollama_request(
        [{"role": "user", "content": "work"}],
        settings,
        [],
    )

    assert captured["request"]["think"] == (effort or True)
    assert "reasoning_effort" not in captured["request"]["options"]
    assert message["content"] == "done"
    thinking_events = [text for text, details in progress if details.get("type") == "thinking"]
    assert thinking_events
    assert all(not text.startswith("Thinking:") for text in thinking_events)


@pytest.mark.parametrize("effort", [None, "", "low", "medium", "high"])
def test_openai_request_reasoning_effort(monkeypatch, effort):
    captured = {}
    monkeypatch.setenv("OPENAI_API_KEY", "test-key")

    def create(**request):
        captured.update(request)
        return SimpleNamespace(choices=[SimpleNamespace(
            message=SimpleNamespace(content="done", tool_calls=[]))])

    monkeypatch.setattr(CodeEditor, "OpenAI", lambda **kwargs: SimpleNamespace(
        chat=SimpleNamespace(completions=SimpleNamespace(create=create))))
    settings = {}
    if effort is not None:
        settings["reasoning_effort"] = effort
    message = CodeEditor._openai_request([{"role": "user", "content": "work"}], settings, [])

    assert message["content"] == "done"
    if effort:
        assert captured["reasoning_effort"] == effort
    else:
        assert "reasoning_effort" not in captured


@pytest.mark.parametrize("effort", [None, True, False, 1, [], {}, "invalid", "HIGH"])
@pytest.mark.parametrize("request_fn", [CodeEditor._ollama_request, CodeEditor._openai_request])
def test_request_rejects_invalid_reasoning_effort(effort, request_fn):
    with pytest.raises(ValueError, match="reasoning_effort"):
        request_fn([], {"reasoning_effort": effort}, [])


def test_ollama_request_sends_keep_alive_at_top_level(monkeypatch):
    class Response:
        def __enter__(self):
            return self

        def __exit__(self, exc_type, exc_value, traceback):
            return False

        def raise_for_status(self):
            pass

        def iter_lines(self, decode_unicode=True):
            yield json.dumps({"message": {"content": "done"}, "done": True})

    captured = {}
    monkeypatch.setattr(CodeEditor, "_check_ollama_tool_support", lambda settings: None)

    def post(endpoint, headers, json, stream, timeout):
        captured["request"] = json
        return Response()

    monkeypatch.setattr(CodeEditor.requests, "post", post)
    CodeEditor._ollama_request(
        [{"role": "user", "content": "work"}],
        {"url": "http://localhost:11434", "model": "qwen3.8:27b",
         "options": {"keep_alive": 1800}},
        [],
    )

    assert captured["request"]["keep_alive"] == 1800
    assert "keep_alive" not in captured["request"]["options"]


def test_context_usage_is_reported_from_ollama_counts():
    context = CodeEditor._context_usage(
        {"_ollama_usage": {"prompt_eval_count": 42000, "eval_count": 6700}},
        {"options": {"num_ctx": 65536}},
    )

    assert context == "Context: 48.7k / 65.5k (74%)"


def test_context_usage_is_omitted_without_num_ctx():
    context = CodeEditor._context_usage(
        {"_ollama_usage": {"prompt_eval_count": 42000, "eval_count": 6700}},
        {"options": {"num_predict": 4096}},
    )

    assert context is None


def test_model_options_keep_safe_output_limit_when_num_predict_is_omitted():
    options = CodeEditor._model_options({"options": {"num_ctx": 160000, "keep_alive": 1800}})
    assert options["num_ctx"] == 160000
    assert options["keep_alive"] == 1800
    assert options["num_predict"] == 16384


@pytest.mark.parametrize("provider", ["openai", "mistral"])
def test_context_usage_is_reported_for_openai_compatible_providers(provider):
    context = CodeEditor._context_usage(
        {"_provider_usage": {"prompt_tokens": 42000, "completion_tokens": 6700}},
        {"provider": provider, "provider_context_limit": 131072},
    )

    assert context == "Context: 48.7k / 131.1k (37%)"


def test_autocompact_uses_openai_compatible_provider_context_limit():
    config = CodeEditor._autocompact_options({
        "provider": "mistral",
        "enable_autocompact": True,
        "provider_context_limit": 8192,
    })

    assert config["context_limit"] == 8192


def test_provider_context_limit_uses_model_metadata_before_fallback(monkeypatch):
    class FakeModels:
        def retrieve(self, model):
            assert model == "mistral-large-latest"
            return {"id": model, "max_context_length": 131072}

    class FakeOpenAI:
        def __init__(self, **options):
            self.models = FakeModels()

    monkeypatch.setattr(CodeEditor, "OpenAI", FakeOpenAI)
    monkeypatch.setattr(CodeEditor.OllamaCredentials, "GetApiKey", lambda self, provider, name: "key")
    settings = {
        "provider": "mistral",
        "model": "mistral-large-latest",
        "provider_context_limit": 32768,
    }

    assert CodeEditor._provider_model_context_limit(settings) == 131072
    assert settings["provider_context_limit_source"] == "max_context_length"


def test_provider_context_limit_keeps_fallback_when_metadata_is_unavailable(monkeypatch):
    class FakeModels:
        def retrieve(self, model):
            raise RuntimeError("model metadata is unsupported")

    class FakeOpenAI:
        def __init__(self, **options):
            self.models = FakeModels()

    monkeypatch.setattr(CodeEditor, "OpenAI", FakeOpenAI)
    monkeypatch.setattr(CodeEditor.OllamaCredentials, "GetApiKey", lambda self, provider, name: "key")
    settings = {"provider": "openai", "provider_context_limit": 65536}

    assert CodeEditor._provider_model_context_limit(settings) == 65536


def test_openai_message_sanitizer_removes_orphan_tool_results_and_preserves_pairs():
    messages = [
        {"role": "system", "content": "rules"},
        {"role": "user", "content": "inspect"},
        {"role": "tool", "tool_call_id": "orphan", "content": "bad"},
        {"role": "assistant", "tool_calls": [{"id": "call-1", "function": {"name": "read_file"}}]},
        {"role": "tool", "tool_call_id": "call-1", "content": "ok"},
    ]

    sanitized, removed = CodeEditor._sanitize_openai_messages(messages)

    assert removed == 1
    assert [message["role"] for message in sanitized] == ["system", "user", "assistant", "tool"]


def test_filesystem_tools_are_limited_to_current_directory(tmp_path):
    apply_tool([], "create_folder", {"path": "new"}, str(tmp_path))
    apply_tool([], "create_file", {"path": "new/file.txt", "content": "hello"}, str(tmp_path))

    assert (tmp_path / "new" / "file.txt").read_text() == "hello"

    with pytest.raises(ValueError):
        apply_tool([], "create_file", {"path": "../outside.txt", "content": "nope"}, str(tmp_path))
    with pytest.raises(ValueError):
        apply_tool([], "create_file", {"path": str(tmp_path / "absolute.txt"), "content": "nope"}, str(tmp_path))


def test_filesystem_delete_tools(tmp_path):
    folder = tmp_path / "remove"
    folder.mkdir()
    (folder / "file.txt").write_text("content")

    apply_tool([], "delete_file", {"path": "remove/file.txt"}, str(tmp_path))
    with pytest.raises(OSError):
        apply_tool([], "delete_file", {"path": "remove/file.txt"}, str(tmp_path))

    apply_tool([], "delete_folder", {"path": "remove", "recursive": False}, str(tmp_path))
    assert not folder.exists()


def test_extract_tar_archive_into_workspace(tmp_path):
    archive = tmp_path / "bundle.tar"
    source = tmp_path / "source.txt"
    source.write_text("extracted")
    with tarfile.open(archive, "w") as handle:
        handle.add(source, arcname="nested/source.txt")

    result = apply_tool([], "extract", {"archive": "bundle.tar", "destination": "out"}, str(tmp_path))

    assert result["ok"]
    assert (tmp_path / "out/nested/source.txt").read_text() == "extracted"


def test_extract_rejects_archive_path_traversal(tmp_path):
    archive = tmp_path / "unsafe.tar"
    with tarfile.open(archive, "w") as handle:
        info = tarfile.TarInfo("../outside.txt")
        content = b"unsafe"
        info.size = len(content)
        import io
        handle.addfile(info, io.BytesIO(content))

    with pytest.raises(ValueError, match="outside the destination"):
        apply_tool([], "extract", {"archive": "unsafe.tar"}, str(tmp_path))


def test_extract_max_size_can_be_configured(tmp_path):
    archive = tmp_path / "bundle.tar"
    source = tmp_path / "source.txt"
    source.write_text("extracted")
    with tarfile.open(archive, "w") as handle:
        handle.add(source, arcname="source.txt")

    with pytest.raises(ValueError, match="configured uncompressed limit"):
        apply_tool([], "extract", {"archive": "bundle.tar"}, str(tmp_path), 1)

    result = apply_tool([], "extract", {"archive": "bundle.tar"}, str(tmp_path), 1024)
    assert result["ok"]


def test_chmod_makes_regular_files_executable(tmp_path):
    path = tmp_path / "script.sh"
    path.write_text("#!/bin/sh\n")
    path.chmod(stat.S_IRUSR | stat.S_IWUSR)

    apply_tool([], "chmod", {"path": "script.sh"}, str(tmp_path))

    mode = path.stat().st_mode
    assert mode & stat.S_IXUSR
    assert mode & stat.S_IXGRP
    assert mode & stat.S_IXOTH
    assert mode & stat.S_IRUSR
    assert mode & stat.S_IWUSR


def test_chmod_rejects_directories(tmp_path):
    (tmp_path / "folder").mkdir()

    with pytest.raises(FileNotFoundError):
        apply_tool([], "chmod", {"path": "folder"}, str(tmp_path))


def test_filesystem_tools_reject_symlink_escape(tmp_path):
    outside = tmp_path.parent / (tmp_path.name + "-outside")
    outside.mkdir()
    try:
        (tmp_path / "link").symlink_to(outside, target_is_directory=True)
        with pytest.raises(ValueError):
            apply_tool([], "create_file", {"path": "link/file.txt", "content": "nope"}, str(tmp_path))
    finally:
        outside.rmdir()


def test_read_file_glob_and_grep(tmp_path):
    source = tmp_path / "src"
    source.mkdir()
    (source / "main.c").write_text("int main(void) {\n    return 0;\n}\n")
    (source / "notes.txt").write_text("main is documented here\n")
    nested = source / "nested"
    nested.mkdir()
    (nested / "other.c").write_text("int main_nested(void) {}\n")

    read_result = apply_tool([], "read_file", {"path": "src/main.c"}, str(tmp_path))
    glob_result = apply_tool([], "glob", {"pattern": "*.c", "path": "src"}, str(tmp_path))
    recursive_glob_result = apply_tool([], "glob", {"pattern": "**/*.c", "path": "src"}, str(tmp_path))
    grep_result = apply_tool([], "grep", {"pattern": r"main", "path": ".", "recursive": True}, str(tmp_path))

    assert "int main" in read_result["content"]
    assert glob_result["content"] == "src/main.c"
    assert recursive_glob_result["content"].splitlines() == ["src/main.c", "src/nested/other.c"]
    assert "src/main.c:1" in grep_result["content"]
    assert "src/notes.txt:1" in grep_result["content"]
    assert "src/nested/other.c:1" in grep_result["content"]


def test_webfetch_converts_html_to_markdown(monkeypatch):
    html = "<html><script>bad()</script><h1>Title</h1><p>Hello <b>world</b>.</p></html>"
    monkeypatch.setattr(CodeEditor, "_fetch_public_url", lambda *args: ("text/html", html))

    result = CodeEditor.apply_tool([], "webfetch", {"url": "https://example.com"})

    assert result["ok"]
    assert "# Title" in result["content"]
    assert "Hello world." in result["content"]
    assert "bad()" not in result["content"]


@pytest.mark.parametrize("ip", ["127.0.0.1", "10.0.0.1", "169.254.1.1", "::1", "::ffff:127.0.0.1"])
def test_webfetch_rejects_nonpublic_dns_answers(monkeypatch, ip):
    records = [(None, None, None, None, (addr, 443)) for addr in ("8.8.8.8", ip)]
    monkeypatch.setattr(CodeEditor.socket, "getaddrinfo", lambda *a, **kw: records)
    with pytest.raises(ValueError, match="public IP"):
        CodeEditor._public_connection("https://example.com", 1)


def test_webfetch_checks_redirect_and_pins_address(monkeypatch):
    from unittest.mock import MagicMock

    def resolve(host, port, **kwargs):
        address = "8.8.8.8" if host == "example.com" else "127.0.0.1"
        return [(None, None, None, None, (address, port))]

    monkeypatch.setattr(CodeEditor.socket, "getaddrinfo", resolve)
    connection = CodeEditor._public_connection("https://example.com", 1)
    monkeypatch.setattr(CodeEditor.socket, "create_connection", lambda addr, *args: addr)
    assert connection.host == "example.com"
    assert connection._create_connection(("example.com", 443)) == ("8.8.8.8", 443)
    mock = MagicMock()
    response = mock.getresponse.return_value.__enter__.return_value
    response.status = 302
    response.getheader.return_value = "https://internal.invalid/"
    monkeypatch.setattr(CodeEditor.http.client, "HTTPSConnection", lambda *a, **kw: mock)
    with pytest.raises(ValueError, match="public IP"):
        CodeEditor._webfetch({"url": "https://example.com"})
    mock.request.assert_called_once()
    mock.close.assert_called_once()


def test_webfetch_rejects_non_http_urls():
    with pytest.raises(ValueError, match="http"):
        CodeEditor.apply_tool([], "webfetch", {"url": "file:///tmp/secret"})


def test_websearch_uses_exa_mcp(monkeypatch):
    calls = []
    response = SimpleNamespace(
        text='{"result":{"content":[{"type":"text","text":"result"}]}}',
    )
    response.raise_for_status = lambda: None

    def post(url, **kwargs):
        calls.append((url, kwargs))
        return response

    monkeypatch.setenv("EXA_API_KEY", "secret")
    monkeypatch.setenv("OPENCODE_WEBSEARCH_PROVIDER", "exa")
    monkeypatch.setattr(CodeEditor.requests, "post", post)

    result = CodeEditor.apply_tool([], "websearch", {"query": "vim ollama"})

    assert result["content"] == "result"
    assert calls[0][0] == "https://mcp.exa.ai/mcp"
    assert calls[0][1]["headers"]["X-API-Key"] == "secret"
    assert calls[0][1]["allow_redirects"] is False
    assert calls[0][1]["json"]["params"]["name"] == "web_search_exa"


def _capture_websearch_post(monkeypatch):
    calls = []
    response = SimpleNamespace(
        text='event: message\ndata: {"result":{"content":[{"type":"text","text":"keenable result"}]}}\n',
    )
    response.raise_for_status = lambda: None

    def post(url, **kwargs):
        calls.append((url, kwargs))
        return response

    monkeypatch.setattr(CodeEditor.requests, "post", post)
    return calls


def test_websearch_uses_keenable_mcp_when_selected(monkeypatch):
    calls = _capture_websearch_post(monkeypatch)
    monkeypatch.setenv("OPENCODE_WEBSEARCH_PROVIDER", "keenable")
    monkeypatch.setenv("KEENABLE_API_KEY", "secret")

    result = CodeEditor.apply_tool([], "websearch", {"query": "vim ollama", "numResults": 80})

    assert result["content"] == "keenable result"
    url, kwargs = calls[0]
    assert url == "https://api.keenable.ai/mcp"
    assert kwargs["headers"]["X-API-Key"] == "secret"
    assert kwargs["headers"]["X-Keenable-Title"] == "vim-ollama"
    assert kwargs["json"]["params"]["name"] == "search_web_pages"
    assert kwargs["json"]["params"]["arguments"] == {"query": "vim ollama", "max_results": 50}


def test_websearch_keenable_works_without_key(monkeypatch):
    calls = _capture_websearch_post(monkeypatch)
    monkeypatch.setenv("OPENCODE_WEBSEARCH_PROVIDER", "keenable")
    monkeypatch.delenv("KEENABLE_API_KEY", raising=False)

    CodeEditor.apply_tool([], "websearch", {"query": "vim ollama"})

    assert "X-API-Key" not in calls[0][1]["headers"]
    assert calls[0][1]["json"]["params"]["arguments"]["max_results"] == 8


def test_websearch_default_ignores_keenable_key(monkeypatch):
    calls = _capture_websearch_post(monkeypatch)
    monkeypatch.delenv("OPENCODE_WEBSEARCH_PROVIDER", raising=False)
    monkeypatch.delenv("EXA_API_KEY", raising=False)
    monkeypatch.delenv("PARALLEL_API_KEY", raising=False)
    monkeypatch.setenv("KEENABLE_API_KEY", "secret")

    with pytest.raises(ValueError, match="configured search provider"):
        CodeEditor.apply_tool([], "websearch", {"query": "vim ollama"})
    assert not calls
    monkeypatch.setenv("PARALLEL_API_KEY", "test")
    CodeEditor.apply_tool([], "websearch", {"query": "vim ollama"})

    assert calls[0][0] == "https://search.parallel.ai/mcp"


@pytest.mark.parametrize("mode", ["plan", "build"])
def test_web_tools_disabled_at_dispatch(monkeypatch, mode):
    def request(messages, settings, tools):
        assert not CodeEditor.WEB_TOOL_NAMES.intersection(t["function"]["name"] for t in tools)
        if messages[-1].get("role") == "tool":
            return {"content": "done"}
        return {"tool_calls": [{"function": {"name": "webfetch", "arguments": {}}}]}

    monkeypatch.setattr(CodeEditor, "_ollama_request", request)
    monkeypatch.setattr(CodeEditor, "_webfetch", lambda args: pytest.fail("disabled tool ran"))
    _, messages = CodeEditor._run_edit("inspect", [], "", {"mode": mode})
    assert "web tools are disabled" in messages[-2]["content"]


@pytest.mark.parametrize("provider", ["exa", "parallel", "keenable"])
@pytest.mark.parametrize("sse", [False, True])
def test_websearch_reports_mcp_tool_errors(monkeypatch, provider, sse):
    monkeypatch.setenv("OPENCODE_WEBSEARCH_PROVIDER", provider)
    payload = json.dumps({
        "jsonrpc": "2.0",
        "id": 1,
        "result": {
            "isError": True,
            "content": [
                {"type": "text", "text": "Error: rate limit exceeded (rate_limited)"},
                {"type": "text", "text": "Retry after: 30s"},
            ],
        },
    })
    response = SimpleNamespace(text=f"event: message\ndata: {payload}\n\n" if sse else payload)
    response.raise_for_status = lambda: None
    monkeypatch.setattr(CodeEditor.requests, "post", lambda *args, **kwargs: response)

    with pytest.raises(RuntimeError) as error:
        CodeEditor.apply_tool([], "websearch", {"query": "vim ollama"})

    assert str(error.value) == (
        "websearch failed: Error: rate limit exceeded (rate_limited)\nRetry after: 30s"
    )


def test_mcp_search_error_without_text_uses_fallback():
    body = json.dumps({"result": {"isError": True, "content": []}})
    with pytest.raises(RuntimeError, match="MCP tool returned an error"):
        CodeEditor._parse_mcp_search_response(body)


@pytest.mark.parametrize("error_flag", [{}, {"isError": False}])
@pytest.mark.parametrize("provider", ["exa", "parallel", "keenable"])
def test_websearch_keeps_successful_mcp_results(monkeypatch, provider, error_flag):
    monkeypatch.setenv("OPENCODE_WEBSEARCH_PROVIDER", provider)
    response = SimpleNamespace(text=json.dumps({
        "result": {
            **error_flag,
            "content": [
                {"type": "image", "data": ""},
                {"type": "text", "text": "first result"},
                {"type": "text", "text": "second result"},
            ],
        },
    }))
    response.raise_for_status = lambda: None
    monkeypatch.setattr(CodeEditor.requests, "post", lambda *args, **kwargs: response)

    result = CodeEditor.apply_tool([], "websearch", {"query": "vim ollama"})

    assert result == {"ok": True, "message": "searched the web for vim ollama", "content": "first result"}


def test_grep_timeout_is_reported_not_skipped(tmp_path, monkeypatch):
    import regex

    def timeout(line, *, timeout):
        assert 0 < timeout <= 1
        raise TimeoutError

    (tmp_path / "test.txt").write_text("example")
    monkeypatch.setattr(regex, "compile", lambda pattern: SimpleNamespace(search=timeout))
    with pytest.raises(ValueError, match="grep timed out"):
        CodeEditor._grep_files(str(tmp_path), {"path": "test.txt", "pattern": "example"})


def test_grep_supports_file_paths(tmp_path):
    path = tmp_path / "main.c"
    path.write_text("int main(void) {}\n")

    grep_result = apply_tool([], "grep", {"pattern": r"main", "path": "main.c"}, str(tmp_path))

    assert grep_result["content"] == "main.c:1:int main(void) {}"

    with pytest.raises(ValueError, match="regular directory"):
        apply_tool([], "glob", {"pattern": "*.c", "path": "main.c"}, str(tmp_path))


def test_list_files_supports_non_recursive_and_recursive_modes(tmp_path):
    source = tmp_path / "src"
    source.mkdir()
    nested = source / "nested"
    nested.mkdir()
    (tmp_path / "README.md").write_text("readme")
    (source / "main.c").write_text("main")
    (nested / "detail.txt").write_text("detail")

    immediate = apply_tool([], "list_files", {"path": "."}, str(tmp_path))
    recursive = apply_tool([], "list_files", {"path": ".", "recursive": True}, str(tmp_path))

    assert immediate["content"] == "README.md"
    assert recursive["content"].splitlines() == ["README.md", "src/main.c", "src/nested/detail.txt"]


def test_list_files_ignores_git_directories(tmp_path):
    (tmp_path / "visible.txt").write_text("visible")
    (tmp_path / ".hidden.txt").write_text("hidden")
    git_directory = tmp_path / ".git"
    git_directory.mkdir()
    (git_directory / "config").write_text("internal")
    nested_git_directory = tmp_path / "src" / ".git"
    nested_git_directory.mkdir(parents=True)
    (nested_git_directory / "index").write_text("internal")
    (tmp_path / "src" / ".hidden.txt").write_text("hidden")

    result = apply_tool([], "list_files", {"path": ".", "recursive": True}, str(tmp_path))

    assert result["content"].splitlines() == ["visible.txt"]


def test_inspection_tools_reject_paths_outside_workspace(tmp_path):
    with pytest.raises(ValueError):
        apply_tool([], "read_file", {"path": "../outside.txt"}, str(tmp_path))
    with pytest.raises(ValueError):
        apply_tool([], "grep", {"pattern": "x", "path": "../"}, str(tmp_path))
    with pytest.raises(ValueError):
        apply_tool([], "list_files", {"path": "../"}, str(tmp_path))


def test_make_result_is_returned_to_model_without_becoming_buffer_operation(monkeypatch):
    responses = iter([
        {"tool_calls": [{"id": "make-1", "function": {"name": "vim-make", "arguments": {"arguments": ""}}}]},
        {"tool_calls": []},
    ])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))
    monkeypatch.setattr(CodeEditor, "_request_make", lambda arguments: {
        "ok": False,
        "message": "Vim :make returned diagnostics",
        "diagnostics": [{"filename": "main.cpp", "lnum": 4, "text": "error"}],
    })

    operations, messages = CodeEditor._run_edit("build it", ["code"], "cpp", {"provider": "ollama"})

    assert operations == []
    tool_result = next(message for message in messages if message.get("role") == "tool")
    assert "diagnostics" in tool_result["content"]


def test_malformed_tool_arguments_are_returned_as_tool_errors(monkeypatch):
    responses = iter([
        {"tool_calls": [{"id": "bad-1", "function": {"name": "read_file", "arguments": '{"path":"main.py"'}}]},
        {"content": "retrying"},
    ])
    monkeypatch.setattr(CodeEditor, "_ollama_request", lambda messages, settings, tools: next(responses))

    operations, messages = CodeEditor._run_edit("inspect", [], "", {"provider": "ollama"})

    assert operations == []
    tool_result = next(message for message in messages if message.get("role") == "tool")
    assert "malformed JSON" in tool_result["content"]


@pytest.mark.parametrize("arguments", ["all && touch hacked", "-f Makefile", "all; clean"])
def test_make_rejects_command_arguments(arguments):
    result = CodeEditor._request_make({"arguments": arguments})

    assert result["ok"] is False
    assert "only make target names" in result["error"]


def test_execute_rejects_paths_outside_workspace(tmp_path):
    project = tmp_path / "workspace"
    project.mkdir()

    result = CodeEditor._request_execute(
        {"path": "../program", "arguments": []},
        cwd=str(project),
        allow_project_executables=True,
    )

    assert result["ok"] is False
    assert "resolves outside the current project" in result["message"]


def test_execute_rejects_system_executable_not_in_allowlist(tmp_path):
    result = CodeEditor._request_execute(
        {"path": "/usr/bin/sh", "arguments": []},
        cwd=str(tmp_path / "workspace"),
        allow_system_tools=True,
        execute_allowlist=[],
    )

    assert result["ok"] is False
    assert "execute allowlist" in result["message"]
    assert "g:ollama_execute_allowlist" in result["message"]
    assert result["resolved"].startswith("/")


def _project_exec_path(tmp_path):
    project = tmp_path / "workspace"
    project.mkdir()
    script = project / "build"
    script.write_text("#!/bin/sh\nexit 0\n")
    script.chmod(script.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return project, script


@pytest.mark.parametrize("absolute", [False, True])
def test_execute_allows_canonical_project_executable_with_option(tmp_path, monkeypatch, absolute):
    project, script = _project_exec_path(tmp_path)
    result_box = {}
    submitted_arguments = []

    original_progress = CodeEditor._progress

    def progress(message, **kwargs):
        if kwargs.get("type") == "execute_request":
            submitted_arguments.append(kwargs["arguments"])
        return original_progress(message, **kwargs)

    monkeypatch.setattr(CodeEditor, "_progress", progress)

    def run():
        result_box["value"] = CodeEditor._request_execute(
            {"path": str(script) if absolute else "sub/../build", "arguments": []},
            cwd=str(project),
            execute_allowlist=[],
            allow_project_executables=True,
        )
    thread = threading.Thread(target=run, daemon=True)
    thread.start()
    deadline = time.time() + 2
    submitted = False
    while not submitted and time.time() < deadline:
        request_id = next(iter(CodeEditor.g_make_results), None)
        if request_id is not None:
            CodeEditor.submit_make_result(request_id, {"ok": True, "output": ""})
            submitted = True
        else:
            time.sleep(0.02)
    thread.join(2)
    assert submitted
    assert result_box["value"]["ok"] is True
    assert submitted_arguments[0]["path"] == str(script.resolve())


@pytest.mark.parametrize("absolute", [False, True])
def test_execute_denies_project_executable_without_option(tmp_path, absolute):
    project, script = _project_exec_path(tmp_path)

    result = CodeEditor._request_execute(
        {"path": str(script) if absolute else "build", "arguments": []},
        cwd=str(project),
        allow_system_tools=True,
        execute_allowlist=[],
        allow_project_executables=False,
    )

    assert result["ok"] is False
    assert "g:ollama_execute_allow_project_executables" in result["message"]


def test_unsandboxed_execution_uses_private_snapshot(tmp_path, monkeypatch):
    project, script = _project_exec_path(tmp_path)
    original = script.read_bytes()
    copies = []

    def submit(arguments):
        copy = Path(arguments["snapshot"])
        copies.append(copy)
        script.write_text("changed")
        assert copy.read_bytes() == original
        assert copy.stat().st_mode & 0o777 == 0o500
        assert arguments["sha256"] == CodeEditor.hashlib.sha256(original).hexdigest()
        return {"ok": True}

    monkeypatch.setattr(CodeEditor, "_submit_execute", submit)
    CodeEditor._request_execute({"path": "build", "arguments": [], "snapshot": str(script)},
                                cwd=str(project), allow_project_executables=True)
    assert copies and not copies[0].exists()


def test_execute_denies_absolute_path_outside_project_with_option(tmp_path):
    result = CodeEditor._request_execute(
        {"path": "/usr/bin/sh", "arguments": []},
        cwd=str(tmp_path / "workspace"),
        allow_system_tools=True,
        execute_allowlist=[],
        allow_project_executables=True,
    )

    assert result["ok"] is False
    assert "g:ollama_execute_allowlist" in result["message"]


def test_execute_denies_project_symlink_that_resolves_outside(tmp_path):
    project = tmp_path / "workspace"
    project.mkdir()
    script = tmp_path / "outside"
    script.write_text("#!/bin/sh\nexit 0\n")
    script.chmod(script.stat().st_mode | stat.S_IXUSR)
    (project / "build").symlink_to(script)

    result = CodeEditor._request_execute(
        {"path": "build", "arguments": []},
        cwd=str(project),
        allow_project_executables=True,
    )

    assert result["ok"] is False
    assert "system executables are disabled" in result["message"]


@pytest.mark.parametrize("field", ["timeout", "kill_timeout"])
def test_execute_rejects_negative_timeouts(field):
    result = CodeEditor._request_execute({
        "path": "program",
        "arguments": [],
        field: -1,
    })

    assert result["ok"] is False
    assert field in result["error"]


def test_execute_schema_defines_timeout_defaults():
    execute_tool = next(tool for tool in CodeEditor.EXECUTE_TOOLS if tool["function"]["name"] == "execute")
    properties = execute_tool["function"]["parameters"]["properties"]

    assert properties["timeout"]["default"] == 30
    assert properties["kill_timeout"]["default"] == 3
    assert properties["cwd"]["type"] == "string"


@pytest.mark.parametrize("cwd", ["", "../other", "/tmp/other", "C:\\other"])
def test_execute_rejects_invalid_cwd(cwd):
    result = CodeEditor._request_execute({
        "path": "program",
        "arguments": [],
        "cwd": cwd,
    })

    assert result["ok"] is False
    assert "execute cwd" in result["error"]


def test_git_add_uses_structured_command_without_shell(monkeypatch, tmp_path):
    calls = []

    def run(command, **kwargs):
        calls.append((command, kwargs))
        return SimpleNamespace(returncode=0, stdout="", stderr="")

    monkeypatch.setattr(CodeEditor.subprocess, "run", run)
    result = CodeEditor._run_git_tool(str(tmp_path), "git_add", {"paths": ["main.c", "src"]})

    assert result["ok"]
    assert calls == [(["git", "add", "--", "main.c", "src"], {
        "cwd": str(tmp_path), "capture_output": True, "text": True, "timeout": 120, "check": False,
    })]


def test_git_restore_requires_paths_and_supports_staged_restore(monkeypatch, tmp_path):
    calls = []

    def run(command, **kwargs):
        calls.append(command)
        return SimpleNamespace(returncode=0, stdout="", stderr="")

    monkeypatch.setattr(CodeEditor.subprocess, "run", run)
    result = CodeEditor._run_git_tool(
        str(tmp_path), "git_restore", {"paths": ["main.c"], "staged": True}
    )

    assert result["ok"]
    assert calls == [["git", "restore", "--staged", "--", "main.c"]]
    with pytest.raises(ValueError, match="non-empty list of paths"):
        CodeEditor._run_git_tool(str(tmp_path), "git_restore", {"paths": []})
