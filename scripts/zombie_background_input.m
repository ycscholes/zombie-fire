#ifdef ZF_ENABLE_OCR
#import <Vision/Vision.h>
#endif
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <math.h>
#include <limits.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static NSDictionary *lastBoundFailure = nil;

static NSString *const kProtocol = @"zombie-background-input/v1";
static NSString *const kResource = @"zombie_background_input";
static NSString *const kGameTitle = @"向僵尸开炮";
typedef void (*CGEventSetWindowLocationFunction)(const void *event, CGPoint location);
typedef CGPoint (*CGEventGetWindowLocationFunction)(CGEventRef event);

// 精确解析已实测的窗口局部坐标 SPI；符号缺失时所有输入操作均拒绝。
static CGEventSetWindowLocationFunction ResolveWindowLocationSetter(void) {
  void *symbol = dlsym(RTLD_DEFAULT, "CGEventSetWindowLocation");
  if (symbol == NULL) return NULL;
  CGEventSetWindowLocationFunction function = NULL;
  memcpy(&function, &symbol, sizeof(function));
  return function;
}

// 精确解析 CoreGraphics 窗口坐标 getter；离线往返验证失败时不向观察器提供函数指针。
static CGEventGetWindowLocationFunction ResolveWindowLocationGetter(void) {
  void *symbol = dlsym(RTLD_DEFAULT, "CGEventGetWindowLocation");
  if (symbol == NULL) return NULL;
  CGEventGetWindowLocationFunction function = NULL;
  memcpy(&function, &symbol, sizeof(function));
  return function;
}

// 统一输出 JSON 并清理 Foundation 序列化错误。
static void WriteJSON(NSDictionary *payload) {
  NSError *error = nil;
  NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:NSJSONWritingFragmentsAllowed error:&error];
  if (data == nil) {
    fprintf(stderr, "JSON serialization failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
    exit(3);
  }
  fwrite(data.bytes, 1, data.length, stdout);
  fputc('\n', stdout);
}

// 统一结构化拒绝结果，Python 包装器会保留其具体原因。
static NSDictionary *Failure(NSString *mode, NSString *error) {
  if (lastBoundFailure) {
    NSData *data=[NSJSONSerialization dataWithJSONObject:lastBoundFailure options:0 error:nil];
    NSString *details=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return @{ @"mode":mode ?: @"unknown", @"error":[NSString stringWithFormat:@"%@；%@",error,details], @"validation_details":lastBoundFailure };
  }
  return @{ @"mode": mode ?: @"unknown", @"error": error ?: @"native helper failed" };
}

// 只在当前进程新建的 raw CGEvent 上验证 getter ABI、窗口坐标读回和 global 坐标不变。
static NSDictionary *ValidateWindowLocationGetter(CGEventGetWindowLocationFunction *validatedGetter) {
  if (validatedGetter != NULL) *validatedGetter = NULL;
  CGEventGetWindowLocationFunction getter = ResolveWindowLocationGetter();
  CGEventSetWindowLocationFunction setter = ResolveWindowLocationSetter();
  BOOL symbolResolved = getter != NULL;
  NSString *status = getter == NULL ? @"symbol_missing" :
    (setter == NULL ? @"setter_missing" : @"not_run");
  NSMutableArray *cases = [NSMutableArray arrayWithCapacity:2];
  BOOL passed = NO;

  if (getter != NULL && setter != NULL) {
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    if (source == NULL) {
      status = @"source_creation_failed";
    } else {
      const CGPoint globalFixture = CGPointMake(432, 333);
      const CGPoint windowFixtures[] = {
        CGPointMake(-12.5, 34.25), CGPointMake(56.75, -78.5)
      };
      BOOL fixturesPassed = YES;
      status = @"event_creation_failed";
      for (NSUInteger index = 0; index < sizeof(windowFixtures) / sizeof(windowFixtures[0]); index++) {
        CGEventRef event = CGEventCreateMouseEvent(source, kCGEventMouseMoved,
          globalFixture, kCGMouseButtonLeft);
        if (event == NULL) {
          fixturesPassed = NO;
          break;
        }
        CGPoint globalBefore = CGEventGetLocation(event);
        setter((const void *)event, windowFixtures[index]);
        CGPoint windowReadback = getter(event);
        CGPoint globalAfter = CGEventGetLocation(event);
        BOOL finite = isfinite(windowReadback.x) && isfinite(windowReadback.y);
        BOOL readbackMatches = finite && windowReadback.x == windowFixtures[index].x &&
          windowReadback.y == windowFixtures[index].y;
        BOOL globalUnchanged = globalBefore.x == globalAfter.x && globalBefore.y == globalAfter.y;
        [cases addObject:@{
          @"global_location_before": @{ @"x": @(globalBefore.x), @"y": @(globalBefore.y) },
          @"window_location_expected": @{ @"x": @(windowFixtures[index].x), @"y": @(windowFixtures[index].y) },
          @"window_location_readback": finite ?
            (id)@{ @"x": @(windowReadback.x), @"y": @(windowReadback.y) } : [NSNull null],
          @"window_location_finite": @(finite),
          @"readback_matches": @(readbackMatches),
          @"global_location_after": @{ @"x": @(globalAfter.x), @"y": @(globalAfter.y) },
          @"global_location_unchanged": @(globalUnchanged)
        }];
        fixturesPassed = fixturesPassed && readbackMatches && globalUnchanged;
        CFRelease(event);
      }
      CFRelease(source);
      passed = fixturesPassed && cases.count == 2;
      status = passed ? @"validated" : (cases.count == 2 ? @"validation_failed" : @"event_creation_failed");
      if (passed && validatedGetter != NULL) *validatedGetter = getter;
    }
  }
  return @{
    @"source": @"CGEventGetWindowLocation",
    @"symbol_resolved": @(symbolResolved),
    @"setter_symbol_resolved": @(setter != NULL),
    @"validated": @(passed),
    @"status": status,
    @"cases": cases
  };
}

// 只读采集 CoreGraphics 报告的物理 HID 与合并会话左键状态，不请求权限也不参与判断。
static NSDictionary *ReadLeftButtonStatesReadOnly(void) {
  return @{
    @"left_button_hid_system_state_read_only": @(
      CGEventSourceButtonState(kCGEventSourceStateHIDSystemState, kCGMouseButtonLeft)),
    @"left_button_combined_session_state_read_only": @(
      CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft))
  };
}

// 读取前台 PID 和真实鼠标位置，仅用于日志，不改变二者。
static NSDictionary *Sample(NSString *phase) {
  NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
  CGEventRef event = CGEventCreate(NULL);
  CGPoint cursor = event == NULL ? CGPointZero : CGEventGetLocation(event);
  if (event != NULL) CFRelease(event);
  NSMutableDictionary *sample = [@{
    @"phase": phase ?: @"sample",
    @"frontmost_pid": @(front == nil ? 0 : front.processIdentifier),
    @"frontmost_bundle": front.bundleIdentifier ?: @"",
    @"cursor": @{ @"x": @(cursor.x), @"y": @(cursor.y) }
  } mutableCopy];
  [sample addEntriesFromDictionary:ReadLeftButtonStatesReadOnly()];
  return sample;
}

// 比较 AX 矩形和 CoreGraphics 矩形，兼容半点以内的坐标表示差异。
static BOOL Near(CGFloat first, CGFloat second) { return fabs(first - second) < 0.5; }

// 读取 AX 属性并将底层错误码留给严格选择逻辑。
static id CopyAXValue(AXUIElementRef element, CFStringRef attribute, AXError *error) {
  CFTypeRef value = NULL;
  AXError result = AXUIElementCopyAttributeValue(element, attribute, &value);
  if (error != NULL) *error = result;
  if (result != kAXErrorSuccess || value == NULL) {
    if (value != NULL) CFRelease(value);
    return nil;
  }
  return CFBridgingRelease(value);
}

// 读取一个 AX 窗口标题、位置、大小与明确的最小化状态。
static NSDictionary *DescribeAXWindow(AXUIElementRef window) {
  AXUIElementSetMessagingTimeout(window, 0.75f);
  AXError titleError = kAXErrorSuccess, positionError = kAXErrorSuccess;
  AXError sizeError = kAXErrorSuccess, minimizedError = kAXErrorSuccess;
  id titleValue = CopyAXValue(window, kAXTitleAttribute, &titleError);
  id positionValue = CopyAXValue(window, kAXPositionAttribute, &positionError);
  id sizeValue = CopyAXValue(window, kAXSizeAttribute, &sizeError);
  id minimizedValue = CopyAXValue(window, kAXMinimizedAttribute, &minimizedError);
  CGPoint position = CGPointZero;
  CGSize size = CGSizeZero;
  BOOL validPosition = positionValue != nil && CFGetTypeID((__bridge CFTypeRef)positionValue) == AXValueGetTypeID() &&
    AXValueGetValue((__bridge AXValueRef)positionValue, kAXValueCGPointType, &position);
  BOOL validSize = sizeValue != nil && CFGetTypeID((__bridge CFTypeRef)sizeValue) == AXValueGetTypeID() &&
    AXValueGetValue((__bridge AXValueRef)sizeValue, kAXValueCGSizeType, &size);
  BOOL minimizedKnown = [minimizedValue isKindOfClass:[NSNumber class]];
  return @{
    @"title": [titleValue isKindOfClass:[NSString class]] ? titleValue : @"",
    @"title_error": @(titleError), @"position_error": @(positionError),
    @"size_error": @(sizeError), @"minimized_error": @(minimizedError),
    @"geometry_valid": @(validPosition && validSize),
    @"x": @(position.x), @"y": @(position.y),
    @"width": @(size.width), @"height": @(size.height),
    @"minimized_known": @(minimizedKnown),
    @"minimized": minimizedKnown ? @([minimizedValue boolValue]) : [NSNull null]
  };
}

// 将 AXWindows 与 focused/main 窗口去重，避免一个窗口被重复当作多个目标。
static void AddUniqueWindow(NSMutableArray *windows, NSMutableArray *sources, id candidate, NSString *source) {
  if (candidate == nil || CFGetTypeID((__bridge CFTypeRef)candidate) != AXUIElementGetTypeID()) return;
  for (NSUInteger index = 0; index < windows.count; index++) {
    if (!CFEqual((__bridge CFTypeRef)windows[index], (__bridge CFTypeRef)candidate)) continue;
    if (![sources[index] containsObject:source]) [sources[index] addObject:source];
    return;
  }
  [windows addObject:candidate];
  [sources addObject:[NSMutableArray arrayWithObject:source]];
}

static NSDictionary *ResolveWindowOwner(int windowID);

// 只读枚举 WeChat/WeApp 的游戏窗，并以 PID+矩形唯一映射 CGWindow ID。
static NSArray<NSDictionary *> *DiscoverGameWindows(void) {
  CFArrayRef rawInfo = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
  NSArray *windowInfo = rawInfo == NULL ? @[] : CFBridgingRelease(rawInfo);
  NSMutableArray *matches = [NSMutableArray array];
  for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
    NSString *bundle = app.bundleIdentifier ?: @"";
    NSString *name = app.localizedName ?: @"";
    BOOL wechat = [name isEqualToString:@"微信"] || [name isEqualToString:@"WeChat"] ||
      [name isEqualToString:@"Weixin"] || [bundle containsString:@"com.tencent.xin"] ||
      [bundle containsString:@"com.tencent.wechat"] || [bundle containsString:@"com.tencent.flue"];
    if (!wechat || app.processIdentifier <= 0) continue;

    AXUIElementRef application = AXUIElementCreateApplication(app.processIdentifier);
    if (application == NULL) continue;
    AXUIElementSetMessagingTimeout(application, 0.75f);
    id rawWindows = CopyAXValue(application, kAXWindowsAttribute, NULL);
    NSArray *axWindows = [rawWindows isKindOfClass:[NSArray class]] ? rawWindows : @[];
    NSMutableArray *elements = [NSMutableArray array], *sources = [NSMutableArray array];
    for (id candidate in axWindows) AddUniqueWindow(elements, sources, candidate, @"ax_windows");
    id focused = CopyAXValue(application, kAXFocusedWindowAttribute, NULL);
    id main = CopyAXValue(application, kAXMainWindowAttribute, NULL);
    AddUniqueWindow(elements, sources, focused, @"focused_window");
    AddUniqueWindow(elements, sources, main, @"main_window");

    NSMutableSet<NSNumber *> *seenWindowIDs = [NSMutableSet set];
    for (NSUInteger index = 0; index < elements.count; index++) {
      NSDictionary *ax = DescribeAXWindow((__bridge AXUIElementRef)elements[index]);
      if (![ax[@"title"] containsString:kGameTitle] || ![ax[@"geometry_valid"] boolValue]) continue;
      CGFloat x = [ax[@"x"] doubleValue], y = [ax[@"y"] doubleValue];
      CGFloat width = [ax[@"width"] doubleValue], height = [ax[@"height"] doubleValue];
      NSMutableArray *cgMatches = [NSMutableArray array];
      BOOL onscreen = NO;
      for (NSDictionary *info in windowInfo) {
        if ([info[(id)kCGWindowOwnerPID] intValue] != app.processIdentifier ||
            [info[(id)kCGWindowLayer] intValue] != 0) continue;
        CGRect rect = CGRectZero;
        id bounds = info[(id)kCGWindowBounds];
        if (bounds == nil || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)bounds, &rect)) continue;
        if (!Near(rect.origin.x, x) || !Near(rect.origin.y, y) ||
            !Near(rect.size.width, width) || !Near(rect.size.height, height)) continue;
        [cgMatches addObject:info];
        onscreen = onscreen || [info[(id)kCGWindowIsOnscreen] boolValue];
      }
      NSNumber *windowID = cgMatches.count == 1 ? cgMatches[0][(id)kCGWindowNumber] : @0;
      if (windowID.intValue > 0 && [seenWindowIDs containsObject:windowID]) continue;
      if (windowID.intValue > 0) [seenWindowIDs addObject:windowID];
      [matches addObject:@{
        @"pid": @(app.processIdentifier), @"name": name, @"bundle": bundle,
        @"title": ax[@"title"], @"x": @(x), @"y": @(y), @"width": @(width), @"height": @(height),
        @"owner_connection_id": windowID.intValue > 0 ? (ResolveWindowOwner(windowID.intValue)[@"owner_connection_id"] ?: @0) : @0,
        @"window_id": windowID, @"cg_matches": @(cgMatches.count), @"onscreen": @(onscreen),
        @"minimized_known": ax[@"minimized_known"], @"minimized": ax[@"minimized"],
        @"minimized_error": ax[@"minimized_error"], @"ax_sources": sources[index]
      }];
    }
    CFRelease(application);
  }
  return matches;
}

// 输出只读窗口清单和观测快照。
static NSDictionary *Inspect(void) {
  NSDictionary *sample = Sample(@"inspect");
  return @{
    @"mode": @"inspect",
    @"frontmost": @{ @"pid": sample[@"frontmost_pid"], @"bundle": sample[@"frontmost_bundle"] },
    @"cursor": sample[@"cursor"], @"windows": DiscoverGameWindows()
  };
}

// 严格核对当前唯一游戏窗与 Python 会话绑定的窗口身份和几何。
static NSDictionary *ValidateTarget(int pid, int windowID, int x, int y, int width, int height) {
  NSArray *windows = DiscoverGameWindows();
  if (windows.count != 1) return nil;
  NSDictionary *target = windows[0];
  if ([target[@"pid"] intValue] != pid || [target[@"window_id"] intValue] != windowID ||
      [target[@"cg_matches"] intValue] != 1 || ![target[@"minimized_known"] boolValue] ||
      [target[@"minimized"] boolValue] || ![target[@"title"] containsString:kGameTitle] ||
      !Near([target[@"x"] doubleValue], x) || !Near([target[@"y"] doubleValue], y) ||
      !Near([target[@"width"] doubleValue], width) || !Near([target[@"height"] doubleValue], height)) return nil;
  return target;
}

typedef int (*SLSMainConnectionIDFunction)(void);
typedef CGError (*SLSGetWindowOwnerFunction)(int connectionID, uint32_t windowID, int *ownerConnectionID);
typedef CGError (*SLSConnectionGetPIDFunction)(int connectionID, pid_t *pid);

// 只解析公开一手参考中明确声明的 SkyLight 只读窗口 owner 查询符号。
static NSDictionary *ResolveWindowOwner(int windowID) {
  void *skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL);
  if (skyLight == NULL) return @{ @"error": @"无法加载 SkyLight 私有框架", @"post_called": @NO };
  void *mainSymbol = dlsym(skyLight, "SLSMainConnectionID");
  void *ownerSymbol = dlsym(skyLight, "SLSGetWindowOwner");
  void *pidSymbol = dlsym(skyLight, "SLSConnectionGetPID");
  if (mainSymbol == NULL || ownerSymbol == NULL || pidSymbol == NULL)
    return @{ @"error": @"SkyLight 缺少 owner 查询符号", @"post_called": @NO };
  SLSMainConnectionIDFunction mainConnectionFunction = NULL;
  SLSGetWindowOwnerFunction windowOwnerFunction = NULL;
  SLSConnectionGetPIDFunction connectionPIDFunction = NULL;
  memcpy(&mainConnectionFunction, &mainSymbol, sizeof(mainConnectionFunction));
  memcpy(&windowOwnerFunction, &ownerSymbol, sizeof(windowOwnerFunction));
  memcpy(&connectionPIDFunction, &pidSymbol, sizeof(connectionPIDFunction));

  int mainConnectionID = mainConnectionFunction();
  int ownerConnectionID = 0;
  pid_t ownerPID = -1;
  CGError ownerError = mainConnectionID > 0
    ? windowOwnerFunction(mainConnectionID, (uint32_t)windowID, &ownerConnectionID) : kCGErrorFailure;
  CGError pidError = ownerError == kCGErrorSuccess && ownerConnectionID > 0
    ? connectionPIDFunction(ownerConnectionID, &ownerPID) : kCGErrorFailure;
  return @{
    @"main_connection_id": @(mainConnectionID),
    @"owner_connection_id": @(ownerConnectionID),
    @"owner_pid": @(ownerPID),
    @"window_owner_error": @(ownerError),
    @"connection_pid_error": @(pidError),
    @"owner_lookup_succeeded": @(mainConnectionID > 0 && ownerError == kCGErrorSuccess &&
      ownerConnectionID > 0 && pidError == kCGErrorSuccess)
  };
}

// 纯快照匹配：窗口ID及几何必须一致；CG隐藏标题时不把权限缺口当作身份变化。
static NSDictionary *SelectBoundCGRecord(NSArray *rows,int pid,int windowID,int x,int y,int width,int height) {
  NSDictionary *found = nil;
  int titled = 0;
  for (NSDictionary *row in rows) {
    if ([row[(id)kCGWindowOwnerPID] intValue] != pid || [row[(id)kCGWindowLayer] intValue] != 0) continue;
    if ([row[(id)kCGWindowName] containsString:kGameTitle]) titled++;
    if ([row[(id)kCGWindowNumber] intValue] == windowID) { if (found) return nil; found = row; }
  }
  CGRect rect;
  NSString *name=found[(id)kCGWindowName];
  BOOL titleConflict=[name isKindOfClass:NSString.class] && name.length > 0 && ![name containsString:kGameTitle];
  if (!found || titled > 1 || titleConflict || !found[(id)kCGWindowBounds] ||
      !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)found[(id)kCGWindowBounds], &rect) ||
      !Near(rect.origin.x,x) || !Near(rect.origin.y,y) || !Near(rect.size.width,width) || !Near(rect.size.height,height)) return nil;
  return found;
}

// 跨桌面会话仅校验已绑定窗口，不从离屏AX清单重新选择目标；不激活窗口。
static NSDictionary *ValidateBoundTargetOnce(int pid, int windowID, int x, int y, int width, int height, int ownerID) {
  lastBoundFailure=@{ @"stage":@"binding_arguments", @"pid":@(pid), @"window_id":@(windowID), @"bound_owner":@(ownerID) };
  if (pid <= 0 || windowID <= 0 || ownerID <= 0) return nil;
  NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
  NSString *bundle = app.bundleIdentifier ?: @"";
  lastBoundFailure=@{ @"stage":@"process_bundle", @"bundle":bundle };
  if (![bundle containsString:@"com.tencent.xin"] && ![bundle containsString:@"com.tencent.wechat"] && ![bundle containsString:@"com.tencent.flue"]) return nil;
  NSDictionary *owner = ResolveWindowOwner(windowID);
  lastBoundFailure=@{ @"stage":@"owner_connection", @"expected_pid":@(pid), @"expected_owner":@(ownerID), @"observed":owner };
  if (![owner[@"owner_lookup_succeeded"] boolValue] || [owner[@"owner_pid"] intValue] != pid || [owner[@"owner_connection_id"] intValue] != ownerID) return nil;
  CFArrayRef raw = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
  NSArray *rows = raw ? CFBridgingRelease(raw) : @[];
  NSDictionary *found = SelectBoundCGRecord(rows,pid,windowID,x,y,width,height);
  NSMutableArray *observed=[NSMutableArray array];
  for (NSDictionary *row in rows) if ([row[(id)kCGWindowNumber] intValue] == windowID) [observed addObject:row];
  lastBoundFailure=@{ @"stage":@"cg_snapshot", @"window_id":@(windowID), @"expected_pid":@(pid), @"observed":observed,
    @"expected_bounds":@[@(x),@(y),@(width),@(height)] };
  if (!found) return nil;
  NSArray *sources = @[];
  BOOL minimizedKnown = NO;
  // AX能核验时仍拒绝明确最小化；未知状态单列，不冒充已经读到false。
  for (NSDictionary *ax in DiscoverGameWindows()) {
    if ([ax[@"pid"] intValue] == pid && [ax[@"window_id"] intValue] == windowID) {
      if ([ax[@"minimized_known"] boolValue] && [ax[@"minimized"] boolValue]) {
        lastBoundFailure=@{ @"stage":@"minimized", @"window_id":@(windowID) }; return nil;
      }
      minimizedKnown = [ax[@"minimized_known"] boolValue]; sources = ax[@"ax_sources"];
    }
  }
  lastBoundFailure=nil;
  return @{ @"pid":@(pid), @"window_id":@(windowID), @"owner_connection_id":@(ownerID),
    @"bundle":bundle, @"name":app.localizedName ?: @"WeChat", @"title":kGameTitle, @"cg_title_available":@([found[(id)kCGWindowName] length] > 0),
    @"x":@(x), @"y":@(y), @"width":@(width), @"height":@(height), @"cg_matches":@1,
    @"onscreen":@([found[(id)kCGWindowIsOnscreen] boolValue]), @"ax_sources":sources,
    @"minimized_known":@(minimizedKnown), @"minimized":minimizedKnown ? (id)@NO : [NSNull null],
    @"validation_source":@"bound_cg_owner_geometry" };
}

// 只等待同一绑定窗的平移；owner、标题、尺寸、最小化等异常仍立即停止。
static BOOL BoundSnapshotIsTranslation(NSDictionary *failure) {
  if (![failure[@"stage"] isEqual:@"cg_snapshot"]) return NO;
  NSArray *observed=failure[@"observed"], *expected=failure[@"expected_bounds"];
  if (observed.count != 1 || expected.count != 4) return NO;
  NSDictionary *row=observed[0]; CGRect rect;
  NSString *title=row[(id)kCGWindowName];
  if (title.length > 0 && ![title containsString:kGameTitle]) return NO;
  if ([row[(id)kCGWindowNumber] intValue] != [failure[@"window_id"] intValue] ||
      [row[(id)kCGWindowOwnerPID] intValue] != [failure[@"expected_pid"] intValue] ||
      [row[(id)kCGWindowLayer] intValue] != 0 || !row[(id)kCGWindowBounds] ||
      !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)row[(id)kCGWindowBounds],&rect)) return NO;
  return Near(rect.size.width,[expected[2] doubleValue]) && Near(rect.size.height,[expected[3] doubleValue]) &&
    (!Near(rect.origin.x,[expected[0] doubleValue]) || !Near(rect.origin.y,[expected[1] doubleValue]));
}

// 重采样仅执行只读窗口核验；没有鼠标事件或自动改绑，等待最多1.5秒。
static NSDictionary *WaitForBoundTranslation(NSDictionary *(^read)(void), void (^pause)(void), int attempts) {
  for (int i=0;i<attempts;i++) {
    NSDictionary *target=read();
    if (target || !BoundSnapshotIsTranslation(lastBoundFailure) || i+1==attempts) return target;
    pause();
  }
  return nil;
}

static NSDictionary *ValidateBoundTarget(int pid,int windowID,int x,int y,int width,int height,int ownerID) {
  return WaitForBoundTranslation(^{ return ValidateBoundTargetOnce(pid,windowID,x,y,width,height,ownerID); },
    ^{ usleep(100000); },16);
}

typedef struct {
  __unsafe_unretained NSMutableArray<NSDictionary *> *records;
  pid_t targetPID;
  int targetWindowID;
  BOOL hitRecordLimit;
  BOOL tapDisabled;
  CGEventGetWindowLocationFunction windowLocationGetter;
  BOOL windowLocationGetterValidated;
  NSUInteger hoverRecords;
  NSUInteger skippedHoverRecords;
  NSUInteger skippedGestureRecords;
} TargetInputTapContext;

static BOOL NSEventTypeIsMouseEvent(NSEventType type) {
  switch (type) {
    case NSEventTypeMouseMoved:
    case NSEventTypeLeftMouseDown: case NSEventTypeLeftMouseUp: case NSEventTypeLeftMouseDragged:
    case NSEventTypeRightMouseDown: case NSEventTypeRightMouseUp: case NSEventTypeRightMouseDragged:
    case NSEventTypeOtherMouseDown: case NSEventTypeOtherMouseUp: case NSEventTypeOtherMouseDragged:
      return YES;
    default:
      return NO;
  }
}

// AppKit 仅允许在 mouse-down/up/drag 等指定事件上读取 pressure。
static BOOL NSEventTypeSupportsPressure(NSEventType type) {
  switch (type) {
    case NSEventTypeLeftMouseDown: case NSEventTypeLeftMouseUp: case NSEventTypeLeftMouseDragged:
    case NSEventTypeRightMouseDown: case NSEventTypeRightMouseUp: case NSEventTypeRightMouseDragged:
    case NSEventTypeOtherMouseDown: case NSEventTypeOtherMouseUp: case NSEventTypeOtherMouseDragged:
    case NSEventTypeTabletPoint: case NSEventTypePressure:
      return YES;
    default:
      return NO;
  }
}

// 同时记录 CoreGraphics double pressure 与受支持的 AppKit 鼠标属性。
static NSDictionary *MouseEventTypedMetadata(CGEventRef event, NSEvent *readback) {
  BOOL isMouseEvent = readback != nil && NSEventTypeIsMouseEvent(readback.type);
  BOOL pressureSupported = readback != nil && NSEventTypeSupportsPressure(readback.type);
  BOOL clickCountSupported = isMouseEvent && (
    readback.type == NSEventTypeLeftMouseDown || readback.type == NSEventTypeLeftMouseUp ||
    readback.type == NSEventTypeRightMouseDown || readback.type == NSEventTypeRightMouseUp ||
    readback.type == NSEventTypeOtherMouseDown || readback.type == NSEventTypeOtherMouseUp);
  return @{
    @"cg_pressure": @(CGEventGetDoubleValueField(event, kCGMouseEventPressure)),
    @"nsevent_type": @(readback == nil ? -1 : readback.type),
    @"nsevent_pressure_supported": @(pressureSupported),
    @"nsevent_pressure": pressureSupported ? @(readback.pressure) : [NSNull null],
    @"nsevent_button_number_supported": @(isMouseEvent),
    @"nsevent_button_number": isMouseEvent ? @(readback.buttonNumber) : [NSNull null],
    @"nsevent_click_count_supported": @(clickCountSupported),
    @"nsevent_click_count": clickCountSupported ? @(readback.clickCount) : [NSNull null]
  };
}

static CGEventTimestamp CurrentMonotonicTimestampNanoseconds(void);

// 只读记录 tap 收到的事件字段；callback 原样返回 event，不修改、不抑制或重发。
static CGEventRef ObserveTargetInputCallback(CGEventTapProxy proxy, CGEventType type,
                                             CGEventRef event, void *userInfo) {
  (void)proxy;
  TargetInputTapContext *context = (TargetInputTapContext *)userInfo;
  if (context == NULL) return event;
  if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
    context->tapDisabled = YES;
    return event;
  }
  if (event == NULL) return event;
  // 悬停最多占32条；总额满前为真实松开保留最后一条，避免旧采样截断手势。
  if (type == kCGEventMouseMoved && context->hoverRecords >= 32) {
    context->skippedHoverRecords++;
    return event;
  }
  if (context->records.count >= 127 && type != kCGEventLeftMouseUp) {
    context->hitRecordLimit = YES;
    context->skippedGestureRecords++;
    return event;
  }
  // 这是 tap callback 入口的单调时钟样本，不是实际 post 时间或游戏处理时间。
  const CGEventTimestamp observerCallbackEntryMonotonicNS = CurrentMonotonicTimestampNanoseconds();
  if (context->records.count >= 128) {
    context->hitRecordLimit = YES;
    CFRunLoopStop(CFRunLoopGetCurrent());
    return event;
  }

  @autoreleasepool {
    NSMutableArray *fields = [NSMutableArray arrayWithCapacity:131];
    for (CGEventField field = 0; field <= 130; field++)
      [fields addObject:@(CGEventGetIntegerValueField(event, field))];
    NSEvent *readback = [NSEvent eventWithCGEvent:event];
    CGPoint global = CGEventGetLocation(event);
    CGPoint local = readback == nil ? CGPointMake(-1, -1) : readback.locationInWindow;
    BOOL windowLocationGetterAvailable = context->windowLocationGetterValidated &&
      context->windowLocationGetter != NULL;
    CGPoint cgWindowLocation;
    BOOL cgWindowLocationFinite = NO;
    id cgWindowLocationValue = [NSNull null];
    id cgWindowLocationFiniteValue = [NSNull null];
    if (windowLocationGetterAvailable) {
      cgWindowLocation = context->windowLocationGetter(event);
      cgWindowLocationFinite = isfinite(cgWindowLocation.x) && isfinite(cgWindowLocation.y);
      cgWindowLocationFiniteValue = @(cgWindowLocationFinite);
      if (cgWindowLocationFinite) {
        cgWindowLocationValue = @{ @"x": @(cgWindowLocation.x), @"y": @(cgWindowLocation.y) };
      }
    }
    CGEventTimestamp timestamp = CGEventGetTimestamp(event);
    NSMutableDictionary *record = [@{
      @"sequence": @(context->records.count + 1),
      @"target_pid": @(context->targetPID), @"target_window_id": @(context->targetWindowID),
      @"event_type": @(type), @"event_type_name":
        type == kCGEventMouseMoved ? @"mouse_moved" :
        type == kCGEventLeftMouseDown ? @"left_mouse_down" :
        type == kCGEventLeftMouseDragged ? @"left_mouse_dragged" :
        type == kCGEventLeftMouseUp ? @"left_mouse_up" :
        type == kCGEventScrollWheel ? @"scroll_wheel" : @"unknown_mouse_event",
      @"global_location": @{ @"x": @(global.x), @"y": @(global.y) },
      @"cg_event_window_location_source": @"CGEventGetWindowLocation",
      @"cg_event_window_location_getter_validated": @(windowLocationGetterAvailable),
      @"cg_event_window_location": cgWindowLocationValue,
      @"cg_event_window_location_finite": cgWindowLocationFiniteValue,
      @"nsevent_window_number": @(readback == nil ? -1 : readback.windowNumber),
      @"location_in_window": @{ @"x": @(local.x), @"y": @(local.y) },
      @"observer_callback_entry_monotonic_ns": @(observerCallbackEntryMonotonicNS),
      @"cg_timestamp_raw": @(timestamp),
      @"cg_flags": @(CGEventGetFlags(event)),
      @"nsevent_modifier_flags": readback == nil ? (id)[NSNull null] : @(readback.modifierFlags),
      @"state_sample_monotonic_ns": @(CurrentMonotonicTimestampNanoseconds()),
      @"cg_timestamp_seconds_approx": @((double)timestamp / 1000000000.0),
      @"nsevent_timestamp_seconds": @(readback == nil ? -1 : readback.timestamp),
      @"left_button_hid_system_state_read_only": @(
        CGEventSourceButtonState(kCGEventSourceStateHIDSystemState, kCGMouseButtonLeft)),
      @"left_button_combined_session_state_read_only": @(
        CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft)),
      @"fields_0_to_130": fields
    } mutableCopy];
    [record addEntriesFromDictionary:MouseEventTypedMetadata(event, readback)];
    [context->records addObject:record];
    if (type == kCGEventMouseMoved) context->hoverRecords++;
    if (context->records.count >= 128) {
      context->hitRecordLimit = YES;
      CFRunLoopStop(CFRunLoopGetCurrent());
    }
  }
  return event;
}

// 仅在严格绑定的目标 PID 上被动观察五类鼠标事件，最多运行八秒/记录128条。
static NSDictionary *ObserveTargetInput(int pid, int windowID, int x, int y, int width, int height) {
  NSDictionary *target = ValidateTarget(pid, windowID, x, y, width, height);
  if (target == nil) return Failure(@"observe-target-input", @"游戏窗身份、几何或最小化状态已变化/不唯一");
  CGEventGetWindowLocationFunction windowLocationGetter = NULL;
  NSDictionary *windowLocationValidation = ValidateWindowLocationGetter(&windowLocationGetter);
  BOOL windowLocationGetterValidated = [windowLocationValidation[@"validated"] boolValue];
  const CGEventMask eventMask = CGEventMaskBit(kCGEventMouseMoved) |
    CGEventMaskBit(kCGEventLeftMouseDown) | CGEventMaskBit(kCGEventLeftMouseDragged) |
    CGEventMaskBit(kCGEventLeftMouseUp) | CGEventMaskBit(kCGEventScrollWheel);
  NSMutableArray<NSDictionary *> *records = [NSMutableArray arrayWithCapacity:128];
  TargetInputTapContext context = { records, pid, windowID, NO, NO,
    windowLocationGetter, windowLocationGetterValidated, 0, 0, 0 };
  double startedAt = NSProcessInfo.processInfo.systemUptime;
  CFMachPortRef tap = CGEventTapCreateForPid(pid, kCGTailAppendEventTap,
    kCGEventTapOptionListenOnly, eventMask, ObserveTargetInputCallback, &context);
  if (tap == NULL) {
    return @{ @"mode": @"observe-target-input", @"target": target,
      @"tap_created": @NO, @"listen_only": @YES,
      @"input_post_called": @NO, @"global_post_called": @NO, @"activation_called": @NO,
      @"event_mask": @(eventMask), @"events": @[],
      @"cg_event_window_location_source": @"CGEventGetWindowLocation",
      @"cg_event_window_location_getter_validated": @(windowLocationGetterValidated),
      @"cg_event_window_location_getter_validation": windowLocationValidation,
      @"error": @"CGEventTapCreateForPid 失败；未尝试全局 tap 或其他路由" };
  }
  CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
  if (source == NULL) {
    CFMachPortInvalidate(tap);
    CFRelease(tap);
    return @{ @"mode": @"observe-target-input", @"target": target,
      @"tap_created": @YES, @"listen_only": @YES,
      @"input_post_called": @NO, @"global_post_called": @NO, @"activation_called": @NO,
      @"cg_event_window_location_source": @"CGEventGetWindowLocation",
      @"cg_event_window_location_getter_validated": @(windowLocationGetterValidated),
      @"cg_event_window_location_getter_validation": windowLocationValidation,
      @"error": @"无法创建 tap run-loop source；未启动观察" };
  }
  CFRunLoopRef runLoop = CFRunLoopGetCurrent();
  CFRunLoopAddSource(runLoop, source, kCFRunLoopDefaultMode);
  CGEventTapEnable(tap, true);
  const CGEventTimestamp observerReadyMonotonicNS = CurrentMonotonicTimestampNanoseconds();
  fprintf(stderr, "zombie-observer-ready pid=%d window=%d monotonic_ns=%llu\n",
    pid, windowID, (unsigned long long)observerReadyMonotonicNS);
  fflush(stderr);
  SInt32 runLoopResult = CFRunLoopRunInMode(kCFRunLoopDefaultMode, 8.0, false);
  const CGEventTimestamp observationFinishedMonotonicNS = CurrentMonotonicTimestampNanoseconds();
  CFRunLoopRemoveSource(runLoop, source, kCFRunLoopDefaultMode);
  CFRelease(source);
  CFMachPortInvalidate(tap);
  CFRelease(tap);
  return @{
    @"mode": @"observe-target-input", @"target": target,
    @"tap_created": @YES, @"listen_only": @YES,
    @"cg_event_window_location_source": @"CGEventGetWindowLocation",
    @"cg_event_window_location_getter_validated": @(windowLocationGetterValidated),
    @"cg_event_window_location_getter_validation": windowLocationValidation,
    @"tap_route": @"CGEventTapCreateForPid", @"tap_pid": @(pid),
    @"event_types": @[ @"mouse_moved", @"left_mouse_down", @"left_mouse_dragged", @"left_mouse_up", @"scroll_wheel" ],
    @"event_mask": @(eventMask), @"record_limit": @128,
    @"observer_callback_entry_monotonic_ns_semantics": @"tap callback entry; not actual post time or game processing time",
    @"cg_timestamp_raw_semantics": @"CGEvent embedded timestamp; not actual post time or game processing time",
    @"observer_ready_monotonic_ns": @(observerReadyMonotonicNS),
    @"observer_ready_monotonic_ns_semantics": @"tap source registered and enabled before observation loop; not post time or game processing time",
    @"observation_finished_monotonic_ns": @(observationFinishedMonotonicNS),
    @"observation_finished_monotonic_ns_semantics": @"observation loop returned; not post time or game processing time",
    @"duration_seconds": @(NSProcessInfo.processInfo.systemUptime - startedAt),
    @"run_loop_result": @(runLoopResult), @"record_limit_reached": @(context.hitRecordLimit),
    @"hover_record_limit": @32, @"skipped_hover_records": @(context.skippedHoverRecords),
    @"skipped_nonrelease_records": @(context.skippedGestureRecords),
    @"tap_disabled": @(context.tapDisabled), @"input_post_called": @NO,
    @"global_post_called": @NO, @"activation_called": @NO, @"events": records
  };
}

// 将 windowNumber、PID、窗口字段、screen/global 坐标与局部坐标写进同一鼠标事件。
static BOOL CreateWindowMouseEvent(NSEventType type, int pid, int windowID, int globalX, int globalY,
                                  int boundsX, int boundsY, NSUInteger flags,
                                  CGEventSetWindowLocationFunction setLocation, CGEventRef *outEvent) {
  CGPoint global = CGPointMake(globalX, globalY);
  CGPoint local = CGPointMake(globalX - boundsX, globalY - boundsY);
  NSEvent *nativeEvent = [NSEvent mouseEventWithType:type location:global modifierFlags:flags
    timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:windowID context:nil
    eventNumber:1 clickCount:1 pressure:type == NSEventTypeLeftMouseUp ? 0.0 : 1.0];
  if (nativeEvent == nil || nativeEvent.CGEvent == NULL || nativeEvent.windowNumber != windowID) return NO;
  CGEventRef event = nativeEvent.CGEvent;
  CFRetain(event);
  CGEventSetIntegerValueField(event, kCGEventTargetUnixProcessID, pid);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer, windowID);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, windowID);
  CGEventSetIntegerValueField(event, kCGMouseEventSubtype, 3);
  CGEventSetIntegerValueField(event, kCGMouseEventButtonNumber, 0);
  CGEventSetIntegerValueField(event, kCGMouseEventClickState,
    type == NSEventTypeMouseMoved ? 0 : 1);
  CGEventSetLocation(event, global);
  setLocation((const void *)event, local);
  *outEvent = event;
  return YES;
}

// 同时记录 down/up 的 PID、windowNumber、坐标、flags 和单次 PostToPid 路由。
static NSDictionary *MouseRoute(NSString *name, int pid, int windowID, CGEventRef event) {
  NSEvent *readback = [NSEvent eventWithCGEvent:event];
  CGPoint global = CGEventGetLocation(event);
  CGPoint local = readback == nil ? CGPointMake(-1, -1) : readback.locationInWindow;
  return @{
    @"event": name, @"post_to_pid": @(pid), @"window_id": @(windowID),
    @"nsevent_window_number": @(readback == nil ? -1 : readback.windowNumber),
    @"event_type": @(CGEventGetType(event)),
    @"global_location": @{ @"x": @(global.x), @"y": @(global.y) },
    @"location_in_window": @{ @"x": @(local.x), @"y": @(local.y) },
    @"delta_x": @(CGEventGetIntegerValueField(event, kCGMouseEventDeltaX)),
    @"delta_y": @(CGEventGetIntegerValueField(event, kCGMouseEventDeltaY)),
    @"event_number": @(CGEventGetIntegerValueField(event, kCGMouseEventNumber)),
    @"click_state": @(CGEventGetIntegerValueField(event, kCGMouseEventClickState)),
    @"pressure": @(CGEventGetIntegerValueField(event, kCGMouseEventPressure)),
    @"timestamp_ns": @(CGEventGetTimestamp(event)),
    @"field_58": @(CGEventGetIntegerValueField(event, (CGEventField)58)),
    @"nsevent_timestamp_seconds": @(readback == nil ? -1 : readback.timestamp),
    @"source_state_id": @(CGEventGetIntegerValueField(event, kCGEventSourceStateID)),
    @"field_51": @(CGEventGetIntegerValueField(event, (CGEventField)51)),
    @"field_52": @(CGEventGetIntegerValueField(event, (CGEventField)52)),
    @"field_101": @(CGEventGetIntegerValueField(event, (CGEventField)101)),
    @"field_55": @(CGEventGetIntegerValueField(event, (CGEventField)55)),
    @"field_108": @(CGEventGetIntegerValueField(event, (CGEventField)108)),
    @"window_field_91": @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer)),
    @"window_field_92": @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent)),
    @"subtype": @(CGEventGetIntegerValueField(event, kCGMouseEventSubtype)),
    @"button_number": @(CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber)),
    @"flags": @(CGEventGetFlags(event))
  };
}

// 以 HIDSystemState source 构造原始鼠标事件，但不投递，也不改变物理鼠标。
static CGEventRef CreateRawHIDMouseEvent(CGEventSourceRef source, CGEventType type,
                                         int x, int y, NSUInteger flags) {
  CGEventRef event = CGEventCreateMouseEvent(source, type, CGPointMake(x, y), kCGMouseButtonLeft);
  if (event != NULL) CGEventSetFlags(event, flags);
  return event;
}

// 将单调 mach 时间换算成 CoreGraphics 所用的纳秒时间戳。
static CGEventTimestamp CurrentMonotonicTimestampNanoseconds(void) {
  mach_timebase_info_data_t timebase = { 0, 0 };
  if (mach_timebase_info(&timebase) != KERN_SUCCESS || timebase.denom == 0) return 0;
  long double nanoseconds = (long double)mach_absolute_time() *
    (long double)timebase.numer / (long double)timebase.denom;
  if (nanoseconds <= 0 || nanoseconds > (long double)UINT64_MAX) return 0;
  return (CGEventTimestamp)nanoseconds;
}

// 单进程CLI内各事件共用单调序列，预构造的正常/安全释放也在发送前刷新。
static void RefreshEventTimestamp(CGEventRef event) {
  static CGEventTimestamp previous = 0;
  CGEventTimestamp now = CurrentMonotonicTimestampNanoseconds();
  if (now <= previous) now = previous + 1;
  CGEventSetTimestamp(event, now);
  previous = now;
}

// 只刷新时间戳并沿原有PID路由发送；不改变位置、按钮、flags或物理光标。
static void PostFreshEventToPid(pid_t pid, CGEventRef event) {
  RefreshEventTimestamp(event);
  CGEventPostToPid(pid, event);
}

// 离线验证公开 timestamp setter、字段58和 NSEvent.timestamp 的读回一致性，不查询或触碰窗口。
static NSDictionary *RawTimestampSelfTest(void) {
  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (source == NULL) return Failure(@"raw-timestamp-self-test", @"无法创建离线 HID event source");
  CGEventRef event = CGEventCreateMouseEvent(source, kCGEventMouseMoved,
    CGPointMake(17, 23), kCGMouseButtonLeft);
  if (event == NULL) {
    CFRelease(source);
    return Failure(@"raw-timestamp-self-test", @"无法创建离线 raw mouse event");
  }
  CGEventTimestamp before = CGEventGetTimestamp(event);
  CGEventTimestamp requested = CurrentMonotonicTimestampNanoseconds();
  if (requested > 0) CGEventSetTimestamp(event, requested);
  CGEventTimestamp after = CGEventGetTimestamp(event);
  int64_t field58 = CGEventGetIntegerValueField(event, (CGEventField)58);
  NSEvent *readback = [NSEvent eventWithCGEvent:event];
  double nseventTimestamp = readback == nil ? -1 : readback.timestamp;
  double timestampSeconds = (double)after / 1000000000.0;
  double timestampDelta = nseventTimestamp < 0 ? -1 : nseventTimestamp - timestampSeconds;
  BOOL passed = requested > 0 && after == requested && field58 == (int64_t)requested &&
    readback != nil && nseventTimestamp > 0 && fabs(timestampDelta) < 0.01;
  NSDictionary *result = @{
    @"mode": @"raw-timestamp-self-test", @"offline": @YES, @"passed": @(passed),
    @"window_discovery_called": @NO, @"post_to_pid_called": @NO,
    @"global_post_called": @NO, @"screen_sampling_called": @NO,
    @"timestamp_before_ns": @(before), @"timestamp_requested_ns": @(requested),
    @"timestamp_after_ns": @(after), @"field_58": @(field58),
    @"nsevent_timestamp_seconds": @(nseventTimestamp),
    @"timestamp_seconds_approx": @(timestampSeconds),
    @"nsevent_timestamp_delta_seconds": @(timestampDelta)
  };
  CFRelease(event);
  CFRelease(source);
  return result;
}

// 输出事件全部 0..130 字段，并分列非零项与构造器差异项供离线审计。
static NSDictionary *CompareMouseEventFields(NSString *name, int windowID,
                                             CGEventRef nseventEvent, CGEventRef rawEvent) {
  NSMutableArray *nseventValues = [NSMutableArray arrayWithCapacity:131];
  NSMutableArray *rawValues = [NSMutableArray arrayWithCapacity:131];
  NSMutableArray *nonzeroFields = [NSMutableArray array];
  NSMutableArray *differentFields = [NSMutableArray array];
  for (CGEventField field = 0; field <= 130; field++) {
    int64_t nseventValue = CGEventGetIntegerValueField(nseventEvent, field);
    int64_t rawValue = CGEventGetIntegerValueField(rawEvent, field);
    [nseventValues addObject:@(nseventValue)];
    [rawValues addObject:@(rawValue)];
    if (nseventValue != 0 || rawValue != 0) {
      [nonzeroFields addObject:@{ @"field": @((int)field),
        @"nsevent": @(nseventValue), @"raw_hid": @(rawValue) }];
    }
    if (nseventValue != rawValue) {
      [differentFields addObject:@{ @"field": @((int)field),
        @"nsevent": @(nseventValue), @"raw_hid": @(rawValue) }];
    }
  }
  NSEvent *nseventReadback = [NSEvent eventWithCGEvent:nseventEvent];
  NSEvent *rawReadback = [NSEvent eventWithCGEvent:rawEvent];
  CGPoint nseventGlobal = CGEventGetLocation(nseventEvent);
  CGPoint rawGlobal = CGEventGetLocation(rawEvent);
  CGPoint nseventLocal = nseventReadback == nil ? CGPointMake(-1, -1) : nseventReadback.locationInWindow;
  CGPoint rawLocal = rawReadback == nil ? CGPointMake(-1, -1) : rawReadback.locationInWindow;
  CGEventTimestamp nseventTimestamp = CGEventGetTimestamp(nseventEvent);
  CGEventTimestamp rawTimestamp = CGEventGetTimestamp(rawEvent);
  CGEventFlags nseventFlags = CGEventGetFlags(nseventEvent);
  CGEventFlags rawFlags = CGEventGetFlags(rawEvent);
  NSDictionary *nseventTypedMetadata = MouseEventTypedMetadata(nseventEvent, nseventReadback);
  NSDictionary *rawTypedMetadata = MouseEventTypedMetadata(rawEvent, rawReadback);
  NSMutableArray *differentTypedProperties = [NSMutableArray array];
  for (NSString *property in @[
      @"cg_pressure", @"nsevent_type", @"nsevent_pressure",
      @"nsevent_button_number", @"nsevent_click_count"]) {
    NSNumber *nseventValue = nseventTypedMetadata[property];
    NSNumber *rawValue = rawTypedMetadata[property];
    if (![nseventValue isEqual:rawValue]) {
      [differentTypedProperties addObject:@{
        @"property": property, @"nsevent": nseventValue, @"raw_hid": rawValue
      }];
    }
  }
  const double nanosecondsPerSecond = 1000000000.0;
  NSMutableDictionary *nseventDiagnostics = [@{
    @"event_type": @(CGEventGetType(nseventEvent)),
    @"window_number": @(nseventReadback == nil ? -1 : nseventReadback.windowNumber),
    @"global_location": @{ @"x": @(nseventGlobal.x), @"y": @(nseventGlobal.y) },
    @"location_in_window": @{ @"x": @(nseventLocal.x), @"y": @(nseventLocal.y) },
    @"cg_timestamp_raw": @(nseventTimestamp),
    @"cg_timestamp_seconds_approx": @((double)nseventTimestamp / nanosecondsPerSecond),
    @"nsevent_timestamp_seconds": @(nseventReadback == nil ? -1 : nseventReadback.timestamp),
    @"timestamp_delta_seconds_approx": @(nseventReadback == nil ? 0 : nseventReadback.timestamp - ((double)nseventTimestamp / nanosecondsPerSecond)),
    @"source_state_id": @(CGEventGetIntegerValueField(nseventEvent, kCGEventSourceStateID)),
    @"flags": @(nseventFlags),
    @"non_coalesced_flag_mask": @(kCGEventFlagMaskNonCoalesced),
    @"non_coalesced": @((nseventFlags & kCGEventFlagMaskNonCoalesced) != 0),
    @"fields_0_to_130": nseventValues
  } mutableCopy];
  [nseventDiagnostics addEntriesFromDictionary:nseventTypedMetadata];
  NSMutableDictionary *rawDiagnostics = [@{
    @"event_type": @(CGEventGetType(rawEvent)),
    @"window_number": @(rawReadback == nil ? -1 : rawReadback.windowNumber),
    @"global_location": @{ @"x": @(rawGlobal.x), @"y": @(rawGlobal.y) },
    @"location_in_window": @{ @"x": @(rawLocal.x), @"y": @(rawLocal.y) },
    @"cg_timestamp_raw": @(rawTimestamp),
    @"cg_timestamp_seconds_approx": @((double)rawTimestamp / nanosecondsPerSecond),
    @"nsevent_timestamp_seconds": @(rawReadback == nil ? -1 : rawReadback.timestamp),
    @"timestamp_delta_seconds_approx": @(rawReadback == nil ? 0 : rawReadback.timestamp - ((double)rawTimestamp / nanosecondsPerSecond)),
    @"source_state_id": @(CGEventGetIntegerValueField(rawEvent, kCGEventSourceStateID)),
    @"flags": @(rawFlags),
    @"non_coalesced_flag_mask": @(kCGEventFlagMaskNonCoalesced),
    @"non_coalesced": @((rawFlags & kCGEventFlagMaskNonCoalesced) != 0),
    @"fields_0_to_130": rawValues
  } mutableCopy];
  [rawDiagnostics addEntriesFromDictionary:rawTypedMetadata];
  return @{
    @"event": name,
    @"expected_window_id": @(windowID),
    @"nsevent": nseventDiagnostics,
    @"raw_hid": rawDiagnostics,
    @"different_typed_properties": differentTypedProperties,
    @"nonzero_fields": nonzeroFields,
    @"different_fields": differentFields
  };
}

// 完全离线比较 NSEvent 与 raw HID 构造器；不查窗口、不采样桌面、不投递任何事件。
// 严格绑定唯一游戏窗口后，只读查询 window owner connection 与其 PID，不构造或投递输入。
static NSDictionary *WindowOwnerSelfTest(int pid, int windowID, int bx, int by, int bw, int bh) {
  NSDictionary *target = ValidateTarget(pid, windowID, bx, by, bw, bh);
  if (target == nil) return Failure(@"window-owner-self-test", @"游戏窗身份、几何或最小化状态已变化/不唯一");
  NSDictionary *owner = ResolveWindowOwner(windowID);
  if ([owner[@"error"] isKindOfClass:[NSString class]]) {
    NSMutableDictionary *failure = [Failure(@"window-owner-self-test", owner[@"error"]) mutableCopy];
    [failure addEntriesFromDictionary:owner];
    failure[@"target"] = target;
    failure[@"global_post_called"] = @NO;
    failure[@"activation_called"] = @NO;
    return failure;
  }
  BOOL ownerPIDMatches = [owner[@"owner_lookup_succeeded"] boolValue] && [owner[@"owner_pid"] intValue] == pid;
  NSMutableDictionary *result = [@{
    @"mode": @"window-owner-self-test", @"target": target,
    @"owner_pid_matches_target": @(ownerPIDMatches),
    @"global_post_called": @NO, @"activation_called": @NO,
    @"input_post_called": @NO
  } mutableCopy];
  [result addEntriesFromDictionary:owner];
  if (!ownerPIDMatches) result[@"error"] = @"窗口 owner API 未确认 owner PID 与已绑定游戏 PID 一致";
  return result;
}

static NSDictionary *OfflineEventDiffSelfTest(void) {
  const int fakePID = 424242, fakeWindowID = 424242;
  const int boundsX = 2, boundsY = 33, startX = 432, startY = 333, endX = 432, endY = 833;
  CGEventGetWindowLocationFunction validatedWindowLocationGetter = NULL;
  NSDictionary *windowLocationValidation = ValidateWindowLocationGetter(&validatedWindowLocationGetter);
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return Failure(@"event-diff-self-test", @"系统未导出 CGEventSetWindowLocation；离线事件差分不可运行");
  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (source == NULL) return Failure(@"event-diff-self-test", @"无法创建 HIDSystemState source");

  struct EventCase { __unsafe_unretained NSString *name; NSEventType type; int x; int y; };
  struct EventCase cases[] = {
    { @"mouse_moved_prime", NSEventTypeMouseMoved, startX, startY },
    { @"left_mouse_down", NSEventTypeLeftMouseDown, startX, startY },
    { @"left_mouse_dragged_midpoint", NSEventTypeLeftMouseDragged, startX, (startY + endY) / 2 },
    { @"left_mouse_dragged_endpoint", NSEventTypeLeftMouseDragged, endX, endY },
    { @"left_mouse_up", NSEventTypeLeftMouseUp, endX, endY }
  };
  NSMutableArray *comparisons = [NSMutableArray arrayWithCapacity:sizeof(cases) / sizeof(cases[0])];
  for (NSUInteger index = 0; index < sizeof(cases) / sizeof(cases[0]); index++) {
    struct EventCase current = cases[index];
    CGEventRef nseventEvent = NULL;
    if (!CreateWindowMouseEvent(current.type, fakePID, fakeWindowID, current.x, current.y,
        boundsX, boundsY, NSEventModifierFlagCommand, setLocation, &nseventEvent)) {
      CFRelease(source);
      return Failure(@"event-diff-self-test", @"无法构造 NSEvent 对照事件");
    }
    CGEventRef rawEvent = CreateRawHIDMouseEvent(source, (CGEventType)current.type,
        current.x, current.y, NSEventModifierFlagCommand);
    if (rawEvent == NULL) {
      CFRelease(nseventEvent);
      CFRelease(source);
      return Failure(@"event-diff-self-test", @"无法构造 raw HID 对照事件");
    }
    [comparisons addObject:CompareMouseEventFields(current.name, fakeWindowID, nseventEvent, rawEvent)];
    CFRelease(nseventEvent);
    CFRelease(rawEvent);
  }
  CGEventRef scrollEvent = CGEventCreateScrollWheelEvent(source, kCGScrollEventUnitLine, 1, 1);
  if (scrollEvent == NULL) {
    CFRelease(source);
    return Failure(@"event-diff-self-test", @"无法构造离线 scroll wheel 事件");
  }
  NSEvent *scrollReadback = [NSEvent eventWithCGEvent:scrollEvent];
  NSMutableDictionary *scrollMetadata = [@{
    @"event_type": @(CGEventGetType(scrollEvent))
  } mutableCopy];
  [scrollMetadata addEntriesFromDictionary:MouseEventTypedMetadata(scrollEvent, scrollReadback)];
  CFRelease(scrollEvent);
  CFRelease(source);
  return @{
    @"mode": @"event-diff-self-test", @"offline": @YES,
    @"window_discovery_called": @NO, @"post_to_pid_called": @NO,
    @"global_post_called": @NO, @"screen_sampling_called": @NO,
    @"cg_event_window_location_source": @"CGEventGetWindowLocation",
    @"cg_event_window_location_getter_validated": @(validatedWindowLocationGetter != NULL),
    @"cg_event_window_location_getter_validation": windowLocationValidation,
    @"fake_pid": @(fakePID), @"fake_window_id": @(fakeWindowID),
    @"path": @{ @"start": @{ @"x": @(startX), @"y": @(startY) },
      @"end": @{ @"x": @(endX), @"y": @(endY) } },
    @"cases": comparisons,
    @"scroll_metadata_self_test": scrollMetadata
  };
}

// 只读验证当前进程 PID 与公开 ProcessSerialNumber API 的往返映射，不读取窗口或投递事件。
static NSDictionary *PSNRoundtripSelfTest(void) {
  pid_t pid = getpid();
  pid_t roundtripPID = -1;
  ProcessSerialNumber processSerialNumber = { 0, 0 };
  OSStatus lookupStatus = GetProcessForPID(pid, &processSerialNumber);
  OSStatus roundtripStatus = lookupStatus == noErr ? GetProcessPID(&processSerialNumber, &roundtripPID) : lookupStatus;
  BOOL passed = lookupStatus == noErr && roundtripStatus == noErr && roundtripPID == pid;
  return @{
    @"mode": @"psn-self-test", @"offline": @YES,
    @"window_discovery_called": @NO, @"screen_sampling_called": @NO,
    @"post_to_psn_called": @NO, @"global_post_called": @NO,
    @"pid": @(pid), @"lookup_status": @(lookupStatus),
    @"roundtrip_status": @(roundtripStatus), @"roundtrip_pid": @(roundtripPID),
    @"psn_high_long_of_psn": @(processSerialNumber.highLongOfPSN),
    @"psn_low_long_of_psn": @(processSerialNumber.lowLongOfPSN),
    @"passed": @(passed)
  };
}

// 单次按下/释放，任何构造失败都在投递前返回；投递后不检查样本变化来重发。
// 同一微信的聊天窗聚焦时，小游戏仍是后台窗口，必须按窗口身份选择Command点击。
static BOOL ClickNeedsCommandFlag(NSDictionary *target, NSDictionary *sample, int pid) {
  return [sample[@"frontmost_pid"] intValue] != pid ||
    ![target[@"ax_sources"] containsObject:@"focused_window"];
}

static NSDictionary *ClickWithBinding(int pid, int windowID, int x, int y, int bx, int by, int bw, int bh, int ownerID) {
  NSDictionary *target = ownerID > 0 ? ValidateBoundTarget(pid, windowID, bx, by, bw, bh, ownerID) : ValidateTarget(pid, windowID, bx, by, bw, bh);
  if (target == nil) return Failure(@"click", @"游戏窗身份、几何或最小化状态已变化/不唯一");
  if (x < bx || x >= bx + bw || y < by || y >= by + bh) return Failure(@"click", @"点击坐标超出目标窗口");
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return Failure(@"click", @"系统未导出 CGEventSetWindowLocation；拒绝投递");
  NSDictionary *before = Sample(@"before");
  BOOL inactive = ClickNeedsCommandFlag(target, before, pid);
  NSUInteger flags = inactive ? NSEventModifierFlagCommand : 0;
  CGEventRef down = NULL, up = NULL;
  if (!CreateWindowMouseEvent(NSEventTypeLeftMouseDown, pid, windowID, x, y, bx, by, flags, setLocation, &down) ||
      !CreateWindowMouseEvent(NSEventTypeLeftMouseUp, pid, windowID, x, y, bx, by, flags, setLocation, &up)) {
    if (down != NULL) CFRelease(down);
    if (up != NULL) CFRelease(up);
    return Failure(@"click", @"NSEvent 构造失败；没有投递输入");
  }
  NSMutableArray *samples = [NSMutableArray arrayWithObject:before];
  NSMutableArray *routes = [NSMutableArray array];
  PostFreshEventToPid(pid, down);
  [routes addObject:MouseRoute(@"left_mouse_down", pid, windowID, down)];
  usleep(80000);
  [samples addObject:Sample(@"holding")];
  PostFreshEventToPid(pid, up);
  [routes addObject:MouseRoute(@"left_mouse_up", pid, windowID, up)];
  usleep(120000);
  [samples addObject:Sample(@"after")];
  CFRelease(down);
  CFRelease(up);
  return @{
    @"mode": @"click", @"target": target, @"point": @{ @"x": @(x), @"y": @(y) },
    @"samples": samples, @"routes": routes, @"post_to_pid": @(pid),
    @"down_post_called": @YES, @"up_post_called": @YES,
    @"click_post_called": @YES, @"result": @"posted; business response requires UI verification"
  };
}

// 旧点击入口保持严格AX校验；跨桌面入口必须显式提供初次绑定的owner连接。
static NSDictionary *Click(int pid, int windowID, int x, int y, int bx, int by, int bw, int bh) {
  return ClickWithBinding(pid,windowID,x,y,bx,by,bw,bh,0);
}

static CGEventRef PenEventAt(NSEventType type, BOOL proximity, BOOL pressed, BOOL entering,
                            int window, CGPoint point, NSEventModifierFlags flags) {
    NSEvent *native = [NSEvent mouseEventWithType:type location:point
        modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime
        windowNumber:window context:nil eventNumber:1 clickCount:1 pressure:pressed ? 0.5 : 0];
    CGEventRef event = native.CGEvent;
    if (!event) return NULL;
    event = CGEventCreateCopy(event);
    CGEventSetIntegerValueField(event, kCGMouseEventSubtype,
        proximity ? kCGEventMouseSubtypeTabletProximity : kCGEventMouseSubtypeTabletPoint);
    if (proximity) {
        CGEventSetType(event, kCGEventTabletProximity);
        CGEventSetIntegerValueField(event, kCGTabletProximityEventPointerType, NSPointingDeviceTypePen);
        CGEventSetIntegerValueField(event, kCGTabletProximityEventDeviceID, 7);
        CGEventSetIntegerValueField(event, kCGTabletProximityEventEnterProximity, entering);
    } else {
        CGEventSetIntegerValueField(event, kCGTabletEventDeviceID, 7);
        CGEventSetIntegerValueField(event, kCGTabletEventPointButtons, pressed ? 1 : 0);
        CGEventSetDoubleValueField(event, kCGTabletEventPointPressure, pressed ? 0.5 : 0);
    }
    return event;
}

// 仅向当前绑定的微信窗口发送笔手势。独立的感应范围事件必须包围整个按压序列。
static NSDictionary *DragBound(int pid, int windowID, int x1, int y1, int x2, int y2,
                               int bx, int by, int bw, int bh, int ownerID) {
  NSString *mode = @"drag-bound";
  NSDictionary *target = ValidateBoundTarget(pid, windowID, bx, by, bw, bh, ownerID);
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (!target || !setLocation || ![target[@"onscreen"] boolValue] || ![target[@"minimized_known"] boolValue] ||
      !CGRectContainsPoint(CGRectMake(bx,by,bw,bh), CGPointMake(x1,y1)) ||
      !CGRectContainsPoint(CGRectMake(bx,by,bw,bh), CGPointMake(x2,y2)) || (x1 == x2 && y1 == y2))
    return Failure(mode, @"拖动窗口不可见、身份不符或轨迹无效，未投递");
  // 先构造全序列，避免按下后因事件创建失败而无法释放。
  CGEventRef events[16] = {0};
  for (int i=0; i<16; ++i) {
    BOOL proximity = i==0 || i==15;
    NSEventType type = proximity ? NSEventTypeMouseMoved :
        i==1 ? NSEventTypeLeftMouseDown : i==14 ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDragged;
    double t = MAX(0,MIN(12,i-1))/12.0;
    CGPoint p = CGPointMake(x1+(x2-(double)x1)*t, y1+(y2-(double)y1)*t);
    CGEventRef event = PenEventAt(type, proximity, i>=1 && i<=13, i==0, windowID, p, NSEventModifierFlagCommand);
    if (!event) {
      for (int j=0; j<i; ++j) CFRelease(events[j]);
      return Failure(mode, @"笔事件构造失败，未投递");
    }
    CGEventSetLocation(event,p);
    setLocation(event,CGPointMake(p.x-bx,p.y-by));
    CGEventSetIntegerValueField(event,kCGEventTargetUnixProcessID,pid);
    CGEventSetIntegerValueField(event,(CGEventField)52,ownerID);
    CGEventSetIntegerValueField(event,kCGMouseEventWindowUnderMousePointer,windowID);
    CGEventSetIntegerValueField(event,kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent,windowID);
    events[i]=event;
  }
  NSMutableArray *routes=[NSMutableArray array], *samples=[NSMutableArray arrayWithObject:Sample(@"before")];
  BOOL interrupted=NO;
  for (int i=0; i<16; ++i) {
    NSDictionary *owner=ResolveWindowOwner(windowID);
    if ([owner[@"owner_pid"] intValue]!=pid || [owner[@"owner_connection_id"] intValue]!=ownerID) {
      interrupted=YES;
      break; // 窗口已更换，不能把释放事件发到新目标。
    }
    PostFreshEventToPid(pid,events[i]);
    if (i>=1 && i<=14) {
      NSString *name = i==1 ? @"left_mouse_down" : i==14 ? @"left_mouse_up" : @"left_mouse_dragged";
      [routes addObject:MouseRoute(name,pid,windowID,events[i])];
      [samples addObject:Sample(i==14 ? @"released" : @"holding")];
    }
    if (i<15) usleep(i==1 ? 80000 : i==13 ? 120000 : i==0 || i==14 ? 30000 : 25000);
  }
  for (int i=0; i<16; ++i) CFRelease(events[i]);
  if (interrupted) return Failure(mode, @"拖动期间窗口归属变化，结果未知，禁止重试");
  [samples addObject:Sample(@"after")];
  return @{@"mode":mode, @"target":target, @"samples":samples, @"routes":routes,
           @"post_to_pid":@(pid), @"proximity_events":@2, @"result":@"posted; business response requires UI verification"};
}

// 以下旧鼠标拖动与字段探针仅保留作对照。
static NSDictionary *DragWithOwnerField(int pid, int windowID, int x1, int y1, int x2, int y2,
                                        int bx, int by, int bw, int bh,
                                        BOOL includeOwnerField, BOOL includeOpaqueField101,
                                        int opaqueField101Value, NSString *mode) {
  NSDictionary *target = ValidateTarget(pid, windowID, bx, by, bw, bh);
  if (target == nil) return Failure(mode, @"游戏窗身份、几何或最小化状态已变化/不唯一");
  if (x1 < bx || x1 >= bx + bw || y1 < by || y1 >= by + bh ||
      x2 < bx || x2 >= bx + bw || y2 < by || y2 >= by + bh) return Failure(mode, @"拖动端点超出目标窗口");
  NSDictionary *owner = includeOwnerField ? ResolveWindowOwner(windowID) : nil;
  if (includeOwnerField && ![owner[@"owner_lookup_succeeded"] boolValue])
    return Failure(mode, @"无法只读确认窗口owner connection；没有投递输入");
  int ownerConnectionID = includeOwnerField ? [owner[@"owner_connection_id"] intValue] : 0;
  if (includeOwnerField && [owner[@"owner_pid"] intValue] != pid)
    return Failure(mode, @"窗口owner PID与目标游戏PID不符；没有投递输入");
  if (includeOpaqueField101 && opaqueField101Value <= 0)
    return Failure(mode, @"field101候选值必须来自非零的当前HID tap记录；没有投递输入");
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return Failure(mode, @"系统未导出 CGEventSetWindowLocation；拒绝投递");
  NSDictionary *before = Sample(@"before");
  NSUInteger flags = [before[@"frontmost_pid"] intValue] == pid ? 0 : NSEventModifierFlagCommand;
  CGEventRef down = NULL, up = NULL;
  if (!CreateWindowMouseEvent(NSEventTypeLeftMouseDown, pid, windowID, x1, y1, bx, by, flags, setLocation, &down) ||
      !CreateWindowMouseEvent(NSEventTypeLeftMouseUp, pid, windowID, x2, y2, bx, by, flags, setLocation, &up)) {
    if (down != NULL) CFRelease(down);
    if (up != NULL) CFRelease(up);
    return Failure(mode, @"NSEvent 构造失败；没有投递输入");
  }
  if (includeOwnerField) {
    CGEventSetIntegerValueField(down, (CGEventField)52, ownerConnectionID);
    CGEventSetIntegerValueField(up, (CGEventField)52, ownerConnectionID);
  }
  if (includeOpaqueField101) {
    CGEventSetIntegerValueField(down, (CGEventField)101, opaqueField101Value);
    CGEventSetIntegerValueField(up, (CGEventField)101, opaqueField101Value);
  }
  NSMutableArray *samples = [NSMutableArray arrayWithObject:before];
  NSMutableArray *routes = [NSMutableArray array];
  PostFreshEventToPid(pid, down);
  [routes addObject:MouseRoute(@"left_mouse_down", pid, windowID, down)];
  usleep(80000);
  for (int step = 1; step <= 12; step++) {
    double fraction = (double)step / 12.0;
    int x = (int)llround(x1 + (x2 - x1) * fraction);
    int y = (int)llround(y1 + (y2 - y1) * fraction);
    CGEventRef moved = NULL;
    if (!CreateWindowMouseEvent(NSEventTypeLeftMouseDragged, pid, windowID, x, y, bx, by, flags, setLocation, &moved)) {
      // down 已发送，因此一定发送预构造好的 up；不重发 down 或业务动作。
      PostFreshEventToPid(pid, up);
      [routes addObject:MouseRoute(@"left_mouse_up_safety_release", pid, windowID, up)];
      CFRelease(down); CFRelease(up);
      return Failure(mode, @"drag 事件构造失败；已尽力发送唯一一次释放事件，输入状态未知");
    }
    if (includeOwnerField) CGEventSetIntegerValueField(moved, (CGEventField)52, ownerConnectionID);
    if (includeOpaqueField101) CGEventSetIntegerValueField(moved, (CGEventField)101, opaqueField101Value);
    PostFreshEventToPid(pid, moved);
    [routes addObject:MouseRoute(@"left_mouse_dragged", pid, windowID, moved)];
    CFRelease(moved);
    usleep(16000);
  }
  PostFreshEventToPid(pid, up);
  [routes addObject:MouseRoute(@"left_mouse_up", pid, windowID, up)];
  [samples addObject:Sample(@"after")];
  CFRelease(down); CFRelease(up);
  NSMutableDictionary *result = [@{
    @"mode": mode, @"target": target, @"samples": samples,
    @"routes": routes, @"post_to_pid": @(pid),
    @"result": @"posted; business response requires UI verification"
  } mutableCopy];
  if (includeOwnerField) {
    [result addEntriesFromDictionary:owner];
    result[@"field_52_source"] = @"dynamic_sls_window_owner_connection";
    result[@"only_event_field_added"] = @52;
  }
  if (includeOpaqueField101) {
    result[@"field_101_value"] = @(opaqueField101Value);
    result[@"field_101_source"] = @"current_os_hid_observer_reference";
    result[@"field_101_reference_file"] = @"docs/evidence/background-input/target-observe-hid-complete.json";
    result[@"field_101_semantics"] = @"opaque; current-run HID sample value, not a documented or universal meaning";
    result[@"only_event_fields_added"] = @[@52, @101];
  }
  return result;
}

// 历史对照使用普通鼠标，不补充 field52。
static NSDictionary *Drag(int pid, int windowID, int x1, int y1, int x2, int y2,
                          int bx, int by, int bw, int bh) {
  return DragWithOwnerField(pid, windowID, x1, y1, x2, y2, bx, by, bw, bh,
    NO, NO, 0, @"drag");
}

// 自然手势探针：按真实人手拖动的字段形态投递（mouseMoved 预热、drag 的 clickstate=0、
// 递增 eventNumber、pressure 用 double 写入），用于定位“事件已送达但不产生位移”的差异。
// 仅协调者验证用，不接入生产动作。
static BOOL CreateNaturalMouseEvent(NSEventType type, int pid, int windowID,
                                    int globalX, int globalY, int boundsX, int boundsY,
                                    CGEventSetWindowLocationFunction setLocation,
                                    int64_t eventNumber, int64_t clickState, double pressure,
                                    uint64_t flags, CGEventRef *outEvent) {
  CGPoint global = CGPointMake(globalX, globalY);
  CGPoint local = CGPointMake(globalX - boundsX, globalY - boundsY);
  NSEvent *nativeEvent = [NSEvent mouseEventWithType:type location:global modifierFlags:0
    timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:windowID context:nil
    eventNumber:eventNumber clickCount:1 pressure:pressure];
  if (nativeEvent == nil || nativeEvent.CGEvent == NULL || nativeEvent.windowNumber != windowID) return NO;
  CGEventRef event = nativeEvent.CGEvent;
  CFRetain(event);
  CGEventSetIntegerValueField(event, kCGEventTargetUnixProcessID, pid);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer, windowID);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, windowID);
  CGEventSetIntegerValueField(event, kCGMouseEventSubtype, 3);
  CGEventSetIntegerValueField(event, kCGMouseEventButtonNumber, 0);
  CGEventSetIntegerValueField(event, kCGMouseEventClickState, clickState);
  CGEventSetIntegerValueField(event, kCGMouseEventNumber, (int64_t)eventNumber);
  CGEventSetDoubleValueField(event, kCGMouseEventPressure, pressure);
  CGEventSetFlags(event, (CGEventFlags)flags);
  CGEventSetLocation(event, global);
  setLocation((const void *)event, local);
  *outEvent = event;
  return YES;
}

static NSDictionary *DragNaturalProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                                      int bx, int by, int bw, int bh, BOOL buttonFlag, NSString *mode) {
  NSDictionary *target = ValidateTarget(pid, windowID, bx, by, bw, bh);
  if (target == nil) return Failure(mode, @"游戏窗身份、几何或最小化状态已变化/不唯一");
  if (x1 < bx || x1 >= bx + bw || y1 < by || y1 >= by + bh ||
      x2 < bx || x2 >= bx + bw || y2 < by || y2 >= by + bh) return Failure(mode, @"拖动端点超出目标窗口");
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return Failure(mode, @"系统未导出 CGEventSetWindowLocation；拒绝投递");
  // CGEvent 的左键标志位为 0x1（与真实拖动事件的 flags 低位一致）；仅探针使用。
  uint64_t flags = buttonFlag ? 0x1u : 0;
  NSDictionary *before = Sample(@"before");
  NSMutableArray *samples = [NSMutableArray arrayWithObject:before];
  NSMutableArray *routes = [NSMutableArray array];
  int64_t number = 1;
  CGEventRef prime = NULL, down = NULL, up = NULL;
  if (!CreateNaturalMouseEvent(NSEventTypeMouseMoved, pid, windowID, x1, y1, bx, by, setLocation,
                              number++, 0, 0.0, flags, &prime) ||
      !CreateNaturalMouseEvent(NSEventTypeLeftMouseDown, pid, windowID, x1, y1, bx, by, setLocation,
                              number++, 1, 1.0, flags, &down) ||
      !CreateNaturalMouseEvent(NSEventTypeLeftMouseUp, pid, windowID, x2, y2, bx, by, setLocation,
                              number++, 1, 0.0, flags, &up)) {
    if (prime != NULL) CFRelease(prime);
    if (down != NULL) CFRelease(down);
    if (up != NULL) CFRelease(up);
    return Failure(mode, @"自然手势事件构造失败；没有投递输入");
  }
  PostFreshEventToPid(pid, prime);
  [routes addObject:MouseRoute(@"mouse_moved_prime", pid, windowID, prime)];
  usleep(20000);
  PostFreshEventToPid(pid, down);
  [routes addObject:MouseRoute(@"left_mouse_down", pid, windowID, down)];
  usleep(80000);
  for (int step = 1; step <= 12; step++) {
    double fraction = (double)step / 12.0;
    int x = (int)llround(x1 + (x2 - x1) * fraction);
    int y = (int)llround(y1 + (y2 - y1) * fraction);
    CGEventRef moved = NULL;
    if (!CreateNaturalMouseEvent(NSEventTypeLeftMouseDragged, pid, windowID, x, y, bx, by, setLocation,
                                number++, 0, 1.0, flags, &moved)) {
      PostFreshEventToPid(pid, up);
      [routes addObject:MouseRoute(@"left_mouse_up_safety_release", pid, windowID, up)];
      CFRelease(prime); CFRelease(down); CFRelease(up);
      return Failure(mode, @"drag 事件构造失败；已尽力发送唯一一次释放事件，输入状态未知");
    }
    PostFreshEventToPid(pid, moved);
    [routes addObject:MouseRoute(@"left_mouse_dragged", pid, windowID, moved)];
    CFRelease(moved);
    usleep(16000);
  }
  PostFreshEventToPid(pid, up);
  [routes addObject:MouseRoute(@"left_mouse_up", pid, windowID, up)];
  [samples addObject:Sample(@"after")];
  CFRelease(prime); CFRelease(down); CFRelease(up);
  return @{
    @"mode": mode, @"target": target, @"samples": samples, @"routes": routes,
    @"post_to_pid": @(pid), @"button_flag": buttonFlag ? @YES : @NO,
    @"result": @"posted; business response requires UI verification"
  };
}

// 单因素验证：复用生产NSEvent拖动，仅为每个事件动态添加window owner connection字段52。
static NSDictionary *DragOwnerFieldProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                                         int bx, int by, int bw, int bh) {
  return DragWithOwnerField(pid, windowID, x1, y1, x2, y2, bx, by, bw, bh,
    YES, NO, 0, @"drag-owner-field-probe");
}

// 单因素尝试：在field52 owner候选上加入当前系统HID样本field101值60，不声明其通用语义。
static NSDictionary *DragRoutingFlagsProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                                           int bx, int by, int bw, int bh, int observedField101Value) {
  return DragWithOwnerField(pid, windowID, x1, y1, x2, y2, bx, by, bw, bh,
    YES, YES, observedField101Value, @"drag-routing-flags-probe");
}

// 显式验证 delta、窗口内 mouseMoved 预热和可选 HID source；生产 drag 路由保持不变。
static NSDictionary *DragProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                               int bx, int by, int bw, int bh, BOOL useHIDSource, NSString *mode) {
  NSDictionary *target = ValidateTarget(pid, windowID, bx, by, bw, bh);
  if (target == nil) return Failure(mode, @"游戏窗身份、几何或最小化状态已变化/不唯一");
  if (x1 < bx || x1 >= bx + bw || y1 < by || y1 >= by + bh ||
      x2 < bx || x2 >= bx + bw || y2 < by || y2 >= by + bh)
    return Failure(mode, @"拖动端点超出目标窗口");
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return Failure(mode, @"系统未导出 CGEventSetWindowLocation；拒绝投递");
  CGEventSourceRef source = useHIDSource ? CGEventSourceCreate(kCGEventSourceStateHIDSystemState) : NULL;
  if (useHIDSource && source == NULL) return Failure(mode, @"无法创建 HIDSystemState event source；没有投递输入");
  NSDictionary *before = Sample(@"before");
  NSUInteger flags = [before[@"frontmost_pid"] intValue] == pid ? 0 : NSEventModifierFlagCommand;
  CGEventRef prime = NULL, down = NULL, up = NULL;
  if (!CreateWindowMouseEvent(NSEventTypeMouseMoved, pid, windowID, x1, y1, bx, by, flags, setLocation, &prime) ||
      !CreateWindowMouseEvent(NSEventTypeLeftMouseDown, pid, windowID, x1, y1, bx, by, flags, setLocation, &down) ||
      !CreateWindowMouseEvent(NSEventTypeLeftMouseUp, pid, windowID, x2, y2, bx, by, flags, setLocation, &up)) {
    if (prime != NULL) CFRelease(prime);
    if (down != NULL) CFRelease(down);
    if (up != NULL) CFRelease(up);
    if (source != NULL) CFRelease(source);
    return Failure(mode, @"NSEvent 构造失败；没有投递输入");
  }
  if (source != NULL) {
    CGEventSetSource(prime, source);
    CGEventSetSource(down, source);
    CGEventSetSource(up, source);
  }
  CGEventSetIntegerValueField(prime, kCGMouseEventDeltaX, 0);
  CGEventSetIntegerValueField(prime, kCGMouseEventDeltaY, 0);
  CGEventSetIntegerValueField(down, kCGMouseEventDeltaX, 0);
  CGEventSetIntegerValueField(down, kCGMouseEventDeltaY, 0);
  NSMutableArray *samples = [NSMutableArray arrayWithObject:before];
  NSMutableArray *routes = [NSMutableArray array];
  PostFreshEventToPid(pid, prime);
  [routes addObject:MouseRoute(@"mouse_moved_prime", pid, windowID, prime)];
  usleep(100000);
  PostFreshEventToPid(pid, down);
  [routes addObject:MouseRoute(@"left_mouse_down", pid, windowID, down)];
  usleep(80000);
  [samples addObject:Sample(@"holding")];
  int previousX = x1, previousY = y1;
  for (int step = 1; step <= 12; step++) {
    double fraction = (double)step / 12.0;
    int x = (int)llround(x1 + (x2 - x1) * fraction);
    int y = (int)llround(y1 + (y2 - y1) * fraction);
    CGEventRef moved = NULL;
    if (!CreateWindowMouseEvent(NSEventTypeLeftMouseDragged, pid, windowID, x, y, bx, by, flags, setLocation, &moved)) {
      // down 已发送，因此只发送预先构造好的唯一释放事件，禁止重试动作。
      PostFreshEventToPid(pid, up);
      [routes addObject:MouseRoute(@"left_mouse_up_safety_release", pid, windowID, up)];
      [samples addObject:Sample(@"after_incomplete_drag")];
      CFRelease(prime); CFRelease(down); CFRelease(up);
      if (source != NULL) CFRelease(source);
      return Failure(mode, @"drag 事件构造失败；已尽力发送唯一一次释放事件，输入状态未知");
    }
    if (source != NULL) CGEventSetSource(moved, source);
    CGEventSetIntegerValueField(moved, kCGMouseEventDeltaX, x - previousX);
    CGEventSetIntegerValueField(moved, kCGMouseEventDeltaY, y - previousY);
    PostFreshEventToPid(pid, moved);
    [routes addObject:MouseRoute(@"left_mouse_dragged", pid, windowID, moved)];
    CFRelease(moved);
    previousX = x;
    previousY = y;
    usleep(16000);
  }
  CGEventSetIntegerValueField(up, kCGMouseEventDeltaX, x2 - previousX);
  CGEventSetIntegerValueField(up, kCGMouseEventDeltaY, y2 - previousY);
  PostFreshEventToPid(pid, up);
  [routes addObject:MouseRoute(@"left_mouse_up", pid, windowID, up)];
  [samples addObject:Sample(@"after")];
  CFRelease(prime); CFRelease(down); CFRelease(up);
  if (source != NULL) CFRelease(source);
  return @{ @"mode": mode, @"target": target, @"samples": samples,
    @"routes": routes, @"post_to_pid": @(pid),
    @"source_variant": useHIDSource ? @"hid_system" : @"nsevent_default",
    @"result": @"probe posted; explicit mouse deltas, source state, and mouseMoved priming require UI verification" };
}

// delta/预热候选：不改事件 source，供与 HID source 单因素比较。
static NSDictionary *DragDeltaProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                                    int bx, int by, int bw, int bh) {
  return DragProbe(pid, windowID, x1, y1, x2, y2, bx, by, bw, bh, NO, @"drag-delta-probe");
}

// source 候选：仅在已验证 delta/预热路由上为每个 NSEvent CGEvent 绑定 HIDSystemState。
static NSDictionary *DragSourceProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                                     int bx, int by, int bw, int bh) {
  return DragProbe(pid, windowID, x1, y1, x2, y2, bx, by, bw, bh, YES, @"drag-source-probe");
}

// 按离线差分只补 raw HID 构造器缺失的目标 PID 与窗口路由字段。
static void CopyMeasuredMouseMetadata(CGEventRef templateEvent, CGEventRef rawEvent) {
  const CGEventField fields[] = {
    kCGEventTargetUnixProcessID,
    (CGEventField)51,
    kCGMouseEventWindowUnderMousePointer,
    kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent
  };
  for (NSUInteger index = 0; index < sizeof(fields) / sizeof(fields[0]); index++) {
    CGEventField field = fields[index];
    CGEventSetIntegerValueField(rawEvent, field,
      CGEventGetIntegerValueField(templateEvent, field));
  }
}

// 构造原始事件后，仅复制已由离线差分确认缺失的路由元数据，保留 raw 默认 subtype/type/button state。
static BOOL CreateRawWindowMouseEvent(CGEventSourceRef source, NSEventType type,
                                      int pid, int windowID, int globalX, int globalY,
                                      int boundsX, int boundsY, NSUInteger flags,
                                      CGEventSetWindowLocationFunction setLocation,
                                      CGEventRef *outEvent) {
  CGEventRef templateEvent = NULL;
  if (!CreateWindowMouseEvent(type, pid, windowID, globalX, globalY, boundsX, boundsY,
      flags, setLocation, &templateEvent)) return NO;
  CGEventRef rawEvent = CreateRawHIDMouseEvent(source, (CGEventType)type, globalX, globalY, flags);
  if (rawEvent == NULL) {
    CFRelease(templateEvent);
    return NO;
  }
  CopyMeasuredMouseMetadata(templateEvent, rawEvent);
  CGEventSetLocation(rawEvent, CGPointMake(globalX, globalY));
  setLocation((const void *)rawEvent, CGPointMake(globalX - boundsX, globalY - boundsY));
  CFRelease(templateEvent);
  *outEvent = rawEvent;
  return YES;
}

// 构造 raw HID drag 候选，只设置实测必需的目标路由标签与当前样本 field101。
static CGEventRef CreateHIDMirrorWindowMouseEvent(CGEventSourceRef source, CGEventType type,
                                                   int pid, int windowID, int ownerConnectionID,
                                                   int globalX, int globalY, int boundsX, int boundsY,
                                                   int field101Value,
                                                   CGEventSetWindowLocationFunction setLocation) {
  CGEventRef event = CreateRawHIDMouseEvent(source, type, globalX, globalY, 0);
  if (event == NULL) return NULL;
  CGEventSetFlags(event, 0);
  CGEventSetIntegerValueField(event, kCGMouseEventNumber, 0);
  CGEventSetIntegerValueField(event, kCGMouseEventSubtype, 0);
  CGEventSetIntegerValueField(event, kCGMouseEventButtonNumber, 0);
  CGEventSetIntegerValueField(event, kCGMouseEventClickState,
    (type == kCGEventLeftMouseDown || type == kCGEventLeftMouseDragged) ? 1 : 0);
  CGEventSetIntegerValueField(event, kCGMouseEventDeltaX, 0);
  CGEventSetIntegerValueField(event, kCGMouseEventDeltaY, 0);
  CGEventSetIntegerValueField(event, kCGEventTargetUnixProcessID, pid);
  CGEventSetIntegerValueField(event, (CGEventField)51, windowID);
  CGEventSetIntegerValueField(event, (CGEventField)52, ownerConnectionID);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer, windowID);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, windowID);
  CGEventSetIntegerValueField(event, (CGEventField)101, field101Value);
  CGEventSetLocation(event, CGPointMake(globalX, globalY));
  setLocation((const void *)event, CGPointMake(globalX - boundsX, globalY - boundsY));
  return event;
}

// 暂存 CF 鼠标事件时仅保存指针值，避免把 CGEventRef 当作 Objective-C 对象桥接。
static void StoreOwnedEvent(NSMutableArray<NSValue *> *events, CGEventRef event) {
  [events addObject:[NSValue valueWithPointer:(void *)event]];
}

static CGEventRef StoredEvent(NSArray<NSValue *> *events, NSUInteger index) {
  return (CGEventRef)[events[index] pointerValue];
}

static void ReleaseStoredEvents(NSArray<NSValue *> *events) {
  for (NSValue *value in events) {
    CGEventRef event = (CGEventRef)value.pointerValue;
    if (event != NULL) CFRelease(event);
  }
}

// 单次显式 raw-HID 构造器候选；所有事件仍只 PostToPid，且不改当前生产拖动。
static NSDictionary *DragRawProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                                  int bx, int by, int bw, int bh) {
  NSDictionary *target = ValidateTarget(pid, windowID, bx, by, bw, bh);
  if (target == nil) return Failure(@"drag-raw-probe", @"游戏窗身份、几何或最小化状态已变化/不唯一");
  if (x1 < bx || x1 >= bx + bw || y1 < by || y1 >= by + bh ||
      x2 < bx || x2 >= bx + bw || y2 < by || y2 >= by + bh)
    return Failure(@"drag-raw-probe", @"拖动端点超出目标窗口");
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return Failure(@"drag-raw-probe", @"系统未导出 CGEventSetWindowLocation；拒绝投递");
  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (source == NULL) return Failure(@"drag-raw-probe", @"无法创建 HIDSystemState source；没有投递输入");

  NSDictionary *before = Sample(@"before");
  NSUInteger flags = [before[@"frontmost_pid"] intValue] == pid ? 0 : NSEventModifierFlagCommand;
  NSMutableArray *events = [NSMutableArray arrayWithCapacity:15];
  NSMutableArray *eventNames = [NSMutableArray arrayWithCapacity:15];
  BOOL created = YES;
  CGEventRef event = NULL;
  created = CreateRawWindowMouseEvent(source, NSEventTypeMouseMoved, pid, windowID,
      x1, y1, bx, by, flags, setLocation, &event);
  if (created) { StoreOwnedEvent(events, event); [eventNames addObject:@"mouse_moved_prime"]; event = NULL; }
  if (created) created = CreateRawWindowMouseEvent(source, NSEventTypeLeftMouseDown, pid, windowID,
      x1, y1, bx, by, flags, setLocation, &event);
  if (created) { StoreOwnedEvent(events, event); [eventNames addObject:@"left_mouse_down"]; event = NULL; }

  int previousX = x1, previousY = y1;
  for (int step = 1; created && step <= 12; step++) {
    double fraction = (double)step / 12.0;
    int x = (int)llround(x1 + (x2 - x1) * fraction);
    int y = (int)llround(y1 + (y2 - y1) * fraction);
    created = CreateRawWindowMouseEvent(source, NSEventTypeLeftMouseDragged, pid, windowID,
        x, y, bx, by, flags, setLocation, &event);
    if (created) {
      CGEventSetIntegerValueField(event, kCGMouseEventDeltaX, x - previousX);
      CGEventSetIntegerValueField(event, kCGMouseEventDeltaY, y - previousY);
      StoreOwnedEvent(events, event);
      [eventNames addObject:@"left_mouse_dragged"];
      event = NULL;
      previousX = x; previousY = y;
    }
  }
  if (created) created = CreateRawWindowMouseEvent(source, NSEventTypeLeftMouseUp, pid, windowID,
      x2, y2, bx, by, flags, setLocation, &event);
  if (created) { StoreOwnedEvent(events, event); [eventNames addObject:@"left_mouse_up"]; event = NULL; }
  if (!created) {
    if (event != NULL) CFRelease(event);
    ReleaseStoredEvents(events);
    [events removeAllObjects];
    [eventNames removeAllObjects];
    CFRelease(source);
    return Failure(@"drag-raw-probe", @"raw/NSEvent 路由事件构造失败；没有投递输入");
  }

  NSMutableArray *samples = [NSMutableArray arrayWithObject:before];
  NSMutableArray *routes = [NSMutableArray arrayWithCapacity:events.count];
  CGEventRef prime = StoredEvent(events, 0);
  PostFreshEventToPid(pid, prime);
  [routes addObject:MouseRoute(eventNames[0], pid, windowID, prime)];
  usleep(100000);
  CGEventRef down = StoredEvent(events, 1);
  PostFreshEventToPid(pid, down);
  [routes addObject:MouseRoute(eventNames[1], pid, windowID, down)];
  usleep(80000);
  [samples addObject:Sample(@"holding")];
  for (NSUInteger index = 2; index + 1 < events.count; index++) {
    CGEventRef moved = StoredEvent(events, index);
    PostFreshEventToPid(pid, moved);
    [routes addObject:MouseRoute(eventNames[index], pid, windowID, moved)];
    usleep(16000);
  }
  CGEventRef up = StoredEvent(events, events.count - 1);
  PostFreshEventToPid(pid, up);
  [routes addObject:MouseRoute(eventNames.lastObject, pid, windowID, up)];
  [samples addObject:Sample(@"after")];
  ReleaseStoredEvents(events);
  [events removeAllObjects];
  CFRelease(source);
  return @{
    @"mode": @"drag-raw-probe", @"target": target, @"samples": samples,
    @"routes": routes, @"post_to_pid": @(pid), @"source_variant": @"hid_system_raw_mouse_event",
    @"copied_metadata_fields": @[ @(kCGEventTargetUnixProcessID), @51,
      @(kCGMouseEventWindowUnderMousePointer), @(kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent) ],
    @"raw_subtype_preserved": @YES,
    @"result": @"probe posted; raw HID fields were window-tagged and business response requires UI verification"
  };
}

// 单次 raw HID mirror 候选：保留 HID 参考字段，逐事件设置单调时间戳并仅投递到已验证 PID。
static NSDictionary *DragHIDMirrorProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                                        int bx, int by, int bw, int bh, int observedField101Value) {
  NSDictionary *target = ValidateTarget(pid, windowID, bx, by, bw, bh);
  if (target == nil) return Failure(@"drag-hid-mirror-probe", @"游戏窗身份、几何或最小化状态已变化/不唯一");
  if (x1 < bx || x1 >= bx + bw || y1 < by || y1 >= by + bh ||
      x2 < bx || x2 >= bx + bw || y2 < by || y2 >= by + bh)
    return Failure(@"drag-hid-mirror-probe", @"拖动端点超出目标窗口");
  if (observedField101Value <= 0)
    return Failure(@"drag-hid-mirror-probe", @"field101 必须使用本轮 HID tap 的非零样本值；没有投递输入");
  NSDictionary *owner = ResolveWindowOwner(windowID);
  if (![owner[@"owner_lookup_succeeded"] boolValue] || [owner[@"owner_pid"] intValue] != pid)
    return Failure(@"drag-hid-mirror-probe", @"无法确认动态窗口 owner 属于目标游戏进程；没有投递输入");
  int ownerConnectionID = [owner[@"owner_connection_id"] intValue];
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL)
    return Failure(@"drag-hid-mirror-probe", @"系统未导出 CGEventSetWindowLocation；拒绝投递");
  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (source == NULL) return Failure(@"drag-hid-mirror-probe", @"无法创建 HIDSystemState source；没有投递输入");

  NSMutableArray<NSValue *> *events = [NSMutableArray arrayWithCapacity:15];
  NSMutableArray<NSString *> *eventNames = [NSMutableArray arrayWithCapacity:15];
  CGEventRef event = CreateHIDMirrorWindowMouseEvent(source, kCGEventMouseMoved, pid,
    windowID, ownerConnectionID, x1, y1, bx, by, observedField101Value, setLocation);
  BOOL created = event != NULL;
  if (created) { StoreOwnedEvent(events, event); [eventNames addObject:@"mouse_moved_prime"]; }
  if (created) {
    event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseDown, pid,
      windowID, ownerConnectionID, x1, y1, bx, by, observedField101Value, setLocation);
    created = event != NULL;
    if (created) { StoreOwnedEvent(events, event); [eventNames addObject:@"left_mouse_down"]; }
  }
  for (int step = 1; created && step <= 12; step++) {
    double fraction = (double)step / 12.0;
    int x = (int)llround(x1 + (x2 - x1) * fraction);
    int y = (int)llround(y1 + (y2 - y1) * fraction);
    event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseDragged, pid,
      windowID, ownerConnectionID, x, y, bx, by, observedField101Value, setLocation);
    created = event != NULL;
    if (created) {
      StoreOwnedEvent(events, event);
      [eventNames addObject:@"left_mouse_dragged"];
    }
  }
  if (created) {
    event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseUp, pid,
      windowID, ownerConnectionID, x2, y2, bx, by, observedField101Value, setLocation);
    created = event != NULL;
    if (created) { StoreOwnedEvent(events, event); [eventNames addObject:@"left_mouse_up"]; }
  }
  if (!created) {
    ReleaseStoredEvents(events);
    CFRelease(source);
    return Failure(@"drag-hid-mirror-probe", @"raw HID 事件构造失败；没有投递输入");
  }
  // 端点路径的 CGEvent delta 保持 HID 观测值 0，不尝试补算位移字段。
  NSDictionary *before = Sample(@"before");
  NSMutableArray *samples = [NSMutableArray arrayWithObject:before];
  NSMutableArray *routes = [NSMutableArray arrayWithCapacity:events.count];
  CGEventTimestamp previousTimestamp = 0;
  BOOL timestampAdjusted = NO;
  for (NSUInteger index = 0; index < events.count; index++) {
    CGEventRef current = StoredEvent(events, index);
    CGEventTimestamp timestamp = CurrentMonotonicTimestampNanoseconds();
    if (timestamp == 0 && index == 0) {
      ReleaseStoredEvents(events);
      CFRelease(source);
      return Failure(@"drag-hid-mirror-probe", @"无法读取单调纳秒时钟；没有投递输入");
    }
    if (timestamp == 0 || timestamp <= previousTimestamp) {
      timestamp = previousTimestamp + 1;
      timestampAdjusted = YES;
    }
    CGEventSetTimestamp(current, timestamp);
    PostFreshEventToPid(pid, current);
    previousTimestamp = timestamp;
    [routes addObject:MouseRoute(eventNames[index], pid, windowID, current)];
    if (index == 1) {
      usleep(80000);
      [samples addObject:Sample(@"holding")];
    } else if (index >= 2 && index < 14) {
      usleep(16000);
    }
  }
  [samples addObject:Sample(@"after")];
  ReleaseStoredEvents(events);
  CFRelease(source);
  NSMutableDictionary *result = [@{
    @"mode": @"drag-hid-mirror-probe", @"target": target, @"samples": samples,
    @"routes": routes, @"post_to_pid": @(pid), @"source_variant": @"hid_system_raw_mouse_event",
    @"flags": @0, @"delta_x_y": @0, @"field_101_value": @(observedField101Value),
    @"field_101_source": @"current_os_hid_observer_reference",
    @"field_101_reference_file": @"docs/evidence/background-input/target-observe-hid-complete.json",
    @"field_101_semantics": @"opaque; current-run HID sample value, not a documented or universal meaning",
    @"field_52_source": @"dynamic_sls_window_owner_connection",
    @"timestamp_source": @"mach_absolute_time converted to nanoseconds; set immediately before each PostToPid",
    @"timestamp_adjusted_for_strict_order": @(timestampAdjusted),
    @"sequence": @"mouseMoved, down, hold 80ms, 12 drag events spaced 16ms, up",
    @"result": @"probe posted; game response requires visible UI verification"
  } mutableCopy];
  [result addEntriesFromDictionary:owner];
  return result;
}

// 仅验证 PSN 定向候选：raw 鼠标事件使用 private source 与窗口局部坐标，只投递到已核验 PSN。
static NSDictionary *DragPSNProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                                  int bx, int by, int bw, int bh) {
  NSDictionary *target = ValidateTarget(pid, windowID, bx, by, bw, bh);
  if (target == nil) return Failure(@"drag-psn-probe", @"游戏窗身份、几何或最小化状态已变化/不唯一");
  if (x1 < bx || x1 >= bx + bw || y1 < by || y1 >= by + bh ||
      x2 < bx || x2 >= bx + bw || y2 < by || y2 >= by + bh)
    return Failure(@"drag-psn-probe", @"拖动端点超出目标窗口");
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return Failure(@"drag-psn-probe", @"系统未导出 CGEventSetWindowLocation；拒绝投递");

  ProcessSerialNumber processSerialNumber = { 0, 0 };
  pid_t resolvedPID = -1;
  OSStatus lookupStatus = GetProcessForPID(pid, &processSerialNumber);
  if (lookupStatus != noErr)
    return @{ @"mode": @"drag-psn-probe", @"error": @"GetProcessForPID 失败；没有投递输入",
      @"lookup_status": @(lookupStatus), @"post_called": @NO };
  OSStatus roundtripStatus = GetProcessPID(&processSerialNumber, &resolvedPID);
  if (roundtripStatus != noErr || resolvedPID != pid)
    return @{ @"mode": @"drag-psn-probe", @"error": @"PSN 往返 PID 不匹配；没有投递输入",
      @"lookup_status": @(lookupStatus), @"roundtrip_status": @(roundtripStatus),
      @"roundtrip_pid": @(resolvedPID), @"post_called": @NO };

  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStatePrivate);
  if (source == NULL) return Failure(@"drag-psn-probe", @"无法创建 private event source；没有投递输入");
  NSDictionary *before = Sample(@"before");
  NSUInteger flags = [before[@"frontmost_pid"] intValue] == pid ? 0 : NSEventModifierFlagCommand;
  NSMutableArray<NSValue *> *events = [NSMutableArray arrayWithCapacity:15];
  NSMutableArray<NSString *> *eventNames = [NSMutableArray arrayWithCapacity:15];
  CGEventRef event = NULL;
  BOOL created = CreateRawWindowMouseEvent(source, NSEventTypeMouseMoved, pid, windowID,
      x1, y1, bx, by, flags, setLocation, &event);
  if (created) { StoreOwnedEvent(events, event); [eventNames addObject:@"mouse_moved_prime"]; event = NULL; }
  if (created) created = CreateRawWindowMouseEvent(source, NSEventTypeLeftMouseDown, pid, windowID,
      x1, y1, bx, by, flags, setLocation, &event);
  if (created) { StoreOwnedEvent(events, event); [eventNames addObject:@"left_mouse_down"]; event = NULL; }

  int previousX = x1, previousY = y1;
  for (int step = 1; created && step <= 12; step++) {
    double fraction = (double)step / 12.0;
    int x = (int)llround(x1 + (x2 - x1) * fraction);
    int y = (int)llround(y1 + (y2 - y1) * fraction);
    created = CreateRawWindowMouseEvent(source, NSEventTypeLeftMouseDragged, pid, windowID,
        x, y, bx, by, flags, setLocation, &event);
    if (created) {
      CGEventSetIntegerValueField(event, kCGMouseEventDeltaX, x - previousX);
      CGEventSetIntegerValueField(event, kCGMouseEventDeltaY, y - previousY);
      StoreOwnedEvent(events, event);
      [eventNames addObject:@"left_mouse_dragged"];
      event = NULL;
      previousX = x; previousY = y;
    }
  }
  if (created) created = CreateRawWindowMouseEvent(source, NSEventTypeLeftMouseUp, pid, windowID,
      x2, y2, bx, by, flags, setLocation, &event);
  if (created) { StoreOwnedEvent(events, event); [eventNames addObject:@"left_mouse_up"]; event = NULL; }
  if (!created) {
    if (event != NULL) CFRelease(event);
    ReleaseStoredEvents(events);
    CFRelease(source);
    return Failure(@"drag-psn-probe", @"raw/private 窗口路由事件构造失败；没有投递输入");
  }

  NSMutableArray *samples = [NSMutableArray arrayWithObject:before];
  NSMutableArray *routes = [NSMutableArray arrayWithCapacity:events.count];
  for (NSUInteger index = 0; index < events.count; index++) {
    CGEventRef queuedEvent = StoredEvent(events, index);
    RefreshEventTimestamp(queuedEvent);
    CGEventPostToPSN((void *)&processSerialNumber, queuedEvent);
    NSMutableDictionary *route = [MouseRoute(eventNames[index], pid, windowID, queuedEvent) mutableCopy];
    [route removeObjectForKey:@"post_to_pid"];
    route[@"post_route"] = @"CGEventPostToPSN";
    route[@"target_pid"] = @(pid);
    route[@"psn_high_long_of_psn"] = @(processSerialNumber.highLongOfPSN);
    route[@"psn_low_long_of_psn"] = @(processSerialNumber.lowLongOfPSN);
    [routes addObject:route];
    if (index == 1) {
      usleep(80000);
      [samples addObject:Sample(@"holding")];
    } else if (index == 0) {
      usleep(100000);
    } else if (index + 1 < events.count) {
      usleep(16000);
    }
  }
  [samples addObject:Sample(@"after")];
  ReleaseStoredEvents(events);
  CFRelease(source);
  return @{
    @"mode": @"drag-psn-probe", @"target": target, @"samples": samples,
    @"routes": routes, @"post_called": @YES, @"post_route": @"CGEventPostToPSN",
    @"target_pid": @(pid), @"roundtrip_pid": @(resolvedPID),
    @"lookup_status": @(lookupStatus), @"roundtrip_status": @(roundtripStatus),
    @"source_variant": @"private", @"global_post_called": @NO,
    @"result": @"PSN probe posted; business response requires UI verification"
  };
}

// 滚动只向已绑定 PID 投递 scroll wheel 事件，并设置匹配的窗口和局部坐标。
static NSDictionary *ScrollVariant(int pid, int windowID, int x, int y, int lines,
                                   int bx, int by, int bw, int bh, BOOL useHIDSource,
                                   BOOL includeWindowNumber, NSString *mode) {
  NSDictionary *target = ValidateTarget(pid, windowID, bx, by, bw, bh);
  if (target == nil) return Failure(mode, @"游戏窗身份、几何或最小化状态已变化/不唯一");
  if (x < bx || x >= bx + bw || y < by || y >= by + bh) return Failure(mode, @"滚动坐标超出目标窗口");
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return Failure(mode, @"系统未导出 CGEventSetWindowLocation；拒绝投递");
  CGEventSourceRef source = useHIDSource ? CGEventSourceCreate(kCGEventSourceStateHIDSystemState) : NULL;
  if (useHIDSource && source == NULL) return Failure(mode, @"无法创建 HIDSystemState event source；没有投递滚动");
  NSDictionary *before = Sample(@"before");
  NSUInteger flags = [before[@"frontmost_pid"] intValue] == pid ? 0 : NSEventModifierFlagCommand;
  CGEventRef moved = NULL;
  if (!CreateWindowMouseEvent(NSEventTypeMouseMoved, pid, windowID, x, y, bx, by, flags, setLocation, &moved))
    { if (source != NULL) CFRelease(source); return Failure(mode, @"无法创建目标窗口 mouseMoved priming 事件；没有投递滚动"); }
  PostFreshEventToPid(pid, moved);
  NSDictionary *moveRoute = MouseRoute(@"mouse_moved_prime", pid, windowID, moved);
  CFRelease(moved);
  usleep(100000);
  CGEventRef event = CGEventCreateScrollWheelEvent(source, kCGScrollEventUnitLine, 1, lines);
  if (event == NULL) {
    if (source != NULL) CFRelease(source);
    return Failure(mode, @"无法创建 scroll wheel 事件；priming 已发送，滚动状态未知");
  }
  CGEventSetIntegerValueField(event, kCGEventTargetUnixProcessID, pid);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer, windowID);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, windowID);
  if (includeWindowNumber) CGEventSetIntegerValueField(event, (CGEventField)51, windowID);
  if (flags != 0) CGEventSetFlags(event, flags);
  CGEventSetLocation(event, CGPointMake(x, y));
  setLocation((const void *)event, CGPointMake(x - bx, y - by));
  PostFreshEventToPid(pid, event);
  NSDictionary *route = @{
    @"event": @"scroll_wheel", @"post_to_pid": @(pid), @"window_id": @(windowID),
    @"event_type": @(CGEventGetType(event)),
    @"global_location": @{ @"x": @(x), @"y": @(y) },
    @"location_in_window": @{ @"x": @(x - bx), @"y": @(y - by) },
    @"lines": @(lines),
    @"delta_axis_1": @(CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis1)),
    @"fixed_delta_axis_1": @(CGEventGetIntegerValueField(event, kCGScrollWheelEventFixedPtDeltaAxis1)),
    @"point_delta_axis_1": @(CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis1)),
    @"continuous": @(CGEventGetIntegerValueField(event, kCGScrollWheelEventIsContinuous)),
    @"scroll_phase": @(CGEventGetIntegerValueField(event, kCGScrollWheelEventScrollPhase)),
    @"momentum_phase": @(CGEventGetIntegerValueField(event, kCGScrollWheelEventMomentumPhase)),
    @"source_state_id": @(CGEventGetIntegerValueField(event, kCGEventSourceStateID)),
    @"field_51": @(CGEventGetIntegerValueField(event, (CGEventField)51)),
    @"window_field_91": @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer)),
    @"window_field_92": @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent)),
    @"window_number_probe": @(includeWindowNumber),
    @"field_55": @(CGEventGetIntegerValueField(event, (CGEventField)55)),
    @"field_108": @(CGEventGetIntegerValueField(event, (CGEventField)108)),
    @"flags": @(CGEventGetFlags(event))
  };
  usleep(120000);
  NSArray *samples = @[before, Sample(@"after")];
  CFRelease(event);
  if (source != NULL) CFRelease(source);
  return @{ @"mode": mode, @"target": target, @"samples": samples,
    @"routes": @[moveRoute, route], @"post_to_pid": @(pid),
    @"source_variant": useHIDSource ? @"hid_system" : @"nsevent_default",
    @"result": @"posted; business response requires UI verification" };
}

// 生产滚动保持 nil source 的现有行为。
static NSDictionary *Scroll(int pid, int windowID, int x, int y, int lines,
                            int bx, int by, int bw, int bh) {
  return ScrollVariant(pid, windowID, x, y, lines, bx, by, bw, bh, NO, NO, @"scroll");
}

// 独立验证 scroll wheel 使用 HIDSystemState source，其余窗口路由和预热保持一致。
static NSDictionary *ScrollSourceProbe(int pid, int windowID, int x, int y, int lines,
                                       int bx, int by, int bw, int bh) {
  return ScrollVariant(pid, windowID, x, y, lines, bx, by, bw, bh, YES, NO, @"scroll-source-probe");
}

// 单因素滚动候选：在已测 HID source 路由上仅增加 field 51 窗口号。
static NSDictionary *ScrollWindowProbe(int pid, int windowID, int x, int y, int lines,
                                       int bx, int by, int bw, int bh) {
  return ScrollVariant(pid, windowID, x, y, lines, bx, by, bw, bh, YES, YES, @"scroll-window-probe");
}

// 在已绑定的唯一 AX 窗口上校准位置和尺寸，不激活、提升或切换 Space。
static NSDictionary *Fit(int pid, int windowID, int x, int y, int width, int height) {
  NSArray *initialWindows = DiscoverGameWindows();
  NSDictionary *initial = initialWindows.count == 1 ? initialWindows[0] : nil;
  NSDictionary *target = initial == nil ? nil : ValidateTarget(pid, windowID,
    (int)[initial[@"x"] intValue], (int)[initial[@"y"] intValue],
    (int)[initial[@"width"] intValue], (int)[initial[@"height"] intValue]);
  if (target == nil || [target[@"pid"] intValue] != pid || [target[@"window_id"] intValue] != windowID)
    return Failure(@"fit", @"校准前窗口身份不唯一或已变化");
  AXUIElementRef application = AXUIElementCreateApplication(pid);
  if (application == NULL) return Failure(@"fit", @"无法打开目标 AX application");
  AXUIElementSetMessagingTimeout(application, 0.75f);
  id rawWindows = CopyAXValue(application, kAXWindowsAttribute, NULL);
  NSArray *windows = [rawWindows isKindOfClass:[NSArray class]] ? rawWindows : @[];
  NSMutableArray *elements = [NSMutableArray array], *sources = [NSMutableArray array];
  for (id candidate in windows) AddUniqueWindow(elements, sources, candidate, @"ax_windows");
  AddUniqueWindow(elements, sources, CopyAXValue(application, kAXFocusedWindowAttribute, NULL), @"focused_window");
  AddUniqueWindow(elements, sources, CopyAXValue(application, kAXMainWindowAttribute, NULL), @"main_window");
  AXUIElementRef chosen = NULL;
  for (id element in elements) {
    NSDictionary *details = DescribeAXWindow((__bridge AXUIElementRef)element);
    if ([details[@"title"] containsString:kGameTitle] && [details[@"minimized_known"] boolValue] &&
        ![details[@"minimized"] boolValue] && Near([details[@"x"] doubleValue], [target[@"x"] doubleValue]) &&
        Near([details[@"y"] doubleValue], [target[@"y"] doubleValue]) &&
        Near([details[@"width"] doubleValue], [target[@"width"] doubleValue]) &&
        Near([details[@"height"] doubleValue], [target[@"height"] doubleValue])) {
      if (chosen != NULL) { CFRelease(application); return Failure(@"fit", @"AX 校准目标不唯一"); }
      chosen = (__bridge AXUIElementRef)element;
    }
  }
  if (chosen == NULL) { CFRelease(application); return Failure(@"fit", @"找不到已绑定的 AX 游戏窗口"); }
  CGPoint position = CGPointMake(x, y);
  CGSize size = CGSizeMake(width, height);
  AXValueRef positionValue = AXValueCreate(kAXValueCGPointType, &position);
  AXValueRef sizeValue = AXValueCreate(kAXValueCGSizeType, &size);
  AXError positionError = positionValue == NULL ? kAXErrorFailure : AXUIElementSetAttributeValue(chosen, kAXPositionAttribute, positionValue);
  AXError sizeError = sizeValue == NULL ? kAXErrorFailure : AXUIElementSetAttributeValue(chosen, kAXSizeAttribute, sizeValue);
  if (positionValue != NULL) CFRelease(positionValue);
  if (sizeValue != NULL) CFRelease(sizeValue);
  CFRelease(application);
  if (positionError != kAXErrorSuccess || sizeError != kAXErrorSuccess)
    return @{ @"mode": @"fit", @"position_error": @(positionError), @"size_error": @(sizeError),
      @"partial_state_possible": @(positionError == kAXErrorSuccess || sizeError == kAXErrorSuccess),
      @"error": @"AX position/size setter 失败；未执行 activate、raise 或回滚" };
  NSArray *after = @[];
  BOOL verified = NO;
  for (int attempt = 0; attempt <= 20; attempt++) {
    after = DiscoverGameWindows();
    if (after.count == 1 && [after[0][@"pid"] intValue] == pid &&
        [after[0][@"window_id"] intValue] == windowID &&
        [after[0][@"cg_matches"] intValue] == 1 &&
        [after[0][@"minimized_known"] boolValue] && ![after[0][@"minimized"] boolValue] &&
        Near([after[0][@"x"] doubleValue], x) && Near([after[0][@"y"] doubleValue], y) &&
        Near([after[0][@"width"] doubleValue], width) && Near([after[0][@"height"] doubleValue], height)) {
      verified = YES;
      break;
    }
    if (attempt < 20) usleep(50000);
  }
  if (!verified)
    return @{ @"mode": @"fit", @"position_error": @(positionError), @"size_error": @(sizeError),
      @"partial_state_possible": @YES,
      @"error": @"AX setter 已调用，但 1 秒只读重新枚举未确认新几何；未重发 setter" };
  return @{ @"mode": @"fit", @"target": after[0], @"position_error": @(positionError), @"size_error": @(sizeError) };
}

// 只报告协议和所编译 helper 的操作集合，不查询桌面或投递输入。
static NSDictionary *Capabilities(void) {
  return @{ @"mode": @"capabilities", @"protocol": kProtocol, @"resource": kResource,
    @"operations": @[ @"check-bound", @"click-bound", @"drag-bound", @"inspect", @"fit", @"click", @"drag", @"scroll",
      @"drag-delta-probe", @"drag-source-probe", @"scroll-source-probe", @"scroll-window-probe",
      @"event-diff-self-test", @"drag-raw-probe", @"psn-self-test", @"drag-psn-probe",
      @"observe-target-input", @"window-owner-self-test", @"drag-owner-field-probe",
      @"drag-routing-flags-probe", @"raw-timestamp-self-test", @"drag-hid-mirror-probe",
      @"drag-natural", @"drag-natural-flag" ] };
}

// 严格解析十进制参数，拒绝缺失、溢出和尾随字符。
static BOOL ParseInt(const char *text, int *value) {
  if (text == NULL || value == NULL || *text == '\0') return NO;
  char *end = NULL;
  long parsed = strtol(text, &end, 10);
  if (end == text || *end != '\0' || parsed < INT_MIN || parsed > INT_MAX) return NO;
  *value = (int)parsed;
  return YES;
}

// 中文 CLI 入口保留生产操作与诊断候选的显式分界，离线 self-test 不进入窗口探测。
#ifdef ZF_ENABLE_OCR
static int read_text(const char *path, CGRect region) {
  @autoreleasepool {
    NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]];
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithURL:url options:@{}];
    VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] init];
    request.regionOfInterest = region;
    request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
    request.recognitionLanguages = @[@"zh-Hans", @"en-US"];
    if (![handler performRequests:@[request] error:NULL]) return 5;
    for (VNRecognizedTextObservation *result in request.results) {
      VNRecognizedText *candidate = [[result topCandidates:1] firstObject];
      if (candidate) puts(candidate.string.UTF8String);
    }
    return 0;
  }
}

#endif

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    NSString *mode = argc > 1 ? [NSString stringWithUTF8String:argv[1]] : @"";
    if ([mode isEqualToString:@"capabilities"] && argc == 2) { WriteJSON(Capabilities()); return 0; }
    if ([mode isEqualToString:@"event-diff-self-test"] && argc == 2) {
      NSDictionary *payload = OfflineEventDiffSelfTest();
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"raw-timestamp-self-test"] && argc == 2) {
      NSDictionary *payload = RawTimestampSelfTest();
      WriteJSON(payload); return [payload[@"passed"] boolValue] ? 0 : 1;
    }
    if ([mode isEqualToString:@"psn-self-test"] && argc == 2) {
      NSDictionary *payload = PSNRoundtripSelfTest();
      WriteJSON(payload); return [payload[@"passed"] boolValue] ? 0 : 1;
    }
#ifdef ZF_ENABLE_OCR
    // 商城免费金币检查只读取绑定窗口截图中的卡片区域。
    if ([mode isEqualToString:@"read-text"] && argc == 9) {
      int rect[6];
      for (int i = 0; i < 6; i++) if (!ParseInt(argv[i+3], &rect[i])) return 2;
      double x = rect[0], y = rect[1], w = rect[2], h = rect[3], width = rect[4], height = rect[5];
      if (x < 0 || y < 0 || w <= 0 || h <= 0 || x+w > width || y+h > height) return 2;
      return read_text(argv[2], CGRectMake(x/width, 1-(y+h)/height, w/width, h/height));
    }
#endif
    if ([mode isEqualToString:@"inspect"] && argc == 2) { WriteJSON(Inspect()); return 0; }
    int values[11] = {0};
    if ([mode isEqualToString:@"observe-target-input"] && argc == 8) {
      for (int i = 0; i < 6; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = ObserveTargetInput(values[0], values[1], values[2], values[3], values[4], values[5]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"window-owner-self-test"] && argc == 8) {
      for (int i = 0; i < 6; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = WindowOwnerSelfTest(values[0], values[1], values[2], values[3], values[4], values[5]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    // 只读校验/定向点击：参数末尾连接ID来自本次初始严格识别，不自动重新绑定。
    if ([mode isEqualToString:@"check-bound"] && argc == 9) {
      for (int i=0;i<7;i++) if (!ParseInt(argv[i+2], &values[i])) { WriteJSON(Failure(mode,@"参数格式错误")); return 2; }
      NSDictionary *target=ValidateBoundTarget(values[0],values[1],values[2],values[3],values[4],values[5],values[6]);
      WriteJSON(target ? @{ @"mode":mode, @"target":target } : Failure(mode,@"绑定窗口owner、标题或几何无法核验；未投递")); return target ? 0 : 1;
    }
    if ([mode isEqualToString:@"click-bound"] && argc == 11) {
      for (int i=0;i<9;i++) if (!ParseInt(argv[i+2], &values[i])) { WriteJSON(Failure(mode,@"参数格式错误")); return 2; }
      if(values[8]<=0) { WriteJSON(Failure(mode,@"缺少绑定owner连接；未投递")); return 1; }
      NSDictionary *payload=ClickWithBinding(values[0],values[1],values[2],values[3],values[4],values[5],values[6],values[7],values[8]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"click"] && argc == 10) {
      for (int i = 0; i < 8; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = Click(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"drag-bound"] && argc == 13) {
      for (int i=0;i<11;i++) if (!ParseInt(argv[i+2], &values[i])) { WriteJSON(Failure(mode,@"参数格式错误")); return 2; }
      NSDictionary *payload = DragBound(values[0], values[1], values[2], values[3], values[4], values[5],
                                        values[6], values[7], values[8], values[9], values[10]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"drag"] && argc == 12) {
      for (int i = 0; i < 10; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = Drag(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7], values[8], values[9]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if (([mode isEqualToString:@"drag-natural"] || [mode isEqualToString:@"drag-natural-flag"]) && argc == 12) {
      for (int i = 0; i < 10; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      BOOL buttonFlag = [mode isEqualToString:@"drag-natural-flag"];
      NSDictionary *payload = DragNaturalProbe(values[0], values[1], values[2], values[3], values[4],
                                               values[5], values[6], values[7], values[8], values[9],
                                               buttonFlag, mode);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"drag-owner-field-probe"] && argc == 12) {
      for (int i = 0; i < 10; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = DragOwnerFieldProbe(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7], values[8], values[9]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"drag-routing-flags-probe"] && argc == 13) {
      for (int i = 0; i < 11; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = DragRoutingFlagsProbe(values[0], values[1], values[2], values[3], values[4], values[5],
        values[6], values[7], values[8], values[9], values[10]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"drag-hid-mirror-probe"] && argc == 13) {
      for (int i = 0; i < 11; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = DragHIDMirrorProbe(values[0], values[1], values[2], values[3], values[4], values[5],
        values[6], values[7], values[8], values[9], values[10]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"drag-delta-probe"] && argc == 12) {
      for (int i = 0; i < 10; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = DragDeltaProbe(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7], values[8], values[9]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"drag-source-probe"] && argc == 12) {
      for (int i = 0; i < 10; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = DragSourceProbe(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7], values[8], values[9]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"drag-raw-probe"] && argc == 12) {
      for (int i = 0; i < 10; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = DragRawProbe(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7], values[8], values[9]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"drag-psn-probe"] && argc == 12) {
      for (int i = 0; i < 10; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = DragPSNProbe(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7], values[8], values[9]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"scroll"] && argc == 11) {
      for (int i = 0; i < 9; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = Scroll(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7], values[8]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"scroll-source-probe"] && argc == 11) {
      for (int i = 0; i < 9; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = ScrollSourceProbe(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7], values[8]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"scroll-window-probe"] && argc == 11) {
      for (int i = 0; i < 9; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = ScrollWindowProbe(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7], values[8]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    if ([mode isEqualToString:@"fit"] && argc == 8) {
      for (int i = 0; i < 6; i++) if (!ParseInt(argv[i + 2], &values[i])) { WriteJSON(Failure(mode, @"参数格式错误")); return 2; }
      NSDictionary *payload = Fit(values[0], values[1], values[2], values[3], values[4], values[5]);
      WriteJSON(payload); return payload[@"error"] == nil ? 0 : 1;
    }
    WriteJSON(Failure(mode, @"用法：capabilities | event-diff-self-test | raw-timestamp-self-test | psn-self-test | inspect | window-owner-self-test pid window_id bounds_x bounds_y bounds_width bounds_height | observe-target-input pid window_id bounds_x bounds_y bounds_width bounds_height | fit pid window_id x y width height | click pid window_id x y bounds_x bounds_y bounds_width bounds_height | drag pid window_id x1 y1 x2 y2 bounds_x bounds_y bounds_width bounds_height | drag-delta-probe/drag-source-probe/drag-raw-probe/drag-psn-probe/drag-owner-field-probe pid window_id x1 y1 x2 y2 bounds_x bounds_y bounds_width bounds_height | drag-routing-flags-probe/drag-hid-mirror-probe pid window_id x1 y1 x2 y2 bounds_x bounds_y bounds_width bounds_height observed_field101_value | scroll/scroll-source-probe/scroll-window-probe pid window_id x y lines bounds_x bounds_y bounds_width bounds_height"));
    return 2;
  }
}
