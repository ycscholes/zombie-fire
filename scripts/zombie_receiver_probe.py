"""真实接收端实验：仅自有子进程，固定六个对照，不向微信输入或改变前台。"""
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


SCRIPTS = Path(__file__).resolve().parent


def summarize_trial(sender, receiver, control):
    """分别报告投递、真实分发和控件结果，避免把tap接收当作业务成功。"""
    web = receiver.get('web_state', {})
    events = web.get('events', [])
    held = False
    lost_left = False
    for event in events:
        if event.get('type') == 'mousedown':
            held = True
        elif event.get('type') == 'mouseup':
            held = False
        elif event.get('type') == 'mousemove' and held and not event.get('buttons', 0) & 1:
            lost_left = True
    moved = (receiver.get('native_final', .5) != receiver.get('native_initial', .5)
             if control == 'native' else web.get('scrollTop', 0) > 0)
    return {
        'post_count': sender.get('post_count', 0),
        'native_dispatch_count': len(receiver.get('native_events', [])),
        'native_action_count': len(receiver.get('actions', [])),
        'tap_count': len(receiver.get('tap_events', [])),
        'web_event_count': len(events), 'control_moved': moved,
        'web_drag_lost_left_button': lost_left,
        'qualified': not sender.get('error') and not receiver.get('error') and sender.get('timing_qualified', False) and sender.get('neutral_reference', False) and not receiver.get('tap_disabled') and not receiver.get('tap_overflow'),
        'sender_error': sender.get('error'), 'receiver_error': receiver.get('error'),
        'wechat_verified': False,
    }


def write_new(path, value):
    """排他写证据，历史结果绝不通过重新运行覆盖。"""
    with path.open('x') as stream:
        json.dump(value, stream, ensure_ascii=False, indent=2)


def build_probe(directory):
    """从当前源码构建临时自有App；无安装、无微信签名修改或第三方依赖。"""
    app = directory / 'Receiver.app'
    binary = app / 'Contents/MacOS/receiver'
    binary.parent.mkdir(parents=True)
    with (app/'Contents/Info.plist').open('wb') as stream:
        plistlib.dump({'CFBundleIdentifier': 'local.codex.zombie-real-receiver', 'CFBundleExecutable': 'receiver',
                      'CFBundleName': 'Codex 接收端诊断', 'CFBundlePackageType': 'APPL', 'LSUIElement': True}, stream)
    run = subprocess.run(['clang', '-fobjc-arc', '-O2', '-Wall', '-Wextra', str(SCRIPTS/'zombie_receiver_probe.m'),
                          '-framework', 'AppKit', '-framework', 'WebKit', '-framework', 'ApplicationServices', '-o', str(binary)],
                         capture_output=True, text=True)
    (directory/'build.log').write_text(run.stdout+run.stderr)
    run.check_returncode()
    return binary.resolve()


def run_trial(binary, recording, directory, profile, control):
    """一个全新接收进程只执行一个手势；所有清理限定本次Popen子进程。"""
    directory.mkdir(mode=0o700)
    nonce = secrets.token_hex(16)
    stderr = (directory/'receiver.stderr.log').open('w')
    child = subprocess.Popen([str(binary), 'receiver', str(directory), str(SCRIPTS/'zombie_receiver_probe.html'), profile, nonce],
                             stdout=subprocess.DEVNULL, stderr=stderr)
    sender = {'error': 'receiver_not_ready', 'post_count': 0}
    try:
        until = time.monotonic()+12
        ready_path = directory/'ready.json'
        ready = None
        while child.poll() is None and time.monotonic()<until:
            if ready_path.exists():
                try:
                    ready = json.loads(ready_path.read_text())
                    break
                except json.JSONDecodeError:
                    pass
            time.sleep(.05)
        if ready is not None:
            if ready.get('nonce') != nonce or ready.get('parent_pid') != os.getpid() or ready.get('binding', {}).get('pid') != child.pid or Path(ready.get('binary', '')).resolve() != binary:
                raise RuntimeError('receiver handshake mismatch; no input')
            check = subprocess.run([str(binary), 'check', str(ready_path)], capture_output=True, text=True, timeout=5)
            checked = json.loads(check.stdout)
            write_new(directory/'check.json', checked)
            if checked['valid']:
                run = subprocess.run([str(binary), 'send', str(ready_path), str(recording), control], capture_output=True, text=True, timeout=12)
                (directory/'sender.stderr.log').write_text(run.stderr)
                sender = json.loads(run.stdout)
            else:
                sender = {'post_count': 0, 'error': 'receiver_check_'+str(checked.get('error'))}
        write_new(directory/'sender.json', sender)
        time.sleep(.5)
        (directory/'finish').touch(exist_ok=False)
        child.wait(timeout=8)
    finally:
        if child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=3)
            except subprocess.TimeoutExpired:
                child.kill(); child.wait()
        stderr.close()
    receiver = json.loads((directory/'result.json').read_text()) if (directory/'result.json').exists() else {'error': 'receiver_missing_result'}
    summary = summarize_trial(sender, receiver, control)
    summary.update(profile=profile, control=control, receiver_pid=child.pid)
    write_new(directory/'summary.json', summary)
    return summary


def main():
    """固定native/web×none/light/full；只报告诊断证据，不触发游戏或全局迁移。"""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--recording', type=Path, required=True)
    parser.add_argument('--output-dir', type=Path, required=True)
    args = parser.parse_args()
    recording = args.recording.resolve()
    output = args.output_dir.resolve()
    output.mkdir(mode=0o700)
    source_names = ('zombie_receiver_probe.m', 'zombie_receiver_probe.py', 'zombie_receiver_probe.html', 'zombie_gesture_replay_probe.m', 'zombie_background_input.m')
    sources_before = {name: hashlib.sha256((SCRIPTS/name).read_bytes()).hexdigest() for name in source_names}
    with tempfile.TemporaryDirectory(prefix='zombie-real-receiver-') as temp:
        binary = build_probe(Path(temp))
        (output/'build.log').write_bytes((Path(temp)/'build.log').read_bytes())
        summaries = []
        for control in ('native', 'web'):
            for profile in ('none', 'light', 'full'):
                summary = run_trial(binary, recording, output/(control+'-'+profile), profile, control)
                summaries.append(summary)
                print(json.dumps(summary, ensure_ascii=False), flush=True)
                if summary['receiver_error'] or summary['sender_error']:
                    break
            else:
                continue
            break
        sources_after = {name: hashlib.sha256((SCRIPTS/name).read_bytes()).hexdigest() for name in source_names}
        write_new(output/'manifest.json', {'trials': summaries, 'wechat_input_posted': False,
                  'sources': sources_before, 'sources_after': sources_after, 'sources_unchanged': sources_before == sources_after,
                  'binary_sha256': hashlib.sha256(binary.read_bytes()).hexdigest()})


if __name__ == '__main__':
    main()
