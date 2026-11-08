#import <WebKit/WebKit.h>
#include <libproc.h>
// 仅复用已测的归档/时钟/只读工具，不进入微信业务入口。
#define ZF_GESTURE_PROBE_TEST
#include "zombie_gesture_replay_probe.m"

// 读取实际可执行路径，发送角色只允许操作同一runner启动的同程序兄弟进程。
static NSString *RCExecutable(pid_t pid) {
  char path[PROC_PIDPATHINFO_MAXSIZE]={0};
  return proc_pidpath(pid,path,sizeof(path))>0 ? @(path) : nil;
}

// 同时核验父进程和映像，不能让一个ready文件把任意应用变成输入目标。
static BOOL RCProcessMatches(pid_t pid,pid_t parent,NSString *binary) {
  struct proc_bsdinfo info={0};
  return pid>0 && proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,sizeof(info))==sizeof(info) &&
    parent>0 && info.pbi_ppid==(uint32_t)parent && [RCExecutable(pid) isEqual:binary];
}

// ready只接受固定协议和完整的自有目标几何，nonce用于关联私有临时目录。
static BOOL RCReadyShapeValid(NSDictionary *ready,NSString *binary) {
  BOOL valid=[ready isKindOfClass:NSDictionary.class] && [ready[@"protocol"] isEqual:@"zombie-real-receiver/v1"] &&
    [ready[@"binary"] isEqual:binary] && [ready[@"nonce"] isKindOfClass:NSString.class] &&
    [ready[@"nonce"] length]>=16 && ZFUnsignedNumber(ready[@"parent_pid"]) &&
    ZFUnsignedNumber(ready[@"process_started_usec"]) && ZFValidBinding(ready[@"binding"]) &&
    [@[@"none",@"light",@"full"] containsObject:ready[@"observer"]];
  if(!valid)return NO;
  for(NSString *key in @[@"native_origin_local",@"web_origin_local"]){
    id point=ready[key];if(![point isKindOfClass:NSDictionary.class])return NO;
    for(NSString *axis in @[@"x",@"y"]){id number=point[axis];
      if(![number isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)number)==CFBooleanGetTypeID() || !isfinite([number doubleValue]))return NO;
    }
  }
  return YES;
}

// 只参考原轨迹/节奏，以新事件平移到自有控件；任何点越窗都在首个down前拒绝。
static NSArray<ZFGestureFrame *> *RCBuildEvents(NSDictionary *source,NSDictionary *binding,CGPoint firstLocal,NSString **error) {
  NSArray *original=ZFDecodeArchive(source,source[@"binding"],error);
  if(!original || !ZFValidBinding(binding))return nil;
  NSMutableArray *frames=[NSMutableArray array];
  CGPoint first=CGEventGetLocation(((ZFGestureFrame *)original.firstObject).event);
  CGPoint desired=CGPointMake([binding[@"x"] doubleValue]+firstLocal.x,[binding[@"y"] doubleValue]+firstLocal.y);
  CGRect bounds=CGRectMake([binding[@"x"] doubleValue],[binding[@"y"] doubleValue],
    [binding[@"width"] doubleValue],[binding[@"height"] doubleValue]);
  int64_t base=CGEventGetIntegerValueField(((ZFGestureFrame *)original.firstObject).event,kCGMouseEventNumber);
  for(ZFGestureFrame *reference in original){
    CGPoint p=CGEventGetLocation(reference.event);p.x+=desired.x-first.x;p.y+=desired.y-first.y;
    if(!CGRectContainsPoint(bounds,p)){if(error)*error=@"translated_path_outside_receiver";return nil;}
    NSEvent *native=[NSEvent mouseEventWithType:(NSEventType)CGEventGetType(reference.event) location:p
      modifierFlags:(NSEventModifierFlags)CGEventGetFlags(reference.event) timestamp:(double)CGEventGetTimestamp(reference.event)/1e9
      windowNumber:[binding[@"window_id"] intValue] context:nil eventNumber:1 clickCount:1 pressure:1];
    CGEventRef event=native.CGEvent;if(!event){if(error)*error=@"own_event_creation_failed";return nil;}CFRetain(event);
    CGEventSetFlags(event,CGEventGetFlags(reference.event));
    CGEventSetLocation(event,p);ResolveWindowLocationSetter()(event,CGPointMake(p.x-bounds.origin.x,p.y-bounds.origin.y));
    CGEventSetIntegerValueField(event,kCGEventTargetUnixProcessID,[binding[@"pid"] intValue]);
    CGEventSetIntegerValueField(event,(CGEventField)52,[binding[@"owner_connection_id"] intValue]);
    for(NSNumber *field in @[@(kCGMouseEventWindowUnderMousePointer),@(kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent)])
      CGEventSetIntegerValueField(event,(CGEventField)field.intValue,[binding[@"window_id"] intValue]);
    for(NSNumber *field in @[@(kCGMouseEventClickState),@(kCGMouseEventButtonNumber),@(kCGMouseEventSubtype),@(kCGMouseEventDeltaX),@(kCGMouseEventDeltaY)])
      CGEventSetIntegerValueField(event,(CGEventField)field.intValue,CGEventGetIntegerValueField(reference.event,(CGEventField)field.intValue));
    CGEventSetIntegerValueField(event,kCGMouseEventNumber,(int64_t)getpid()*10000+CGEventGetIntegerValueField(reference.event,kCGMouseEventNumber)-base);
    CGEventSetDoubleValueField(event,kCGMouseEventPressure,CGEventGetDoubleValueField(reference.event,kCGMouseEventPressure));
    CGEventSetTimestamp(event,CGEventGetTimestamp(reference.event));
    ZFGestureFrame *frame=ZFFrameCopy(event,reference.entry);CFRelease(event);
    if(!frame){if(error)*error=@"own_event_copy_failed";return nil;}[frames addObject:frame];
  }
  NSString *failure=ZFFramesError(frames,binding);if(failure){if(error)*error=failure;return nil;}return frames;
}

// 自有窗口按nonce标题匹配，不借用游戏专用选择器，也不修改原有微信校验。
static NSDictionary *RCSelectOwnWindow(NSArray *rows,NSDictionary *binding,NSString *nonce) {
  NSDictionary *found=nil;
  for(NSDictionary *row in rows){
    if([row[(id)kCGWindowOwnerPID] intValue]!=[binding[@"pid"] intValue] ||
       [row[(id)kCGWindowNumber] intValue]!=[binding[@"window_id"] intValue])continue;
    if(found)return nil;found=row;
  }
  NSString *expected=[@"Codex 接收端诊断 " stringByAppendingString:[nonce substringToIndex:8]];
  CGRect rect;
  if(!found || [found[(id)kCGWindowLayer] intValue]!=0 || ![found[(id)kCGWindowName] isEqual:expected] ||
     !found[(id)kCGWindowBounds] || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)found[(id)kCGWindowBounds],&rect) ||
     !Near(rect.origin.x,[binding[@"x"] intValue]) || !Near(rect.origin.y,[binding[@"y"] intValue]) ||
     !Near(rect.size.width,[binding[@"width"] intValue]) || !Near(rect.size.height,[binding[@"height"] intValue]))return nil;
  return found;
}

// 只读返回具体拦截层；热路径不创建诊断字典，不自动改绑或激活窗口。
static NSString *RCOwnWindowFailure(NSDictionary *ready,NSDictionary **details) {
  if(!RCReadyShapeValid(ready,RCExecutable(getpid())))return @"ready_shape";
  NSDictionary *b=ready[@"binding"];pid_t pid=[b[@"pid"] intValue];
  if(pid==getpid() ||
    [ready[@"parent_pid"] intValue]!=getppid() || !RCProcessMatches(pid,getppid(),RCExecutable(getpid())))return @"sibling_process";
  if(!ZFSessionNow())return @"session_unavailable";
  struct proc_bsdinfo info={0};proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,sizeof(info));
  if((uint64_t)info.pbi_start_tvsec*1000000+info.pbi_start_tvusec!=[ready[@"process_started_usec"] unsignedLongLongValue])return @"process_start_time";
  NSDictionary *owner=ResolveWindowOwner([b[@"window_id"] intValue]);
  if([owner[@"owner_pid"] intValue]!=pid || [owner[@"owner_connection_id"] intValue]!=[b[@"owner_connection_id"] intValue])return @"window_owner";
  NSArray *rows=CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow,[b[@"window_id"] intValue]));
  if(details){NSMutableArray *own=[NSMutableArray array];for(NSDictionary *row in rows)if([row[(id)kCGWindowOwnerPID] intValue]==pid)[own addObject:row];*details=@{@"own_rows":own,@"owner":owner,@"sender_pid":@(getpid()),@"parent_pid":@(getppid())};}
  NSDictionary *row=RCSelectOwnWindow(rows,b,ready[@"nonce"]);
  if(!row)return @"window_record";
  if(![row[(id)kCGWindowIsOnscreen] boolValue])return @"window_not_onscreen";
  return NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier==pid ? @"receiver_foreground" : nil;
}

// 异步监测只需布尔结果，完整原因由实机前的check报告保存。
static BOOL RCOwnWindowValid(NSDictionary *ready) {
  return RCOwnWindowFailure(ready,NULL)==nil;
}

// check仅验证自有目标，永不创建输入事件或attempt文件。
static NSDictionary *RCCheck(NSString *path) {
  NSDictionary *details=nil;NSString *failure=RCOwnWindowFailure(ZFReadRecording(path),&details);
  return @{@"valid":@(failure==nil),@"error":failure ?: (id)NSNull.null,@"details":details ?: @{},@"post_count":@0,@"input_post_called":@NO};
}

// 自有面板始终不能成为key/main，不借诊断获取用户键盘焦点。
@interface RCPanel : NSPanel @end
@implementation RCPanel
- (BOOL)canBecomeKeyWindow{return NO;}
- (BOOL)canBecomeMainWindow{return NO;}
@end

// 顶部原生控件和下方网页采用明确的布局点坐标。
@interface RCRootView : NSView @end
@implementation RCRootView
- (BOOL)isFlipped{return YES;}
@end

typedef struct { uint64_t entry,stamp;NSUInteger type,pressed;CGPoint point; } RCNativeFact;
static RCNativeFact RCNativeFacts[2048];static NSUInteger RCNativeCount=0;

// 在真实NSWindow分发入口轻量记录后调用系统实现，不自行模拟控件处理。
@interface RCEventPanel : RCPanel @end
@implementation RCEventPanel
- (void)sendEvent:(NSEvent *)event {
  if(RCNativeCount<2048 && (event.type==NSEventTypeLeftMouseDown || event.type==NSEventTypeLeftMouseDragged || event.type==NSEventTypeLeftMouseUp)){
    RCNativeFacts[RCNativeCount++]=(RCNativeFact){CurrentMonotonicTimestampNanoseconds(),CGEventGetTimestamp(event.CGEvent),event.type,NSEvent.pressedMouseButtons,event.locationInWindow};
  }
  [super sendEvent:event];
}
@end

// 非key窗口的首击也进入真实WebKit；此配置只属于自有诊断，不推断微信配置。
@interface RCWebView : WKWebView @end
@implementation RCWebView
- (BOOL)acceptsFirstMouse:(NSEvent *)event{(void)event;return YES;}
@end

typedef struct {
  BOOL full;int window;TargetInputTapContext legacy;
  __unsafe_unretained NSMutableArray<ZFGestureFrame *> *frames;
  BOOL disabled,overflow;
} RCTapContext;

// light只复制事件和时钟；full调用原来的完整callback，均为listen-only。
static CGEventRef RCTapCallback(CGEventTapProxy proxy,CGEventType type,CGEventRef event,void *info) {
  RCTapContext *context=info;
  if(context->full)return ObserveTargetInputCallback(proxy,type,event,&context->legacy);
  if(type==kCGEventTapDisabledByTimeout || type==kCGEventTapDisabledByUserInput){context->disabled=YES;return event;}
  if(!event || CGEventGetIntegerValueField(event,(CGEventField)51)!=context->window)return event;
  if(context->frames.count>=2048){context->overflow=YES;return event;}
  ZFGestureFrame *frame=ZFFrameCopy(event,CurrentMonotonicTimestampNanoseconds());
  if(frame)[context->frames addObject:frame];else context->overflow=YES;return event;
}

@interface RCReceiver : NSObject<WKNavigationDelegate>
@property NSString *directory,*profile,*nonce;
@property RCEventPanel *panel;
@property NSSlider *slider;
@property WKWebView *web;
@property NSMutableArray *actions,*environment,*lightFrames,*fullRecords;
@property NSDictionary *before;
@property NSTimer *timer;
@property BOOL ready,finishing;
@property uint64_t started;
@property CFMachPortRef tap;
@property CFRunLoopSourceRef tapSource;
@property RCTapContext tapContext;
@end
@implementation RCReceiver
// 系统NSSlider的真实action，不以自己计算的位移替代控件结果。
- (void)sliderChanged:(NSSlider *)slider {
  if(self.actions.count<2048)[self.actions addObject:@{@"value":@(slider.doubleValue),@"time_ns":@(CurrentMonotonicTimestampNanoseconds())}];
}
// 网页完成真实加载后建立监听、绑定和ready文件；没有ready不得发送。
- (void)webView:(WKWebView *)web didFinishNavigation:(WKNavigation *)navigation {
  (void)navigation;
  [web evaluateJavaScript:@"probeSnapshot()" completionHandler:^(id state,NSError *error){
    if(error || ![state isKindOfClass:NSDictionary.class]){[self finish:@"web_initialization_failed"];return;}
    [self publishReady:state previous:nil stable:0 remaining:20];
  }];
}
// 新窗口先确认连续四次几何相同；只在首次输入前等待，不重绑已发送的窗口。
- (void)publishReady:(NSDictionary *)state previous:(NSDictionary *)previous stable:(int)stable remaining:(int)remaining {
    int wid=(int)self.panel.windowNumber;NSArray *rows=CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow,wid));
    NSDictionary *row=nil;for(NSDictionary *item in rows)if([item[(id)kCGWindowOwnerPID] intValue]==getpid() && [item[(id)kCGWindowNumber] intValue]==wid)row=item;
    CGRect bounds;NSDictionary *owner=ResolveWindowOwner(wid);
    if(!row || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)row[(id)kCGWindowBounds],&bounds) || ![owner[@"owner_lookup_succeeded"] boolValue]){[self finish:@"own_window_not_available"];return;}
    NSDictionary *geometry=row[(id)kCGWindowBounds];int next=[geometry isEqual:previous] ? stable+1 : 0;
    if(next<3){
      if(remaining<=0){[self finish:@"own_window_geometry_unstable"];return;}
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self publishReady:state previous:geometry stable:next remaining:remaining-1];});return;
    }
    NSDictionary *binding=@{@"pid":@(getpid()),@"window_id":@(wid),@"owner_connection_id":owner[@"owner_connection_id"],
      @"x":@(bounds.origin.x),@"y":@(bounds.origin.y),@"width":@(bounds.size.width),@"height":@(bounds.size.height)};
    if(![self.profile isEqual:@"none"]){
      CGEventGetWindowLocationFunction getter=NULL;ValidateWindowLocationGetter(&getter);
      RCTapContext context={0};context.full=[self.profile isEqual:@"full"];context.window=wid;context.frames=self.lightFrames;
      context.legacy=(TargetInputTapContext){self.fullRecords,getpid(),wid,NO,NO,getter,getter!=NULL,0,0,0};self.tapContext=context;
      CGEventMask mask=CGEventMaskBit(kCGEventLeftMouseDown)|CGEventMaskBit(kCGEventLeftMouseDragged)|CGEventMaskBit(kCGEventLeftMouseUp);
      self.tap=CGEventTapCreateForPid(getpid(),kCGTailAppendEventTap,kCGEventTapOptionListenOnly,mask,RCTapCallback,&_tapContext);
      if(!self.tap){[self finish:@"own_tap_unavailable"];return;}
      self.tapSource=CFMachPortCreateRunLoopSource(NULL,self.tap,0);if(!self.tapSource){[self finish:@"own_tap_source_unavailable"];return;}
      CFRunLoopAddSource(CFRunLoopGetMain(),self.tapSource,kCFRunLoopCommonModes);CGEventTapEnable(self.tap,true);
    }
    NSRect knob=[(NSSliderCell *)self.slider.cell knobRectFlipped:self.slider.isFlipped];
    NSPoint point=[self.slider convertPoint:NSMakePoint(NSMidX(knob),NSMidY(knob)) toView:nil];
    NSPoint nativeScreen=[self.panel convertPointToScreen:point];
    NSPoint webScreen=[self.panel convertPointToScreen:[self.web convertPoint:NSMakePoint(250,500) toView:nil]];
    CGFloat screenHeight=CGDisplayBounds(CGMainDisplayID()).size.height;
    struct proc_bsdinfo proc={0};proc_pidinfo(getpid(),PROC_PIDTBSDINFO,0,&proc,sizeof(proc));
    NSDictionary *ready=@{@"protocol":@"zombie-real-receiver/v1",@"binding":binding,@"observer":self.profile,@"binary":RCExecutable(getpid()),
      @"nonce":self.nonce,@"parent_pid":@(getppid()),@"process_started_usec":@((uint64_t)proc.pbi_start_tvsec*1000000+proc.pbi_start_tvusec),
      @"native_origin_local":@{@"x":@(nativeScreen.x-bounds.origin.x),@"y":@(screenHeight-nativeScreen.y-bounds.origin.y)},
      @"web_origin_local":@{@"x":@(webScreen.x-bounds.origin.x),@"y":@(screenHeight-webScreen.y-bounds.origin.y)},@"initial_web":state};
    self.ready=ZFWriteNewJSON([self.directory stringByAppendingPathComponent:@"ready.json"],ready);
    if(!self.ready)[self finish:@"ready_write_failed"];
}
// 加载错误有界退出，不能把空白网页当作实验成功。
- (void)webView:(WKWebView *)web didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
  (void)web;(void)navigation;(void)error;[self finish:@"web_navigation_failed"];
}
// 仅采自有试验环境和完成信号，用户光标移动不触发恢复/抢占。
- (void)tick:(NSTimer *)timer {
  (void)timer;if(self.finishing)return;
  NSDictionary *sample=Sample(@"receiver_monitor");
  if(self.environment.count<300)[self.environment addObject:sample];
  if([sample[@"frontmost_pid"] intValue]==getpid()){[self finish:@"receiver_became_foreground"];return;}
  if(!ZFSessionNow()){[self finish:@"session_unavailable"];return;}
  if([NSFileManager.defaultManager fileExistsAtPath:[self.directory stringByAppendingPathComponent:@"finish"]]){[self finish:nil];return;}
  if(CurrentMonotonicTimestampNanoseconds()-self.started>20000000000ULL)[self finish:@"receiver_timeout"];
}
// 读取真实网页结果并退出；清理限本程序资源，不激活其他应用。
- (void)finish:(NSString *)failure {
  if(self.finishing)return;self.finishing=YES;[self.timer invalidate];
  [self.web evaluateJavaScript:@"probeSnapshot()" completionHandler:^(id state,NSError *error){
    NSMutableArray *native=[NSMutableArray array],*tapEvents=[NSMutableArray array];
    for(NSUInteger i=0;i<RCNativeCount;i++){RCNativeFact f=RCNativeFacts[i];[native addObject:@{@"type":@(f.type),@"timestamp_ns":@(f.stamp),@"entry_ns":@(f.entry),@"pressed_buttons":@(f.pressed),@"x":@(f.point.x),@"y":@(f.point.y)}];}
    if([self.profile isEqual:@"full"])[tapEvents addObjectsFromArray:self.fullRecords];
    else for(ZFGestureFrame *f in self.lightFrames)[tapEvents addObject:@{@"event_type":@(CGEventGetType(f.event)),@"cg_timestamp_raw":@(CGEventGetTimestamp(f.event)),@"observer_callback_entry_monotonic_ns":@(f.entry)}];
    NSDictionary *result=@{@"error":failure ?: (error ? @"web_snapshot_failed" : (id)NSNull.null),@"profile":self.profile,
      @"native_events":native,@"actions":self.actions,@"native_initial":@0.5,@"native_final":@(self.slider.doubleValue),
      @"web_state":[state isKindOfClass:NSDictionary.class] ? state : @{},@"tap_events":tapEvents,
      @"tap_disabled":@(self.tapContext.disabled || self.tapContext.legacy.tapDisabled),@"tap_overflow":@(self.tapContext.overflow || self.tapContext.legacy.hitRecordLimit),
      @"environment_samples":self.environment,@"before":self.before,@"after":Sample(@"receiver_after"),@"wechat_input_posted":@NO};
    ZFWriteNewJSON([self.directory stringByAppendingPathComponent:@"result.json"],result);
    if(self.tapSource){CFRunLoopRemoveSource(CFRunLoopGetMain(),self.tapSource,kCFRunLoopCommonModes);CFRelease(self.tapSource);self.tapSource=NULL;}
    if(self.tap){CFMachPortInvalidate(self.tap);CFRelease(self.tap);self.tap=NULL;}
    [self.panel orderOut:nil];[NSApp terminate:nil];
  }];
}
@end

// 自有后台接收程序，禁止自动key/main/activate；本地HTML不访问网络或用户数据。
static int RCRunReceiver(NSString *directory,NSString *htmlPath,NSString *profile,NSString *nonce) {
  if(!ZFSessionNow() || ![@[@"none",@"light",@"full"] containsObject:profile] || nonce.length<16)return 2;
  NSString *html=[NSString stringWithContentsOfFile:htmlPath encoding:NSUTF8StringEncoding error:nil];if(!html)return 2;
  RCReceiver *controller=[RCReceiver new];controller.before=Sample(@"before_receiver_creation");
  [NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
  controller.directory=directory;controller.profile=profile;controller.nonce=nonce;controller.actions=[NSMutableArray array];
  controller.environment=[NSMutableArray array];controller.lightFrames=[NSMutableArray array];controller.fullRecords=[NSMutableArray array];controller.started=CurrentMonotonicTimestampNanoseconds();
  NSRect screen=NSScreen.screens.firstObject.visibleFrame;
  controller.panel=[[RCEventPanel alloc] initWithContentRect:NSMakeRect(0,0,508,921)
    styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
  controller.panel.title=[@"Codex 接收端诊断 " stringByAppendingString:[nonce substringToIndex:8]];
  controller.panel.hidesOnDeactivate=NO;controller.panel.releasedWhenClosed=NO;
  controller.panel.floatingPanel=NO;controller.panel.level=NSNormalWindowLevel;
  controller.panel.animationBehavior=NSWindowAnimationBehaviorNone;
  [controller.panel setFrame:NSMakeRect(NSMaxX(screen)-528,NSMinY(screen)+20,508,949) display:NO];
  RCRootView *root=[[RCRootView alloc] initWithFrame:NSMakeRect(0,0,508,controller.panel.contentView.bounds.size.height)];controller.panel.contentView=root;
  controller.slider=[[NSSlider alloc] initWithFrame:NSMakeRect(180,10,40,110)];controller.slider.minValue=0;controller.slider.maxValue=1;controller.slider.doubleValue=.5;
  controller.slider.vertical=YES;controller.slider.continuous=YES;controller.slider.target=controller;controller.slider.action=@selector(sliderChanged:);[root addSubview:controller.slider];
  WKWebViewConfiguration *config=[WKWebViewConfiguration new];config.websiteDataStore=WKWebsiteDataStore.nonPersistentDataStore;
  controller.web=[[RCWebView alloc] initWithFrame:NSMakeRect(0,130,508,root.bounds.size.height-130) configuration:config];
  controller.web.navigationDelegate=controller;[root addSubview:controller.web];[controller.panel makeFirstResponder:controller.web];
  [controller.panel orderBack:nil];[controller.web loadHTMLString:html baseURL:nil];
  controller.timer=[NSTimer timerWithTimeInterval:.1 target:controller selector:@selector(tick:) userInfo:nil repeats:YES];
  [NSRunLoop.mainRunLoop addTimer:controller.timer forMode:NSRunLoopCommonModes];[NSApp run];return 0;
}

// 首个输入前等待有效且新鲜的查询，固定睡眠不代表冷启动查询已经完成。
static BOOL RCWaitForFreshGuard(ZFGuardMonitor *monitor,uint64_t timeout) {
  uint64_t start=CurrentMonotonicTimestampNanoseconds();
  while(CurrentMonotonicTimestampNanoseconds()-start<timeout){
    ZFGuardSnapshot snapshot=ZFReadGuard(monitor);
    if(snapshot.initialized && !snapshot.valid)return NO;
    if(ZFGuardIsFresh(snapshot,CurrentMonotonicTimestampNanoseconds()))return YES;
    usleep(1000);
  }
  return NO;
}

// 同一runner的兄弟进程发送，只创建当前目标新事件；热路径使用已测的异步只读身份保护。
static NSDictionary *RCSend(NSString *readyPath,NSString *recordPath,NSString *control) {
  NSDictionary *ready=ZFReadRecording(readyPath);
  if(!RCOwnWindowValid(ready))return ZFNoInputFailure(@"receiver-send",@"not_current_owned_sibling_receiver");
  if(![@[@"native",@"web"] containsObject:control])return ZFNoInputFailure(@"receiver-send",@"invalid_control");
  NSDictionary *source=ZFReadRecording(recordPath);if(!source)return ZFNoInputFailure(@"receiver-send",@"invalid_recording");
  NSDictionary *origin=ready[[control stringByAppendingString:@"_origin_local"]];NSString *error=nil;
  NSArray<ZFGestureFrame *> *frames=RCBuildEvents(source,ready[@"binding"],CGPointMake([origin[@"x"] doubleValue],[origin[@"y"] doubleValue]),&error);
  if(!frames)return ZFNoInputFailure(@"receiver-send",error);
  NSString *attempt=[readyPath stringByAppendingString:@".send.attempt.json"];
  if(!ZFWriteNewJSON(attempt,@{@"control":control,@"pid":ready[@"binding"][@"pid"]}))return ZFNoInputFailure(@"receiver-send",@"attempt_exists_no_retry");
  int pid=[ready[@"binding"][@"pid"] intValue];NSDictionary *before=Sample(@"before_receiver_send");
  ZFGuardMonitor *monitor=[ZFGuardMonitor new];ZFStartGuardMonitor(monitor,^BOOL{return RCOwnWindowValid(ready);});
  CGEventRef safety=ZFSafetyReleaseAtLastPoint(frames.lastObject.event,frames.firstObject.event);
  if(!safety){ZFStopGuardMonitor(monitor);return ZFNoInputFailure(@"receiver-send",@"cannot_prebuild_release");}
  ZFReplayPostFact *facts=calloc(frames.count,sizeof(ZFReplayPostFact));
  if(!facts){ZFStopGuardMonitor(monitor);CFRelease(safety);return ZFNoInputFailure(@"receiver-send",@"allocation_failed");}
  if(!RCWaitForFreshGuard(monitor,1000000000)){
    ZFStopGuardMonitor(monitor);free(facts);CFRelease(safety);
    NSMutableDictionary *failure=[ZFNoInputFailure(@"receiver-send",@"initial_guard_not_ready_or_invalid") mutableCopy];failure[@"binding_check"]=RCCheck(readyPath);return failure;
  }
  uint64_t original=CGEventGetTimestamp(frames.firstObject.event),start=CurrentMonotonicTimestampNanoseconds(),previous=0,previousOffset=0;
  ZFGuardSnapshot failedGuard={0};uint64_t failedNow=0;
  NSUInteger count=0;BOOL held=NO,timing=YES,neutral=YES;
  for(NSUInteger i=0;i<frames.count;i++){
    CGEventRef event=frames[i].event;uint64_t offset=CGEventGetTimestamp(event)-original,deadline=start+offset;
    while(CurrentMonotonicTimestampNanoseconds()<deadline){uint64_t now=CurrentMonotonicTimestampNanoseconds();if(deadline>now+200000)usleep(50);}
    uint64_t now=CurrentMonotonicTimestampNanoseconds();ZFGuardSnapshot guard=ZFReadGuard(monitor);
    if(!ZFGuardIsFresh(guard,now) || now-deadline>10000000){
      error=!guard.valid ? @"identity_invalid" : now-guard.started>10000000 ? @"identity_snapshot_stale" : @"deadline_missed";
      failedGuard=guard;failedNow=now;timing=NO;break;
    }
    CGEventSetTimestamp(event,now);ZFReplayPostFact *f=&facts[count];f->deadline=deadline;f->stamp=now;f->guardStart=guard.started;f->guardFinished=guard.finished;
    f->postStart=CurrentMonotonicTimestampNanoseconds();CGEventPostToPid(pid,event);f->postEnd=CurrentMonotonicTimestampNanoseconds();
    f->type=CGEventGetType(event);f->expectedGap=i ? offset-previousOffset : 0;f->actualGap=i ? f->postStart-previous : 0;
    if(i && fabs((double)f->actualGap-(double)f->expectedGap)>fmax(2000000,(double)f->expectedGap/2))timing=NO;
    f->hid=CGEventSourceButtonState(kCGEventSourceStateHIDSystemState,0);f->combined=CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,0);neutral &= !f->hid && !f->combined;
    CGEventSetLocation(safety,CGEventGetLocation(event));ResolveWindowLocationSetter()(safety,ResolveWindowLocationGetter()(event));
    held=f->type!=kCGEventLeftMouseUp;previous=f->postStart;previousOffset=offset;count++;
  }
  BOOL stopped=ZFStopGuardMonitor(monitor),released=NO;
  if(!stopped)error=error ?: @"guard_monitor_stop_timeout";
  if(held && stopped && RCOwnWindowValid(ready)){RefreshEventTimestamp(safety);CGEventPostToPid(pid,safety);released=YES;}
  CFRelease(safety);NSMutableArray *posts=[NSMutableArray array];
  for(NSUInteger i=0;i<count;i++){ZFReplayPostFact f=facts[i];[posts addObject:@{@"type":@(f.type),@"timestamp_ns":@(f.stamp),@"post_start_ns":@(f.postStart),@"post_end_ns":@(f.postEnd),@"recorded_gap_ns":@(f.expectedGap),@"actual_post_gap_ns":@(f.actualGap),@"lateness_ns":@(f.stamp-f.deadline),@"guard_age_ns":@(f.stamp-f.guardStart),@"hid_left":@(f.hid),@"combined_left":@(f.combined)}];}free(facts);
  return @{@"error":error ?: (id)NSNull.null,@"post_count":@(count),@"posts":posts,@"control":control,@"target":ready[@"binding"],
    @"timing_qualified":@(timing),@"neutral_reference":@(neutral),@"safety_release_posted":@(released),@"guard_stopped":@(stopped),
    @"global_post_called":@NO,@"wechat_input_posted":@NO,@"before":before,@"after":Sample(@"after_receiver_send"),@"after_binding_check":RCCheck(readyPath),
    @"failed_guard":failedNow ? (id)@{@"valid":@(failedGuard.valid),@"initialized":@(failedGuard.initialized),@"started":@(failedGuard.started),@"finished":@(failedGuard.finished),@"checked_now":@(failedNow)} : NSNull.null};
}

#ifndef RC_RECEIVER_TEST
// 研究CLI仅启动自有接收端或向通过兄弟进程校验的自有窗口发送，不接受微信PID参数。
int main(int argc,const char **argv){@autoreleasepool{
  if(argc==3 && !strcmp(argv[1],"check")){NSDictionary *result=RCCheck(@(argv[2]));WriteJSON(result);return [result[@"valid"] boolValue] ? 0 : 1;}
  if(argc==6 && !strcmp(argv[1],"receiver"))return RCRunReceiver(@(argv[2]),@(argv[3]),@(argv[4]),@(argv[5]));
  if(argc==5 && !strcmp(argv[1],"send")){NSDictionary *result=RCSend(@(argv[2]),@(argv[3]),@(argv[4]));WriteJSON(result);return result[@"error"]==NSNull.null ? 0 : 1;}
  WriteJSON(ZFNoInputFailure(@"receiver-usage",@"receiver private-directory local-html none/light/full nonce | send owned-ready recording native/web"));return 2;
}}
#endif
