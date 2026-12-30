"""Run on a fresh, dedicated English API 37 emulator with a 1080x2400 display."""
import os
from pathlib import Path
import re
import subprocess
import sys
import threading
import time
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Android/Jarvis"))
import mock_mac

PACKAGE = "app.jarvis.phone"
SDK = Path(os.environ.get("ANDROID_HOME", Path.home() / "Library/Android/sdk"))


def adb(*args):
    return subprocess.check_output(
        [SDK / "platform-tools/adb", "-s", sys.argv[1], *args], timeout=90, text=True
    )


def shell(*args):
    return adb("shell", *args)


def touch(node):
    x, y, right, bottom = map(int, re.findall(r"\d+", node.get("bounds")))
    shell("input", "tap", str((x + right) // 2), str((y + bottom) // 2))


def find(label, tap=False):
    for _ in range(12):
        data = adb("exec-out", "uiautomator", "dump", "/dev/tty")
        end = data.find("</hierarchy>")
        if end >= 0:
            nodes = list(ET.fromstring(data[:end + len("</hierarchy>")]).iter("node"))
            # A slow emulator may show an unrelated System UI watchdog prompt.
            # Never mask an ANR in the app under test.
            if any("System UI isn't responding" in n.get("text", "") for n in nodes):
                wait = next((n for n in nodes if n.get("text") == "Wait"), None)
                if wait is not None:
                    touch(wait)
                    time.sleep(2)
                    continue
            for node in nodes:
                if not any(label in node.get(k, "") for k in ("text", "content-desc")):
                    continue
                if tap:
                    touch(node)
                print("Found", label, flush=True)
                return
        time.sleep(1)
    raise AssertionError(f"Could not find {label!r}")


def exercise(port):
    shell("am", "start", "-n", PACKAGE + "/local.aurafall.phone.MainActivity")
    find("Practice confirmations", True)
    find("Try yes", True)
    shell("input", "text", "maybe")
    find("Check reply", True)
    find("Unclear.")
    shell("input", "keyevent", "4")
    shell("input", "keyevent", "4")
    link = f"'jarvis://pair?host=10.0.2.2:{port}&code={mock_mac.CODE}'"
    shell("am", "start", "-a", "android.intent.action.VIEW", "-d", link, PACKAGE)
    time.sleep(1)
    shell("input", "swipe", "536", "1800", "536", "250", "420")
    find("Anthropic, DeepSeek, Kimi, OpenRouter or a custom service")
    find("Agree and connect", True)
    find("Connected")
    assert "TalkService" not in shell("dumpsys", "activity", "services", PACKAGE)
    assert "android.permission.RECORD_AUDIO: granted=true" not in shell("dumpsys", "package", PACKAGE)
    find("Or type it", True)
    shell("input", "text", "Open%sChrome")
    find("Send", True)
    find("Chrome is open")
    find("More", True)
    find("Enable headset session", True)
    find("Anyone with the headset")
    find("Cancel", True)
    assert "TalkService" not in shell("dumpsys", "activity", "services", PACKAGE)


if __name__ == "__main__":
    if len(sys.argv) != 2 or not re.fullmatch(r"emulator-\d+", sys.argv[1]):
        sys.exit("Supply a dedicated emulator serial, e.g. emulator-5554")
    if shell("pm", "list", "packages", PACKAGE).strip():
        sys.exit("Use a fresh emulator with no existing Jarvis installation.")
    apk = ROOT / "Android/Jarvis/build/outputs/apk/debug/Jarvis-debug.apk"
    adb("install", str(apk))
    shell("pm", "grant", PACKAGE, "android.permission.ACCESS_LOCAL_NETWORK")
    with mock_mac.ThreadingHTTPServer(("127.0.0.1", 0), mock_mac.Mac) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            exercise(server.server_port)
        finally:
            server.shutdown()
    print("Passed pairing, offline practice, typing and headset opt-out.")
