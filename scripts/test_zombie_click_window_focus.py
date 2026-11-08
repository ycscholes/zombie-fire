"""离线验证点击按目标窗口而非仅按微信PID判断后台状态。"""
import subprocess
import tempfile
import unittest
from pathlib import Path


class WindowFocusClickTests(unittest.TestCase):
    def test_bound_window_snapshot_checks_identity_and_geometry(self):
        """原生快照允许离屏，拒绝错PID、错ID、错几何和重复同名窗；允许系统隐藏标题。"""
        source = Path(__file__).with_name('zombie_background_input.m').resolve()
        with tempfile.TemporaryDirectory(prefix='zombie-bound-window-') as directory:
            harness = Path(directory) / 'bound.m'
            harness.write_text('#define main unused_helper_main\n#include "' + str(source) + '"\n#undef main\n' + '''
int main(void) { @autoreleasepool {
  NSDictionary *row = @{ (id)kCGWindowOwnerPID:@42, (id)kCGWindowNumber:@812,
    (id)kCGWindowLayer:@0, (id)kCGWindowName:@"向僵尸开炮", (id)kCGWindowIsOnscreen:@NO,
    (id)kCGWindowBounds:CFBridgingRelease(CGRectCreateDictionaryRepresentation(CGRectMake(1,33,508,949))) };
  if (!SelectBoundCGRecord(@[row],42,812,1,33,508,949)) return 1;
  if (SelectBoundCGRecord(@[row],43,812,1,33,508,949)) return 2;
  if (SelectBoundCGRecord(@[row],42,813,1,33,508,949)) return 3;
  if (SelectBoundCGRecord(@[row],42,812,2,33,508,949)) return 4;
  if (SelectBoundCGRecord(@[row,row],42,812,1,33,508,949)) return 5;
  NSMutableDictionary *missing=[row mutableCopy]; [missing removeObjectForKey:(id)kCGWindowName];
  if (!SelectBoundCGRecord(@[missing],42,812,1,33,508,949)) return 6;
  missing[(id)kCGWindowName]=@"其他窗口";
  if (SelectBoundCGRecord(@[missing],42,812,1,33,508,949)) return 7;
  NSMutableDictionary *moving=[row mutableCopy];
  moving[(id)kCGWindowBounds]=CFBridgingRelease(CGRectCreateDictionaryRepresentation(CGRectMake(-1571,33,508,949)));
  NSDictionary *translation=@{ @"stage":@"cg_snapshot", @"expected_pid":@42, @"window_id":@812,
    @"expected_bounds":@[@1,@33,@508,@949], @"observed":@[moving] };
  __block int reads=0,pauses=0;
  NSDictionary *stable=WaitForBoundTranslation(^{ reads++; lastBoundFailure=translation; return reads<3 ? nil : row; },^{pauses++;},16);
  if (!stable || reads!=3 || pauses!=2) return 8;
  reads=0;pauses=0;
  if (WaitForBoundTranslation(^{reads++;lastBoundFailure=translation;return (NSDictionary *)nil;},^{pauses++;},3) || reads!=3 || pauses!=2) return 9;
  reads=0;pauses=0;
  WaitForBoundTranslation(^{reads++;lastBoundFailure=@{@"stage":@"owner_connection"};return (NSDictionary *)nil;},^{pauses++;},16);
  if (reads!=1 || pauses!=0) return 10;
  moving[(id)kCGWindowBounds]=CFBridgingRelease(CGRectCreateDictionaryRepresentation(CGRectMake(-1571,33,507,949)));
  if (BoundSnapshotIsTranslation(translation)) return 11;
  return 0;
} }
''')
            binary = Path(directory) / 'bound'
            subprocess.run(['clang', '-fobjc-arc', '-O2', str(harness), '-framework', 'AppKit', '-framework', 'ApplicationServices', '-o', str(binary)], check=True, capture_output=True)
            subprocess.run([str(binary)], check=True)

    def test_native_mouse_coordinates_without_posting_events(self):
        """离线核对按下、拖动、松开的真实CG窗口坐标，不以NSEvent转换坐标代替。"""
        source = Path(__file__).with_name('zombie_background_input.m').resolve()
        with tempfile.TemporaryDirectory(prefix='zombie-window-coordinates-') as directory:
            harness = Path(directory) / 'coordinates.m'
            harness.write_text('#define main unused_helper_main\n#include "' + str(source) + '"\n#undef main\n' + '''
int main(void) { @autoreleasepool {
  CGEventGetWindowLocationFunction getter = NULL;
  ValidateWindowLocationGetter(&getter);
  CGEventSetWindowLocationFunction setter = ResolveWindowLocationSetter();
  if (getter == NULL || setter == NULL) return 1;
  for (NSNumber *kind in @[@1, @6, @2]) {
    CGEventRef event = NULL;
    // 使用虚构窗口号，仅构造内存事件，不查询或投递任何窗口。
    if (!CreateWindowMouseEvent(kind.unsignedIntegerValue, 42, 987654,
        399, 834, 5, 34, NSEventModifierFlagCommand, setter, &event)) return 2;
    CGPoint windowBefore = getter(event);
    NSEvent *roundtrip = [NSEvent eventWithCGEvent:event];
    CGPoint windowAfter = getter(event);
    CGPoint global = CGEventGetLocation(event);
    BOOL valid = roundtrip != nil && windowBefore.x == 394 && windowBefore.y == 800 &&
      CGPointEqualToPoint(windowBefore, windowAfter) && global.x == 399 && global.y == 834;
    CFRelease(event);
    if (!valid) return 3;
  }
  return 0;
} }
''')
            binary = Path(directory) / 'coordinates'
            subprocess.run(['clang', '-fobjc-arc', '-O2', str(harness), '-framework', 'AppKit', '-framework', 'ApplicationServices', '-o', str(binary)], check=True, capture_output=True)
            subprocess.run([str(binary)], check=True)

    def test_native_focus_policy_without_posting_events(self):
        """直接调用原生纯判断函数，覆盖聊天窗聚焦、游戏聚焦及其他应用前台。"""
        source = Path(__file__).with_name('zombie_background_input.m').resolve()
        with tempfile.TemporaryDirectory(prefix='zombie-window-click-') as directory:
            harness = Path(directory) / 'focus.m'
            harness.write_text('#define main unused_helper_main\n#include "' + str(source) + '"\n#undef main\n' + '''
int main(void) { @autoreleasepool {
  NSDictionary *game = @{ @"ax_sources": @[@"ax_windows", @"focused_window"] };
  NSDictionary *chat = @{ @"ax_sources": @[@"ax_windows"] };
  NSDictionary *same = @{ @"frontmost_pid": @42 };
  NSDictionary *other = @{ @"frontmost_pid": @99 };
  if (ClickNeedsCommandFlag(game, same, 42)) return 1;
  if (!ClickNeedsCommandFlag(chat, same, 42)) return 2;
  if (!ClickNeedsCommandFlag(game, other, 42)) return 3;
  return 0;
} }
''')
            binary = Path(directory) / 'focus'
            subprocess.run(['clang', '-fobjc-arc', '-O2', str(harness), '-framework', 'AppKit', '-framework', 'ApplicationServices', '-o', str(binary)], check=True, capture_output=True)
            subprocess.run([str(binary)], check=True)
