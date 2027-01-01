#!/usr/bin/env python3
import importlib.util
import os
import re
import sys

sys.dont_write_bytecode = True

CONFIG_UI = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..",
                         "templates", "orchestrator-spec", "config-ui.py")
PINNED = 'model = "my-codex-model"'


def load_ui():
    spec = importlib.util.spec_from_file_location("orch_config_ui", CONFIG_UI)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def change(ui, claude, codex):
    ui.apply_setting(claude, False, "role.worker.model", "opus")
    ui.apply_setting(claude, False, "role.judge.desiredEffort", "high")
    ui.apply_setting(claude, False, "group.testWrites", True)
    ui.apply_setting(codex, True, "role.validator.desiredEffort", "high")
    worker = os.path.join(codex, "agents", "implementation-worker.toml")
    ui.write_text(worker, re.sub(r"(?m)^# model = .*$", PINNED,
                                 ui.read_text(worker), count=1))


def check(ui, claude, codex):
    wanted = (
        (claude, "implementation-worker.md", r"(?m)^model: opus$"),
        (claude, "result-judge.md", r"(?m)^effort: high$"),
        (claude, "test-validator.md", r"(?m)^tools:.*\bEdit, Write\b"),
        (codex, "test-validator.toml",
         r'(?m)^model_reasoning_effort = "high"$'),
        (codex, "implementation-worker.toml",
         r"(?m)^%s$" % re.escape(PINNED)),
    )
    lost = [name for root, name, pattern in wanted
            if not re.search(pattern, ui.read_text(
                os.path.join(root, "agents", name)))]
    if lost:
        print("FAIL: back to the shipped settings: %s" % ", ".join(lost))
    return not lost


def refuses_extra_lines(ui, claude):
    config = os.path.join(claude, "orchestration.json")
    agent = os.path.join(claude, "agents", "implementation-worker.md")
    kept, before = ui.read_text(config), ui.read_text(agent)
    for model in ("opus\\nhooks: x", "opus\\\\nhooks:\\\\tx"):
        ui.write_text(config, kept.replace('"opus"', '"%s"' % model, 1))
        try:
            ui.reapply_settings(claude, False)
        except ValueError:
            pass
        finally:
            ui.write_text(config, kept)
        if ui.read_text(agent) != before:
            print("FAIL: the model %s was written into an agent file" % model)
            return False
    return True


if __name__ == "__main__":
    step, claude_dir, codex_dir = sys.argv[1:]
    if step == "change":
        change(load_ui(), claude_dir, codex_dir)
    elif not all([check(load_ui(), claude_dir, codex_dir),
                  refuses_extra_lines(load_ui(), claude_dir)]):
        sys.exit(1)
