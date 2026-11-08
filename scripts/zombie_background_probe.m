#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <dlfcn.h>
#import <unistd.h>

static NSString *const kGameTitle = @"向僵尸开炮";

// 按已查验的本机参考实现声明私有 SPI 签名；运行时解析失败时必须拒绝输入。
typedef void (*CGEventSetWindowLocationFunction)(const void *event, CGPoint location);

// 只从已加载系统库解析精确符号名，不静态链接，也不替换为前台或全局输入。
static CGEventSetWindowLocationFunction ResolveCGEventSetWindowLocation(void) {
  void *symbol = dlsym(RTLD_DEFAULT, "CGEventSetWindowLocation");
  if (symbol == NULL) return NULL;
  CGEventSetWindowLocationFunction function = NULL;
  memcpy(&function, &symbol, sizeof(function));
  return function;
}

// 读取当前前台应用标识，作为后台投递前后的观察证据。
static NSDictionary *FrontmostApplication(void) {
  NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
  if (app == nil) return @{@"pid": @0, @"name": @"", @"bundle": @""};
  return @{
    @"pid": @(app.processIdentifier),
    @"name": app.localizedName ?: @"",
    @"bundle": app.bundleIdentifier ?: @""
  };
}

// 读取当前光标位置，不创建或投递任何鼠标事件。
static NSDictionary *CursorPosition(void) {
  CGEventRef event = CGEventCreate(NULL);
  if (event == NULL) return @{@"x": @0, @"y": @0};
  CGPoint point = CGEventGetLocation(event);
  CFRelease(event);
  return @{@"x": @(point.x), @"y": @(point.y)};
}

// 在每个采样点同时记录前台 PID 和光标位置。
static NSDictionary *Sample(void) {
  return @{@"frontmost": FrontmostApplication(), @"cursor": CursorPosition()};
}

// 给观测值标注阶段，供合成激活流程保留完整前台和光标证据。
static NSDictionary *SampleWithPhase(NSString *phase) {
  NSDictionary *sample = Sample();
  return @{@"phase": phase, @"frontmost": sample[@"frontmost"], @"cursor": sample[@"cursor"]};
}

// 比较阶段样本与点击前基线；发现前台或光标变化时停止尚未发送的点击。
static BOOL SamplesStable(NSDictionary *baseline, NSArray<NSDictionary *> *samples) {
  for (NSDictionary *sample in samples) {
    if (![sample[@"frontmost"][@"pid"] isEqual:baseline[@"frontmost"][@"pid"]] ||
        ![sample[@"cursor"][@"x"] isEqual:baseline[@"cursor"][@"x"]] ||
        ![sample[@"cursor"][@"y"] isEqual:baseline[@"cursor"][@"y"]]) return NO;
  }
  return YES;
}

// 允许 AX 与 CoreGraphics 矩形在半点以内的表示差异。
static BOOL Near(CGFloat a, CGFloat b) { return fabs(a - b) < 0.5; }

// 读取 AX 属性并在调用方负责时限与属性名，保留原始 AX 错误码供 inspect 诊断。
static id CopyAXAttribute(AXUIElementRef element, CFStringRef attribute, AXError *error) {
  CFTypeRef rawValue = NULL;
  AXError result = AXUIElementCopyAttributeValue(element, attribute, &rawValue);
  if (error != NULL) *error = result;
  if (result != kAXErrorSuccess || rawValue == NULL) {
    if (rawValue != NULL) CFRelease(rawValue);
    return nil;
  }
  return CFBridgingRelease(rawValue);
}

// 只读一个 AX 窗口的原始标题与位置/尺寸，并保留每个字段的 AX 错误码。
static NSDictionary *DescribeAXWindow(AXUIElementRef window) {
  AXUIElementSetMessagingTimeout(window, 0.75f);
  AXError titleError = kAXErrorSuccess;
  AXError positionError = kAXErrorSuccess;
  AXError sizeError = kAXErrorSuccess;
  AXError minimizedError = kAXErrorSuccess;
  id rawTitle = CopyAXAttribute(window, kAXTitleAttribute, &titleError);
  id rawPosition = CopyAXAttribute(window, kAXPositionAttribute, &positionError);
  id rawSize = CopyAXAttribute(window, kAXSizeAttribute, &sizeError);
  id rawMinimized = CopyAXAttribute(window, kAXMinimizedAttribute, &minimizedError);
  NSString *title = [rawTitle isKindOfClass:[NSString class]] ? rawTitle : @"";
  CGPoint position = CGPointZero;
  CGSize size = CGSizeZero;
  BOOL validPosition = rawPosition != nil && CFGetTypeID((__bridge CFTypeRef)rawPosition) == AXValueGetTypeID() &&
                       AXValueGetValue((__bridge AXValueRef)rawPosition, kAXValueCGPointType, &position);
  BOOL validSize = rawSize != nil && CFGetTypeID((__bridge CFTypeRef)rawSize) == AXValueGetTypeID() &&
                   AXValueGetValue((__bridge AXValueRef)rawSize, kAXValueCGSizeType, &size);
  BOOL minimizedKnown = [rawMinimized isKindOfClass:[NSNumber class]];
  id minimized = minimizedKnown ? @([rawMinimized boolValue]) : [NSNull null];
  id geometry = validPosition && validSize ? @{
    @"x": @(position.x), @"y": @(position.y),
    @"width": @(size.width), @"height": @(size.height)
  } : [NSNull null];
  return @{
    @"title": title,
    @"title_error": @(titleError),
    @"position_error": @(positionError),
    @"size_error": @(sizeError),
    @"minimized_error": @(minimizedError),
    @"minimized_known": @(minimizedKnown),
    @"minimized": minimized,
    @"geometry_valid": @(validPosition && validSize),
    @"geometry": geometry
  };
}

// 合并 AXWindows 与 focused/main 返回的重复 AX 元素，并记录每个元素的来源。
static NSUInteger AddUniqueAXWindow(NSMutableArray *windows, NSMutableArray *sources, id candidate,
                                    NSString *source) {
  AXUIElementRef candidateElement = (__bridge AXUIElementRef)candidate;
  for (NSUInteger index = 0; index < windows.count; index++) {
    id existing = windows[index];
    if (!CFEqual((__bridge CFTypeRef)existing, (CFTypeRef)candidateElement)) continue;
    NSMutableArray *knownSources = sources[index];
    if (![knownSources containsObject:source]) [knownSources addObject:source];
    return index;
  }
  [windows addObject:candidate];
  [sources addObject:[NSMutableArray arrayWithObject:source]];
  return windows.count - 1;
}

// 找到 focused/main 引用对应的已去重窗口索引，未找到时返回 NSNotFound。
static NSUInteger IndexOfAXWindow(NSArray *windows, id candidate) {
  if (candidate == nil || CFGetTypeID((__bridge CFTypeRef)candidate) != AXUIElementGetTypeID()) return NSNotFound;
  for (NSUInteger index = 0; index < windows.count; index++) {
    if (CFEqual((__bridge CFTypeRef)windows[index], (__bridge CFTypeRef)candidate)) return index;
  }
  return NSNotFound;
}

// 只读输出 focused/main 查询状态，并引用其对应的窗口诊断，不额外作为可点击目标。
static NSDictionary *WindowAttributeDiagnostic(AXError queryError, id candidate,
                                               NSArray *windows, NSArray<NSDictionary *> *details) {
  if (queryError != kAXErrorSuccess || candidate == nil) {
    return @{@"query_error": @(queryError), @"window": [NSNull null]};
  }
  NSUInteger index = IndexOfAXWindow(windows, candidate);
  if (index == NSNotFound) {
    return @{@"query_error": @(queryError), @"window": [NSNull null], @"value_is_ax_element": @NO};
  }
  return @{@"query_error": @(queryError), @"window": details[index], @"value_is_ax_element": @YES};
}

// 输出一个微信候选 PID 的所有 CGWindowList 窗口，不按可见性或层级过滤诊断项。
static NSArray<NSDictionary *> *DescribeCGWindows(NSArray<NSDictionary *> *windowInfo, int pid) {
  NSMutableArray *diagnostics = [NSMutableArray array];
  for (NSDictionary *info in windowInfo) {
    if ([info[(id)kCGWindowOwnerPID] intValue] != pid) continue;
    NSDictionary *boundsDictionary = info[(id)kCGWindowBounds];
    CGRect bounds = CGRectZero;
    BOOL validBounds = boundsDictionary != nil &&
                       CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)boundsDictionary, &bounds);
    id geometry = validBounds ? @{
      @"x": @(bounds.origin.x), @"y": @(bounds.origin.y),
      @"width": @(bounds.size.width), @"height": @(bounds.size.height)
    } : [NSNull null];
    [diagnostics addObject:@{
      @"window_id": info[(id)kCGWindowNumber] ?: @0,
      @"title": info[(id)kCGWindowName] ?: @"",
      @"onscreen": info[(id)kCGWindowIsOnscreen] ?: @NO,
      @"layer": info[(id)kCGWindowLayer] ?: @0,
      @"geometry_valid": @(validBounds),
      @"geometry": geometry
    }];
  }
  return diagnostics;
}

// 只枚举 WeChat/WeApp 候选进程，严格按原有 AX 标题、几何和 CGWindow 映射生成可选游戏窗。
static NSArray<NSDictionary *> *GameWindows(NSString **errorText,
                                            NSMutableArray<NSDictionary *> *processDiagnostics,
                                            BOOL *cgWindowListAvailable) {
  CFArrayRef rawInfo = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
  if (cgWindowListAvailable != NULL) *cgWindowListAvailable = rawInfo != NULL;
  NSArray *windowInfo = rawInfo == NULL ? @[] : CFBridgingRelease(rawInfo);
  NSMutableArray *matches = [NSMutableArray array];
  int errors = 0;

  for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
    NSString *bundle = app.bundleIdentifier ?: @"";
    NSString *name = app.localizedName ?: @"";
    BOOL isWechat = [name isEqualToString:@"微信"] || [name isEqualToString:@"WeChat"] ||
                    [name isEqualToString:@"Weixin"] || [bundle containsString:@"com.tencent.xin"] ||
                    [bundle containsString:@"com.tencent.wechat"] || [bundle containsString:@"com.tencent.flue"];
    if (!isWechat || app.processIdentifier <= 0) continue;

    AXUIElementRef application = AXUIElementCreateApplication(app.processIdentifier);
    if (application == NULL) {
      errors++;
      [processDiagnostics addObject:@{
        @"pid": @(app.processIdentifier), @"name": name, @"bundle": bundle,
        @"ax_application_created": @NO, @"ax_windows_query_error": [NSNull null],
        @"ax_windows_value_is_array": @NO, @"ax_windows": @[],
        @"cg_windows": DescribeCGWindows(windowInfo, app.processIdentifier),
        @"focused_window": [NSNull null], @"main_window": [NSNull null]
      }];
      continue;
    }
    AXUIElementSetMessagingTimeout(application, 0.75f);
    AXError axWindowsError = kAXErrorSuccess;
    id rawAXWindows = CopyAXAttribute(application, kAXWindowsAttribute, &axWindowsError);
    BOOL axWindowsValueIsArray = rawAXWindows != nil &&
                                 CFGetTypeID((__bridge CFTypeRef)rawAXWindows) == CFArrayGetTypeID();
    NSArray *rawAXWindowList = axWindowsValueIsArray ? rawAXWindows : @[];
    if (axWindowsError != kAXErrorSuccess || !axWindowsValueIsArray) errors++;

    NSMutableArray *windowElements = [NSMutableArray array];
    NSMutableArray *windowSources = [NSMutableArray array];
    NSMutableArray *rawAXWindowElements = [NSMutableArray array];
    for (id rawWindow in rawAXWindowList) {
      if (CFGetTypeID((__bridge CFTypeRef)rawWindow) != AXUIElementGetTypeID()) continue;
      [rawAXWindowElements addObject:rawWindow];
      AddUniqueAXWindow(windowElements, windowSources, rawWindow, @"ax_windows");
    }

    AXError focusedWindowError = kAXErrorSuccess;
    AXError mainWindowError = kAXErrorSuccess;
    id focusedWindow = CopyAXAttribute(application, kAXFocusedWindowAttribute, &focusedWindowError);
    id mainWindow = CopyAXAttribute(application, kAXMainWindowAttribute, &mainWindowError);
    BOOL focusedValueIsAXElement = focusedWindow != nil &&
        CFGetTypeID((__bridge CFTypeRef)focusedWindow) == AXUIElementGetTypeID();
    BOOL mainValueIsAXElement = mainWindow != nil &&
        CFGetTypeID((__bridge CFTypeRef)mainWindow) == AXUIElementGetTypeID();
    if (focusedValueIsAXElement) AddUniqueAXWindow(windowElements, windowSources, focusedWindow, @"focused_window");
    if (mainValueIsAXElement) AddUniqueAXWindow(windowElements, windowSources, mainWindow, @"main_window");

    NSMutableArray<NSDictionary *> *windowDetails = [NSMutableArray array];
    for (NSUInteger index = 0; index < windowElements.count; index++) {
      NSMutableDictionary *details = [DescribeAXWindow((__bridge AXUIElementRef)windowElements[index]) mutableCopy];
      details[@"sources"] = windowSources[index];
      [windowDetails addObject:details];
    }
    NSMutableArray *rawAXWindowDetails = [NSMutableArray array];
    for (id rawWindow in rawAXWindowElements) {
      NSUInteger index = IndexOfAXWindow(windowElements, rawWindow);
      if (index != NSNotFound) [rawAXWindowDetails addObject:windowDetails[index]];
    }
    NSUInteger focusedIndex = focusedValueIsAXElement ? IndexOfAXWindow(windowElements, focusedWindow) : NSNotFound;
    NSUInteger mainIndex = mainValueIsAXElement ? IndexOfAXWindow(windowElements, mainWindow) : NSNotFound;
    NSMutableDictionary *processDiagnostic = [@{
      @"pid": @(app.processIdentifier), @"name": name, @"bundle": bundle,
      @"ax_application_created": @YES,
      @"ax_windows_query_error": @(axWindowsError),
      @"ax_windows_value_is_array": @(axWindowsValueIsArray),
      @"ax_windows_list_count": @(rawAXWindowList.count),
      @"ax_windows": rawAXWindowDetails,
      @"window_candidates": windowDetails,
      @"cg_windows": DescribeCGWindows(windowInfo, app.processIdentifier),
      @"focused_window": WindowAttributeDiagnostic(focusedWindowError, focusedWindow,
                                                     windowElements, windowDetails),
      @"main_window": WindowAttributeDiagnostic(mainWindowError, mainWindow,
                                                  windowElements, windowDetails),
      @"focused_window_is_ax_element": @(focusedValueIsAXElement),
      @"main_window_is_ax_element": @(mainValueIsAXElement),
      @"focused_window_index": focusedIndex == NSNotFound ? [NSNull null] : @(focusedIndex),
      @"main_window_index": mainIndex == NSNotFound ? [NSNull null] : @(mainIndex),
      @"deduplicated_cg_window_ids": [NSMutableArray array]
    } mutableCopy];
    if (rawAXWindowList.count == 0 && windowDetails.count > 0) {
      processDiagnostic[@"focused_or_main_fallback_used"] = @YES;
    } else {
      processDiagnostic[@"focused_or_main_fallback_used"] = @NO;
    }

    NSMutableSet<NSNumber *> *seenCGWindowIDs = [NSMutableSet set];
    NSMutableArray *deduplicatedCGWindowIDs = processDiagnostic[@"deduplicated_cg_window_ids"];
    for (NSDictionary *axDetails in windowDetails) {
      NSString *title = axDetails[@"title"];
      NSDictionary *geometry = axDetails[@"geometry"];
      if (![title containsString:kGameTitle] || ![axDetails[@"geometry_valid"] boolValue] ||
          geometry == (id)[NSNull null]) continue;
      BOOL minimizedKnown = [axDetails[@"minimized_known"] boolValue];
      id minimized = axDetails[@"minimized"];
      CGFloat positionX = [geometry[@"x"] doubleValue];
      CGFloat positionY = [geometry[@"y"] doubleValue];
      CGFloat width = [geometry[@"width"] doubleValue];
      CGFloat height = [geometry[@"height"] doubleValue];

      NSMutableArray *cgMatches = [NSMutableArray array];
      BOOL onscreen = NO;
      for (NSDictionary *info in windowInfo) {
        if ([info[(id)kCGWindowOwnerPID] intValue] != app.processIdentifier) continue;
        if ([info[(id)kCGWindowLayer] intValue] != 0) continue;
        NSDictionary *rectDictionary = info[(id)kCGWindowBounds];
        CGRect rect = CGRectZero;
        if (rectDictionary == nil || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)rectDictionary, &rect)) continue;
        if (!Near(rect.origin.x, positionX) || !Near(rect.origin.y, positionY) ||
            !Near(rect.size.width, width) || !Near(rect.size.height, height)) continue;
        [cgMatches addObject:info];
        onscreen = onscreen || [info[(id)kCGWindowIsOnscreen] boolValue];
      }
      NSNumber *windowID = cgMatches.count == 1 ? cgMatches[0][(id)kCGWindowNumber] : @0;
      if (windowID.intValue > 0) {
        if ([seenCGWindowIDs containsObject:windowID]) {
          [deduplicatedCGWindowIDs addObject:windowID];
          continue;
        }
        [seenCGWindowIDs addObject:windowID];
      }
      [matches addObject:@{
        @"pid": @(app.processIdentifier), @"name": name, @"bundle": bundle,
        @"title": title, @"x": @(positionX), @"y": @(positionY),
        @"width": @(width), @"height": @(height),
        @"window_id": windowID, @"cg_matches": @(cgMatches.count),
        @"onscreen": @(onscreen), @"minimized_known": @(minimizedKnown),
        @"minimized": minimized ?: [NSNull null], @"minimized_error": axDetails[@"minimized_error"],
        @"ax_sources": axDetails[@"sources"]
      }];
    }
    [processDiagnostics addObject:processDiagnostic];
    CFRelease(application);
  }
  if (errors > 0 && matches.count == 0 && errorText != NULL) {
    *errorText = [NSString stringWithFormat:@"读取 WeChat/WeApp AX 窗口失败 (%d 个进程)", errors];
  }
  return matches;
}

// 输出只读窗口、前台应用和光标快照。
static NSDictionary *Inspect(void) {
  NSString *errorText = nil;
  NSMutableArray<NSDictionary *> *processDiagnostics = [NSMutableArray array];
  BOOL cgWindowListAvailable = NO;
  NSArray *windows = GameWindows(&errorText, processDiagnostics, &cgWindowListAvailable);
  NSMutableDictionary *payload = [@{
    @"mode": @"inspect", @"frontmost": FrontmostApplication(),
    @"cursor": CursorPosition(), @"windows": windows,
    @"cg_window_list_available": @(cgWindowListAvailable),
    @"process_diagnostics": processDiagnostics
  } mutableCopy];
  if (errorText != nil) payload[@"window_error"] = errorText;
  return payload;
}

// 生成结构化拒绝原因，供 CLI 原样显示。
static NSDictionary *ErrorPayload(NSString *message) {
  return @{@"error": message ?: @"后台输入探针失败"};
}

// 复核点击前的窗口几何仍与校准快照一致。
static BOOL SameGeometry(NSDictionary *window, int x, int y, int width, int height) {
  return [window[@"x"] intValue] == x && [window[@"y"] intValue] == y &&
         [window[@"width"] intValue] == width && [window[@"height"] intValue] == height;
}

// 将目标 PID 与窗口 ID 写入单次按下和释放事件。
static void ConfigureTargetPID(CGEventRef event, int pid) {
  CGEventSetIntegerValueField(event, kCGEventTargetUnixProcessID, pid);
}

// 写入目标 PID、窗口字段与单击状态；不使用共享 HID event tap。
static void ConfigureInputEvent(CGEventRef event, int pid, int windowID) {
  ConfigureTargetPID(event, pid);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer, windowID);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, windowID);
  CGEventSetIntegerValueField(event, kCGMouseEventClickState, 1);
}

// 按 windowlocal 候选只写入已核对的 PID、91/92、subtype 3/button 0 与局部坐标。
static void ConfigureWindowLocalEvent(CGEventRef event, int pid, int windowID,
                                      CGPoint screenPoint, CGPoint localPoint,
                                      CGEventSetWindowLocationFunction setWindowLocation) {
  ConfigureTargetPID(event, pid);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer, windowID);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, windowID);
  CGEventSetIntegerValueField(event, kCGMouseEventSubtype, 3);
  CGEventSetIntegerValueField(event, kCGMouseEventButtonNumber, 0);
  CGEventSetIntegerValueField(event, kCGMouseEventClickState, 1);
  CGEventSetLocation(event, screenPoint);
  setWindowLocation((const void *)event, localPoint);
}

// 为窗口局部坐标候选输出每个事件的实际字段与 AppKit 读回值。
static NSDictionary *WindowLocalRoute(NSString *eventName, int pid, int windowID,
                                      CGEventRef event, NSEvent *readback) {
  CGPoint global = CGEventGetLocation(event);
  CGPoint local = readback == nil ? CGPointMake(-1, -1) : readback.locationInWindow;
  return @{
    @"event": eventName, @"post_to_pid": @(pid), @"window_id": @(windowID),
    @"global_location": @{ @"x": @(global.x), @"y": @(global.y) },
    @"location_in_window": readback == nil ? @{} : @{ @"x": @(local.x), @"y": @(local.y) },
    @"window_field_91": @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer)),
    @"window_field_92": @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent)),
    @"subtype": @(CGEventGetIntegerValueField(event, kCGMouseEventSubtype)),
    @"button_number": @(CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber)),
    @"click_state": @(CGEventGetIntegerValueField(event, kCGMouseEventClickState)),
    @"flags": @(CGEventGetFlags(event)),
    @"nsevent_window_number": @(readback == nil ? -1 : readback.windowNumber)
  };
}

// 通过公开 NSEvent 构造器写入 windowNumber，再读回并明确设置全局 Quartz 坐标。
static BOOL CreateNSEventPair(int windowID, int x, int y, CGEventRef *downRef, CGEventRef *upRef,
                              NSUInteger modifierFlags, BOOL factoryLocationIsScreenPoint,
                              NSInteger *createdWindow, NSInteger *roundTripDown,
                              NSInteger *roundTripUp, NSString **errorText) {
  NSTimeInterval timestamp = NSProcessInfo.processInfo.systemUptime;
  NSPoint factoryPoint = factoryLocationIsScreenPoint ? NSMakePoint(x, y) : NSZeroPoint;
  NSEvent *downEvent = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                         location:factoryPoint modifierFlags:modifierFlags timestamp:timestamp
                                      windowNumber:windowID context:nil eventNumber:1 clickCount:1 pressure:1.0];
  NSEvent *upEvent = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                       location:factoryPoint modifierFlags:modifierFlags timestamp:timestamp + 0.08
                                    windowNumber:windowID context:nil eventNumber:1 clickCount:1 pressure:0.0];
  if (downEvent == nil || upEvent == nil || downEvent.CGEvent == NULL || upEvent.CGEvent == NULL) {
    if (errorText != NULL) *errorText = @"AppKit 未能创建按下/释放事件";
    return NO;
  }
  CGEventRef down = downEvent.CGEvent;
  CGEventRef up = upEvent.CGEvent;
  CFRetain(down);
  CFRetain(up);
  CGPoint point = CGPointMake(x, y);
  CGEventSetLocation(down, point);
  CGEventSetLocation(up, point);
  NSEvent *downRoundTrip = [NSEvent eventWithCGEvent:down];
  NSEvent *upRoundTrip = [NSEvent eventWithCGEvent:up];
  if (createdWindow != NULL) *createdWindow = downEvent.windowNumber;
  if (roundTripDown != NULL) *roundTripDown = downRoundTrip == nil ? -1 : downRoundTrip.windowNumber;
  if (roundTripUp != NULL) *roundTripUp = upRoundTrip == nil ? -1 : upRoundTrip.windowNumber;
  *downRef = down;
  *upRef = up;
  return YES;
}

// 用公开 AppKit API 构造 ApplicationActivated 通知，并读回其类型、子类型和窗口号。
static BOOL CreateSyntheticActivationEvent(int windowID, CGEventRef *eventRef, NSInteger *roundTripWindow,
                                           NSInteger *roundTripType, NSInteger *roundTripSubtype,
                                           NSString **errorText) {
  NSEvent *created = [NSEvent otherEventWithType:NSEventTypeAppKitDefined
                                        location:NSZeroPoint modifierFlags:0
                                        timestamp:NSProcessInfo.processInfo.systemUptime
                                     windowNumber:windowID context:nil
                                          subtype:NSEventSubtypeApplicationActivated data1:0 data2:0];
  if (created == nil || created.CGEvent == NULL) {
    if (errorText != NULL) *errorText = @"AppKit 未能创建 ApplicationActivated 通知";
    return NO;
  }
  CGEventRef event = created.CGEvent;
  CFRetain(event);
  NSEvent *readback = [NSEvent eventWithCGEvent:event];
  if (roundTripWindow != NULL) *roundTripWindow = readback == nil ? -1 : readback.windowNumber;
  if (roundTripType != NULL) *roundTripType = readback == nil ? -1 : readback.type;
  if (roundTripSubtype != NULL) *roundTripSubtype = readback == nil ? -1 : readback.subtype;
  *eventRef = event;
  return YES;
}

// 用公开 NSEvent 鼠标构造器生成带窗口号的移动事件，不移动真实光标。
static BOOL CreateNSEventMouseMoved(int windowID, int x, int y, CGEventRef *eventRef,
                                    NSInteger *roundTripWindow, NSInteger *roundTripType,
                                    NSString **errorText) {
  NSEvent *created = [NSEvent mouseEventWithType:NSEventTypeMouseMoved
                                        location:NSZeroPoint modifierFlags:0
                                        timestamp:NSProcessInfo.processInfo.systemUptime
                                     windowNumber:windowID context:nil eventNumber:2 clickCount:0 pressure:0.0];
  if (created == nil || created.CGEvent == NULL) {
    if (errorText != NULL) *errorText = @"AppKit 未能创建 mouseMoved 事件";
    return NO;
  }
  CGEventRef event = created.CGEvent;
  CFRetain(event);
  CGEventSetLocation(event, CGPointMake(x, y));
  NSEvent *readback = [NSEvent eventWithCGEvent:event];
  if (roundTripWindow != NULL) *roundTripWindow = readback == nil ? -1 : readback.windowNumber;
  if (roundTripType != NULL) *roundTripType = readback == nil ? -1 : readback.type;
  *eventRef = event;
  return YES;
}

// 只检查 AppKit 构造事件能否在转为 CGEvent 后保留目标窗口，不投递输入。
static NSDictionary *CheckNSEventWindow(int pid, int windowID, int x, int y, int bx, int by, int bw, int bh) {
  NSDictionary *inspection = Inspect();
  NSArray *windows = inspection[@"windows"];
  if (windows.count != 1) return ErrorPayload(@"检查前发现多个或没有游戏窗口，拒绝继续");
  NSDictionary *target = windows[0];
  if ([target[@"pid"] intValue] != pid || [target[@"window_id"] intValue] != windowID ||
      [target[@"cg_matches"] intValue] != 1 || ![target[@"minimized_known"] boolValue] ||
      [target[@"minimized"] boolValue] ||
      !SameGeometry(target, bx, by, bw, bh) || x < bx || x >= bx + bw || y < by || y >= by + bh) {
    return ErrorPayload(@"AppKit 检查前窗口身份、坐标或几何已变化");
  }
  CGEventRef down = NULL;
  CGEventRef up = NULL;
  NSInteger createdWindow = -1;
  NSInteger roundTripDown = -1;
  NSInteger roundTripUp = -1;
  NSString *errorText = nil;
  if (!CreateNSEventPair(windowID, x, y, &down, &up, 0, NO,
                         &createdWindow, &roundTripDown, &roundTripUp, &errorText)) {
    return ErrorPayload(errorText);
  }
  NSEvent *downReadback = [NSEvent eventWithCGEvent:down];
  NSEvent *upReadback = [NSEvent eventWithCGEvent:up];
  BOOL preserved = createdWindow == windowID && roundTripDown == windowID && roundTripUp == windowID;
  CFRelease(down);
  CFRelease(up);
  return @{
    @"mode": @"check-nsevent", @"target": target,
    @"nsevent_window_number": @(createdWindow), @"roundtrip_down_window_number": @(roundTripDown),
    @"roundtrip_up_window_number": @(roundTripUp), @"window_number_preserved": @(preserved),
    @"down_location_in_window": downReadback == nil ? @{} : @{ @"x": @(downReadback.locationInWindow.x), @"y": @(downReadback.locationInWindow.y) },
    @"up_location_in_window": upReadback == nil ? @{} : @{ @"x": @(upReadback.locationInWindow.x), @"y": @(upReadback.locationInWindow.y) },
    @"post_called": @NO
  };
}

// 汇总合成激活候选的每次 PID 路由及阶段观测，不隐去部分完成的流程。
static NSDictionary *SyntheticActivationResult(NSDictionary *target, int pid, int x, int y,
                                               NSArray<NSDictionary *> *routes, NSArray<NSDictionary *> *samples,
                                               BOOL activationPosted, BOOL movePosted,
                                               BOOL downPosted, BOOL upPosted,
                                               NSDictionary *activationEvent, NSDictionary *moveEvent,
                                               NSDictionary *clickEvents, NSString *errorText) {
  NSDictionary *before = samples.firstObject;
  NSArray *laterSamples = samples.count > 1 ? [samples subarrayWithRange:NSMakeRange(1, samples.count - 1)] : @[];
  BOOL stable = before != nil && SamplesStable(before, laterSamples);
  NSDictionary *baselineCursor = before[@"cursor"] ?: @{};
  return @{
    @"mode": @"click-activated-nsevent", @"action": @"patrol_truck", @"target": target ?: @{},
    @"point": @{ @"x": @(x), @"y": @(y) }, @"routes": routes, @"samples": samples,
    @"frontmost_stable": @(stable), @"cursor_stable": @(stable),
    @"cursor_status": stable ? @"stable" : @"changed_or_user_moved",
    @"activation_post_called": @(activationPosted), @"mouse_move_post_called": @(movePosted),
    @"down_post_called": @(downPosted), @"up_post_called": @(upPosted),
    @"click_post_called": @(downPosted && upPosted),
    @"post_called": @(routes.count > 0), @"post_target_pid": @(pid),
    @"activation_event": activationEvent ?: @{}, @"mouse_moved_event": moveEvent ?: @{},
    @"click_events": clickEvents ?: @{}, @"baseline_cursor": baselineCursor,
    @"business_result": downPosted ? @"需由界面截图确认" : @"未发送点击",
    @"error": errorText ?: @""
  };
}

// 单次显式候选：合成激活、PID mouseMoved 预热 30ms、NSEvent 按下 80ms/释放。
static NSDictionary *ClickWithSyntheticActivation(int pid, int windowID, int x, int y,
                                                   int bx, int by, int bw, int bh) {
  NSDictionary *inspection = Inspect();
  NSArray *windows = inspection[@"windows"];
  if (windows.count != 1) return ErrorPayload(@"点击前发现多个或没有游戏窗口，拒绝继续");
  NSDictionary *target = windows[0];
  if ([target[@"pid"] intValue] != pid || [target[@"window_id"] intValue] != windowID ||
      [target[@"cg_matches"] intValue] != 1 || ![target[@"minimized_known"] boolValue] ||
      [target[@"minimized"] boolValue] ||
      !SameGeometry(target, bx, by, bw, bh)) return ErrorPayload(@"点击前窗口复核失败：PID、windowID 或几何已变化");
  if (windowID <= 0 || x < bx || x >= bx + bw || y < by || y >= by + bh) {
    return ErrorPayload(@"点击坐标超出已校准游戏窗口");
  }

  NSMutableArray<NSDictionary *> *routes = [NSMutableArray array];
  NSMutableArray<NSDictionary *> *samples = [NSMutableArray array];
  NSDictionary *before = SampleWithPhase(@"before");
  [samples addObject:before];
  if ([before[@"frontmost"][@"pid"] intValue] == pid) {
    return SyntheticActivationResult(target, pid, x, y, routes, samples, NO, NO, NO, NO,
                                     nil, nil, nil, @"游戏已位于前台；本模式只验证后台投递");
  }

  CGEventRef activation = NULL;
  NSInteger activationWindow = -1;
  NSInteger activationType = -1;
  NSInteger activationSubtype = -1;
  NSString *errorText = nil;
  if (!CreateSyntheticActivationEvent(windowID, &activation, &activationWindow,
                                      &activationType, &activationSubtype, &errorText)) {
    return SyntheticActivationResult(target, pid, x, y, routes, samples, NO, NO, NO, NO,
                                     nil, nil, nil, errorText);
  }
  if (activationWindow != windowID || activationType != NSEventTypeAppKitDefined ||
      activationSubtype != NSEventSubtypeApplicationActivated) {
    CFRelease(activation);
    return SyntheticActivationResult(target, pid, x, y, routes, samples, NO, NO, NO, NO,
                                     nil, nil, nil, @"合成激活事件往返字段不匹配；未投递");
  }
  ConfigureTargetPID(activation, pid);
  CGEventPostToPid(pid, activation);
  CFRelease(activation);
  [routes addObject:@{
    @"event": @"appkit_defined_application_activated", @"post_to_pid": @(pid),
    @"window_number": @(activationWindow), @"nsevent_type": @(activationType),
    @"nsevent_subtype": @(activationSubtype)
  }];

  NSDictionary *afterActivationImmediate = SampleWithPhase(@"after_activation_immediate");
  [samples addObject:afterActivationImmediate];
  usleep(150000);
  NSDictionary *afterActivation150ms = SampleWithPhase(@"after_activation_150ms");
  [samples addObject:afterActivation150ms];
  NSArray *activationSamples = @[afterActivationImmediate, afterActivation150ms];
  if (!SamplesStable(before, activationSamples)) {
    return SyntheticActivationResult(target, pid, x, y, routes, samples, YES, NO, NO, NO,
                                     @{@"window_number": @(activationWindow), @"nsevent_type": @(activationType),
                                       @"nsevent_subtype": @(activationSubtype)}, nil, nil,
                                     @"激活通知后前台或光标发生变化；已停止，不恢复现场也不继续点击");
  }

  CGEventRef move = NULL;
  NSInteger moveWindow = -1;
  NSInteger moveType = -1;
  errorText = nil;
  if (!CreateNSEventMouseMoved(windowID, x, y, &move, &moveWindow, &moveType, &errorText)) {
    return SyntheticActivationResult(target, pid, x, y, routes, samples, YES, NO, NO, NO,
                                     @{@"window_number": @(activationWindow), @"nsevent_type": @(activationType),
                                       @"nsevent_subtype": @(activationSubtype)}, nil, nil, errorText);
  }
  if (moveWindow != windowID || moveType != NSEventTypeMouseMoved) {
    CFRelease(move);
    return SyntheticActivationResult(target, pid, x, y, routes, samples, YES, NO, NO, NO,
                                     @{@"window_number": @(activationWindow), @"nsevent_type": @(activationType),
                                       @"nsevent_subtype": @(activationSubtype)}, nil, nil,
                                     @"mouseMoved 的 windowNumber 或类型往返不匹配；未投递");
  }
  ConfigureInputEvent(move, pid, windowID);
  CGEventPostToPid(pid, move);
  CGPoint moveLocation = CGEventGetLocation(move);
  CFRelease(move);
  [routes addObject:@{
    @"event": @"mouse_moved", @"post_to_pid": @(pid), @"window_number": @(moveWindow),
    @"nsevent_type": @(moveType), @"location": @{ @"x": @(moveLocation.x), @"y": @(moveLocation.y) }
  }];
  usleep(30000);
  NSDictionary *afterMouseMove = SampleWithPhase(@"after_mouse_moved_30ms");
  [samples addObject:afterMouseMove];
  NSDictionary *activationDetails = @{
    @"window_number": @(activationWindow), @"nsevent_type": @(activationType),
    @"nsevent_subtype": @(activationSubtype)
  };
  NSDictionary *moveDetails = @{
    @"window_number": @(moveWindow), @"nsevent_type": @(moveType),
    @"location": @{ @"x": @(moveLocation.x), @"y": @(moveLocation.y) }
  };
  if (!SamplesStable(before, @[afterMouseMove])) {
    return SyntheticActivationResult(target, pid, x, y, routes, samples, YES, YES, NO, NO,
                                     activationDetails, moveDetails, nil,
                                     @"mouseMoved 后前台或光标发生变化；已停止，未发送点击");
  }

  CGEventRef down = NULL;
  CGEventRef up = NULL;
  NSInteger createdWindow = -1;
  NSInteger roundTripDown = -1;
  NSInteger roundTripUp = -1;
  errorText = nil;
  if (!CreateNSEventPair(windowID, x, y, &down, &up, 0, NO, &createdWindow,
                         &roundTripDown, &roundTripUp, &errorText)) {
    return SyntheticActivationResult(target, pid, x, y, routes, samples, YES, YES, NO, NO,
                                     activationDetails, moveDetails, nil, errorText);
  }
  if (createdWindow != windowID || roundTripDown != windowID || roundTripUp != windowID) {
    CFRelease(down);
    CFRelease(up);
    return SyntheticActivationResult(target, pid, x, y, routes, samples, YES, YES, NO, NO,
                                     activationDetails, moveDetails, nil,
                                     @"NSEvent 按下/释放的 windowNumber 往返不匹配；未发送点击");
  }
  ConfigureInputEvent(down, pid, windowID);
  ConfigureInputEvent(up, pid, windowID);
  NSEvent *downReadback = [NSEvent eventWithCGEvent:down];
  NSEvent *upReadback = [NSEvent eventWithCGEvent:up];
  NSDictionary *clickDetails = @{
    @"window_number": @(createdWindow), @"roundtrip_down_window_number": @(roundTripDown),
    @"roundtrip_up_window_number": @(roundTripUp),
    @"down_location_in_window": downReadback == nil ? @{} : @{@"x": @(downReadback.locationInWindow.x), @"y": @(downReadback.locationInWindow.y)},
    @"up_location_in_window": upReadback == nil ? @{} : @{@"x": @(upReadback.locationInWindow.x), @"y": @(upReadback.locationInWindow.y)}
  };
  CGEventPostToPid(pid, down);
  [routes addObject:@{@"event": @"left_mouse_down", @"post_to_pid": @(pid), @"window_number": @(createdWindow)}];
  usleep(40000);
  [samples addObject:SampleWithPhase(@"mouse_down_held_40ms")];
  usleep(40000);
  CGEventPostToPid(pid, up);
  [routes addObject:@{@"event": @"left_mouse_up", @"post_to_pid": @(pid), @"window_number": @(createdWindow)}];
  usleep(120000);
  [samples addObject:SampleWithPhase(@"after_mouse_up_120ms")];
  CFRelease(down);
  CFRelease(up);
  return SyntheticActivationResult(target, pid, x, y, routes, samples, YES, YES, YES, YES,
                                   activationDetails, moveDetails, clickDetails, nil);
}

// 记录 window-local 候选在尚未投递时的拒绝证据，不改焦点也不重试。
static NSDictionary *WindowLocalAbort(NSDictionary *target, int pid, int x, int y, int bx, int by,
                                      NSArray<NSDictionary *> *samples, BOOL setterResolved,
                                      NSString *errorText) {
  return @{
    @"mode": @"click-windowlocal", @"action": @"patrol_truck", @"target": target ?: @{},
    @"point": @{ @"x": @(x), @"y": @(y) },
    @"local_point": @{ @"x": @(x - bx), @"y": @(y - by) },
    @"samples": samples ?: @[], @"routes": @[],
    @"window_local_setter_symbol": @"CGEventSetWindowLocation",
    @"window_local_setter_resolved": @(setterResolved),
    @"down_post_called": @NO, @"up_post_called": @NO,
    @"click_post_called": @NO, @"post_called": @NO,
    @"post_target_pid": @(pid), @"business_result": @"未发送点击",
    @"error": errorText ?: @"window-local 事件准备失败"
  };
}

// 唯一窗口复核通过后，仅对目标 PID 投递一次 80ms 按下/释放并采样副作用。
static NSDictionary *Click(int pid, int windowID, int x, int y, int bx, int by, int bw, int bh,
                           BOOL useNSEvent, BOOL useWindowLocal) {
  NSDictionary *inspection = Inspect();
  NSArray *windows = inspection[@"windows"];
  if (windows.count != 1) return ErrorPayload(@"点击前发现多个或没有游戏窗口，拒绝继续");
  NSMutableArray *targets = [NSMutableArray array];
  for (NSDictionary *window in windows) {
    if ([window[@"pid"] intValue] == pid && [window[@"window_id"] intValue] == windowID &&
        [window[@"cg_matches"] intValue] == 1 && [window[@"minimized_known"] boolValue] &&
        ![window[@"minimized"] boolValue] &&
        SameGeometry(window, bx, by, bw, bh)) [targets addObject:window];
  }
  if (windowID <= 0 || targets.count != 1) return ErrorPayload(@"点击前窗口复核失败：PID、windowID、标题或几何已变化/不唯一");
  if (x < bx || x >= bx + bw || y < by || y >= by + bh) return ErrorPayload(@"点击坐标超出已校准游戏窗口");

  NSDictionary *before = Sample();
  if ([before[@"frontmost"][@"pid"] intValue] == pid) return ErrorPayload(@"游戏当前位于前台；请先切到另一个应用再验证");
  CGEventSetWindowLocationFunction setWindowLocation = useWindowLocal ? ResolveCGEventSetWindowLocation() : NULL;
  if (useWindowLocal && setWindowLocation == NULL) {
    return WindowLocalAbort(targets[0], pid, x, y, bx, by, @[before], NO,
                            @"系统未导出 CGEventSetWindowLocation；拒绝投递，且不回退到其他路由");
  }
  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (source == NULL) return ErrorPayload(@"无法创建 CoreGraphics event source");
  CGPoint point = CGPointMake(x, y);
  CGEventRef down = NULL;
  CGEventRef up = NULL;
  NSInteger createdWindow = -1;
  NSInteger roundTripDown = -1;
  NSInteger roundTripUp = -1;
  if (useNSEvent) {
    NSString *errorText = nil;
    NSUInteger modifierFlags = useWindowLocal ? NSEventModifierFlagCommand : 0;
    if (!CreateNSEventPair(windowID, x, y, &down, &up, modifierFlags, useWindowLocal,
                           &createdWindow, &roundTripDown, &roundTripUp, &errorText)) {
      CFRelease(source);
      if (useWindowLocal) return WindowLocalAbort(targets[0], pid, x, y, bx, by, @[before], YES, errorText);
      return ErrorPayload(errorText);
    }
    if (createdWindow != windowID || roundTripDown != windowID || roundTripUp != windowID) {
      CFRelease(down);
      CFRelease(up);
      CFRelease(source);
      if (useWindowLocal) {
        return WindowLocalAbort(targets[0], pid, x, y, bx, by, @[before], YES,
                                @"NSEvent windowNumber 往返不匹配；没有投递输入");
      }
      return ErrorPayload(@"NSEvent 转为 CGEvent 后 windowNumber 未保留；没有投递输入");
    }
  } else {
    down = CGEventCreateMouseEvent(source, kCGEventLeftMouseDown, point, kCGMouseButtonLeft);
    up = CGEventCreateMouseEvent(source, kCGEventLeftMouseUp, point, kCGMouseButtonLeft);
  }
  if (down == NULL || up == NULL) {
    if (down != NULL) CFRelease(down);
    if (up != NULL) CFRelease(up);
    CFRelease(source);
    return ErrorPayload(@"无法创建鼠标按下/释放事件");
  }
  CGPoint localPoint = CGPointMake(x - bx, y - by);
  if (useWindowLocal) {
    ConfigureWindowLocalEvent(down, pid, windowID, point, localPoint, setWindowLocation);
    ConfigureWindowLocalEvent(up, pid, windowID, point, localPoint, setWindowLocation);
  } else {
    ConfigureInputEvent(down, pid, windowID);
    ConfigureInputEvent(up, pid, windowID);
  }
  int64_t underPointer = CGEventGetIntegerValueField(down, kCGMouseEventWindowUnderMousePointer);
  int64_t canHandle = CGEventGetIntegerValueField(down, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent);
  NSEvent *downReadback = useNSEvent ? [NSEvent eventWithCGEvent:down] : nil;
  NSEvent *upReadback = useNSEvent ? [NSEvent eventWithCGEvent:up] : nil;
  NSMutableArray<NSDictionary *> *routes = [NSMutableArray array];

  CGEventPostToPid(pid, down);
  [routes addObject:useWindowLocal ? WindowLocalRoute(@"left_mouse_down", pid, windowID, down, downReadback)
                                  : @{ @"event": @"left_mouse_down", @"post_to_pid": @(pid), @"window_id": @(windowID) }];
  usleep(40000);
  NSDictionary *holding = Sample();
  usleep(40000);
  CGEventPostToPid(pid, up);
  [routes addObject:useWindowLocal ? WindowLocalRoute(@"left_mouse_up", pid, windowID, up, upReadback)
                                  : @{ @"event": @"left_mouse_up", @"post_to_pid": @(pid), @"window_id": @(windowID) }];
  usleep(120000);
  NSDictionary *after = Sample();
  CFRelease(down);
  CFRelease(up);
  CFRelease(source);

  NSArray *samples = @[before, holding, after];
  NSDictionary *baselineFront = before[@"frontmost"];
  NSDictionary *baselineCursor = before[@"cursor"];
  BOOL frontStable = YES;
  BOOL cursorStable = YES;
  for (NSDictionary *sample in samples) {
    frontStable = frontStable && [sample[@"frontmost"][@"pid"] isEqual:baselineFront[@"pid"]];
    cursorStable = cursorStable && [sample[@"cursor"][@"x"] isEqual:baselineCursor[@"x"]] &&
                   [sample[@"cursor"][@"y"] isEqual:baselineCursor[@"y"]];
  }
  return @{
    @"mode": useWindowLocal ? @"click-windowlocal" : (useNSEvent ? @"click-nsevent" : @"click"),
    @"action": @"patrol_truck", @"target": targets[0],
    @"point": @{@"x": @(x), @"y": @(y)}, @"samples": samples,
    @"local_point": useWindowLocal ? @{ @"x": @(localPoint.x), @"y": @(localPoint.y) } : @{},
    @"routes": routes,
    @"frontmost_stable": @(frontStable), @"cursor_stable": @(cursorStable),
    @"cursor_status": cursorStable ? @"stable" : @"changed_or_user_moved",
    @"post_called": @YES, @"down_post_called": @YES, @"up_post_called": @YES,
    @"click_post_called": @YES, @"post_target_pid": @(pid), @"window_field_91": @(underPointer),
    @"window_field_92": @(canHandle), @"nsevent_window_number": @(createdWindow),
    @"roundtrip_down_window_number": @(roundTripDown), @"roundtrip_up_window_number": @(roundTripUp),
    @"window_local_setter_symbol": useWindowLocal ? @"CGEventSetWindowLocation" : @"",
    @"window_local_setter_resolved": @(useWindowLocal && setWindowLocation != NULL),
    @"window_local_subtype": @(useWindowLocal ? CGEventGetIntegerValueField(down, kCGMouseEventSubtype) : 0),
    @"window_local_button_number": @(useWindowLocal ? CGEventGetIntegerValueField(down, kCGMouseEventButtonNumber) : 0),
    @"window_local_command_flag": @(useWindowLocal ? ((CGEventGetFlags(down) & NSEventModifierFlagCommand) != 0) : NO),
    @"business_result": @"需由界面截图确认"
  };
}

// 仅用虚构窗口号检查 AppKit 到 CGEvent 的转换字段，不查询桌面状态或投递输入。
static NSDictionary *SelfTestNSEvent(void) {
  const int fakeWindowID = 424242;
  const int expectedX = 123;
  const int expectedY = 456;
  CGEventRef down = NULL;
  CGEventRef up = NULL;
  NSInteger createdWindow = -1;
  NSInteger roundTripDown = -1;
  NSInteger roundTripUp = -1;
  NSString *errorText = nil;
  if (!CreateNSEventPair(fakeWindowID, expectedX, expectedY, &down, &up, 0, NO,
                         &createdWindow, &roundTripDown, &roundTripUp, &errorText)) {
    return @{
      @"mode": @"self-test-nsevent", @"passed": @NO, @"posted": @NO,
      @"synthetic_window_number": @(fakeWindowID), @"error": errorText ?: @"AppKit 事件构造失败"
    };
  }

  NSEvent *downRoundTrip = [NSEvent eventWithCGEvent:down];
  NSEvent *upRoundTrip = [NSEvent eventWithCGEvent:up];
  CGPoint expectedPoint = CGPointMake(expectedX, expectedY);
  CGPoint downLocation = CGEventGetLocation(down);
  CGPoint upLocation = CGEventGetLocation(up);
  CGPoint downLocal = downRoundTrip == nil ? CGPointMake(-1, -1) : downRoundTrip.locationInWindow;
  CGPoint upLocal = upRoundTrip == nil ? CGPointMake(-1, -1) : upRoundTrip.locationInWindow;
  CGEventType downType = CGEventGetType(down);
  CGEventType upType = CGEventGetType(up);
  int64_t downClickState = CGEventGetIntegerValueField(down, kCGMouseEventClickState);
  int64_t upClickState = CGEventGetIntegerValueField(up, kCGMouseEventClickState);
  NSInteger downRoundTripWindow = downRoundTrip == nil ? -1 : downRoundTrip.windowNumber;
  NSInteger upRoundTripWindow = upRoundTrip == nil ? -1 : upRoundTrip.windowNumber;
  CGEventRef activation = NULL;
  NSInteger activationWindow = -1;
  NSInteger activationType = -1;
  NSInteger activationSubtype = -1;
  errorText = nil;
  if (!CreateSyntheticActivationEvent(fakeWindowID, &activation, &activationWindow,
                                      &activationType, &activationSubtype, &errorText)) {
    CFRelease(down);
    CFRelease(up);
    return @{@"mode": @"self-test-nsevent", @"passed": @NO, @"posted": @NO,
             @"synthetic_window_number": @(fakeWindowID), @"error": errorText ?: @"激活事件构造失败"};
  }
  NSEvent *activationRoundTrip = [NSEvent eventWithCGEvent:activation];
  CGEventRef move = NULL;
  NSInteger moveWindow = -1;
  NSInteger moveType = -1;
  errorText = nil;
  if (!CreateNSEventMouseMoved(fakeWindowID, expectedX, expectedY, &move, &moveWindow, &moveType, &errorText)) {
    CFRelease(activation);
    CFRelease(down);
    CFRelease(up);
    return @{@"mode": @"self-test-nsevent", @"passed": @NO, @"posted": @NO,
             @"synthetic_window_number": @(fakeWindowID), @"error": errorText ?: @"mouseMoved 构造失败"};
  }
  NSEvent *moveRoundTrip = [NSEvent eventWithCGEvent:move];
  CGPoint moveLocation = CGEventGetLocation(move);
  CGPoint moveLocal = moveRoundTrip == nil ? CGPointMake(-1, -1) : moveRoundTrip.locationInWindow;
  BOOL passed = downRoundTrip != nil && upRoundTrip != nil && activationRoundTrip != nil && moveRoundTrip != nil &&
                createdWindow == fakeWindowID && roundTripDown == fakeWindowID && roundTripUp == fakeWindowID &&
                downRoundTripWindow == fakeWindowID && upRoundTripWindow == fakeWindowID &&
                activationWindow == fakeWindowID && activationType == NSEventTypeAppKitDefined &&
                activationSubtype == NSEventSubtypeApplicationActivated &&
                activationRoundTrip.windowNumber == fakeWindowID &&
                activationRoundTrip.type == NSEventTypeAppKitDefined &&
                activationRoundTrip.subtype == NSEventSubtypeApplicationActivated &&
                moveWindow == fakeWindowID && moveType == NSEventTypeMouseMoved &&
                moveRoundTrip.windowNumber == fakeWindowID && moveRoundTrip.type == NSEventTypeMouseMoved &&
                CGPointEqualToPoint(downLocation, expectedPoint) && CGPointEqualToPoint(upLocation, expectedPoint) &&
                CGPointEqualToPoint(moveLocation, expectedPoint) &&
                downType == kCGEventLeftMouseDown && upType == kCGEventLeftMouseUp &&
                downRoundTrip.type == NSEventTypeLeftMouseDown && upRoundTrip.type == NSEventTypeLeftMouseUp &&
                downClickState == 1 && upClickState == 1;
  NSDictionary *result = @{
    @"mode": @"self-test-nsevent", @"passed": @(passed), @"posted": @NO,
    @"synthetic_window_number": @(fakeWindowID), @"nsevent_window_number": @(createdWindow),
    @"roundtrip_down_window_number": @(downRoundTripWindow), @"roundtrip_up_window_number": @(upRoundTripWindow),
    @"expected_point": @{ @"x": @(expectedX), @"y": @(expectedY) },
    @"down_location": @{ @"x": @(downLocation.x), @"y": @(downLocation.y) },
    @"up_location": @{ @"x": @(upLocation.x), @"y": @(upLocation.y) },
    @"down_location_in_window": @{ @"x": @(downLocal.x), @"y": @(downLocal.y) },
    @"up_location_in_window": @{ @"x": @(upLocal.x), @"y": @(upLocal.y) },
    @"down_cg_type": @(downType), @"up_cg_type": @(upType),
    @"expected_down_cg_type": @(kCGEventLeftMouseDown), @"expected_up_cg_type": @(kCGEventLeftMouseUp),
    @"down_nsevent_type": @(downRoundTrip.type), @"up_nsevent_type": @(upRoundTrip.type),
    @"down_click_state": @(downClickState), @"up_click_state": @(upClickState),
    @"activation_event": @{
      @"nsevent_type": @(activationType), @"expected_type": @(NSEventTypeAppKitDefined),
      @"nsevent_subtype": @(activationSubtype), @"expected_subtype": @(NSEventSubtypeApplicationActivated),
      @"roundtrip_window_number": @(activationRoundTrip.windowNumber)
    },
    @"mouse_moved_event": @{
      @"nsevent_type": @(moveType), @"expected_type": @(NSEventTypeMouseMoved),
      @"roundtrip_window_number": @(moveRoundTrip.windowNumber),
      @"location": @{ @"x": @(moveLocation.x), @"y": @(moveLocation.y) },
      @"location_in_window": @{ @"x": @(moveLocal.x), @"y": @(moveLocal.y) }
    }
  };
  CFRelease(activation);
  CFRelease(move);
  CFRelease(down);
  CFRelease(up);
  return result;
}

// 离线验证窗口局部 SPI 与 NSEvent 字段；只用虚构窗口号，不枚举、采样或投递。
static NSDictionary *SelfTestWindowLocal(void) {
  const int fakeWindowID = 424242;
  const int boundsX = 100;
  const int boundsY = 200;
  const int expectedX = 123;
  const int expectedY = 456;
  CGPoint expectedGlobal = CGPointMake(expectedX, expectedY);
  CGPoint expectedLocal = CGPointMake(expectedX - boundsX, expectedY - boundsY);
  CGEventSetWindowLocationFunction setWindowLocation = ResolveCGEventSetWindowLocation();
  if (setWindowLocation == NULL) {
    return @{
      @"mode": @"self-test-windowlocal", @"passed": @NO, @"posted": @NO,
      @"window_local_setter_symbol": @"CGEventSetWindowLocation",
      @"window_local_setter_resolved": @NO, @"synthetic_window_number": @(fakeWindowID),
      @"expected_global_point": @{ @"x": @(expectedX), @"y": @(expectedY) },
      @"expected_local_point": @{ @"x": @(expectedLocal.x), @"y": @(expectedLocal.y) },
      @"error": @"系统未导出 CGEventSetWindowLocation；未尝试替代路由"
    };
  }

  CGEventRef down = NULL;
  CGEventRef up = NULL;
  NSInteger createdWindow = -1;
  NSInteger roundTripDown = -1;
  NSInteger roundTripUp = -1;
  NSString *errorText = nil;
  if (!CreateNSEventPair(fakeWindowID, expectedX, expectedY, &down, &up,
                         NSEventModifierFlagCommand, YES, &createdWindow,
                         &roundTripDown, &roundTripUp, &errorText)) {
    return @{
      @"mode": @"self-test-windowlocal", @"passed": @NO, @"posted": @NO,
      @"window_local_setter_symbol": @"CGEventSetWindowLocation",
      @"window_local_setter_resolved": @YES, @"synthetic_window_number": @(fakeWindowID),
      @"error": errorText ?: @"NSEvent 事件构造失败"
    };
  }
  ConfigureWindowLocalEvent(down, 424243, fakeWindowID, expectedGlobal, expectedLocal, setWindowLocation);
  ConfigureWindowLocalEvent(up, 424243, fakeWindowID, expectedGlobal, expectedLocal, setWindowLocation);

  NSEvent *downReadback = [NSEvent eventWithCGEvent:down];
  NSEvent *upReadback = [NSEvent eventWithCGEvent:up];
  CGPoint downGlobal = CGEventGetLocation(down);
  CGPoint upGlobal = CGEventGetLocation(up);
  CGPoint downLocal = downReadback == nil ? CGPointMake(-1, -1) : downReadback.locationInWindow;
  CGPoint upLocal = upReadback == nil ? CGPointMake(-1, -1) : upReadback.locationInWindow;
  int64_t down91 = CGEventGetIntegerValueField(down, kCGMouseEventWindowUnderMousePointer);
  int64_t up91 = CGEventGetIntegerValueField(up, kCGMouseEventWindowUnderMousePointer);
  int64_t down92 = CGEventGetIntegerValueField(down, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent);
  int64_t up92 = CGEventGetIntegerValueField(up, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent);
  int64_t downSubtype = CGEventGetIntegerValueField(down, kCGMouseEventSubtype);
  int64_t upSubtype = CGEventGetIntegerValueField(up, kCGMouseEventSubtype);
  int64_t downButton = CGEventGetIntegerValueField(down, kCGMouseEventButtonNumber);
  int64_t upButton = CGEventGetIntegerValueField(up, kCGMouseEventButtonNumber);
  int64_t downClickState = CGEventGetIntegerValueField(down, kCGMouseEventClickState);
  int64_t upClickState = CGEventGetIntegerValueField(up, kCGMouseEventClickState);
  CGEventFlags downFlags = CGEventGetFlags(down);
  CGEventFlags upFlags = CGEventGetFlags(up);
  BOOL localPointMatchesExpected = CGPointEqualToPoint(downLocal, expectedLocal) &&
                                   CGPointEqualToPoint(upLocal, expectedLocal);
  BOOL passed = createdWindow == fakeWindowID && roundTripDown == fakeWindowID && roundTripUp == fakeWindowID &&
                downReadback != nil && upReadback != nil && downReadback.windowNumber == fakeWindowID &&
                upReadback.windowNumber == fakeWindowID && CGPointEqualToPoint(downGlobal, expectedGlobal) &&
                CGPointEqualToPoint(upGlobal, expectedGlobal) && down91 == fakeWindowID && up91 == fakeWindowID &&
                down92 == fakeWindowID && up92 == fakeWindowID && downSubtype == 3 && upSubtype == 3 &&
                downButton == 0 && upButton == 0 && downClickState == 1 && upClickState == 1 &&
                (downFlags & NSEventModifierFlagCommand) != 0 && (upFlags & NSEventModifierFlagCommand) != 0 &&
                CGEventGetType(down) == kCGEventLeftMouseDown && CGEventGetType(up) == kCGEventLeftMouseUp;
  NSDictionary *result = @{
    @"mode": @"self-test-windowlocal", @"passed": @(passed), @"posted": @NO,
    @"window_local_setter_symbol": @"CGEventSetWindowLocation", @"window_local_setter_resolved": @YES,
    @"synthetic_window_number": @(fakeWindowID), @"nsevent_window_number": @(createdWindow),
    @"roundtrip_down_window_number": @(roundTripDown), @"roundtrip_up_window_number": @(roundTripUp),
    @"expected_global_point": @{ @"x": @(expectedX), @"y": @(expectedY) },
    @"expected_local_point": @{ @"x": @(expectedLocal.x), @"y": @(expectedLocal.y) },
    @"down_global_location": @{ @"x": @(downGlobal.x), @"y": @(downGlobal.y) },
    @"up_global_location": @{ @"x": @(upGlobal.x), @"y": @(upGlobal.y) },
    @"down_location_in_window": @{ @"x": @(downLocal.x), @"y": @(downLocal.y) },
    @"up_location_in_window": @{ @"x": @(upLocal.x), @"y": @(upLocal.y) },
    @"local_point_matches_expected": @(localPointMatchesExpected),
    @"local_point_readback_is_observational_only": @YES,
    @"down_window_field_91": @(down91), @"up_window_field_91": @(up91),
    @"down_window_field_92": @(down92), @"up_window_field_92": @(up92),
    @"down_subtype": @(downSubtype), @"up_subtype": @(upSubtype),
    @"down_button_number": @(downButton), @"up_button_number": @(upButton),
    @"down_click_state": @(downClickState), @"up_click_state": @(upClickState),
    @"down_flags": @(downFlags), @"up_flags": @(upFlags),
    @"down_cg_type": @(CGEventGetType(down)), @"up_cg_type": @(CGEventGetType(up))
  };
  CFRelease(down);
  CFRelease(up);
  return result;
}

// 把探针结果写成 JSON，避免调试文本混入机器可读证据。
static void WriteJSON(NSDictionary *payload) {
  NSError *error = nil;
  NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:NSJSONWritingPrettyPrinted error:&error];
  if (data == nil) {
    fprintf(stderr, "JSON 编码失败：%s\n", error.localizedDescription.UTF8String);
    exit(3);
  }
  fwrite(data.bytes, 1, data.length, stdout);
  fputc('\n', stdout);
}

// CLI 入口只暴露显式点击模式；合成激活必须由调用者单独选择。
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc == 2 && strcmp(argv[1], "inspect") == 0) {
      WriteJSON(Inspect());
      return 0;
    }
    if (argc == 2 && strcmp(argv[1], "self-test-nsevent") == 0) {
      NSDictionary *result = SelfTestNSEvent();
      WriteJSON(result);
      return [result[@"passed"] boolValue] ? 0 : 1;
    }
    if (argc == 2 && strcmp(argv[1], "self-test-windowlocal") == 0) {
      NSDictionary *result = SelfTestWindowLocal();
      WriteJSON(result);
      return [result[@"passed"] boolValue] ? 0 : 1;
    }
    if (argc == 10 && strcmp(argv[1], "click-activated-nsevent") == 0) {
      int values[8];
      for (int i = 0; i < 8; i++) values[i] = atoi(argv[i + 2]);
      NSDictionary *result = ClickWithSyntheticActivation(values[0], values[1], values[2], values[3],
                                                          values[4], values[5], values[6], values[7]);
      WriteJSON(result);
      return [result[@"error"] length] > 0 ? 1 : 0;
    }
    if (argc == 10 && (strcmp(argv[1], "click") == 0 || strcmp(argv[1], "click-nsevent") == 0 ||
                       strcmp(argv[1], "click-windowlocal") == 0 || strcmp(argv[1], "check-nsevent") == 0)) {
      int values[8];
      for (int i = 0; i < 8; i++) values[i] = atoi(argv[i + 2]);
      NSDictionary *result = nil;
      if (strcmp(argv[1], "check-nsevent") == 0) {
        result = CheckNSEventWindow(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7]);
      } else {
        BOOL useWindowLocal = strcmp(argv[1], "click-windowlocal") == 0;
        BOOL useNSEvent = useWindowLocal || strcmp(argv[1], "click-nsevent") == 0;
        result = Click(values[0], values[1], values[2], values[3], values[4], values[5], values[6], values[7],
                       useNSEvent, useWindowLocal);
      }
      WriteJSON(result);
      if (strcmp(argv[1], "click-windowlocal") == 0 && ![result[@"click_post_called"] boolValue]) return 1;
      return result[@"error"] == nil ? 0 : 2;
    }
    WriteJSON(ErrorPayload(@"用法：zombie_background_probe inspect | self-test-nsevent | self-test-windowlocal | check-nsevent pid window_id x y bounds_x bounds_y bounds_width bounds_height | click[-nsevent|-windowlocal] pid window_id x y bounds_x bounds_y bounds_width bounds_height | click-activated-nsevent pid window_id x y bounds_x bounds_y bounds_width bounds_height"));
    return 2;
  }
}
