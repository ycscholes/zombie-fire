"""使用自有 App 测两个方向的像素滚轮，记录系统和网页的真实处理结果。"""

import argparse
import hashlib
import json
import os
import plistlib
import secrets
import subprocess
import tempfile
import time
from pathlib import Path


SOURCE = Path(__file__).resolve().with_name("owned_wheel_probe.m")
ROOT = SOURCE.parents[4]
PAGE = """<!doctype html>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
<style>
html,body{margin:0;width:100%;height:100%;overflow:hidden}
#panel{width:100%;height:100%;overflow:scroll}
#content{width:1400px;height:2200px;background:repeating-linear-gradient(45deg,#ddd 0 30px,#eee 30px 60px)}
</style>
<div id="panel"><div id="content">自有滚轮接收测试</div></div>
<script>
const panel=document.getElementById('panel');
const events=[];
panel.addEventListener('wheel',e=>{
  events.push({dx:e.deltaX,dy:e.deltaY,mode:e.deltaMode,buttons:e.buttons,trusted:e.isTrusted});
},{passive:true});
window.probeSnapshot=()=>({events,scrollTop:panel.scrollTop,scrollLeft:panel.scrollLeft,
  hasFocus:document.hasFocus(),width:innerWidth,height:innerHeight});
</script>
"""


def save(path, payload):
    """排他写入每次实验的原始结果。"""
    with path.open("x") as stream:
        json.dump(payload, stream, ensure_ascii=False, indent=2)


def trial(binary, page, directory, axis):
    """创建本次自有接收窗口并完成一次滚轮序列，退出时清理自有进程。"""
    directory.mkdir(mode=0o700)
    nonce = secrets.token_hex(16)
    ready_path = directory / "ready.json"
    sender = {"post_count": 0, "error": "receiver_not_ready"}
    with (directory / "appkit.jsonl").open("x") as appkit, (directory / "receiver.stderr").open("x") as errors:
        child = subprocess.Popen(
            [str(binary), "receiver", str(directory), str(page), "none", nonce],
            stdout=appkit, stderr=errors,
        )
        try:
            ready = None
            deadline = time.monotonic() + 12
            while child.poll() is None and time.monotonic() < deadline:
                if ready_path.exists():
                    try:
                        ready = json.loads(ready_path.read_text())
                    except json.JSONDecodeError:
                        pass
                    else:
                        break
                time.sleep(0.05)
            if ready is not None:
                if (ready["nonce"] != nonce or ready["parent_pid"] != os.getpid()
                        or ready["binding"]["pid"] != child.pid
                        or Path(ready["binary"]).resolve() != binary):
                    raise RuntimeError("owned receiver handshake mismatch")
                checked = subprocess.run([str(binary), "check", str(ready_path)],
                                         capture_output=True, text=True, timeout=5)
                check = json.loads(checked.stdout)
                save(directory / "check.json", check)
                if checked.returncode == 0 and check["valid"]:
                    sent = subprocess.run([str(binary), "wheel", str(ready_path), axis],
                                          capture_output=True, text=True, timeout=8)
                    sender = json.loads(sent.stdout)
                    (directory / "sender.stderr").write_text(sent.stderr)
                else:
                    sender = {"post_count": 0, "error": check["error"]}
            save(directory / "sender.json", sender)
            time.sleep(0.6)
            (directory / "finish").touch(exist_ok=False)
            child.wait(timeout=8)
        finally:
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()
    result_path = directory / "result.json"
    receiver = json.loads(result_path.read_text()) if result_path.exists() else {"error": "receiver_missing_result"}
    web = receiver.get("web_state", {})
    appkit_events = [json.loads(line) for line in (directory / "appkit.jsonl").read_text().splitlines()]
    samples = receiver.get("environment_samples", [])
    summary = {
        "axis": axis, "post_count": sender["post_count"], "sender_error": sender.get("error"),
        "receiver_error": receiver.get("error"), "appkit_count": len(appkit_events),
        "appkit_phases": [event["phase"] for event in appkit_events],
        "appkit_pressed_buttons": sorted({event["pressed_buttons"] for event in appkit_events}),
        "web_events": web.get("events", []), "scroll_top": web.get("scrollTop"),
        "scroll_left": web.get("scrollLeft"),
        "foreground_pids": sorted({sample["frontmost_pid"] for sample in samples}),
        "cursor_positions": sorted({(sample["cursor"]["x"], sample["cursor"]["y"]) for sample in samples}),
    }
    save(directory / "summary.json", summary)
    return summary


def main():
    """编译当前实验源码并分别执行纵向和横向的自有窗口对照。"""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, required=True)
    output = parser.parse_args().output_dir.resolve()
    output.mkdir(mode=0o700)
    page = output / "fixture.html"
    page.write_text(PAGE, encoding="utf-8")
    with tempfile.TemporaryDirectory(prefix="zombie-owned-wheel-") as temp:
        app = Path(temp) / "OwnedWheel.app"
        binary = app / "Contents/MacOS/probe"
        binary.parent.mkdir(parents=True)
        with (app / "Contents/Info.plist").open("wb") as stream:
            plistlib.dump({"CFBundleIdentifier": "local.codex.zombie-owned-wheel",
                           "CFBundleExecutable": "probe", "CFBundlePackageType": "APPL",
                           "CFBundleName": "Codex 滚轮接收诊断", "LSUIElement": True}, stream)
        built = subprocess.run(
            ["clang", "-fobjc-arc", "-O2", "-Wall", "-Wextra", "-I", str(ROOT / "scripts"),
             str(SOURCE), "-framework", "AppKit", "-framework", "WebKit",
             "-framework", "ApplicationServices", "-o", str(binary)],
            capture_output=True, text=True, timeout=20,
        )
        (output / "build.log").write_text(built.stdout + built.stderr)
        built.check_returncode()
        results = []
        for axis in ("y", "x"):
            result = trial(binary.resolve(), page, output / axis, axis)
            results.append(result)
            print(json.dumps(result, ensure_ascii=False), flush=True)
            if result["sender_error"] or result["receiver_error"]:
                break
        save(output / "manifest.json", {
            "trials": results, "source_sha256": hashlib.sha256(SOURCE.read_bytes()).hexdigest(),
            "binary_sha256": hashlib.sha256(binary.read_bytes()).hexdigest(),
            "wechat_wheel_posts": 0,
        })


if __name__ == "__main__":
    main()
