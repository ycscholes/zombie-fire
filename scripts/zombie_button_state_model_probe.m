#import <AppKit/AppKit.h>
#import <objc/runtime.h>

// 只重建已反汇编确认的左键分支，不冒充微信实际renderer或完整Chromium转换器。
static NSUInteger ModelLeftModifier(NSEvent *event) {
  return ((NSEvent.pressedMouseButtons & 1) || event.type == NSEventTypeLeftMouseDown) ? 0x40 : 0;
}

// 独立进程内存事件对照：仅替换本进程查询，结束恢复；不附加微信、不安装tap或投递输入。
int main(void) { @autoreleasepool {
  Method method = class_getClassMethod(NSEvent.class, @selector(pressedMouseButtons));
  if (!method) return 2;
  IMP original = method_getImplementation(method);
  __block NSUInteger simulatedButtons = 0;
  IMP replacement = imp_implementationWithBlock(^NSUInteger(id receiver) {
    (void)receiver; return simulatedButtons;
  });
  NSMutableArray *rows = [NSMutableArray array];
  BOOL passed = YES;
  @try {
    method_setImplementation(method, replacement);
    NSEvent *drag = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged
      location:NSMakePoint(20,30) modifierFlags:0 timestamp:1 windowNumber:987654
      context:nil eventNumber:1 clickCount:0 pressure:1];
    NSEvent *down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
      location:NSMakePoint(20,30) modifierFlags:0 timestamp:1 windowNumber:987654
      context:nil eventNumber:1 clickCount:1 pressure:1];
    if (!drag || !down) return 3;
    for (NSNumber *buttons in @[@0,@1]) {
      simulatedButtons = buttons.unsignedIntegerValue;
      NSUInteger dragModifier = ModelLeftModifier(drag), downModifier = ModelLeftModifier(down);
      passed &= dragModifier == (simulatedButtons ? 0x40 : 0) && downModifier == 0x40;
      [rows addObject:@{ @"simulated_query_mask":buttons, @"same_drag_event_type":@(drag.type),
        @"same_drag_event_flags":@(drag.modifierFlags), @"model_drag_left_modifier":@(dragModifier),
        @"model_down_left_modifier":@(downModifier) }];
    }
  } @finally {
    method_setImplementation(method, original);
    imp_removeBlock(replacement);
  }
  BOOL restored = method_getImplementation(method) == original;
  passed &= restored;
  NSDictionary *result = @{ @"mode":@"independent-button-state-model", @"passed":@(passed),
    @"query_implementation_restored":@(restored), @"input_post_called":@NO,
    @"target_process_attached":@NO, @"scope":@"reconstructed left-button branch in this process only; not game validation",
    @"cases":rows };
  NSData *data = [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:nil];
  fwrite(data.bytes,1,data.length,stdout); fputc('\n',stdout);
  return passed ? 0 : 4;
} }
