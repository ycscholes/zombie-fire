"""离线验证预构造松开事件在实际投递前刷新，所有投递由本进程桩截获。"""
import subprocess
import tempfile
import unittest
from pathlib import Path


class FreshTimestampTests(unittest.TestCase):
    def test_prebuilt_release_gets_fresh_time_before_post(self):
        source = Path(__file__).with_name('zombie_background_input.m').resolve()
        with tempfile.TemporaryDirectory(prefix='zombie-fresh-post-') as directory:
            harness = Path(directory) / 'fresh.m'
            harness.write_text('''#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
static CGEventTimestamp seen[4]; static int posts=0;
static void CapturePost(pid_t pid,CGEventRef event) { seen[posts++]=CGEventGetTimestamp(event); }
#define CGEventPostToPid CapturePost
#define main unused_native_main
#include "''' + str(source) + '''"
#undef main
#undef CGEventPostToPid
int main(void) { @autoreleasepool {
  CGEventRef down=CGEventCreateMouseEvent(NULL,kCGEventLeftMouseDown,CGPointMake(10,20),0);
  CGEventRef up=CGEventCreateMouseEvent(NULL,kCGEventLeftMouseUp,CGPointMake(10,30),0);
  CGEventSetTimestamp(down,1);CGEventSetTimestamp(up,2);
  PostFreshEventToPid(42,down);
  CGEventRef drag=CGEventCreateMouseEvent(NULL,kCGEventLeftMouseDragged,CGPointMake(10,25),0);
  PostFreshEventToPid(42,drag); PostFreshEventToPid(42,up);
  BOOL passed=posts==3 && seen[0]>2 && seen[0]<seen[1] && seen[1]<seen[2];
  CFRelease(down);CFRelease(drag);CFRelease(up);
  // 独立感应事件与移动子类型必须由 AppKit 读回，避免误将 mouseMoved 当作进入。
  for (int i=0; i<3; ++i) {
    BOOL edge = i!=1;
    CGEventRef pen = PenEventAt(edge ? NSEventTypeMouseMoved : NSEventTypeLeftMouseDragged,
        edge, !edge, i==0, 0, CGPointMake(10,20), NSEventModifierFlagCommand);
    if (!pen) return 2;
    NSEvent *ns = [NSEvent eventWithCGEvent:pen];
    passed &= ns.deviceID==7 && (edge ?
        ns.type==NSEventTypeTabletProximity && ns.enteringProximity==(i==0) :
        ns.type==NSEventTypeLeftMouseDragged && ns.subtype==NSEventSubtypeTabletPoint && ns.buttonMask==1);
    CFRelease(pen);
  }
  return passed && posts==3 ? 0 : 1;
} }
''')
            binary = Path(directory) / 'fresh'
            subprocess.run(['clang', '-fobjc-arc', '-O2', str(harness), '-framework', 'AppKit', '-framework', 'ApplicationServices', '-o', str(binary)], check=True, capture_output=True)
            subprocess.run([str(binary)], check=True)

    def test_drag_normal_and_safety_release_use_shared_fresh_route(self):
        source = Path(__file__).with_name('zombie_background_input.m').read_text()
        body = source.split('static NSDictionary *DragWithOwnerField(',1)[1].split('static NSDictionary *Drag(',1)[0]
        self.assertNotIn('CGEventPostToPid(',body)
        self.assertEqual(body.count('PostFreshEventToPid(pid, up)'),2)
