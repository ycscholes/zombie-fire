"""实机并发对照。只在已核验的历练首屏或末屏执行一次固定方向拖动，禁止自动补发。"""
import argparse
import json
import queue
import subprocess
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import verify_pointer_isolation as iso

ROOT = Path(__file__).resolve().parents[1]
TYPES = {1: "down", 2: "up", 5: "move", 6: "drag", 22: "wheel"}


def overlap(routes, events):
    """只计入按下与松开之间到达前台进程的配对事件，排除启动和观察尾段。"""
    times = [route["timestamp_ns"] for route in routes]
    if len(times) != 14 or any(a >= b for a, b in zip(times, times[1:])):
        raise ValueError("拖动时间序列不完整")
    inside = sorted({(t, kind) for t, kind in events if times[0] < t < times[-1]})
    counts = {name: sum(k == kind for _, k in inside) for kind, name in TYPES.items()}
    held = False
    click = False
    for _, kind in inside:
        if kind == 1:
            held = True
        elif kind == 2 and held:
            click = True
    return {"paired": counts, "complete_click": click,
            "concurrent": click or counts["move"] + counts["drag"] >= 3 or counts["wheel"] >= 2}


def endpoint(positions, up):
    anchors = {"深渊挑战": .203, "深渊同行": .343} if up else {"跨服战场争霸": .407, "元素试炼": .751}
    return all(abs(positions.get(k, -1) - y) <= .015 for k, y in anchors.items())


def verify(up):
    state = iso._inspect()
    target = iso._select_target(state)
    front = state["frontmost"]
    if (front["pid"] == target["pid"] or front.get("bundle") == "com.apple.loginwindow"
            or not target["onscreen"] or (target["width"], target["height"]) != (508, 949)
            or not target.get("owner_connection_id")):
        raise iso.IsolationBlocked("需要外部前台和可见的标准游戏窗口")
    seen = queue.Queue()
    observer = ROOT / ".generated/zombie_pointer_overlap"
    with subprocess.Popen([observer, str(front["pid"])], stdout=subprocess.PIPE, text=True) as proc:
        deadline = time.monotonic() + 10
        try:
            if proc.stdout.readline().strip() != "ready":
                raise iso.IsolationBlocked("前台监听未就绪")
            def collect():
                for line in proc.stdout:
                    stamp, kind = map(int, line.split())
                    seen.put((time.monotonic(), stamp, kind))
            reader = threading.Thread(target=collect, daemon=True)
            reader.start()
            deadline = time.monotonic() + 10
            while proc.poll() is None and time.monotonic() < deadline:
                before = iso._read_business_evidence(target, [])["hall_positions"]
                if not endpoint(before, up):
                    raise iso.IsolationBlocked("当前页面不在预期的历练列表端点")
                try:
                    arrival, _, _ = seen.get(timeout=.8)
                    while not seen.empty():
                        arrival, _, _ = seen.get_nowait()
                except queue.Empty:
                    continue
                if time.monotonic() - arrival > .15:
                    continue
                now = iso._inspect()
                if now["frontmost"] != front or iso._select_target(now) != target or proc.poll() is not None:
                    raise iso.IsolationBlocked("前台或游戏窗口发生变化")
                x, y = target["x"] + 425, target["y"]
                start, end = (845, 205) if up else (205, 845)
                result = iso._post_drag(target, (x, y + start), (x, y + end))
                time.sleep(.1)
                alive = proc.poll() is None
                break
            else:
                raise iso.IsolationBlocked("未等到可验证的前台活动，零投递")
        finally:
            if proc.poll() is None and time.monotonic() < deadline:
                proc.terminate()
            proc.wait(timeout=4)
    reader.join(timeout=1)
    events = []
    while not seen.empty():
        _, stamp, kind = seen.get_nowait()
        events.append((stamp, kind))
    summary = overlap(result["routes"], events)
    time.sleep(1.5)
    final = iso._inspect()
    if iso._select_target(final) != target:
        raise RuntimeError("投递后窗口已变，效果未知")
    after = iso._read_business_evidence(target, [])["hall_positions"]
    motion = iso._hall_motion(before, after, up)
    checks = {"observer": alive, "routes": iso._drag_routes_ok(result), "effect": motion["full_page"],
              "front": final["frontmost"] == front and len(result["samples"]) == 16 and
              all(s["frontmost_pid"] == front["pid"] for s in result["samples"]),
              "overlap": summary["concurrent"]}
    return {"verdict": "pass" if all(checks.values()) else "inconclusive", "checks": checks,
            "window": target["window_id"], "front": front["bundle"], "motion": motion, **summary}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("direction", choices=["up", "down"], help="up 从顶部拖到底，down 从底部拖到顶")
    try:
        report = verify(parser.parse_args().direction == "up")
    except iso.IsolationBlocked as exc:
        report = {"verdict": "blocked", "error": str(exc)}
    print(json.dumps(report, ensure_ascii=False, indent=2))
    sys.exit(0 if report["verdict"] == "pass" else 1)
