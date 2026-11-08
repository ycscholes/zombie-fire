#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <fcntl.h>
#include <errno.h>
#include <pthread.h>
#include <dispatch/dispatch.h>

// 复用当前源码的只读身份/owner核验；不调用其业务或历史候选入口。
#define main zombie_gesture_embedded_native_main
#include "zombie_background_input.m"
#undef main

static NSString *const ZFProtocol = @"zombie-gesture-copy/v1";
static const NSUInteger ZFMaxFrames = 2048;
static const NSUInteger ZFMaxBytes = 32 * 1024 * 1024;

// 所有投递前拒绝都显式输出零计数，不能把拦截误当成一次失败的业务输入。
static NSDictionary *ZFNoInputFailure(NSString *mode,NSString *error) {
  NSMutableDictionary *result=[Failure(mode,error) mutableCopy];
  result[@"input_post_called"]=@NO;result[@"post_count"]=@0;result[@"global_post_called"]=@NO;
  return result;
}

// 会话未知、未登录、离开控制台或锁屏时拒绝实机；不写任何系统状态。
static BOOL ZFSessionAvailable(NSDictionary *session,NSString *frontBundle) {
  if(![session isKindOfClass:NSDictionary.class] || ![frontBundle isKindOfClass:NSString.class] || !frontBundle.length ||
      [frontBundle isEqual:@"com.apple.loginwindow"] || ![session[(id)kCGSessionOnConsoleKey] isEqual:@YES] ||
      ![session[(id)kCGSessionLoginDoneKey] isEqual:@YES])return NO;
  id locked=session[@"CGSSessionScreenIsLocked"];
  return !locked || ([locked isKindOfClass:NSNumber.class] && ![locked boolValue]);
}

// 每次输入前只读确认同一用户会话可用，不从历史ready信号推断已解锁。
static BOOL ZFSessionNow(void) {
  NSDictionary *session=CFBridgingRelease(CGSessionCopyCurrentDictionary());
  return ZFSessionAvailable(session,NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier);
}

// 事件元数据必须为非负整数；不把数组、字符串或布尔值转换成数值。
static BOOL ZFUnsignedNumber(id value) {
  return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value)!=CFBooleanGetTypeID() &&
    isfinite([value doubleValue]) && [value doubleValue]>=0 && floor([value doubleValue])==[value doubleValue] &&
    [value compare:@(UINT64_MAX)]!=NSOrderedDescending;
}

@interface ZFGestureFrame : NSObject
@property(nonatomic, assign) CGEventRef event;
@property(nonatomic) uint64_t entry;
@property(nonatomic) uint64_t stateTime;
@property(nonatomic) BOOL hidDown;
@property(nonatomic) BOOL combinedDown;
@end
@implementation ZFGestureFrame
- (void)dealloc { if (_event) CFRelease(_event); }
@end

// 仅复制本次鼠标事件并采只读状态；不在tap里序列化或查询AX。
static ZFGestureFrame *ZFFrameCopy(CGEventRef event, uint64_t entry) {
  CGEventRef copied = CGEventCreateCopy(event);
  if (!copied) return nil;
  ZFGestureFrame *frame = [ZFGestureFrame new]; frame.event = copied; frame.entry = entry;
  frame.stateTime = CurrentMonotonicTimestampNanoseconds();
  frame.hidDown = CGEventSourceButtonState(kCGEventSourceStateHIDSystemState, 0);
  frame.combinedDown = CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, 0);
  return frame;
}

// 归档只保留稳定绑定字段，AX来源或当前前台等瞬态属性不作为窗口身份。
static NSDictionary *ZFStableBinding(NSDictionary *target) {
  NSMutableDictionary *binding = [NSMutableDictionary dictionary];
  for (NSString *key in @[@"pid",@"window_id",@"owner_connection_id",@"x",@"y",@"width",@"height"])
    if (target[key]) binding[key] = target[key];
  return binding;
}

// 拒绝损坏绑定，坐标允许负值；布尔值不冒充PID/窗口号。
static BOOL ZFValidBinding(NSDictionary *binding) {
  if (![binding isKindOfClass:NSDictionary.class]) return NO;
  for (NSString *key in @[@"pid",@"window_id",@"owner_connection_id",@"x",@"y",@"width",@"height"]) {
    id value = binding[key];
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()) return NO;
    double n = [value doubleValue];
    if (!isfinite(n) || floor(n)!=n || n<INT_MIN || n>INT_MAX) return NO;
    if (![key isEqual:@"x"] && ![key isEqual:@"y"] && n<=0) return NO;
  }
  return YES;
}

// 校验完整单手势和严格时序；任何缺尾、混入键盘/其他窗、丢包都不能回放。
static NSString *ZFFramesError(NSArray<ZFGestureFrame *> *frames, NSDictionary *binding) {
  if (!ZFValidBinding(binding)) return @"invalid_binding";
  if (frames.count<3 || frames.count>ZFMaxFrames) return @"incomplete_gesture_count";
  CGEventGetWindowLocationFunction getter = NULL;
  ValidateWindowLocationGetter(&getter);
  if (!getter) return @"window_location_getter_unavailable";
  CGRect bounds = CGRectMake([binding[@"x"] doubleValue],[binding[@"y"] doubleValue],
    [binding[@"width"] doubleValue],[binding[@"height"] doubleValue]);
  uint64_t previous=0,first=0,previousEntry=0;
  CGPoint start=CGEventGetLocation(frames.firstObject.event); double movement=0;
  for (NSUInteger i=0;i<frames.count;i++) {
    ZFGestureFrame *frame=frames[i]; CGEventRef event=frame.event;
    CGEventType expected = i==0 ? kCGEventLeftMouseDown : i==frames.count-1 ? kCGEventLeftMouseUp : kCGEventLeftMouseDragged;
    if (!event || CGEventGetType(event)!=expected) return @"invalid_gesture_order_or_type";
    if (CGEventGetIntegerValueField(event,kCGMouseEventButtonNumber)!=0 ||
        CGEventGetIntegerValueField(event,(CGEventField)51)!=[binding[@"window_id"] intValue]) return @"event_binding_mismatch";
    CGPoint global=CGEventGetLocation(event),local=getter(event);
    if (!isfinite(global.x) || !isfinite(global.y) || !CGRectContainsPoint(bounds,global) ||
        !isfinite(local.x) || !isfinite(local.y) || fabs(local.x-(global.x-bounds.origin.x))>0.01 ||
        fabs(local.y-(global.y-bounds.origin.y))>0.01) return @"event_geometry_mismatch";
    uint64_t timestamp=CGEventGetTimestamp(event);
    if (!timestamp || timestamp<=previous || !frame.entry || frame.entry<=previousEntry) return @"non_monotonic_gesture";
    if (!first) first=timestamp;
    if (timestamp-first>8000000000ULL) return @"gesture_exceeds_eight_seconds";
    previous=timestamp;previousEntry=frame.entry;
    movement=fmax(movement,hypot(global.x-start.x,global.y-start.y));
  }
  return movement>=10 ? nil : @"no_meaningful_drag";
}

// 采集结束后归档公开CGEvent数据，失败也保留诊断，但complete=false永不回放。
static NSDictionary *ZFArchive(NSArray<ZFGestureFrame *> *frames, NSDictionary *binding,
    NSString *captureError, BOOL tapDisabled, BOOL overflow, NSString *origin) {
  NSString *error=captureError ?: (tapDisabled ? @"tap_disabled" : overflow ? @"capture_overflow" : ZFFramesError(frames,binding));
  NSMutableArray *events=[NSMutableArray array];NSUInteger bytes=0;
  for (ZFGestureFrame *frame in frames) {
    NSData *data=CFBridgingRelease(CGEventCreateData(NULL,frame.event));
    if (!data || data.length>65536 || bytes+data.length>ZFMaxBytes) { error=@"serialization_failed_or_too_large";break; }
    bytes+=data.length;NSEvent *native=[NSEvent eventWithCGEvent:frame.event];
    [events addObject:@{ @"event_data":[data base64EncodedStringWithOptions:0],
      @"event_type":@(CGEventGetType(frame.event)),@"cg_timestamp_raw":@(CGEventGetTimestamp(frame.event)),
      @"cg_flags":@(CGEventGetFlags(frame.event)),@"nsevent_modifier_flags":native ? (id)@(native.modifierFlags) : [NSNull null],
      @"callback_entry_monotonic_ns":@(frame.entry),@"state_sample_monotonic_ns":@(frame.stateTime),
      @"hid_left_down":@(frame.hidDown),@"combined_left_down":@(frame.combinedDown) }];
  }
  return @{ @"protocol":ZFProtocol,@"origin":origin,@"binding":binding,@"complete":@(error==nil),
    @"lossless":@(!overflow && !tapDisabled && !captureError),@"error":error ?: (id)[NSNull null],
    @"events":events,@"input_post_called":@NO,@"format_note":@"CGEvent data is local diagnostic data, not proof of transferable hardware trust" };
}

// 先还原并验证全部事件，任何损坏尾部均在发送第一个down前拒绝。
static NSArray<ZFGestureFrame *> *ZFDecodeArchive(NSDictionary *record, NSDictionary *expectedBinding, NSString **error) {
  if (error) *error=nil;
  NSString *failure=nil;
  if (![record isKindOfClass:NSDictionary.class] || ![record[@"protocol"] isEqual:ZFProtocol] ||
      ![record[@"complete"] isEqual:@YES] || ![record[@"lossless"] isEqual:@YES]) failure=@"recording_not_complete_lossless";
  else if (!ZFValidBinding(record[@"binding"]) || ![record[@"binding"] isEqual:expectedBinding]) failure=@"recording_binding_mismatch";
  id entries=failure ? nil : record[@"events"];
  if (!failure && (![entries isKindOfClass:NSArray.class] || [entries count]<3 || [entries count]>ZFMaxFrames)) failure=@"invalid_recording_size";
  NSMutableArray *frames=[NSMutableArray array];NSUInteger bytes=0;
  for (id entry in failure ? @[] : entries) {
    if (![entry isKindOfClass:NSDictionary.class] || ![entry[@"event_data"] isKindOfClass:NSString.class] || [entry[@"event_data"] length]>90000) { failure=@"invalid_frame_encoding";break; }
    NSData *data=[[NSData alloc] initWithBase64EncodedString:entry[@"event_data"] options:0];
    if (!data.length || data.length>65536 || (bytes+=data.length)>ZFMaxBytes) { failure=@"invalid_frame_data_size";break; }
    CGEventRef event=CGEventCreateFromData(NULL,(__bridge CFDataRef)data);
    if (!event) { failure=@"event_decode_failed";break; }
    ZFGestureFrame *frame=[ZFGestureFrame new];frame.event=event;
    if (!ZFUnsignedNumber(entry[@"callback_entry_monotonic_ns"]) ||
        !ZFUnsignedNumber(entry[@"cg_timestamp_raw"]) || !ZFUnsignedNumber(entry[@"cg_flags"]) ||
        !ZFUnsignedNumber(entry[@"event_type"]) ||
        [entry[@"cg_timestamp_raw"] unsignedLongLongValue]!=CGEventGetTimestamp(event) ||
        [entry[@"cg_flags"] unsignedLongLongValue]!=CGEventGetFlags(event) ||
        [entry[@"event_type"] unsignedIntValue]!=CGEventGetType(event)) { failure=@"frame_metadata_mismatch";break; }
    frame.entry=[entry[@"callback_entry_monotonic_ns"] unsignedLongLongValue];
    [frames addObject:frame];
  }
  failure=failure ?: ZFFramesError(frames,expectedBinding);
  if (failure) { if(error)*error=failure;return nil; }
  return frames;
}

// 独立对照只提取已知鼠标属性/轨迹，从头创建本程序事件；不搬运旧来源或未知字段。
static NSDictionary *ZFNormalizeRecording(NSDictionary *source,NSDictionary *binding,NSString **error) {
  if(error)*error=nil;NSString *failure=nil;
  NSArray<ZFGestureFrame *> *original=ZFDecodeArchive(source,source[@"binding"],&failure);
  NSDictionary *old=source[@"binding"];
  if(!original || !ZFValidBinding(binding) || ![old[@"width"] isEqual:binding[@"width"]] ||
      ![old[@"height"] isEqual:binding[@"height"]]) {
    if(error)*error=failure ?: @"normalization_requires_identical_window_size";return nil;
  }
  CGEventSetWindowLocationFunction setter=ResolveWindowLocationSetter();
  if(!setter){if(error)*error=@"window_location_setter_unavailable";return nil;}
  NSMutableArray *frames=[NSMutableArray arrayWithCapacity:original.count];
  int64_t firstNumber=CGEventGetIntegerValueField(original.firstObject.event,kCGMouseEventNumber);
  int64_t newBase=(int64_t)getpid()*10000;
  for(ZFGestureFrame *reference in original) {
    CGPoint global=CGEventGetLocation(reference.event);
    CGPoint local=CGPointMake(global.x-[old[@"x"] doubleValue],global.y-[old[@"y"] doubleValue]);
    global=CGPointMake([binding[@"x"] doubleValue]+local.x,[binding[@"y"] doubleValue]+local.y);
    CGEventType type=CGEventGetType(reference.event);CGEventFlags flags=CGEventGetFlags(reference.event);
    NSEvent *native=[NSEvent mouseEventWithType:(NSEventType)type location:global modifierFlags:(NSEventModifierFlags)flags
      timestamp:(double)CGEventGetTimestamp(reference.event)/1e9 windowNumber:[binding[@"window_id"] intValue]
      context:nil eventNumber:(NSInteger)newBase clickCount:1 pressure:1];
    if(!native || !native.CGEvent){failure=@"normalized_event_creation_failed";break;}
    CGEventRef event=native.CGEvent;CFRetain(event);
    CGEventSetFlags(event,flags);CGEventSetLocation(event,global);setter(event,local);
    CGEventSetIntegerValueField(event,kCGEventTargetUnixProcessID,[binding[@"pid"] intValue]);
    CGEventSetIntegerValueField(event,(CGEventField)52,[binding[@"owner_connection_id"] intValue]);
    CGEventSetIntegerValueField(event,kCGMouseEventWindowUnderMousePointer,[binding[@"window_id"] intValue]);
    CGEventSetIntegerValueField(event,kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent,[binding[@"window_id"] intValue]);
    for(NSNumber *field in @[@(kCGMouseEventClickState),@(kCGMouseEventButtonNumber),@(kCGMouseEventSubtype),@(kCGMouseEventDeltaX),@(kCGMouseEventDeltaY)])
      CGEventSetIntegerValueField(event,(CGEventField)field.intValue,CGEventGetIntegerValueField(reference.event,(CGEventField)field.intValue));
    int64_t delta=CGEventGetIntegerValueField(reference.event,kCGMouseEventNumber)-firstNumber;
    if(delta < -65535 || delta > 65535){CFRelease(event);failure=@"event_number_pattern_out_of_range";break;}
    CGEventSetIntegerValueField(event,kCGMouseEventNumber,newBase+delta);
    CGEventSetDoubleValueField(event,kCGMouseEventPressure,CGEventGetDoubleValueField(reference.event,kCGMouseEventPressure));
    CGEventSetTimestamp(event,CGEventGetTimestamp(reference.event));
    ZFGestureFrame *frame=ZFFrameCopy(event,reference.entry);CFRelease(event);
    if(!frame){failure=@"normalized_event_copy_failed";break;}[frames addObject:frame];
  }
  NSMutableDictionary *result=[ZFArchive(frames,binding,failure,NO,NO,@"normalized-public-attributes") mutableCopy];
  if(![result[@"complete"] boolValue]){if(error)*error=result[@"error"];return nil;}
  result[@"source_recording_binding"]=old;
  result[@"lossless_scope"]=@"no template frames dropped; not a copy of original CGEvent bytes";
  return result;
}

typedef struct {
  __unsafe_unretained NSMutableArray<ZFGestureFrame *> *frames;
  int windowID;
  BOOL started,finished,disabled,overflow;
  NSUInteger ignoredClicks;
  __unsafe_unretained NSString *error;
  CFRunLoopRef loop;
  uint64_t readyTime,gestureStartTime;
} ZFCaptureContext;

// 人工准备最多等待60秒；首次按下后单独限8秒，悬停不再耗尽手势窗口。
static NSString *ZFCaptureTimeoutReason(ZFCaptureContext *context,uint64_t now) {
  if(context->finished)return nil;
  uint64_t since=context->started ? context->gestureStartTime : context->readyTime;
  if(!since || now<since)return @"capture_clock_unavailable";
  uint64_t limit=context->started ? 8000000000ULL : 60000000000ULL;
  return now-since>limit ? (context->started ? @"gesture_timeout_without_release" : @"arming_timeout_without_gesture") : nil;
}

// 定时器只负责有界结束监听，不投递事件或重新启用被禁用的tap。
static void ZFCaptureTimer(CFRunLoopTimerRef timer,void *info) {
  (void)timer;ZFCaptureContext *context=info;
  NSString *reason=ZFCaptureTimeoutReason(context,CurrentMonotonicTimestampNanoseconds());
  if(reason){context->error=reason;context->finished=YES;CFRunLoopStop(context->loop);}
}

// 仅监听指定窗口的一次左键手势；忽略聚焦单击，不把多个手势拼接成有效录制。
static CGEventRef ZFCaptureCallback(CGEventTapProxy proxy,CGEventType type,CGEventRef event,void *info) {
  (void)proxy;ZFCaptureContext *context=info;
  if (!context || context->finished) return event;
  if (type==kCGEventTapDisabledByTimeout || type==kCGEventTapDisabledByUserInput) {
    context->disabled=YES;context->finished=YES;
  } else if (event) {
    int window=(int)CGEventGetIntegerValueField(event,(CGEventField)51);
    if (window!=context->windowID) {
      if (context->started) { context->error=@"window_changed_during_gesture";context->finished=YES; }
      if(context->finished && context->loop)CFRunLoopStop(context->loop);
      return event;
    }
    if (type!=kCGEventLeftMouseDown && type!=kCGEventLeftMouseDragged && type!=kCGEventLeftMouseUp) return event;
    if (type==kCGEventLeftMouseDown) {
      if (context->started) { context->error=@"duplicate_down";context->finished=YES; }
      else {context->started=YES;context->gestureStartTime=CurrentMonotonicTimestampNanoseconds();}
    }
    if (context->started && !context->finished) {
      if (context->frames.count>=ZFMaxFrames) { context->overflow=YES;context->finished=YES; }
      else {
        ZFGestureFrame *frame=ZFFrameCopy(event,CurrentMonotonicTimestampNanoseconds());
        if (!frame) { context->error=@"event_copy_failed";context->finished=YES; }
        else [context->frames addObject:frame];
      }
      if (type==kCGEventLeftMouseUp && !context->finished) {
        CGPoint start=CGEventGetLocation(context->frames.firstObject.event);double movement=0;
        for (ZFGestureFrame *frame in context->frames) {
          CGPoint p=CGEventGetLocation(frame.event);movement=fmax(movement,hypot(p.x-start.x,p.y-start.y));
        }
        if (context->frames.count<3 || movement<10) {
          [context->frames removeAllObjects];context->started=NO;context->gestureStartTime=0;context->ignoredClicks++;
        } else context->finished=YES;
      }
    }
  }
  if (context->finished && context->loop) CFRunLoopStop(context->loop);
  return event;
}

// 当前诊断只在同屏可见的已绑定窗执行；离屏不被称为最小化，也不回退旧身份。
static BOOL ZFQuickBindingValid(NSDictionary *binding) {
  if(!ZFSessionNow())return NO;
  int window=[binding[@"window_id"] intValue],pid=[binding[@"pid"] intValue];
  NSDictionary *owner=ResolveWindowOwner(window);
  if (![owner[@"owner_lookup_succeeded"] boolValue] || [owner[@"owner_pid"] intValue]!=pid ||
      [owner[@"owner_connection_id"] intValue]!=[binding[@"owner_connection_id"] intValue]) return NO;
  NSArray *rows=CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow,window));
  NSDictionary *found=SelectBoundCGRecord(rows,pid,window,[binding[@"x"] intValue],[binding[@"y"] intValue],
    [binding[@"width"] intValue],[binding[@"height"] intValue]);
  return found && [found[(id)kCGWindowIsOnscreen] boolValue];
}

// 全量只读绑定核验放在采集/回放前后；热路径复核owner和单窗口快照。
static NSDictionary *ZFFullBinding(NSDictionary *binding) {
  if (!ZFValidBinding(binding)) return nil;
  return ValidateBoundTarget([binding[@"pid"] intValue],[binding[@"window_id"] intValue],
    [binding[@"x"] intValue],[binding[@"y"] intValue],[binding[@"width"] intValue],
    [binding[@"height"] intValue],[binding[@"owner_connection_id"] intValue]);
}

// 排他创建本地证据，已有文件不覆盖；不修改用户其他配置。
static BOOL ZFWriteNewJSON(NSString *path,NSDictionary *payload) {
  NSData *data=[NSJSONSerialization dataWithJSONObject:payload options:NSJSONWritingPrettyPrinted error:nil];
  if (!data) return NO;
  int fd=open(path.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL,0600);
  if (fd<0) return NO;
  NSUInteger offset=0;BOOL ok=YES;
  while(offset<data.length) {
    ssize_t count=write(fd,(const char *)data.bytes+offset,data.length-offset);
    if (count<0 && errno==EINTR) continue;
    if (count<=0) { ok=NO;break; }offset+=(NSUInteger)count;
  }
  if(close(fd)!=0)ok=NO;return ok;
}

// 有界被动采样，只有明确ready后才让用户做一次短拖动；没有自动回放。
static NSDictionary *ZFRunCapture(NSDictionary *binding,NSString *path) {
  if ([NSFileManager.defaultManager fileExistsAtPath:path]) return ZFNoInputFailure(@"gesture-capture",@"output_exists; no tap or input");
  if(!ZFSessionNow())return ZFNoInputFailure(@"gesture-capture",@"session_locked_or_unavailable");
  NSDictionary *target=ZFFullBinding(binding);
  if (!target || !ZFQuickBindingValid(binding)) return ZFNoInputFailure(@"gesture-capture",@"current_visible_binding_unavailable");
  binding=ZFStableBinding(target);
  CGEventGetWindowLocationFunction getter=NULL;ValidateWindowLocationGetter(&getter);
  if (!getter) return ZFNoInputFailure(@"gesture-capture",@"window_location_getter_unavailable");
  NSMutableArray *frames=[NSMutableArray array];
  ZFCaptureContext context={0};context.frames=frames;context.windowID=[binding[@"window_id"] intValue];context.loop=CFRunLoopGetCurrent();
  CGEventMask mask=CGEventMaskBit(kCGEventLeftMouseDown)|CGEventMaskBit(kCGEventLeftMouseDragged)|CGEventMaskBit(kCGEventLeftMouseUp);
  CFMachPortRef tap=CGEventTapCreateForPid([binding[@"pid"] intValue],kCGTailAppendEventTap,kCGEventTapOptionListenOnly,mask,ZFCaptureCallback,&context);
  if (!tap) return ZFNoInputFailure(@"gesture-capture",@"listen_only_tap_unavailable");
  CFRunLoopSourceRef source=CFMachPortCreateRunLoopSource(NULL,tap,0);
  if(!source){CFRelease(tap);return ZFNoInputFailure(@"gesture-capture",@"tap_source_unavailable");}
  CFRunLoopAddSource(context.loop,source,kCFRunLoopDefaultMode);CGEventTapEnable(tap,true);
  NSDictionary *before=Sample(@"before_capture");uint64_t ready=CurrentMonotonicTimestampNanoseconds();
  context.readyTime=ready;
  CFRunLoopTimerContext timerInfo={0,&context,NULL,NULL,NULL};
  CFRunLoopTimerRef timer=CFRunLoopTimerCreate(NULL,CFAbsoluteTimeGetCurrent()+0.05,0.05,0,0,ZFCaptureTimer,&timerInfo);
  if(!timer){CFRunLoopRemoveSource(context.loop,source,kCFRunLoopDefaultMode);CFRelease(source);CFMachPortInvalidate(tap);CFRelease(tap);return ZFNoInputFailure(@"gesture-capture",@"capture_timer_unavailable");}
  CFRunLoopAddTimer(context.loop,timer,kCFRunLoopDefaultMode);
  fprintf(stderr,"zombie-gesture-ready pid=%d window=%d monotonic_ns=%llu\n",[binding[@"pid"] intValue],context.windowID,(unsigned long long)ready);fflush(stderr);
  CFRunLoopRunInMode(kCFRunLoopDefaultMode,68.1,false);
  uint64_t finished=CurrentMonotonicTimestampNanoseconds();
  CFRunLoopRemoveTimer(context.loop,timer,kCFRunLoopDefaultMode);CFRunLoopTimerInvalidate(timer);CFRelease(timer);
  CFRunLoopRemoveSource(context.loop,source,kCFRunLoopDefaultMode);CFRelease(source);CFMachPortInvalidate(tap);CFRelease(tap);
  NSString *error=context.error ?: (!context.finished ? @"capture_timeout_without_complete_gesture" : nil);
  if (!ZFFullBinding(binding) || !ZFQuickBindingValid(binding)) error=@"binding_changed_during_capture";
  NSMutableDictionary *archive=[ZFArchive(frames,binding,error,context.disabled,context.overflow,@"live-target-tap") mutableCopy];
  archive[@"ready_monotonic_ns"]=@(ready);archive[@"finished_monotonic_ns"]=@(finished);
  archive[@"arming_limit_seconds"]=@60;archive[@"gesture_limit_seconds"]=@8;
  archive[@"ignored_focus_clicks"]=@(context.ignoredClicks);archive[@"before"]=before;archive[@"after"]=Sample(@"after_capture");
  if (!ZFWriteNewJSON(path,archive)) return ZFNoInputFailure(@"gesture-capture",@"evidence_write_failed; no input sent");
  return @{ @"mode":@"gesture-capture",@"complete":archive[@"complete"],@"error":archive[@"error"],
    @"frame_count":@(frames.count),@"file":path,@"input_post_called":@NO,@"ignored_focus_clicks":@(context.ignoredClicks) };
}

// 先检查大小和JSON类型；仅读取本地录制，不查询窗口、不发输入。
static NSDictionary *ZFReadRecording(NSString *path) {
  NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
  if (!attrs || [attrs fileSize]>ZFMaxBytes*2) return nil;
  NSData *data=[NSData dataWithContentsOfFile:path];
  id value=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
  return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

// 异常清理只在最后实际投递的位置松开，不借安全up跳到未执行的终点。
static CGEventRef ZFSafetyReleaseAtLastPoint(CGEventRef up,CGEventRef lastPosted) {
  CGEventSetWindowLocationFunction setter=ResolveWindowLocationSetter();
  CGEventGetWindowLocationFunction getter=ResolveWindowLocationGetter();
  if(!setter || !getter || !lastPosted)return NULL;
  CGEventRef release=CGEventCreateCopy(up);
  if(release){CGEventSetLocation(release,CGEventGetLocation(lastPosted));setter(release,getter(lastPosted));}
  return release;
}

typedef struct { BOOL initialized,valid;uint64_t started,finished; } ZFGuardSnapshot;
@interface ZFGuardMonitor : NSObject {
@public
  pthread_mutex_t mutex;
  BOOL stopped;
  BOOL mutexReady;
  ZFGuardSnapshot snapshot;
  dispatch_group_t group;
}
@end
@implementation ZFGuardMonitor
- (instancetype)init { self=[super init];if(self){mutexReady=pthread_mutex_init(&mutex,NULL)==0;if(!mutexReady)return nil;}return self; }
- (void)dealloc { if(mutexReady)pthread_mutex_destroy(&mutex); }
@end

// 阻塞的WindowServer只读查询在独立线程执行；锁只保护快照，不包裹任何系统调用。
static void ZFStartGuardMonitor(ZFGuardMonitor *monitor,BOOL (^check)(void)) {
  monitor->group=dispatch_group_create();
  dispatch_group_async(monitor->group,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
    while(YES) { @autoreleasepool {
      pthread_mutex_lock(&monitor->mutex);BOOL stop=monitor->stopped;pthread_mutex_unlock(&monitor->mutex);
      if(stop)break;
      uint64_t started=CurrentMonotonicTimestampNanoseconds();BOOL valid=check();uint64_t finished=CurrentMonotonicTimestampNanoseconds();
      pthread_mutex_lock(&monitor->mutex);monitor->snapshot=(ZFGuardSnapshot){YES,valid,started,finished};pthread_mutex_unlock(&monitor->mutex);
      usleep(1000);
    } }
  });
}

// 发送线程只读快照，不能因正在进行的慢查询阻塞；过期/未知状态一律拒绝。
static ZFGuardSnapshot ZFReadGuard(ZFGuardMonitor *monitor) {
  pthread_mutex_lock(&monitor->mutex);ZFGuardSnapshot snapshot=monitor->snapshot;pthread_mutex_unlock(&monitor->mutex);return snapshot;
}
static BOOL ZFGuardIsFresh(ZFGuardSnapshot snapshot,uint64_t now) {
  return snapshot.initialized && snapshot.valid && snapshot.started>0 && snapshot.finished>=snapshot.started &&
    now>=snapshot.finished && now-snapshot.started<=10000000;
}

// 结束后等待只读线程退出再释放对象，避免异步回调使用已失效的上下文。
static BOOL ZFStopGuardMonitor(ZFGuardMonitor *monitor) {
  pthread_mutex_lock(&monitor->mutex);monitor->stopped=YES;pthread_mutex_unlock(&monitor->mutex);
  return dispatch_group_wait(monitor->group,dispatch_time(DISPATCH_TIME_NOW,500*NSEC_PER_MSEC))==0;
}

typedef struct {
  uint64_t deadline,postStart,postEnd,stamp,guardStart,guardFinished,expectedGap,actualGap;
  CGEventType type;BOOL hid,combined;
} ZFReplayPostFact;

// 同窗一次性副本回放：全部解码/绑定核验后才post；只改时间戳，不改来源标识或flags。
static NSDictionary *ZFRunReplay(NSDictionary *record,NSString *path,NSString *mode,BOOL normalized) {
  NSString *error=nil;NSArray<ZFGestureFrame *> *frames=ZFDecodeArchive(record,record[@"binding"],&error);
  if(!frames || ![record[@"origin"] isEqual:(normalized ? @"normalized-public-attributes" : @"live-target-tap")]) return ZFNoInputFailure(@"gesture-replay",error ?: @"not_a_live_target_recording");
  if(![mode isEqual:@"foreground"] && ![mode isEqual:@"background"]) return ZFNoInputFailure(@"gesture-replay",@"mode_must_be_explicit");
  if(!ZFSessionNow())return ZFNoInputFailure(@"gesture-replay",@"session_locked_or_unavailable");
  NSDictionary *binding=record[@"binding"],*target=ZFFullBinding(binding);
  if(!target || !ZFQuickBindingValid(binding)) return ZFNoInputFailure(@"gesture-replay",@"current_binding_changed");
  BOOL foreground=[mode isEqual:@"foreground"];int pid=[binding[@"pid"] intValue];
  NSDictionary *before=Sample(@"before_replay");
  if (([before[@"frontmost_pid"] intValue]==pid)!=foreground ||
      (foreground && ![target[@"ax_sources"] containsObject:@"focused_window"])) return ZFNoInputFailure(@"gesture-replay",@"foreground_condition_not_met; no activation attempted");
  if([before[@"left_button_hid_system_state_read_only"] boolValue] || [before[@"left_button_combined_session_state_read_only"] boolValue]) return ZFNoInputFailure(@"gesture-replay",@"neutral_reference_requires_released_physical_button");
  uint64_t clock=CurrentMonotonicTimestampNanoseconds();
  if(!clock || clock>UINT64_MAX-8050000000ULL)return ZFNoInputFailure(@"gesture-replay",@"monotonic_clock_unavailable");
  CGEventRef safety=ZFSafetyReleaseAtLastPoint(frames.lastObject.event,frames.firstObject.event);
  ZFReplayPostFact *facts=calloc(frames.count,sizeof(ZFReplayPostFact));
  if(!safety || !facts){if(safety)CFRelease(safety);free(facts);return ZFNoInputFailure(@"gesture-replay",@"prebuild_or_allocation_failed");}
  ZFGuardMonitor *monitor=[ZFGuardMonitor new];
  if(!monitor){CFRelease(safety);free(facts);return ZFNoInputFailure(@"gesture-replay",@"guard_monitor_unavailable");}
  ZFStartGuardMonitor(monitor,^BOOL {
    return ZFQuickBindingValid(binding) && ((NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier==pid)==foreground);
  });
  // 冷启动和快照预热均在首个输入前；不把RPC完成时间当成其采集开始时间。
  uint64_t warmStart=CurrentMonotonicTimestampNanoseconds();
  while(CurrentMonotonicTimestampNanoseconds()-warmStart<100000000)usleep(1000);
  if(!ZFGuardIsFresh(ZFReadGuard(monitor),CurrentMonotonicTimestampNanoseconds())) {
    ZFStopGuardMonitor(monitor);CFRelease(safety);free(facts);return ZFNoInputFailure(@"gesture-replay",@"guard_snapshot_not_ready_or_stale");
  }
  NSString *profile=normalized ? @"normalized_public_attrs_async_guard_v2" : @"async_guard_timing_v2";
  NSString *attempt=[path stringByAppendingFormat:@".%@.%@.attempt.json",mode,profile];
  if(!ZFWriteNewJSON(attempt,@{@"mode":mode,@"profile":profile,@"binding":binding,@"started_ns":@(CurrentMonotonicTimestampNanoseconds())})) {
    ZFStopGuardMonitor(monitor);CFRelease(safety);free(facts);return ZFNoInputFailure(@"gesture-replay",@"attempt_exists_or_cannot_be_reserved; no automatic retry");
  }
  uint64_t originalStart=CGEventGetTimestamp(frames.firstObject.event),start=CurrentMonotonicTimestampNanoseconds()+50000000;
  uint64_t previous=0,previousOffset=0,previousPost=0;NSUInteger count=0;
  BOOL held=NO,neutral=YES,timing=YES;
  CGEventSetWindowLocationFunction setLocal=ResolveWindowLocationSetter();
  CGEventGetWindowLocationFunction getLocal=ResolveWindowLocationGetter();
  for(NSUInteger i=0;i<frames.count;i++) {
    ZFGestureFrame *frame=frames[i];uint64_t offset=CGEventGetTimestamp(frame.event)-originalStart,deadline=start+offset;
    while(YES) {
      uint64_t now=CurrentMonotonicTimestampNanoseconds();
      if(!now){error=@"monotonic_clock_unavailable";timing=NO;break;}
      if(now>=deadline)break;
      uint64_t remaining=deadline-now;if(remaining>2000000)usleep(1000);else if(remaining>100000)usleep(50);
    }
    if(error)break;
    uint64_t now=CurrentMonotonicTimestampNanoseconds();ZFGuardSnapshot guard=ZFReadGuard(monitor);
    if(!ZFGuardIsFresh(guard,now)){error=@"guard_snapshot_invalid_or_older_than_10ms";timing=NO;break;}
    if(now-deadline>10000000){error=@"deadline_missed_more_than_10ms";timing=NO;break;}
    if(now<=previous)now=previous+1;CGEventSetTimestamp(frame.event,now);previous=now;
    ZFReplayPostFact *fact=&facts[count];fact->deadline=deadline;fact->stamp=now;
    fact->guardStart=guard.started;fact->guardFinished=guard.finished;
    fact->postStart=CurrentMonotonicTimestampNanoseconds();CGEventPostToPid(pid,frame.event);fact->postEnd=CurrentMonotonicTimestampNanoseconds();
    CGEventSetLocation(safety,CGEventGetLocation(frame.event));setLocal(safety,getLocal(frame.event));
    fact->expectedGap=i ? offset-previousOffset : 0;fact->actualGap=i ? fact->postStart-previousPost : 0;
    if(i && fabs((double)fact->actualGap-(double)fact->expectedGap)>fmax(2000000.0,(double)fact->expectedGap/2.0))timing=NO;
    previousOffset=offset;previousPost=fact->postStart;fact->type=CGEventGetType(frame.event);
    if(fact->type==kCGEventLeftMouseDown)held=YES;if(fact->type==kCGEventLeftMouseUp)held=NO;
    fact->hid=CGEventSourceButtonState(kCGEventSourceStateHIDSystemState,0);
    fact->combined=CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,0);
    neutral &= !fact->hid && !fact->combined;count++;
    if(!neutral){error=@"shared_buttons_changed_during_neutral_reference";break;}
  }
  BOOL guardStopped=ZFStopGuardMonitor(monitor);
  if(!guardStopped)error=error ?: @"guard_monitor_stop_timeout";
  BOOL safetyRelease=NO;
  if(held && guardStopped && ZFQuickBindingValid(binding)) {
    uint64_t now=CurrentMonotonicTimestampNanoseconds();if(now<=previous)now=previous+1;
    CGEventSetTimestamp(safety,now);CGEventPostToPid(pid,safety);safetyRelease=YES;
  }
  CFRelease(safety);NSMutableArray *posts=[NSMutableArray arrayWithCapacity:count];
  for(NSUInteger i=0;i<count;i++) {
    ZFReplayPostFact fact=facts[i];
    [posts addObject:@{@"index":@(i),@"type":@(fact.type),@"scheduled_ns":@(fact.deadline),@"post_start_ns":@(fact.postStart),@"post_end_ns":@(fact.postEnd),
      @"lateness_ns":@(fact.stamp-fact.deadline),@"timestamp_ns":@(fact.stamp),@"guard_sample_started_ns":@(fact.guardStart),
      @"guard_sample_finished_ns":@(fact.guardFinished),@"guard_age_ns":@(fact.stamp-fact.guardStart),
      @"recorded_gap_ns":@(fact.expectedGap),@"actual_post_gap_ns":@(fact.actualGap),
      @"buttons_after_post":@{@"left_button_hid_system_state_read_only":@(fact.hid),@"left_button_combined_session_state_read_only":@(fact.combined)}}];
  }
  free(facts);if(!ZFFullBinding(binding))error=error ?: @"binding_changed_after_replay";
  return @{@"mode":@"gesture-replay",@"phase":mode,@"replay_profile":profile,@"binding":binding,@"posts":posts,@"post_count":@(count),
    @"error":error ?: (id)[NSNull null],@"timing_qualified":@(timing),@"neutral_buttons_observed":@(neutral),@"guard_age_limit_ns":@10000000,
    @"safety_release_posted":@(safetyRelease),@"input_post_called":@(count>0),@"global_post_called":@NO,
    @"release_state":!held ? @"normal_up_or_no_down" : safetyRelease ? @"safety_up_posted_not_processing_proof" : @"target_unavailable_input_state_unknown",
    @"before":before,@"after":Sample(@"after_replay"),@"attempt_file":attempt,@"business_verified":@NO,
    @"result":@"post facts only; verify actual list movement and foreground/cursor independently"};
}

#ifndef ZF_GESTURE_PROBE_TEST
// 研究CLI：capture只监听；inspect只解码；replay按文件/阶段/明示调度版本只执行一次。
int main(int argc,const char *argv[]) { @autoreleasepool {
  if(argc==11 && !strcmp(argv[1],"capture") && !strcmp(argv[2],"currentWeChat")) {
    int values[7];for(int i=0;i<7;i++)if(!ParseInt(argv[i+3],&values[i])) {
      WriteJSON(ZFNoInputFailure(@"gesture-capture",@"invalid_integer_argument; no tap or input"));return 2;
    }
    NSDictionary *binding=@{@"pid":@(values[0]),@"window_id":@(values[1]),@"x":@(values[2]),@"y":@(values[3]),
      @"width":@(values[4]),@"height":@(values[5]),@"owner_connection_id":@(values[6])};
    NSDictionary *result=ZFRunCapture(binding,@(argv[10]));WriteJSON(result);return [result[@"complete"] boolValue] ? 0 : 1;
  }
  if(argc==3 && !strcmp(argv[1],"inspect")) {
    NSDictionary *record=ZFReadRecording(@(argv[2]));NSString *error=nil;
    NSArray *frames=ZFDecodeArchive(record,record[@"binding"],&error);
    WriteJSON(@{@"mode":@"gesture-inspect",@"valid":@(frames!=nil),@"frame_count":@(frames.count),@"error":error ?: (id)[NSNull null],@"input_post_called":@NO});return frames ? 0 : 1;
  }
  // 归一化候选必须显式给出当前窗口绑定；原录制只作数据参考，不允许旧窗口直接改绑回放。
  if(argc==12 && !strcmp(argv[1],"normalized") && !strcmp(argv[2],"currentWeChat")) {
    int values[7];for(int i=0;i<7;i++)if(!ParseInt(argv[i+4],&values[i])) {
      WriteJSON(ZFNoInputFailure(@"normalized-gesture",@"invalid_integer_argument"));return 2;
    }
    NSDictionary *source=ZFReadRecording(@(argv[3]));
    if(![source[@"origin"] isEqual:@"live-target-tap"]) {WriteJSON(ZFNoInputFailure(@"normalized-gesture",@"source_recording_not_live"));return 1;}
    NSDictionary *binding=@{@"pid":@(values[0]),@"window_id":@(values[1]),@"x":@(values[2]),@"y":@(values[3]),
      @"width":@(values[4]),@"height":@(values[5]),@"owner_connection_id":@(values[6])};
    NSString *error=nil;NSDictionary *record=ZFNormalizeRecording(source,binding,&error);
    if(!record){WriteJSON(ZFNoInputFailure(@"normalized-gesture",error));return 1;}
    NSMutableDictionary *result=[ZFRunReplay(record,@(argv[3]),@(argv[11]),YES) mutableCopy];
    result[@"source_recording_binding"]=source[@"binding"];result[@"original_bytes_replayed"]=@NO;
    WriteJSON(result);return result[@"error"]==[NSNull null] ? 0 : 1;
  }
  if(argc==5 && !strcmp(argv[1],"replay") && !strcmp(argv[2],"currentWeChat")) {
    NSDictionary *record=ZFReadRecording(@(argv[3]));NSDictionary *result=ZFRunReplay(record,@(argv[3]),@(argv[4]),NO);WriteJSON(result);
    return result[@"error"]==[NSNull null] ? 0 : 1;
  }
  WriteJSON(ZFNoInputFailure(@"gesture-probe-usage",@"capture currentWeChat pid window x y width height owner output.json | inspect recording.json | replay currentWeChat recording.json foreground/background | normalized currentWeChat recording.json pid window x y width height owner foreground/background"));return 2;
} }
#endif
