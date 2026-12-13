"""离线驱动原生监听回调，验证悬停和长拖动不挤掉松开事件；不安装tap或投递输入。"""
import subprocess
import tempfile
import unittest
from pathlib import Path


class ObserverGestureBudgetTests(unittest.TestCase):
    def test_hover_and_long_drag_preserve_release(self):
        source = Path(__file__).with_name('zombie_background_input.m').resolve()
        with tempfile.TemporaryDirectory(prefix='zombie-observer-budget-') as directory:
            harness = Path(directory) / 'budget.m'
            harness.write_text('#define main unused_helper_main\n#include "' + str(source) + '"\n#undef main\n' + '''
// 仅用本进程内存事件调用回调，覆盖悬停洪流、长拖动和松开保留。
static BOOL feed(TargetInputTapContext *context, CGEventType type, int count) {
  CGEventRef event = CGEventCreateMouseEvent(NULL, type, CGPointMake(20,30), kCGMouseButtonLeft);
  if (!event) return NO;
  BOOL unchanged = YES;
  for (int i=0;i<count;i++) unchanged &= ObserveTargetInputCallback(NULL,type,event,context)==event;
  CFRelease(event);
  return unchanged;
}
int main(void) { @autoreleasepool {
  NSMutableArray *records=[NSMutableArray array];
  TargetInputTapContext context={0}; context.records=records;
  if (!feed(&context,kCGEventMouseMoved,1000) || !feed(&context,kCGEventLeftMouseDown,1) ||
      !feed(&context,kCGEventLeftMouseDragged,5) || !feed(&context,kCGEventLeftMouseUp,1)) return 1;
  if (records.count!=39 || [records.lastObject[@"event_type"] intValue]!=2 || context.hitRecordLimit ||
      context.skippedHoverRecords!=968 || context.skippedGestureRecords) return 2;
  CGEventRef flagged=CGEventCreateMouseEvent(NULL,kCGEventLeftMouseDragged,CGPointMake(10,20),0);
  CGEventSetFlags(flagged,kCGEventFlagMaskCommand);
  ObserveTargetInputCallback(NULL,kCGEventLeftMouseDragged,flagged,&context);
  CFRelease(flagged);
  if ([records.lastObject[@"cg_flags"] unsignedLongLongValue]!=kCGEventFlagMaskCommand ||
      [records.lastObject[@"nsevent_modifier_flags"] unsignedLongLongValue]!=NSEventModifierFlagCommand ||
      [records.lastObject[@"state_sample_monotonic_ns"] unsignedLongLongValue]==0) return 5;
  [records removeAllObjects]; context=(TargetInputTapContext){0};context.records=records;
  if (!feed(&context,kCGEventLeftMouseDown,1) || !feed(&context,kCGEventLeftMouseDragged,1000) ||
      !feed(&context,kCGEventLeftMouseUp,1)) return 3;
  if (records.count!=128 || [records.firstObject[@"event_type"] intValue]!=1 ||
      [records.lastObject[@"event_type"] intValue]!=2 || !context.hitRecordLimit ||
      context.skippedGestureRecords!=874) return 4;
  return 0;
} }
''')
            binary = Path(directory) / 'budget'
            subprocess.run(['clang', '-fobjc-arc', '-O2', str(harness), '-framework', 'AppKit', '-framework', 'ApplicationServices', '-o', str(binary)], check=True, capture_output=True)
            subprocess.run([str(binary)], check=True)
