import importlib.util
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import threading

sys.dont_write_bytecode = True
ROOT = pathlib.Path(__file__).resolve().parent.parent
PICTURES = ROOT / "docs" / "pictures"
DEMO_HOME = "/home/you"
BROWSERS = (
    "google-chrome", "chromium", "chromium-browser", "chrome", "msedge",
    "C:/Program Files/Google/Chrome/Application/chrome.exe",
    "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe",
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
)
SIZE = (980, 760)
OPEN_CODEX = """<script>
const waiting = setInterval(() => {
  const tabs = document.querySelectorAll(".tab");
  if (tabs.length < 2) return;
  clearInterval(waiting);
  tabs[1].click();
}, 50);
</script></body>"""
SHOTS = {"settings-claude": "</body>", "settings-codex": OPEN_CODEX}


def find_browser():
    for candidate in BROWSERS:
        found = shutil.which(candidate)
        if found:
            return found
    sys.exit("Chrome, Chromium or Edge is needed to take the pictures.")


def install(home):
    env = {key: value for key, value in os.environ.items()
           if not key.startswith("ORCH_")}
    env.update(ORCH_NONINTERACTIVE="1", ORCH_PLATFORM="both",
               ORCH_SCOPE="project", ORCH_PROJECT_DIR=str(home),
               ORCH_CODEX_CONFIG_PATH_OVERRIDE=str(home / "config.toml"))
    if os.name == "nt":
        command = ["powershell.exe", "-NoProfile", "-ExecutionPolicy",
                   "Bypass", "-File", str(ROOT / "install.ps1")]
    else:
        command = ["bash", str(ROOT / "install.sh")]
    subprocess.run(command, env=env, check=True, stdout=subprocess.DEVNULL)
    for target in (".claude", ".codex"):
        state = home / target / "orchestrator-spec" / "install-state.json"
        data = json.loads(state.read_text(encoding="utf-8"))
        data["lastCheckedAt"] = data["installedAt"]
        state.write_text(json.dumps(data), encoding="utf-8")


def load_ui():
    path = ROOT / "templates" / "orchestrator-spec" / "config-ui.py"
    spec = importlib.util.spec_from_file_location("config_ui", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def tune_codex(ui, home):
    directory = str(home / ".codex")
    ui.apply_profile(directory, True, "thorough")
    ui.apply_setting(directory, True, "workflow.maximumParallelWorkers", 2)


def serve(ui, home):
    class DemoHandler(ui.Handler):
        token = "demo"
        root = str(home / ".claude")

        def state(self):
            text = json.dumps(super().state())
            for shown in (str(home), home.as_posix()):
                text = text.replace(json.dumps(shown)[1:-1], DEMO_HOME)
            return json.loads(text.replace("\\\\", "/"))

    server = ui.http.server.ThreadingHTTPServer(("127.0.0.1", 0), DemoHandler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def main():
    browser = find_browser()
    PICTURES.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as scratch:
        home = pathlib.Path(scratch).resolve() / "home"
        home.mkdir()
        install(home)
        ui = load_ui()
        tune_codex(ui, home)
        original_page = ui.page()
        server = serve(ui, home)
        url = "http://127.0.0.1:%d/?t=demo" % server.server_address[1]
        for name, ending in SHOTS.items():
            ui.page = lambda: original_page.replace("</body>", ending)
            subprocess.run(
                [browser, "--headless=new", "--disable-gpu",
                 "--hide-scrollbars", "--force-device-scale-factor=2",
                 "--virtual-time-budget=4000",
                 "--user-data-dir=" + str(pathlib.Path(scratch) / name),
                 "--window-size=%d,%d" % SIZE,
                 "--screenshot=" + str(PICTURES / (name + ".png")), url],
                check=True, stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL)
            print(PICTURES / (name + ".png"))
        server.shutdown()


if __name__ == "__main__":
    main()
