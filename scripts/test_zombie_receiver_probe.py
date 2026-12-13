"""真实接收实验的轨迹/身份边界和分层结论回归，不对微信输入。"""
import importlib.util
import json
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent


class ReceiverSummaryTests(unittest.TestCase):
    def load_runner(self):
        """加载实际归约器；实现缺失时明确失败而非用测试替身补齐。"""
        path = ROOT / 'zombie_receiver_probe.py'
        self.assertTrue(path.exists(), 'real receiver runner is not implemented')
        spec = importlib.util.spec_from_file_location('receiver_probe', path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def test_tap_delivery_does_not_imply_web_movement(self):
        summarize = self.load_runner().summarize_trial
        result = summarize({'post_count': 3, 'error': None}, {
            'native_events': [{'type': 1}, {'type': 6}, {'type': 2}],
            'actions': [], 'tap_events': [{}, {}, {}],
            'web_state': {'events': [{'type': 'mousedown', 'buttons': 1},
                                     {'type': 'mousemove', 'buttons': 0},
                                     {'type': 'mouseup', 'buttons': 0}],
                          'scrollTop': 0}, 'native_initial': .5, 'native_final': .5,
        }, 'web')
        self.assertEqual(result['post_count'], 3)
        self.assertEqual(result['tap_count'], 3)
        self.assertFalse(result['control_moved'])
        self.assertTrue(result['web_drag_lost_left_button'])
        self.assertFalse(result['wechat_verified'])

    def test_real_control_change_is_separate_from_input_error(self):
        summarize = self.load_runner().summarize_trial
        result = summarize({'post_count': 2, 'error': 'target_changed'}, {
            'native_events': [], 'actions': [{'value': .75}], 'tap_events': [],
            'web_state': {}, 'native_initial': .5, 'native_final': .75,
        }, 'native')
        self.assertTrue(result['control_moved'])
        self.assertFalse(result['qualified'])

    def test_hover_outside_a_drag_is_not_lost_button_state(self):
        """正常悬停buttons为0，不应误判为按住过程丢状态。"""
        result = self.load_runner().summarize_trial({'post_count': 3, 'error': None}, {
            'web_state': {'events': [{'type': 'mousemove', 'buttons': 0},
                                     {'type': 'mousedown', 'buttons': 1},
                                     {'type': 'mousemove', 'buttons': 1},
                                     {'type': 'mouseup', 'buttons': 0},
                                     {'type': 'mousemove', 'buttons': 0}], 'scrollTop': 44},
        }, 'web')
        self.assertFalse(result['web_drag_lost_left_button'])
        self.assertTrue(result['control_moved'])


class ReceiverNativeTests(unittest.TestCase):
    def test_cli_rejects_malformed_ready_with_zero_input(self):
        """损坏ready必须正常拒绝，不能异常退出或触及任意应用。"""
        source = ROOT / 'zombie_receiver_probe.m'
        with tempfile.TemporaryDirectory(prefix='receiver-cli-') as directory:
            binary = Path(directory) / 'probe'
            subprocess.run(['clang', '-fobjc-arc', '-O2', str(source), '-framework', 'AppKit', '-framework', 'WebKit', '-framework', 'ApplicationServices', '-o', str(binary)], check=True, capture_output=True)
            ready = Path(directory) / 'ready.json'
            ready.write_text(json.dumps({'binding': []}))
            run = subprocess.run([str(binary), 'send', str(ready), '/not-a-recording', 'web'], capture_output=True, text=True)
            self.assertEqual(run.returncode, 1)
            self.assertEqual(json.loads(run.stdout)['post_count'], 0)
            self.assertFalse(list(Path(directory).glob('*.attempt.json')))

    def test_native_remap_and_identity_contracts_without_post(self):
        """编译当前原生实现，真实构造事件并检验拒绝门，不安装监听。"""
        source = ROOT / 'zombie_receiver_probe.m'
        self.assertTrue(source.exists(), 'real receiver native implementation is missing')
        with tempfile.TemporaryDirectory(prefix='receiver-contract-') as directory:
            harness = Path(directory) / 'contract.m'
            harness.write_text('#define RC_RECEIVER_TEST\n#include "' + str(source) + '"\n' + r'''
int main(void) { @autoreleasepool {
  if(RCReadyShapeValid(@{},@"/tmp/probe"))return 1;
  NSString *binary=RCExecutable(getpid());
  if(!RCProcessMatches(getpid(),getppid(),binary) || RCProcessMatches(42,getppid(),binary))return 2;
  __block int checks=0;ZFGuardMonitor *monitor=[ZFGuardMonitor new];
  ZFStartGuardMonitor(monitor,^BOOL {if(++checks==1)usleep(60000);return YES;});
  BOOL fresh=RCWaitForFreshGuard(monitor,300000000);ZFStopGuardMonitor(monitor);
  if(!fresh)return 11;
  NSDictionary *old=@{@"pid":@42,@"window_id":@987654,@"owner_connection_id":@77,
    @"x":@2,@"y":@33,@"width":@508,@"height":@949};
  NSDictionary *ready=@{@"protocol":@"zombie-real-receiver/v1",@"binary":binary,
    @"nonce":@"0123456789abcdef",@"parent_pid":@(getppid()),@"process_started_usec":@1,
    @"binding":old,@"observer":@"none",@"native_origin_local":@{@"x":@200,@"y":@90},
    @"web_origin_local":@{@"x":@432,@"y":@698}};
  if(!RCReadyShapeValid(ready,binary))return 6;
  NSDictionary *bounds=CFBridgingRelease(CGRectCreateDictionaryRepresentation(CGRectMake(2,33,508,949)));
  NSDictionary *row=@{(id)kCGWindowOwnerPID:@42,(id)kCGWindowNumber:@987654,(id)kCGWindowLayer:@0,
    (id)kCGWindowBounds:bounds,(id)kCGWindowName:@"Codex 接收端诊断 01234567",(id)kCGWindowIsOnscreen:@YES};
  if(!RCSelectOwnWindow(@[row],old,@"0123456789abcdef"))return 8;
  NSMutableDictionary *otherRow=[row mutableCopy];otherRow[(id)kCGWindowName]=@"向僵尸开炮";
  if(RCSelectOwnWindow(@[otherRow],old,@"0123456789abcdef"))return 9;
  NSMutableDictionary *bad=[ready mutableCopy];bad[@"native_origin_local"]=@[];
  if(RCReadyShapeValid(bad,binary))return 7;
  NSMutableArray *frames=[NSMutableArray array];
  CGEventType types[]={kCGEventLeftMouseDown,kCGEventLeftMouseDragged,kCGEventLeftMouseUp};
  CGPoint points[]={ {434,731},{435,711},{440,687} };
  for(int i=0;i<3;i++){
    CGEventRef event=CGEventCreateMouseEvent(NULL,types[i],points[i],0);
    CGEventSetIntegerValueField(event,(CGEventField)51,987654);
    ResolveWindowLocationSetter()(event,CGPointMake(points[i].x-2,points[i].y-33));
    CGEventSetTimestamp(event,1000000000+i*10000000);
    [frames addObject:ZFFrameCopy(event,2000000000+i*10000000)];CFRelease(event);
  }
  NSDictionary *source=ZFArchive(frames,old,nil,NO,NO,@"live-target-tap");
  NSDictionary *bound=@{@"pid":@43,@"window_id":@987655,@"owner_connection_id":@78,
    @"x":@600,@"y":@50,@"width":@508,@"height":@949};
  NSString *error=nil;NSArray *mapped=RCBuildEvents(source,bound,CGPointMake(200,90),&error);
  if(mapped.count!=3 || error)return 3;
  CGEventRef down=((ZFGestureFrame*)mapped[0]).event,up=((ZFGestureFrame*)mapped[2]).event;
  if(CGEventGetLocation(down).x!=800 || CGEventGetLocation(down).y!=140 ||
     CGEventGetLocation(up).x!=806 || CGEventGetLocation(up).y!=96 ||
     CGEventGetIntegerValueField(down,(CGEventField)51)!=987655)return 4;
  NSMutableDictionary *smaller=[bound mutableCopy];smaller[@"width"]=@506;smaller[@"height"]=@945;
  if(RCBuildEvents(source,smaller,CGPointMake(200,90),&error).count!=3)return 10;
  if(RCBuildEvents(source,bound,CGPointMake(5,5),&error))return 5;
  return 0;
} }
''')
            binary = Path(directory) / 'contract'
            subprocess.run(['clang', '-fobjc-arc', '-O2', str(harness), '-framework', 'AppKit', '-framework', 'WebKit', '-framework', 'ApplicationServices', '-o', str(binary)], check=True, capture_output=True)
            subprocess.run([str(binary)], check=True, capture_output=True, timeout=10)


if __name__ == '__main__':
    unittest.main()
