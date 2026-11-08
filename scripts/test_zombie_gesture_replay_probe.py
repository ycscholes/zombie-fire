"""原生手势归档与拒绝门回归：只构造内存鼠标事件，不安装tap、不发送输入。"""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path


class GestureReplayProbeTests(unittest.TestCase):
    def test_cli_rejects_incomplete_archive_without_post_or_attempt_file(self):
        """用真实CLI检验损坏尾部在任何窗口查询/输入前拒绝，并保留零投递事实。"""
        source = Path(__file__).with_name('zombie_gesture_replay_probe.m').resolve()
        with tempfile.TemporaryDirectory(prefix='zombie-gesture-cli-') as directory:
            binary = Path(directory) / 'probe'
            subprocess.run(['clang', '-fobjc-arc', '-O2', str(source), '-framework', 'AppKit', '-framework', 'ApplicationServices', '-o', str(binary)], check=True, capture_output=True)
            recording = Path(directory) / 'incomplete.json'
            recording.write_text(json.dumps({'protocol': 'zombie-gesture-copy/v1', 'complete': False, 'events': []}))
            run = subprocess.run([str(binary), 'replay', 'currentWeChat', str(recording), 'foreground'], capture_output=True, text=True)
            self.assertEqual(run.returncode, 1)
            result = json.loads(run.stdout)
            self.assertIs(result['input_post_called'], False)
            self.assertEqual(result['post_count'], 0)
            self.assertFalse(list(Path(directory).glob('*.attempt.json')))

    def test_archive_roundtrip_and_invalid_gesture_rejection(self):
        source = Path(__file__).with_name('zombie_gesture_replay_probe.m').resolve()
        with tempfile.TemporaryDirectory(prefix='zombie-gesture-codec-') as directory:
            harness = Path(directory) / 'codec.m'
            harness.write_text('#define ZF_GESTURE_PROBE_TEST\n#include "' + str(source) + '"\n' + '''
// 虚构窗口的完整三事件fixture，仅供本进程的复制/解码/校验测试。
static NSDictionary *fixture(void) {
  NSDictionary *binding=@{@"pid":@42,@"window_id":@987654,@"owner_connection_id":@77,
    @"x":@5,@"y":@34,@"width":@508,@"height":@949};
  NSMutableArray *frames=[NSMutableArray array];
  CGEventType types[]={kCGEventLeftMouseDown,kCGEventLeftMouseDragged,kCGEventLeftMouseUp};
  for(int i=0;i<3;i++) {
    CGEventRef event=CGEventCreateMouseEvent(NULL,types[i],CGPointMake(200,800-i*100),0);
    CGEventSetTimestamp(event,1000000000+i*10000000);
    CGEventSetFlags(event,kCGEventFlagMaskCommand|kCGEventFlagMaskNonCoalesced);
    CGEventSetIntegerValueField(event,(CGEventField)51,987654);
    CGEventSetIntegerValueField(event,kCGMouseEventWindowUnderMousePointer,987654);
    CGEventSetIntegerValueField(event,kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent,987654);
    ResolveWindowLocationSetter()(event,CGPointMake(195,766-i*100));
    [frames addObject:ZFFrameCopy(event,2000000000+i*10000000)];CFRelease(event);
  }
  return ZFArchive(frames,binding,nil,NO,NO,@"offline-fixture");
}
int main(void) { @autoreleasepool {
  NSDictionary *session=@{(id)kCGSessionOnConsoleKey:@YES,(id)kCGSessionLoginDoneKey:@YES};
  if(!ZFSessionAvailable(session,@"com.openai.codex") || ZFSessionAvailable(session,@"com.apple.loginwindow") ||
      ZFSessionAvailable(nil,@"com.openai.codex")) return 16;
  NSMutableDictionary *locked=[session mutableCopy];locked[@"CGSSessionScreenIsLocked"]=@YES;
  if(ZFSessionAvailable(locked,@"com.openai.codex")) return 17;
  ZFCaptureContext waiting={0};waiting.readyTime=100;
  if(ZFCaptureTimeoutReason(&waiting,8000000100ULL))return 19;
  if(![ZFCaptureTimeoutReason(&waiting,60000000101ULL) isEqual:@"arming_timeout_without_gesture"])return 20;
  waiting.started=YES;waiting.gestureStartTime=1000;
  if(ZFCaptureTimeoutReason(&waiting,7000001000ULL) ||
      ![ZFCaptureTimeoutReason(&waiting,8000001001ULL) isEqual:@"gesture_timeout_without_release"])return 21;
  dispatch_semaphore_t entered=dispatch_semaphore_create(0),unblock=dispatch_semaphore_create(0);
  __block int calls=0;ZFGuardMonitor *monitor=[ZFGuardMonitor new];
  ZFStartGuardMonitor(monitor,^BOOL {
    if(++calls==2){dispatch_semaphore_signal(entered);dispatch_semaphore_wait(unblock,DISPATCH_TIME_FOREVER);}
    return YES;
  });
  if(dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC)))return 22;
  usleep(15000);ZFGuardSnapshot snapshot=ZFReadGuard(monitor);
  BOOL stale=ZFGuardIsFresh(snapshot,CurrentMonotonicTimestampNanoseconds());
  dispatch_semaphore_signal(unblock);ZFStopGuardMonitor(monitor);
  if(stale || !snapshot.initialized || !snapshot.valid)return 23;
  NSDictionary *record=fixture(); NSString *error=nil;
  NSArray *frames=ZFDecodeArchive(record,record[@"binding"],&error);
  if(!frames || ![record[@"complete"] boolValue] || frames.count!=3 || error) return 1;
  NSMutableDictionary *newBinding=[record[@"binding"] mutableCopy];newBinding[@"window_id"]=@987655;
  newBinding[@"owner_connection_id"]=@78;newBinding[@"x"]=@10;newBinding[@"y"]=@40;
  CGEventSetIntegerValueField(((ZFGestureFrame *)frames[1]).event,(CGEventField)101,777777);
  NSDictionary *seed=ZFArchive(frames,record[@"binding"],nil,NO,NO,@"offline-fixture");
  NSDictionary *normalized=ZFNormalizeRecording(seed,newBinding,&error);
  NSArray *normalizedFrames=ZFDecodeArchive(normalized,newBinding,&error);
  if(!normalizedFrames || ![normalized[@"origin"] isEqual:@"normalized-public-attributes"])return 24;
  CGEventRef normalizedDrag=((ZFGestureFrame *)normalizedFrames[1]).event;
  if(CGEventGetLocation(normalizedDrag).x!=205 || CGEventGetLocation(normalizedDrag).y!=706 ||
      CGEventGetIntegerValueField(normalizedDrag,(CGEventField)51)!=987655 ||
      CGEventGetIntegerValueField(normalizedDrag,(CGEventField)52)!=78 ||
      CGEventGetIntegerValueField(normalizedDrag,(CGEventField)101)==777777 ||
      CGEventGetFlags(normalizedDrag)!=CGEventGetFlags(((ZFGestureFrame *)frames[1]).event))return 25;
  NSMutableDictionary *resized=[newBinding mutableCopy];resized[@"width"]=@509;
  if(ZFNormalizeRecording(seed,resized,&error))return 26;
  ZFGestureFrame *drag=frames[1];
  CGPoint local=ResolveWindowLocationGetter()(drag.event);
  if(CGEventGetFlags(drag.event)!=(kCGEventFlagMaskCommand|kCGEventFlagMaskNonCoalesced) ||
      local.x!=195 || local.y!=666 || CGEventGetTimestamp(drag.event)!=1010000000) return 2;
  CGEventRef safety=ZFSafetyReleaseAtLastPoint(((ZFGestureFrame *)frames.lastObject).event,drag.event);
  if(!safety || CGEventGetType(safety)!=kCGEventLeftMouseUp || CGEventGetLocation(safety).y!=700 ||
      ResolveWindowLocationGetter()(safety).y!=666 || CGEventGetLocation(((ZFGestureFrame *)frames.lastObject).event).y!=600) return 18;
  CFRelease(safety);
  NSMutableDictionary *bad=[record mutableCopy];bad[@"complete"]=@NO;
  if(ZFDecodeArchive(bad,record[@"binding"],&error)) return 3;
  bad=[record mutableCopy];bad[@"lossless"]=@NO;
  if(ZFDecodeArchive(bad,record[@"binding"],&error)) return 4;
  NSMutableDictionary *other=[record[@"binding"] mutableCopy];other[@"owner_connection_id"]=@78;
  if(ZFDecodeArchive(record,other,&error)) return 5;
  NSMutableArray *items=[record[@"events"] mutableCopy];[items removeLastObject];
  bad=[record mutableCopy];bad[@"events"]=items;
  if(ZFDecodeArchive(bad,record[@"binding"],&error)) return 6;
  items=[record[@"events"] mutableCopy];NSMutableDictionary *item=[items[1] mutableCopy];
  item[@"event_data"]=@"not base64";items[1]=item;bad=[record mutableCopy];bad[@"events"]=items;
  if(ZFDecodeArchive(bad,record[@"binding"],&error)) return 7;
  CGEventSetTimestamp(((ZFGestureFrame *)frames.lastObject).event,1);
  bad=[ZFArchive(frames,record[@"binding"],nil,NO,NO,@"offline-fixture") mutableCopy];
  if([bad[@"complete"] boolValue] || ZFDecodeArchive(bad,record[@"binding"],&error)) return 8;
  frames=ZFDecodeArchive(record,record[@"binding"],&error);
  CGEventSetType(((ZFGestureFrame *)frames[1]).event,kCGEventKeyDown);
  if([ZFArchive(frames,record[@"binding"],nil,NO,NO,@"offline-fixture")[@"complete"] boolValue]) return 9;
  NSMutableArray *captured=[NSMutableArray array];
  ZFCaptureContext context={0};context.frames=captured;context.windowID=987654;
  for(ZFGestureFrame *frame in ZFDecodeArchive(record,record[@"binding"],&error))
    if(ZFCaptureCallback(NULL,CGEventGetType(frame.event),frame.event,&context)!=frame.event) return 10;
  if(!context.finished || captured.count!=3 || context.error) return 11;
  items=[record[@"events"] mutableCopy];item=[items[1] mutableCopy];
  item[@"event_type"]=@[];items[1]=item;bad=[record mutableCopy];bad[@"events"]=items;
  if(ZFDecodeArchive(bad,record[@"binding"],&error)) return 12;
  if(ZFDecodeArchive((id)@[],record[@"binding"],&error)) return 13;
  [captured removeAllObjects];context=(ZFCaptureContext){0};context.frames=captured;context.windowID=987654;
  NSArray *clean=ZFDecodeArchive(record,record[@"binding"],&error);
  ZFCaptureCallback(NULL,kCGEventLeftMouseDown,((ZFGestureFrame *)clean[0]).event,&context);
  CGEventRef clickUp=CGEventCreateCopy(((ZFGestureFrame *)clean[0]).event);CGEventSetType(clickUp,kCGEventLeftMouseUp);
  ZFCaptureCallback(NULL,kCGEventLeftMouseUp,clickUp,&context);CFRelease(clickUp);
  if(context.finished || context.started || captured.count || context.ignoredClicks!=1) return 14;
  for(ZFGestureFrame *frame in clean) ZFCaptureCallback(NULL,CGEventGetType(frame.event),frame.event,&context);
  if(!context.finished || captured.count!=3) return 15;
  NSLog(@"archive/rejection/callback checks passed; no tap or input post");return 0;
} }
''')
            binary = Path(directory) / 'codec'
            subprocess.run(['clang', '-fobjc-arc', '-O2', str(harness), '-framework', 'AppKit', '-framework', 'ApplicationServices', '-o', str(binary)], check=True, capture_output=True)
            subprocess.run([str(binary)], check=True, capture_output=True, timeout=10)
