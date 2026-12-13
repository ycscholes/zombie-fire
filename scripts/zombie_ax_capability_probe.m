#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <limits.h>
#include <dlfcn.h>
#include <libproc.h>
#include <sys/proc_info.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const NSUInteger kMaximumTreeNodes = 32;
static const NSInteger kMaximumTreeDepth = 3;
static NSString *const kGameTitle = @"向僵尸开炮";
static NSString *const kNavigationChildrenAttribute = @"AXChildrenInNavigationOrder";
static NSString *const kContentsAttribute = @"AXContents";
static NSString *const kActivationPointAttribute = @"AXActivationPoint";
static NSArray<NSString *> *KnownAccessibilityFlags(void) {
  return @[ @"AXManualAccessibility", @"AXEnhancedUserInterface" ];
}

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

static NSDictionary *Failure(NSString *mode, NSString *error) {
  return @{ @"mode": mode ?: @"unknown", @"error": error ?: @"probe failed" };
}

static BOOL Near(CGFloat first, CGFloat second) { return fabs(first - second) < 0.5; }

static BOOL ParseInt(const char *text, int *value) {
  if (text == NULL || value == NULL || text[0] == '\0') return NO;
  char *end = NULL;
  long parsed = strtol(text, &end, 10);
  if (end == text || *end != '\0' || parsed < INT_MIN || parsed > INT_MAX) return NO;
  *value = (int)parsed;
  return YES;
}

typedef AXError (*AXGetWindowFunction)(AXUIElementRef, CGWindowID *);

typedef struct {
  NSDictionary *report;
  AXUIElementRef application;
  AXUIElementRef gameWindow;
} ValidatedTarget;

// 仅解析绑定目标窗口所需的私有只读 AX window-ID 查询符号。
static AXGetWindowFunction ResolveAXGetWindow(void) {
  void *symbol = dlsym(RTLD_DEFAULT, "_AXUIElementGetWindow");
  AXGetWindowFunction function = NULL;
  if (symbol != NULL) memcpy(&function, &symbol, sizeof(function));
  return function;
}

// 有界读取数组属性：先取元素数，再把单次复制限制在调用方给出的上限内。
static NSArray *CopyLimitedAttributeValues(AXUIElementRef element, CFStringRef attribute,
                                           CFIndex maxValues, CFIndex *reportedCount,
                                           AXError *countError, AXError *copyError) {
  CFIndex count = 0;
  AXError countResult = AXUIElementGetAttributeValueCount(element, attribute, &count);
  if (countError != NULL) *countError = countResult;
  if (reportedCount != NULL) *reportedCount = countResult == kAXErrorSuccess ? count : -1;
  if (countResult != kAXErrorSuccess || count <= 0 || maxValues <= 0) {
    if (copyError != NULL) *copyError = countResult == kAXErrorSuccess ? kAXErrorSuccess : countResult;
    return @[];
  }
  CFIndex boundedCount = MIN(count, maxValues);
  CFArrayRef rawValues = NULL;
  AXError result = AXUIElementCopyAttributeValues(element, attribute, 0, boundedCount, &rawValues);
  if (copyError != NULL) *copyError = result;
  if (result != kAXErrorSuccess || rawValues == NULL) {
    if (rawValues != NULL) CFRelease(rawValues);
    return @[];
  }
  NSArray *values = CFBridgingRelease(rawValues);
  if (values.count <= (NSUInteger)boundedCount) return values;
  return [values subarrayWithRange:NSMakeRange(0, (NSUInteger)boundedCount)];
}

// 仅作目标绑定：读取已知游戏标题、位置、大小和最小化状态，不把标题写入报告。
static id CopyTargetValidationValue(AXUIElementRef element, CFStringRef attribute, AXError *error) {
  CFTypeRef value = NULL;
  AXError result = AXUIElementCopyAttributeValue(element, attribute, &value);
  if (error != NULL) *error = result;
  if (result != kAXErrorSuccess || value == NULL) {
    if (value != NULL) CFRelease(value);
    return nil;
  }
  return CFBridgingRelease(value);
}

// 将 AXWindows、focused window 与 main window 合并；相同 AX element 只保留一次来源记录。
static void AddUniqueAXWindow(NSMutableArray *windows, NSMutableArray *sources,
                              id candidate, NSString *source) {
  if (candidate == nil || CFGetTypeID((__bridge CFTypeRef)candidate) != AXUIElementGetTypeID()) return;
  for (NSUInteger index = 0; index < windows.count; index++) {
    if (!CFEqual((__bridge CFTypeRef)windows[index], (__bridge CFTypeRef)candidate)) continue;
    NSMutableArray *existingSources = sources[index];
    if (![existingSources containsObject:source]) [existingSources addObject:source];
    return;
  }
  [windows addObject:candidate];
  [sources addObject:[NSMutableArray arrayWithObject:source]];
}

// 只读确认显式 PID 属于微信进程，避免对其它应用的 AX 树进行查询。
static NSRunningApplication *WechatProcess(int pid) {
  for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
    if (app.processIdentifier != pid) continue;
    NSString *bundle = app.bundleIdentifier ?: @"";
    return [bundle isEqualToString:@"com.tencent.xinWeChat"] ? app : nil;
  }
  return nil;
}

// 复刻 ValidateTarget 的只读身份/几何/最小化约束；只返回匹配元素与非内容元数据。
static ValidatedTarget ValidateTargetReadOnly(int pid, int windowID, int x, int y, int width, int height) {
  ValidatedTarget result = { nil, NULL, NULL };
  NSRunningApplication *app = WechatProcess(pid);
  if (app == nil || windowID <= 0 || width <= 0 || height <= 0) return result;

  AXGetWindowFunction getWindow = ResolveAXGetWindow();
  if (getWindow == NULL) return result;

  CFArrayRef rawInfo = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
  NSArray *windowInfo = rawInfo == NULL ? @[] : CFBridgingRelease(rawInfo);
  NSMutableArray<NSDictionary *> *cgMatches = [NSMutableArray array];
  for (NSDictionary *info in windowInfo) {
    if ([info[(id)kCGWindowOwnerPID] intValue] != pid ||
        [info[(id)kCGWindowNumber] intValue] != windowID ||
        [info[(id)kCGWindowLayer] intValue] != 0) continue;
    CGRect rect = CGRectZero;
    id bounds = info[(id)kCGWindowBounds];
    if (bounds == nil || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)bounds, &rect)) continue;
    if (!Near(rect.origin.x, x) || !Near(rect.origin.y, y) ||
        !Near(rect.size.width, width) || !Near(rect.size.height, height)) continue;
    [cgMatches addObject:info];
  }
  if (cgMatches.count != 1) return result;

  AXUIElementRef application = AXUIElementCreateApplication(pid);
  if (application == NULL) return result;
  AXUIElementSetMessagingTimeout(application, 0.75f);
  CFIndex appWindowCount = 0;
  AXError windowsCountError = kAXErrorFailure, windowsCopyError = kAXErrorFailure;
  NSArray *axWindows = CopyLimitedAttributeValues(application, kAXWindowsAttribute,
    (CFIndex)kMaximumTreeNodes, &appWindowCount, &windowsCountError, &windowsCopyError);
  AXError focusedWindowError = kAXErrorFailure, mainWindowError = kAXErrorFailure;
  id focusedWindow = CopyTargetValidationValue(application, kAXFocusedWindowAttribute, &focusedWindowError);
  id mainWindow = CopyTargetValidationValue(application, kAXMainWindowAttribute, &mainWindowError);
  NSMutableArray *candidateWindows = [NSMutableArray array];
  NSMutableArray *candidateSources = [NSMutableArray array];
  for (id candidate in axWindows) AddUniqueAXWindow(candidateWindows, candidateSources, candidate, @"AXWindows");
  AddUniqueAXWindow(candidateWindows, candidateSources, focusedWindow, @"AXFocusedWindow");
  AddUniqueAXWindow(candidateWindows, candidateSources, mainWindow, @"AXMainWindow");
  NSMutableArray *gameWindows = [NSMutableArray array];
  NSMutableArray *gameWindowSources = [NSMutableArray array];
  NSMutableSet<NSNumber *> *matchedWindowIDs = [NSMutableSet set];
  for (NSUInteger index = 0; index < candidateWindows.count; index++) {
    id candidate = candidateWindows[index];
    AXUIElementRef window = (__bridge AXUIElementRef)candidate;
    AXUIElementSetMessagingTimeout(window, 0.75f);
    CGWindowID actualWindowID = 0;
    if (getWindow(window, &actualWindowID) != kAXErrorSuccess || actualWindowID != (CGWindowID)windowID) continue;
    AXError titleError = kAXErrorFailure, positionError = kAXErrorFailure;
    AXError sizeError = kAXErrorFailure, minimizedError = kAXErrorFailure;
    id title = CopyTargetValidationValue(window, kAXTitleAttribute, &titleError);
    id positionValue = CopyTargetValidationValue(window, kAXPositionAttribute, &positionError);
    id sizeValue = CopyTargetValidationValue(window, kAXSizeAttribute, &sizeError);
    id minimizedValue = CopyTargetValidationValue(window, kAXMinimizedAttribute, &minimizedError);
    CGPoint position = CGPointZero;
    CGSize size = CGSizeZero;
    BOOL validPosition = positionError == kAXErrorSuccess && positionValue != nil &&
      CFGetTypeID((__bridge CFTypeRef)positionValue) == AXValueGetTypeID() &&
      AXValueGetValue((__bridge AXValueRef)positionValue, kAXValueCGPointType, &position);
    BOOL validSize = sizeError == kAXErrorSuccess && sizeValue != nil &&
      CFGetTypeID((__bridge CFTypeRef)sizeValue) == AXValueGetTypeID() &&
      AXValueGetValue((__bridge AXValueRef)sizeValue, kAXValueCGSizeType, &size);
    BOOL validMinimized = minimizedError == kAXErrorSuccess && [minimizedValue isKindOfClass:[NSNumber class]];
    if (titleError == kAXErrorSuccess && [title isKindOfClass:[NSString class]] &&
        [title containsString:kGameTitle] && validPosition && validSize && validMinimized &&
        ![minimizedValue boolValue] && Near(position.x, x) && Near(position.y, y) &&
        Near(size.width, width) && Near(size.height, height)) {
      NSNumber *actualWindowIDNumber = @(actualWindowID);
      if ([matchedWindowIDs containsObject:actualWindowIDNumber]) continue;
      [matchedWindowIDs addObject:actualWindowIDNumber];
      [gameWindows addObject:candidate];
      [gameWindowSources addObject:candidateSources[index]];
    }
  }
  if (gameWindows.count != 1) {
    CFRelease(application);
    return result;
  }

  NSDictionary *cg = cgMatches[0];
  AXUIElementRef gameWindow = (AXUIElementRef)CFRetain((__bridge CFTypeRef)gameWindows[0]);
  result.report = @{
    @"pid": @(pid), @"window_id": @(windowID), @"bundle": app.bundleIdentifier ?: @"",
    @"localized_name": app.localizedName ?: @"",
    @"bounds": @{ @"x": @(x), @"y": @(y), @"width": @(width), @"height": @(height) },
    @"cg_matches": @(cgMatches.count), @"ax_game_window_matches": @(gameWindows.count),
    @"ax_windows_total_count": windowsCountError == kAXErrorSuccess ? @(appWindowCount) : (id)[NSNull null],
    @"ax_windows_count_error": @(windowsCountError), @"ax_windows_copy_error": @(windowsCopyError),
    @"ax_windows_truncated": @(windowsCountError == kAXErrorSuccess && appWindowCount > (CFIndex)axWindows.count),
    @"focused_window_error": @(focusedWindowError), @"main_window_error": @(mainWindowError),
    @"ax_candidate_sources": gameWindowSources[0],
    @"onscreen": cg[(id)kCGWindowIsOnscreen] ?: @NO,
    @"minimized": @NO,
    @"target_validation": @"unique PID/window/title/geometry, unminimized"
  };
  result.application = application;
  result.gameWindow = gameWindow;
  return result;
}

// 读取属性名数组；报告保留错误码，名称只作为结构元数据输出。
static NSArray<NSString *> *CopyAttributeNames(AXUIElementRef element, AXError *error) {
  CFArrayRef rawNames = NULL;
  AXError result = AXUIElementCopyAttributeNames(element, &rawNames);
  if (error != NULL) *error = result;
  if (result != kAXErrorSuccess || rawNames == NULL) {
    if (rawNames != NULL) CFRelease(rawNames);
    return @[];
  }
  NSArray *names = CFBridgingRelease(rawNames);
  NSMutableArray<NSString *> *strings = [NSMutableArray array];
  for (id name in names) if ([name isKindOfClass:[NSString class]]) [strings addObject:name];
  return strings;
}

// 仅查询两项既知布尔属性及其可写能力，不对属性执行任何更改。
static NSDictionary *ReadBooleanCapability(AXUIElementRef element, NSString *name,
                                            NSArray<NSString *> *advertisedNames) {
  BOOL advertised = [advertisedNames containsObject:name];
  if (!advertised) {
    return @{
      @"attribute": name, @"advertised": @NO,
      @"read_error": [NSNull null], @"value_type": @"not_read",
      @"bool_value": [NSNull null], @"is_settable_error": [NSNull null],
      @"is_settable": [NSNull null]
    };
  }
  AXError readError = kAXErrorFailure;
  id value = CopyTargetValidationValue(element, (__bridge CFStringRef)name, &readError);
  NSString *type = @"other";
  id boolValue = [NSNull null];
  if (value != nil && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) {
    type = @"boolean";
    boolValue = @([value boolValue]);
  } else if (value == nil) {
    type = @"unavailable";
  }
  Boolean settable = false;
  AXError settableError = AXUIElementIsAttributeSettable(element, (__bridge CFStringRef)name, &settable);
  return @{
    @"attribute": name, @"advertised": @YES, @"read_error": @(readError),
    @"value_type": type, @"bool_value": boolValue,
    @"is_settable_error": @(settableError),
    @"is_settable": settableError == kAXErrorSuccess ? @(settable) : (id)[NSNull null]
  };
}

static NSDictionary *ReadAXTreeNode(AXUIElementRef element, NSInteger depth,
                                    NSMutableDictionary *limits, BOOL budgetReserved);

// 对一个子节点属性先读数量，再逐项以 maxValues=1 读取并立即递归，共享全树 32 节点预算。
static NSDictionary *ReadAXChildList(AXUIElementRef element, CFStringRef attribute,
                                     NSInteger depth, NSMutableDictionary *limits,
                                     BOOL attributeAdvertised) {
  if (!attributeAdvertised) {
    return @{
      @"advertised": @NO, @"child_count": [NSNull null],
      @"count_error": [NSNull null], @"values_returned": @0,
      @"copy_error": [NSNull null], @"truncated": @NO, @"children": @[]
    };
  }
  CFIndex childCount = 0;
  AXError countError = AXUIElementGetAttributeValueCount(element, attribute, &childCount);
  NSMutableArray *reports = [NSMutableArray array];
  NSUInteger returned = 0;
  AXError copyError = countError;
  BOOL truncated = NO;
  BOOL depthLimitReached = countError == kAXErrorSuccess && childCount > 0 && depth >= kMaximumTreeDepth;
  if (depthLimitReached) limits[@"depth_limit_reached"] = @YES;
  for (CFIndex index = 0; countError == kAXErrorSuccess && index < childCount &&
       depth < kMaximumTreeDepth; index++) {
    NSUInteger used = [limits[@"budget_used"] unsignedIntegerValue];
    if (used >= kMaximumTreeNodes) {
      limits[@"node_limit_reached"] = @YES;
      truncated = YES;
      break;
    }
    limits[@"budget_used"] = @(used + 1);
    CFArrayRef rawChild = NULL;
    copyError = AXUIElementCopyAttributeValues(element, attribute, index, 1, &rawChild);
    if (copyError != kAXErrorSuccess || rawChild == NULL) {
      if (rawChild != NULL) CFRelease(rawChild);
      truncated = YES;
      break;
    }
    NSArray *oneChild = CFBridgingRelease(rawChild);
    if (oneChild.count == 0) {
      truncated = YES;
      break;
    }
    returned += oneChild.count;
    id child = oneChild[0];
    if (CFGetTypeID((__bridge CFTypeRef)child) != AXUIElementGetTypeID()) continue;
    NSDictionary *report = ReadAXTreeNode((__bridge AXUIElementRef)child, depth + 1, limits, YES);
    if (report != nil) [reports addObject:report];
  }
  if (countError == kAXErrorSuccess && depth < kMaximumTreeDepth && returned < (NSUInteger)childCount)
    truncated = YES;
  return @{
    @"advertised": @YES,
    @"child_count": countError == kAXErrorSuccess ? @(childCount) : (id)[NSNull null],
    @"count_error": @(countError), @"values_returned": @(returned),
    @"copy_error": @(copyError), @"truncated": @(truncated),
    @"depth_limit_reached_here": @(depthLimitReached), @"children": reports
  };
}

// 只读取角色、子角色、两类受限子节点及 action/属性名称；action 仅列举，不执行。
static NSDictionary *ReadAXTreeNode(AXUIElementRef element, NSInteger depth,
                                    NSMutableDictionary *limits, BOOL budgetReserved) {
  if (!budgetReserved) {
    NSUInteger used = [limits[@"budget_used"] unsignedIntegerValue];
    if (used >= kMaximumTreeNodes) {
      limits[@"node_limit_reached"] = @YES;
      return nil;
    }
    limits[@"budget_used"] = @(used + 1);
  }
  NSUInteger visited = [limits[@"visited"] unsignedIntegerValue] + 1;
  limits[@"visited"] = @(visited);
  limits[@"deepest_depth"] = @(MAX([limits[@"deepest_depth"] integerValue], depth));

  AXError attributesError = kAXErrorFailure;
  NSArray<NSString *> *attributeNames = CopyAttributeNames(element, &attributesError);
  AXError roleError = kAXErrorFailure, subroleError = kAXErrorFailure;
  id role = CopyTargetValidationValue(element, kAXRoleAttribute, &roleError);
  id subrole = CopyTargetValidationValue(element, kAXSubroleAttribute, &subroleError);
  NSDictionary *children = ReadAXChildList(element, kAXChildrenAttribute, depth, limits, YES);
  NSDictionary *navigationChildren = ReadAXChildList(element,
    (__bridge CFStringRef)kNavigationChildrenAttribute, depth, limits,
    [attributeNames containsObject:kNavigationChildrenAttribute]);
  CFArrayRef rawActions = NULL;
  AXError actionsError = AXUIElementCopyActionNames(element, &rawActions);
  NSArray *actions = @[];
  if (actionsError == kAXErrorSuccess && rawActions != NULL) {
    actions = CFBridgingRelease(rawActions);
  } else if (rawActions != NULL) {
    CFRelease(rawActions);
  }
  NSMutableArray<NSString *> *actionNames = [NSMutableArray array];
  for (id action in actions) if ([action isKindOfClass:[NSString class]]) [actionNames addObject:action];
  return @{
    @"depth": @(depth),
    @"role": [role isKindOfClass:[NSString class]] ? role : (id)[NSNull null],
    @"role_error": @(roleError),
    @"subrole": [subrole isKindOfClass:[NSString class]] ? subrole : (id)[NSNull null],
    @"subrole_error": @(subroleError),
    @"attribute_names": attributeNames, @"attribute_names_error": @(attributesError),
    @"available_action_names": actionNames, @"action_names_error": @(actionsError),
    @"children": children[@"children"], @"child_count": children[@"child_count"],
    @"children_values_returned": children[@"values_returned"],
    @"children_count_error": children[@"count_error"],
    @"children_copy_error": children[@"copy_error"],
    @"children_truncated": children[@"truncated"],
    @"children_in_navigation_order_advertised": navigationChildren[@"advertised"],
    @"children_in_navigation_order": navigationChildren[@"children"],
    @"children_in_navigation_order_count": navigationChildren[@"child_count"],
    @"children_in_navigation_order_values_returned": navigationChildren[@"values_returned"],
    @"children_in_navigation_order_count_error": navigationChildren[@"count_error"],
    @"children_in_navigation_order_copy_error": navigationChildren[@"copy_error"],
    @"children_in_navigation_order_truncated": navigationChildren[@"truncated"],
    @"depth_limit_reached_here": @([children[@"depth_limit_reached_here"] boolValue] ||
      [navigationChildren[@"depth_limit_reached_here"] boolValue])
  };
}

// 离线 fixture 与实时树共用相同的节点/深度限制，但不会调用任何系统桌面或 AX 接口。
static NSDictionary *SummarizeFixtureNode(NSDictionary *fixture, NSInteger depth,
                                          NSMutableDictionary *limits) {
  NSUInteger visited = [limits[@"visited"] unsignedIntegerValue];
  if (visited >= kMaximumTreeNodes) {
    limits[@"node_limit_reached"] = @YES;
    return nil;
  }
  limits[@"visited"] = @(visited + 1);
  limits[@"deepest_depth"] = @(MAX([limits[@"deepest_depth"] integerValue], depth));
  NSArray *children = [fixture[@"children"] isKindOfClass:[NSArray class]] ? fixture[@"children"] : @[];
  BOOL depthLimitReached = depth >= kMaximumTreeDepth && children.count > 0;
  if (depthLimitReached) limits[@"depth_limit_reached"] = @YES;
  NSMutableArray *childReports = [NSMutableArray array];
  if (depth < kMaximumTreeDepth) {
    for (id child in children) {
      if ([limits[@"visited"] unsignedIntegerValue] >= kMaximumTreeNodes) {
        limits[@"node_limit_reached"] = @YES;
        break;
      }
      if (![child isKindOfClass:[NSDictionary class]]) continue;
      NSDictionary *report = SummarizeFixtureNode(child, depth + 1, limits);
      if (report != nil) [childReports addObject:report];
    }
  }
  return @{
    @"depth": @(depth), @"role": fixture[@"role"] ?: [NSNull null],
    @"subrole": fixture[@"subrole"] ?: [NSNull null],
    @"child_count": @(children.count),
    @"attribute_names": [fixture[@"attribute_names"] isKindOfClass:[NSArray class]]
      ? fixture[@"attribute_names"] : @[],
    @"available_action_names": [fixture[@"action_names"] isKindOfClass:[NSArray class]]
      ? fixture[@"action_names"] : @[],
    @"depth_limit_reached_here": @(depthLimitReached), @"children": childReports
  };
}

static NSMutableDictionary *NewLimits(void) {
  return [@{ @"visited": @0, @"budget_used": @0, @"deepest_depth": @0,
             @"node_limit_reached": @NO, @"depth_limit_reached": @NO } mutableCopy];
}

typedef int (*SLSMainConnectionIDFunction)(void);
typedef CGError (*SLSGetWindowOwnerFunction)(int, uint32_t, int *);
typedef CGError (*SLSConnectionGetPIDFunction)(int, pid_t *);
typedef CGError (*SLSGetWindowBoundsFunction)(int, uint32_t, CGRect *);

// 只读调用 SkyLight owner 查询符号；不请求/修改窗口状态，也不回退到其他路由。
static NSDictionary *SkyLightWindowOwnerEvidence(int windowID, int expectedPID) {
  void *handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL);
  if (handle == NULL) {
    return @{
      @"lookup_attempted": @YES, @"framework_loaded": @NO,
      @"symbols_resolved": @NO, @"lookup_succeeded": @NO,
      @"owner_pid": @(-1), @"owner_pid_matches_runtime": @NO,
      @"window_owner_error": @(-1), @"connection_pid_error": @(-1),
      @"window_bounds_symbol_resolved": @NO, @"window_bounds_lookup_attempted": @NO,
      @"window_bounds_error": @(-1), @"window_bounds_valid": @NO,
      @"window_bounds_coordinate_semantics": @"unclassified",
      @"window_bounds": [NSNull null]
    };
  }
  void *mainSymbol = dlsym(handle, "SLSMainConnectionID");
  void *ownerSymbol = dlsym(handle, "SLSGetWindowOwner");
  void *pidSymbol = dlsym(handle, "SLSConnectionGetPID");
  void *boundsSymbol = dlsym(handle, "SLSGetWindowBounds");
  SLSMainConnectionIDFunction mainFunction = NULL;
  SLSGetWindowOwnerFunction ownerFunction = NULL;
  SLSConnectionGetPIDFunction pidFunction = NULL;
  SLSGetWindowBoundsFunction boundsFunction = NULL;
  if (mainSymbol != NULL) memcpy(&mainFunction, &mainSymbol, sizeof(mainFunction));
  if (ownerSymbol != NULL) memcpy(&ownerFunction, &ownerSymbol, sizeof(ownerFunction));
  if (pidSymbol != NULL) memcpy(&pidFunction, &pidSymbol, sizeof(pidFunction));
  if (boundsSymbol != NULL) memcpy(&boundsFunction, &boundsSymbol, sizeof(boundsFunction));
  BOOL symbolsResolved = mainFunction != NULL && ownerFunction != NULL && pidFunction != NULL;
  int mainConnectionID = mainFunction != NULL ? mainFunction() : 0;
  int ownerConnectionID = 0;
  pid_t ownerPID = -1;
  CGError ownerError = symbolsResolved && mainConnectionID > 0
    ? ownerFunction(mainConnectionID, (uint32_t)windowID, &ownerConnectionID) : kCGErrorFailure;
  CGError pidError = ownerError == kCGErrorSuccess && ownerConnectionID > 0
    ? pidFunction(ownerConnectionID, &ownerPID) : kCGErrorFailure;
  CGRect windowBounds = CGRectZero;
  BOOL boundsLookupAttempted = mainFunction != NULL && boundsFunction != NULL && mainConnectionID > 0;
  CGError boundsError = boundsLookupAttempted
    ? boundsFunction(mainConnectionID, (uint32_t)windowID, &windowBounds) : kCGErrorFailure;
  BOOL boundsValid = boundsLookupAttempted && boundsError == kCGErrorSuccess &&
    isfinite(windowBounds.origin.x) && isfinite(windowBounds.origin.y) &&
    isfinite(windowBounds.size.width) && isfinite(windowBounds.size.height);
  BOOL succeeded = symbolsResolved && mainConnectionID > 0 && ownerError == kCGErrorSuccess &&
    ownerConnectionID > 0 && pidError == kCGErrorSuccess;
  NSDictionary *result = @{
    @"lookup_attempted": @YES, @"framework_loaded": @YES,
    @"symbols_resolved": @(symbolsResolved), @"lookup_succeeded": @(succeeded),
    @"window_id": @(windowID), @"main_connection_id": @(mainConnectionID),
    @"owner_connection_id": @(ownerConnectionID), @"owner_pid": @(ownerPID),
    @"window_owner_error": @(ownerError), @"connection_pid_error": @(pidError),
    @"owner_pid_matches_runtime": @(succeeded && ownerPID == expectedPID),
    @"window_bounds_symbol_resolved": @(boundsFunction != NULL),
    @"window_bounds_lookup_attempted": @(boundsLookupAttempted),
    @"window_bounds_error": @(boundsError), @"window_bounds_valid": @(boundsValid),
    @"window_bounds_coordinate_semantics": @"unclassified",
    @"window_bounds": boundsValid ? @{
      @"x": @(windowBounds.origin.x), @"y": @(windowBounds.origin.y),
      @"width": @(windowBounds.size.width), @"height": @(windowBounds.size.height)
    } : (id)[NSNull null]
  };
  dlclose(handle);
  return result;
}

// 只读取 AX 坐标属性并校验 AXValue 类型；不推断其屏幕或窗口局部坐标语义。
static NSDictionary *ReadAXGeometryAttribute(AXUIElementRef element, CFStringRef attribute,
                                              AXValueType expectedType) {
  AXError readError = kAXErrorFailure;
  id value = CopyTargetValidationValue(element, attribute, &readError);
  BOOL isAXValue = value != nil && CFGetTypeID((__bridge CFTypeRef)value) == AXValueGetTypeID();
  AXValueType actualType = isAXValue ? AXValueGetType((__bridge AXValueRef)value) : (AXValueType)0;
  BOOL typeMatches = isAXValue && actualType == expectedType;
  CGPoint point = CGPointZero;
  CGSize size = CGSizeZero;
  BOOL valid = NO;
  if (typeMatches && expectedType == kAXValueCGPointType)
    valid = AXValueGetValue((__bridge AXValueRef)value, kAXValueCGPointType, &point) &&
      isfinite(point.x) && isfinite(point.y);
  else if (typeMatches && expectedType == kAXValueCGSizeType)
    valid = AXValueGetValue((__bridge AXValueRef)value, kAXValueCGSizeType, &size) &&
      isfinite(size.width) && isfinite(size.height);
  NSMutableDictionary *report = [@{
    @"read_error": @(readError), @"is_ax_value": @(isAXValue),
    @"type_matches_expected": @(typeMatches), @"geometry_valid": @(valid),
    @"value_kind": expectedType == kAXValueCGPointType ? @"point" : @"size",
    @"coordinate_semantics": expectedType == kAXValueCGPointType ? @"unclassified" : (id)[NSNull null]
  } mutableCopy];
  if (valid && expectedType == kAXValueCGPointType)
    report[@"value"] = @{ @"x": @(point.x), @"y": @(point.y) };
  else if (valid && expectedType == kAXValueCGSizeType)
    report[@"value"] = @{ @"width": @(size.width), @"height": @(size.height) };
  else
    report[@"value"] = [NSNull null];
  return report;
}

// 按真实 AXValue 校验 AXActivationPoint，并只与调用方显式提供的窗口边界比较，不推断坐标变换。
static NSDictionary *ValidateActivationPointValue(id value, AXError readError, CGRect explicitBounds) {
  BOOL isAXValue = readError == kAXErrorSuccess && value != nil &&
    CFGetTypeID((__bridge CFTypeRef)value) == AXValueGetTypeID();
  AXValueType actualType = isAXValue ? AXValueGetType((__bridge AXValueRef)value) : (AXValueType)0;
  BOOL isCGPointType = isAXValue && actualType == kAXValueCGPointType;
  CGPoint point = CGPointZero;
  BOOL pointRead = isCGPointType &&
    AXValueGetValue((__bridge AXValueRef)value, kAXValueCGPointType, &point);
  BOOL pointFinite = pointRead && isfinite(point.x) && isfinite(point.y);
  CGFloat maxX = explicitBounds.origin.x + explicitBounds.size.width;
  CGFloat maxY = explicitBounds.origin.y + explicitBounds.size.height;
  BOOL boundsValid = isfinite(explicitBounds.origin.x) && isfinite(explicitBounds.origin.y) &&
    isfinite(explicitBounds.size.width) && isfinite(explicitBounds.size.height) &&
    explicitBounds.size.width > 0 && explicitBounds.size.height > 0 &&
    isfinite(maxX) && isfinite(maxY);
  BOOL insideBounds = pointFinite && boundsValid &&
    point.x >= explicitBounds.origin.x && point.x <= maxX &&
    point.y >= explicitBounds.origin.y && point.y <= maxY;
  return @{
    @"read_error": @(readError),
    @"is_ax_value": @(isAXValue),
    @"ax_value_type": isAXValue ? @(actualType) : (id)[NSNull null],
    @"is_cgpoint_type": @(isCGPointType),
    @"point_finite": @(pointFinite),
    @"point": pointFinite ? @{ @"x": @(point.x), @"y": @(point.y) } : (id)[NSNull null],
    @"explicit_window_bounds_valid": @(boundsValid),
    @"explicit_window_bounds": boundsValid ? @{
      @"x": @(explicitBounds.origin.x), @"y": @(explicitBounds.origin.y),
      @"width": @(explicitBounds.size.width), @"height": @(explicitBounds.size.height)
    } : (id)[NSNull null],
    @"inside_explicit_window_bounds": @(insideBounds),
    @"coordinate_semantics": @"unclassified"
  };
}

// 只读复制已知 AXActivationPoint 属性，实际窗口身份门由调用方先行完成。
static NSDictionary *ReadAXActivationPoint(AXUIElementRef element, CGRect explicitBounds) {
  AXError readError = kAXErrorFailure;
  id value = CopyTargetValidationValue(element,
    (__bridge CFStringRef)kActivationPointAttribute, &readError);
  return ValidateActivationPointValue(value, readError, explicitBounds);
}

// 命中节点的 AXWindow 仅在 PID/window ID 匹配后读取几何；runtime-hit 可额外读取 ActivationPoint。
static NSDictionary *ReadRuntimeAXWindowEvidence(AXUIElementRef hitElement,
                                                  int expectedPID, int expectedWindowID,
                                                  AXGetWindowFunction getWindow,
                                                  BOOL includeActivationPoint,
                                                  CGRect explicitBounds) {
  AXError windowAttributeError = kAXErrorFailure;
  id rawWindow = CopyTargetValidationValue(hitElement, kAXWindowAttribute, &windowAttributeError);
  BOOL isAXElement = rawWindow != nil && CFGetTypeID((__bridge CFTypeRef)rawWindow) == AXUIElementGetTypeID();
  AXUIElementRef axWindow = isAXElement ? (__bridge AXUIElementRef)rawWindow : NULL;
  pid_t windowPID = -1;
  AXError pidError = axWindow != NULL ? AXUIElementGetPid(axWindow, &windowPID) : kAXErrorFailure;
  CGWindowID windowID = 0;
  AXError windowIDError = axWindow != NULL && getWindow != NULL
    ? getWindow(axWindow, &windowID) : kAXErrorFailure;
  BOOL identityMatches = windowAttributeError == kAXErrorSuccess && isAXElement &&
    pidError == kAXErrorSuccess && windowIDError == kAXErrorSuccess &&
    windowPID == expectedPID && windowID == (CGWindowID)expectedWindowID;
  NSMutableDictionary *report = [@{
    @"attribute_read_error": @(windowAttributeError), @"is_ax_element": @(isAXElement),
    @"pid": pidError == kAXErrorSuccess ? @(windowPID) : (id)[NSNull null],
    @"pid_error": @(pidError),
    @"window_id": windowIDError == kAXErrorSuccess ? @(windowID) : (id)[NSNull null],
    @"window_id_error": @(windowIDError), @"identity_matches_expected": @(identityMatches),
    @"geometry_read": @NO
  } mutableCopy];
  if (!identityMatches) return report;

  AXError minimizedError = kAXErrorFailure;
  id minimizedValue = CopyTargetValidationValue(axWindow, kAXMinimizedAttribute, &minimizedError);
  BOOL minimizedIsBoolean = minimizedError == kAXErrorSuccess && minimizedValue != nil &&
    CFGetTypeID((__bridge CFTypeRef)minimizedValue) == CFBooleanGetTypeID();
  report[@"position"] = ReadAXGeometryAttribute(axWindow, kAXPositionAttribute, kAXValueCGPointType);
  report[@"size"] = ReadAXGeometryAttribute(axWindow, kAXSizeAttribute, kAXValueCGSizeType);
  if (includeActivationPoint)
    report[@"activation_point"] = ReadAXActivationPoint(axWindow, explicitBounds);
  report[@"minimized"] = @{
    @"read_error": @(minimizedError), @"is_boolean": @(minimizedIsBoolean),
    @"value": minimizedIsBoolean ? @([minimizedValue boolValue]) : (id)[NSNull null]
  };
  report[@"geometry_read"] = @YES;
  return report;
}

// 比对 runtime 路径、四层内父子链与单一窗口元数据；CG 缺记录可由 SkyLight owner 补充。
static NSDictionary *RuntimeAssociationEvidence(int runtimePID, int runtimeWindowID, int outerPID,
                                               int outerX, int outerY,
                                               int outerWidth, int outerHeight) {
  NSString *expectedPath = @"/Applications/微信.app/Contents/MacOS/WeChatAppEx.app/Contents/MacOS/WeChatAppEx";
  char processPath[PROC_PIDPATHINFO_MAXSIZE] = { 0 };
  int pathLength = runtimePID > 0 ? proc_pidpath(runtimePID, processPath, sizeof(processPath)) : 0;
  NSString *path = pathLength > 0 ? [NSString stringWithUTF8String:processPath] : nil;
  BOOL pathMatches = path != nil && [path isEqualToString:expectedPath];

  NSMutableArray *ancestry = [NSMutableArray array];
  pid_t currentPID = runtimePID;
  BOOL outerAncestorFound = NO, ancestryLookupSucceeded = runtimePID > 0 && outerPID > 0;
  for (NSUInteger depth = 0; ancestryLookupSucceeded && depth < 4; depth++) {
    struct proc_bsdinfo info = { 0 };
    int infoLength = proc_pidinfo(currentPID, PROC_PIDTBSDINFO, 0, &info, sizeof(info));
    if (infoLength < (int)sizeof(info) || info.pbi_pid != (uint32_t)currentPID) {
      ancestryLookupSucceeded = NO;
      break;
    }
    pid_t parentPID = (pid_t)info.pbi_ppid;
    [ancestry addObject:@{ @"pid": @(currentPID), @"parent_pid": @(parentPID) }];
    if (parentPID == outerPID) {
      outerAncestorFound = YES;
      break;
    }
    if (parentPID <= 0 || parentPID == currentPID) break;
    currentPID = parentPID;
  }

  CFArrayRef rawWindowInfo = runtimeWindowID > 0
    ? CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow, (CGWindowID)runtimeWindowID) : NULL;
  BOOL cgArrayIsNull = rawWindowInfo == NULL;
  NSArray *windowInfo = cgArrayIsNull ? @[] : CFBridgingRelease(rawWindowInfo);
  NSUInteger targetMatches = 0;
  NSDictionary *targetWindowMetadata = nil;
  int cgOwnerPID = -1;
  for (NSDictionary *entry in windowInfo) {
    if ([entry[(id)kCGWindowNumber] intValue] != runtimeWindowID) continue;
    targetMatches++;
    cgOwnerPID = [entry[(id)kCGWindowOwnerPID] intValue];
    CGRect bounds = CGRectZero;
    id rawBounds = entry[(id)kCGWindowBounds];
    BOOL boundsValid = rawBounds != nil &&
      CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)rawBounds, &bounds);
    if (targetMatches == 1) {
      targetWindowMetadata = @{
        @"window_id": @(runtimeWindowID), @"owner_pid": @(cgOwnerPID),
        @"bounds_valid": @(boundsValid),
        @"bounds": boundsValid ? @{
          @"x": @(bounds.origin.x), @"y": @(bounds.origin.y),
          @"width": @(bounds.size.width), @"height": @(bounds.size.height)
        } : (id)[NSNull null],
        @"onscreen": entry[(id)kCGWindowIsOnscreen] ?: @NO
      };
    } else {
      targetWindowMetadata = nil;
    }
  }
  BOOL cgOwnerMatches = targetMatches == 1 && cgOwnerPID == runtimePID;
  BOOL cgGatePasses = targetMatches == 0 || cgOwnerMatches;
  NSDictionary *skyLight = runtimeWindowID > 0
    ? SkyLightWindowOwnerEvidence(runtimeWindowID, runtimePID)
    : @{ @"lookup_attempted": @NO, @"lookup_succeeded": @NO, @"owner_pid": @(-1), @"owner_pid_matches_runtime": @NO };
  BOOL skyLightOwnerMatches = [skyLight[@"lookup_succeeded"] boolValue] &&
    [skyLight[@"owner_pid_matches_runtime"] boolValue];
  NSDictionary *slsBounds = skyLight[@"window_bounds"];
  BOOL slsBoundsMatchOuter = [skyLight[@"window_bounds_valid"] boolValue] &&
    [slsBounds isKindOfClass:[NSDictionary class]] &&
    Near([slsBounds[@"x"] doubleValue], outerX) && Near([slsBounds[@"y"] doubleValue], outerY) &&
    Near([slsBounds[@"width"] doubleValue], outerWidth) &&
    Near([slsBounds[@"height"] doubleValue], outerHeight);
  BOOL verified = pathMatches && outerAncestorFound && skyLightOwnerMatches &&
    cgGatePasses && slsBoundsMatchOuter;
  NSString *error = nil;
  if (runtimePID <= 0 || runtimeWindowID <= 0 || outerPID <= 0) error = @"invalid_explicit_runtime_identity";
  else if (!pathMatches) error = pathLength <= 0 ? @"runtime_path_unavailable" : @"runtime_path_mismatch";
  else if (!ancestryLookupSucceeded) error = @"runtime_ancestry_unavailable";
  else if (!outerAncestorFound) error = @"outer_pid_not_found_within_four_ancestors";
  else if (!skyLightOwnerMatches) error = @"skylight_window_owner_unverified_or_mismatched";
  else if (!slsBoundsMatchOuter) error = @"runtime_sls_bounds_unavailable_or_did_not_match_outer_geometry";
  else if (!cgGatePasses) error = @"unique_cg_runtime_window_owner_mismatch";
  NSMutableDictionary *report = [@{
    @"verified": @(verified), @"runtime_pid": @(runtimePID),
    @"runtime_window_id": @(runtimeWindowID), @"outer_pid": @(outerPID),
    @"expected_runtime_path": expectedPath, @"runtime_path_matches": @(pathMatches),
    @"ancestry_lookup_succeeded": @(ancestryLookupSucceeded),
    @"outer_ancestor_found_within_four_levels": @(outerAncestorFound),
    @"ancestor_chain": ancestry, @"cg_window_info_is_null": @(cgArrayIsNull),
    @"cg_array_total_count": @(windowInfo.count), @"cg_target_id_match_count": @(targetMatches),
    @"cg_owner_pid": targetMatches == 1 ? @(cgOwnerPID) : (id)[NSNull null],
    @"cg_owner_matches_runtime": @(cgOwnerMatches),
    @"cg_window_metadata": targetWindowMetadata ?: (id)[NSNull null],
    @"cg_missing_metadata_supplemented_by_skylight": @(targetMatches == 0 && skyLightOwnerMatches),
    @"skylight_owner": skyLight,
    @"expected_outer_bounds": @{
      @"x": @(outerX), @"y": @(outerY),
      @"width": @(outerWidth), @"height": @(outerHeight)
    },
    @"runtime_sls_bounds_match_outer": @(slsBoundsMatchOuter)
  } mutableCopy];
  if (error != nil) report[@"error"] = error;
  return report;
}

// 新候选只检查显式 runtime 子进程；命中元素身份与外层 PID/windowID 不同会拒绝读取其树。
static NSDictionary *InspectRuntimeHit(int outerPID, int outerWindowID,
                                       int x, int y, int width, int height,
                                       int expectedRuntimePID, int expectedRuntimeWindowID) {
  ValidatedTarget validated = ValidateTargetReadOnly(outerPID, outerWindowID, x, y, width, height);
  if (validated.report == nil || validated.application == NULL || validated.gameWindow == NULL)
    return Failure(@"ax-runtime-hit-inspect", @"outer_wechat_window_identity_mismatch");
  CFRelease(validated.gameWindow);

  CGFloat hitX = x + 430, hitY = y + 700;
  AXUIElementRef hitElement = NULL;
  AXError hitTestError = AXUIElementCopyElementAtPosition(validated.application,
    (float)hitX, (float)hitY, &hitElement);
  pid_t hitPID = -1;
  AXError hitPIDError = hitElement == NULL ? kAXErrorFailure : AXUIElementGetPid(hitElement, &hitPID);
  CGWindowID hitWindowID = 0;
  AXGetWindowFunction getWindow = ResolveAXGetWindow();
  AXError hitWindowError = hitElement == NULL || getWindow == NULL
    ? kAXErrorFailure : getWindow(hitElement, &hitWindowID);
  BOOL explicitHitMatch = hitTestError == kAXErrorSuccess && hitPIDError == kAXErrorSuccess &&
    hitWindowError == kAXErrorSuccess && hitPID == expectedRuntimePID &&
    hitWindowID == (CGWindowID)expectedRuntimeWindowID;
  if (!explicitHitMatch) {
    if (hitElement != NULL) CFRelease(hitElement);
    CFRelease(validated.application);
    return @{
      @"mode": @"ax-runtime-hit-inspect", @"target": validated.report,
      @"hit_test_point": @{ @"x": @(hitX), @"y": @(hitY) },
      @"copy_element_error": @(hitTestError), @"identity_error": @"hit_pid_or_window_id_did_not_match_explicit_expectation",
      @"tree_read": @NO
    };
  }

  NSDictionary *evidence = RuntimeAssociationEvidence(expectedRuntimePID,
    expectedRuntimeWindowID, outerPID, x, y, width, height);
  pid_t latestPID = -1;
  CGWindowID latestWindowID = 0;
  AXError latestPIDError = AXUIElementGetPid(hitElement, &latestPID);
  AXError latestWindowError = getWindow(hitElement, &latestWindowID);
  BOOL stableAXIdentity = latestPIDError == kAXErrorSuccess && latestWindowError == kAXErrorSuccess &&
    latestPID == expectedRuntimePID && latestWindowID == (CGWindowID)expectedRuntimeWindowID;
  if (![evidence[@"verified"] boolValue] || !stableAXIdentity) {
    if (hitElement != NULL) CFRelease(hitElement);
    CFRelease(validated.application);
    return @{
      @"mode": @"ax-runtime-hit-inspect", @"target": validated.report,
      @"hit_test_point": @{ @"x": @(hitX), @"y": @(hitY) },
      @"association_error": evidence[@"error"] ?: @"hit_element_identity_changed",
      @"association": evidence,
      @"tree_read": @NO
    };
  }

  NSDictionary *hitPosition = ReadAXGeometryAttribute(hitElement, kAXPositionAttribute, kAXValueCGPointType);
  NSDictionary *hitSize = ReadAXGeometryAttribute(hitElement, kAXSizeAttribute, kAXValueCGSizeType);
  NSDictionary *axWindowEvidence = ReadRuntimeAXWindowEvidence(hitElement,
    expectedRuntimePID, expectedRuntimeWindowID, getWindow, YES,
    CGRectMake(x, y, width, height));

  // 只在 runtime hit 身份通过后读取 runtime 应用的属性名与两项既知布尔能力，不遍历应用树。
  AXUIElementRef runtimeApplication = AXUIElementCreateApplication(expectedRuntimePID);
  NSMutableDictionary *runtimeApplicationEvidence = [@{
    @"available": @(runtimeApplication != NULL),
    @"attribute_names_error": @(kAXErrorFailure),
    @"attribute_names": @[], @"accessibility_flags": @[]
  } mutableCopy];
  if (runtimeApplication != NULL) {
    AXUIElementSetMessagingTimeout(runtimeApplication, 0.75f);
    AXError runtimeNamesError = kAXErrorFailure;
    NSArray<NSString *> *runtimeApplicationNames = CopyAttributeNames(runtimeApplication, &runtimeNamesError);
    NSMutableArray *runtimeApplicationFlags = [NSMutableArray array];
    for (NSString *flag in KnownAccessibilityFlags())
      [runtimeApplicationFlags addObject:ReadBooleanCapability(runtimeApplication, flag, runtimeApplicationNames)];
    runtimeApplicationEvidence[@"attribute_names_error"] = @(runtimeNamesError);
    runtimeApplicationEvidence[@"attribute_names"] = runtimeApplicationNames;
    runtimeApplicationEvidence[@"accessibility_flags"] = runtimeApplicationFlags;
  }

  NSMutableDictionary *limits = NewLimits();
  NSDictionary *tree = ReadAXTreeNode(hitElement, 0, limits, NO);
  // AXContents 只走计数和限量 CopyAttributeValues；非数组错误不回退读取原始内容。
  BOOL contentsAdvertised = tree != nil && [tree[@"attribute_names"] containsObject:kContentsAttribute];
  NSDictionary *contents = ReadAXChildList(hitElement, (__bridge CFStringRef)kContentsAttribute,
    0, limits, contentsAdvertised);
  NSDictionary *result = @{
    @"mode": @"ax-runtime-hit-inspect", @"target": validated.report,
    @"hit_test_point": @{ @"x": @(hitX), @"y": @(hitY) },
    @"association": evidence, @"identity_rechecked_before_tree": @YES,
    @"hit_element_position": hitPosition, @"hit_element_size": hitSize,
    @"ax_window": axWindowEvidence,
    @"runtime_application": runtimeApplicationEvidence,
    @"tree_read": @(tree != nil), @"tree": tree ?: (id)[NSNull null],
    @"ax_contents": contents,
    @"tree_limits": @{
      @"max_nodes": @(kMaximumTreeNodes), @"max_depth": @(kMaximumTreeDepth),
      @"nodes_reported": limits[@"visited"], @"budget_used": limits[@"budget_used"],
      @"node_limit_reached": limits[@"node_limit_reached"],
      @"depth_limit_reached": limits[@"depth_limit_reached"]
    }
  };
  if (runtimeApplication != NULL) CFRelease(runtimeApplication);
  CFRelease(hitElement);
  CFRelease(validated.application);
  return result;
}

// runtime 引用只有 PID 与 _AXUIElementGetWindow 都匹配显式身份，且外层/进程关系复核通过，才允许读几何或树。
static BOOL AXReferenceIdentityMatches(BOOL isAXElement, AXError pidError, pid_t pid,
                                       AXError windowIDError, CGWindowID windowID,
                                       int expectedPID, int expectedWindowID) {
  return isAXElement && pidError == kAXErrorSuccess && windowIDError == kAXErrorSuccess &&
    pid == expectedPID && windowID == (CGWindowID)expectedWindowID;
}

// 合并不同属性指向的同一 AX element，同时保留来源及各属性读取错误码。
static void AddRuntimeReference(NSMutableArray *references, id element,
                                NSString *source, AXError readError) {
  BOOL isAXElement = element != nil && element != [NSNull null] &&
    CFGetTypeID((__bridge CFTypeRef)element) == AXUIElementGetTypeID();
  if (isAXElement) {
    for (NSMutableDictionary *existing in references) {
      id existingElement = existing[@"element"];
      if (existingElement == [NSNull null] ||
          CFGetTypeID((__bridge CFTypeRef)existingElement) != AXUIElementGetTypeID() ||
          !CFEqual((__bridge CFTypeRef)existingElement, (__bridge CFTypeRef)element)) continue;
      [existing[@"sources"] addObject:source];
      [existing[@"attribute_read_errors"] addObject:@{ @"source": source, @"error": @(readError) }];
      return;
    }
  }
  [references addObject:[@{
    @"element": element ?: (id)[NSNull null],
    @"sources": [NSMutableArray arrayWithObject:source],
    @"attribute_read_errors": [NSMutableArray arrayWithObject:@{ @"source": source, @"error": @(readError) }]
  } mutableCopy]];
}

// 每条引用只报告 AX 元素类型、PID/window ID 和 role；非精确身份不读几何、AXWindow 或树。
static NSDictionary *ReadRuntimeReferenceMetadata(NSDictionary *reference,
                                                  int expectedPID, int expectedWindowID,
                                                  BOOL identityGateRechecked,
                                                  AXGetWindowFunction getWindow,
                                                  NSMutableDictionary *limits) {
  id rawElement = reference[@"element"];
  BOOL isAXElement = rawElement != nil && rawElement != [NSNull null] &&
    CFGetTypeID((__bridge CFTypeRef)rawElement) == AXUIElementGetTypeID();
  AXUIElementRef element = isAXElement ? (__bridge AXUIElementRef)rawElement : NULL;
  if (element != NULL) AXUIElementSetMessagingTimeout(element, 0.75f);
  pid_t pid = -1;
  AXError pidError = element != NULL ? AXUIElementGetPid(element, &pid) : kAXErrorFailure;
  CGWindowID windowID = 0;
  AXError windowIDError = element != NULL && getWindow != NULL
    ? getWindow(element, &windowID) : kAXErrorFailure;
  AXError roleError = kAXErrorFailure;
  id roleValue = element != NULL ? CopyTargetValidationValue(element, kAXRoleAttribute, &roleError) : nil;
  BOOL identityMatches = AXReferenceIdentityMatches(isAXElement, pidError, pid,
    windowIDError, windowID, expectedPID, expectedWindowID);
  NSMutableDictionary *report = [@{
    @"sources": reference[@"sources"] ?: @[],
    @"attribute_read_errors": reference[@"attribute_read_errors"] ?: @[],
    @"is_ax_element": @(isAXElement),
    @"pid_error": @(pidError), @"pid": pidError == kAXErrorSuccess ? @(pid) : (id)[NSNull null],
    @"window_id_error": @(windowIDError),
    @"window_id": windowIDError == kAXErrorSuccess ? @(windowID) : (id)[NSNull null],
    @"role_error": @(roleError),
    @"role": [roleValue isKindOfClass:[NSString class]] ? roleValue : (id)[NSNull null],
    @"identity_matches_expected": @(identityMatches),
    @"identity_gate_rechecked": @(identityGateRechecked),
    @"geometry_read": @NO, @"ax_window": [NSNull null],
    @"tree_read": @NO, @"tree": [NSNull null]
  } mutableCopy];
  if (!identityMatches || !identityGateRechecked) return report;

  report[@"position"] = ReadAXGeometryAttribute(element, kAXPositionAttribute, kAXValueCGPointType);
  report[@"size"] = ReadAXGeometryAttribute(element, kAXSizeAttribute, kAXValueCGSizeType);
  report[@"ax_window"] = ReadRuntimeAXWindowEvidence(element, expectedPID,
    expectedWindowID, getWindow, NO, CGRectZero);
  report[@"geometry_read"] = @YES;
  NSDictionary *tree = ReadAXTreeNode(element, 0, limits, NO);
  report[@"tree_read"] = @(tree != nil);
  report[@"tree"] = tree ?: (id)[NSNull null];
  return report;
}

// 只读比较 runtime 应用引用和直接 hit-test；身份不匹配时绝不读取其几何或 AX 树。
static NSDictionary *InspectRuntimeReferences(int outerPID, int outerWindowID,
                                              int x, int y, int width, int height,
                                              int expectedRuntimePID, int expectedRuntimeWindowID) {
  ValidatedTarget outer = ValidateTargetReadOnly(outerPID, outerWindowID, x, y, width, height);
  if (outer.report == nil || outer.application == NULL || outer.gameWindow == NULL)
    return Failure(@"ax-runtime-references-inspect", @"outer_wechat_window_identity_mismatch");
  NSDictionary *initialAssociation = RuntimeAssociationEvidence(expectedRuntimePID,
    expectedRuntimeWindowID, outerPID, x, y, width, height);
  if (![initialAssociation[@"verified"] boolValue]) {
    NSDictionary *failure = @{
      @"mode": @"ax-runtime-references-inspect", @"target": outer.report,
      @"association": initialAssociation, @"references": @[],
      @"identity_rechecked_before_geometry_or_tree": @NO, @"tree_read": @NO,
      @"error": initialAssociation[@"error"] ?: @"runtime_association_unverified"
    };
    CFRelease(outer.gameWindow);
    CFRelease(outer.application);
    return failure;
  }
  AXGetWindowFunction getWindow = ResolveAXGetWindow();
  if (getWindow == NULL) {
    CFRelease(outer.gameWindow);
    CFRelease(outer.application);
    return Failure(@"ax-runtime-references-inspect", @"AX window ID resolver unavailable");
  }

  AXUIElementRef runtimeApplication = AXUIElementCreateApplication(expectedRuntimePID);
  if (runtimeApplication == NULL) {
    CFRelease(outer.gameWindow);
    CFRelease(outer.application);
    return Failure(@"ax-runtime-references-inspect", @"runtime AX application unavailable");
  }
  AXUIElementSetMessagingTimeout(runtimeApplication, 0.75f);
  NSMutableArray *references = [NSMutableArray array];
  NSArray<NSDictionary *> *singleAttributes = @[
    @{ @"name": @"AXFocusedUIElement", @"attribute": (__bridge id)kAXFocusedUIElementAttribute },
    @{ @"name": @"AXFocusedWindow", @"attribute": (__bridge id)kAXFocusedWindowAttribute },
    @{ @"name": @"AXMainWindow", @"attribute": (__bridge id)kAXMainWindowAttribute }
  ];
  for (NSDictionary *item in singleAttributes) {
    AXError readError = kAXErrorFailure;
    id element = CopyTargetValidationValue(runtimeApplication,
      (__bridge CFStringRef)item[@"attribute"], &readError);
    AddRuntimeReference(references, element, item[@"name"], readError);
  }

  CFIndex runtimeWindowsCount = 0;
  AXError runtimeWindowsCountError = kAXErrorFailure;
  AXError runtimeWindowsCopyError = kAXErrorFailure;
  NSArray *runtimeWindows = CopyLimitedAttributeValues(runtimeApplication, kAXWindowsAttribute,
    (CFIndex)kMaximumTreeNodes, &runtimeWindowsCount,
    &runtimeWindowsCountError, &runtimeWindowsCopyError);
  for (NSUInteger index = 0; index < runtimeWindows.count; index++)
    AddRuntimeReference(references, runtimeWindows[index],
      [NSString stringWithFormat:@"AXWindows[%lu]", (unsigned long)index], runtimeWindowsCopyError);

  CGFloat hitX = x + 430, hitY = y + 700;
  AXUIElementRef hitElement = NULL;
  AXError hitError = AXUIElementCopyElementAtPosition(runtimeApplication,
    (float)hitX, (float)hitY, &hitElement);
  AddRuntimeReference(references, (__bridge id)hitElement,
    @"AXUIElementCopyElementAtPosition", hitError);
  if (hitElement != NULL) CFRelease(hitElement);

  // 读取引用后再次核验宿主和 runtime 归属；失败时仍只报告引用的身份元数据。
  ValidatedTarget latestOuter = ValidateTargetReadOnly(outerPID, outerWindowID, x, y, width, height);
  BOOL outerIdentityStable = latestOuter.report != nil &&
    [latestOuter.report[@"pid"] intValue] == outerPID &&
    [latestOuter.report[@"window_id"] intValue] == outerWindowID &&
    [latestOuter.report[@"cg_matches"] intValue] == 1 &&
    [latestOuter.report[@"bundle"] isEqual:outer.report[@"bundle"]];
  NSDictionary *latestAssociation = RuntimeAssociationEvidence(expectedRuntimePID,
    expectedRuntimeWindowID, outerPID, x, y, width, height);
  BOOL identityGateRechecked = outerIdentityStable && [latestAssociation[@"verified"] boolValue];
  if (latestOuter.gameWindow != NULL) CFRelease(latestOuter.gameWindow);
  if (latestOuter.application != NULL) CFRelease(latestOuter.application);

  NSMutableDictionary *limits = NewLimits();
  NSMutableArray *referenceReports = [NSMutableArray arrayWithCapacity:references.count];
  NSUInteger matchingReferences = 0, treeReadCount = 0;
  for (NSDictionary *reference in references) {
    NSDictionary *report = ReadRuntimeReferenceMetadata(reference,
      expectedRuntimePID, expectedRuntimeWindowID, identityGateRechecked, getWindow, limits);
    [referenceReports addObject:report];
    if ([report[@"identity_matches_expected"] boolValue]) matchingReferences++;
    if ([report[@"tree_read"] boolValue]) treeReadCount++;
  }
  NSMutableDictionary *result = [@{
    @"mode": @"ax-runtime-references-inspect", @"read_only": @YES,
    @"target": outer.report,
    @"expected_runtime_identity": @{
      @"pid": @(expectedRuntimePID), @"window_id": @(expectedRuntimeWindowID),
      @"outer_pid": @(outerPID)
    },
    @"association_initial": initialAssociation,
    @"association_recheck": latestAssociation,
    @"outer_identity_stable": @(outerIdentityStable),
    @"identity_rechecked_before_geometry_or_tree": @(identityGateRechecked),
    @"runtime_application_available": @YES,
    @"runtime_windows_count_error": @(runtimeWindowsCountError),
    @"runtime_windows_copy_error": @(runtimeWindowsCopyError),
    @"runtime_windows_total_count": runtimeWindowsCountError == kAXErrorSuccess
      ? @(runtimeWindowsCount) : (id)[NSNull null],
    @"runtime_windows_truncated": @(runtimeWindowsCountError == kAXErrorSuccess &&
      runtimeWindowsCount > (CFIndex)runtimeWindows.count),
    @"direct_hit_test": @{
      @"point": @{ @"x": @(hitX), @"y": @(hitY) },
      @"copy_element_error": @(hitError),
      @"source": @"runtime application AXUIElementCopyElementAtPosition"
    },
    @"references": referenceReports,
    @"matching_reference_count": @(matchingReferences),
    @"tree_read": @(treeReadCount > 0),
    @"tree_read_count": @(treeReadCount),
    @"tree_limits": @{
      @"max_nodes": @(kMaximumTreeNodes), @"max_depth": @(kMaximumTreeDepth),
      @"nodes_reported": limits[@"visited"], @"budget_used": limits[@"budget_used"],
      @"node_limit_reached": limits[@"node_limit_reached"],
      @"depth_limit_reached": limits[@"depth_limit_reached"]
    },
    @"actions_performed": @NO, @"attributes_written": @NO, @"input_posted": @NO
  } mutableCopy];
  if (!identityGateRechecked) result[@"error"] = @"outer_or_runtime_identity_changed_before_geometry_or_tree_read";
  else if (matchingReferences == 0) result[@"error"] = @"no_runtime_application_reference_matches_explicit_pid_and_window_id";
  CFRelease(runtimeApplication);
  CFRelease(outer.gameWindow);
  CFRelease(outer.application);
  return result;
}

// 离线 fixture 用实际 AXValueCreate 生成值，并调用生产点校验器覆盖属性缺失、类型及边界情况。
static NSDictionary *ActivationPointValidationFixture(void) {
  CGRect bounds = CGRectMake(100, 200, 500, 600);
  CGSize wrongSize = CGSizeMake(12, 34);
  CGPoint nonfinitePoint = CGPointMake(NAN, 300);
  CGPoint outsidePoint = CGPointMake(700, 800);
  CGPoint insidePoint = CGPointMake(250, 300);
  id wrongTypeValue = CFBridgingRelease(AXValueCreate(kAXValueCGSizeType, &wrongSize));
  id nonfiniteValue = CFBridgingRelease(AXValueCreate(kAXValueCGPointType, &nonfinitePoint));
  id outsideValue = CFBridgingRelease(AXValueCreate(kAXValueCGPointType, &outsidePoint));
  id insideValue = CFBridgingRelease(AXValueCreate(kAXValueCGPointType, &insidePoint));
  NSDictionary *cases = @{
    @"missing": ValidateActivationPointValue(nil, kAXErrorNoValue, bounds),
    @"wrong_type": ValidateActivationPointValue(wrongTypeValue, kAXErrorSuccess, bounds),
    @"nonfinite": ValidateActivationPointValue(nonfiniteValue, kAXErrorSuccess, bounds),
    @"outside": ValidateActivationPointValue(outsideValue, kAXErrorSuccess, bounds),
    @"in_bounds": ValidateActivationPointValue(insideValue, kAXErrorSuccess, bounds)
  };
  BOOL passed = [cases[@"missing"][@"read_error"] intValue] == kAXErrorNoValue &&
    ![cases[@"missing"][@"is_ax_value"] boolValue] &&
    ![cases[@"missing"][@"is_cgpoint_type"] boolValue] &&
    ![cases[@"missing"][@"point_finite"] boolValue] &&
    ![cases[@"missing"][@"inside_explicit_window_bounds"] boolValue] &&
    [cases[@"wrong_type"][@"is_ax_value"] boolValue] &&
    ![cases[@"wrong_type"][@"is_cgpoint_type"] boolValue] &&
    ![cases[@"wrong_type"][@"point_finite"] boolValue] &&
    [cases[@"nonfinite"][@"is_cgpoint_type"] boolValue] &&
    ![cases[@"nonfinite"][@"point_finite"] boolValue] &&
    [cases[@"outside"][@"point_finite"] boolValue] &&
    ![cases[@"outside"][@"inside_explicit_window_bounds"] boolValue] &&
    [cases[@"in_bounds"][@"point_finite"] boolValue] &&
    [cases[@"in_bounds"][@"inside_explicit_window_bounds"] boolValue];
  return @{ @"passed": @(passed), @"cases": cases };
}

// 自测仅处理内存 fixture，验证截断与内容排除，不创建 AX element、不查询桌面。
static NSDictionary *RunOfflineSelfTest(void) {
  NSDictionary *beyondDepthFixture = @{
    @"role": @"AXStaticText", @"subrole": [NSNull null], @"children": @[],
    @"attribute_names": @[ @"AXRole" ], @"action_names": @[]
  };
  NSDictionary *overflowFixture = @{
    @"role": @"AXStaticText", @"subrole": [NSNull null], @"children": @[ beyondDepthFixture ],
    @"attribute_names": @[ @"AXRole", @"AXValue" ], @"action_names": @[]
  };
  NSMutableArray *leafs = [NSMutableArray array];
  for (NSUInteger index = 0; index < 5; index++) {
    [leafs addObject:@{
      @"role": @"AXButton", @"subrole": [NSNull null], @"children": @[ overflowFixture ],
      @"attribute_names": @[ @"AXRole", @"AXSubrole", @"AXValue" ],
      @"action_names": @[ @"AXPress" ],
      @"title": @"PRIVATE_FIXTURE_TITLE", @"text": @"PRIVATE_FIXTURE_TEXT",
      @"value": @"PRIVATE_FIXTURE_VALUE"
    }];
  }
  NSMutableArray *branches = [NSMutableArray array];
  for (NSUInteger index = 0; index < 5; index++) {
    [branches addObject:@{
      @"role": @"AXGroup", @"subrole": [NSNull null], @"children": leafs,
      @"attribute_names": @[ @"AXRole", @"AXChildren" ], @"action_names": @[]
    }];
  }
  NSDictionary *fixtureRoot = @{
    @"role": @"AXScrollArea", @"subrole": @"AXStandardWindow",
    @"children": branches,
    @"attribute_names": @[ @"AXRole", @"AXSubrole", @"AXChildren", @"AXTitle", @"AXValue" ],
    @"action_names": @[ @"AXScrollDown" ],
    @"title": @"PRIVATE_FIXTURE_TITLE", @"text": @"PRIVATE_FIXTURE_TEXT",
    @"value": @"PRIVATE_FIXTURE_VALUE"
  };
  NSMutableDictionary *limits = NewLimits();
  NSDictionary *tree = SummarizeFixtureNode(fixtureRoot, 0, limits);
  NSData *treeData = [NSJSONSerialization dataWithJSONObject:tree options:0 error:nil];
  NSString *treeJSON = treeData == nil ? @"" : [[NSString alloc] initWithData:treeData encoding:NSUTF8StringEncoding];
  BOOL fixtureContentExcluded = ![treeJSON containsString:@"PRIVATE_FIXTURE_TITLE"] &&
    ![treeJSON containsString:@"PRIVATE_FIXTURE_TEXT"] &&
    ![treeJSON containsString:@"PRIVATE_FIXTURE_VALUE"];
  BOOL expectedRuntimeIdentityMatches = AXReferenceIdentityMatches(YES,
    kAXErrorSuccess, 10019, kAXErrorSuccess, 144318, 10019, 144318);
  BOOL outerHostIdentityRejected = !AXReferenceIdentityMatches(YES,
    kAXErrorSuccess, 80645, kAXErrorSuccess, 144319, 10019, 144318);
  NSDictionary *activationPointFixture = ActivationPointValidationFixture();
  BOOL passed = [limits[@"visited"] unsignedIntegerValue] == kMaximumTreeNodes &&
    [limits[@"deepest_depth"] integerValue] <= kMaximumTreeDepth &&
    [limits[@"node_limit_reached"] boolValue] && [limits[@"depth_limit_reached"] boolValue] &&
    fixtureContentExcluded &&
    expectedRuntimeIdentityMatches && outerHostIdentityRejected &&
    [activationPointFixture[@"passed"] boolValue] &&
    [tree[@"role"] isEqual:@"AXScrollArea"] &&
    [tree[@"available_action_names"] containsObject:@"AXScrollDown"];
  return @{
    @"mode": @"self-test", @"offline": @YES, @"passed": @(passed),
    @"fixture_max_nodes": @(kMaximumTreeNodes), @"fixture_max_depth": @(kMaximumTreeDepth),
    @"fixture_nodes_reported": limits[@"visited"], @"fixture_deepest_depth": limits[@"deepest_depth"],
    @"node_limit_reached": limits[@"node_limit_reached"],
    @"depth_limit_reached": limits[@"depth_limit_reached"],
    @"runtime_reference_gate_fixture": @{
      @"expected_runtime_identity_matches": @(expectedRuntimeIdentityMatches),
      @"outer_host_identity_matches": @NO,
      @"outer_host_geometry_read": @NO, @"outer_host_tree_read": @NO
    },
    @"activation_point_fixture": activationPointFixture,
    @"fixture_root_metadata": @{
      @"role": tree[@"role"], @"subrole": tree[@"subrole"],
      @"child_count": tree[@"child_count"],
      @"available_action_names": tree[@"available_action_names"]
    },
    @"ax_queries_called": @NO, @"desktop_queries_called": @NO,
    @"actions_performed": @NO, @"attributes_written": @NO, @"input_posted": @NO,
    @"fixture_content_read": @NO, @"fixture_content_excluded": @(fixtureContentExcluded)
  };
}

// 实际模式先严格绑定唯一、未最小化的目标窗，再只读取属性能力和受限 AX 树。
static NSDictionary *InspectTarget(int pid, int windowID, int x, int y, int width, int height) {
  ValidatedTarget validated = ValidateTargetReadOnly(pid, windowID, x, y, width, height);
  if (validated.report == nil || validated.application == NULL || validated.gameWindow == NULL)
    return Failure(@"ax-capability-inspect", @"目标微信游戏窗身份、几何、窗口 ID 或最小化状态不匹配/不唯一");
  AXUIElementRef application = validated.application;
  AXUIElementRef gameWindow = validated.gameWindow;
  NSArray<NSString *> *applicationNames = CopyAttributeNames(application, NULL);
  NSArray<NSString *> *windowNames = CopyAttributeNames(gameWindow, NULL);
  NSMutableArray *applicationFlags = [NSMutableArray array];
  NSMutableArray *windowFlags = [NSMutableArray array];
  for (NSString *flag in KnownAccessibilityFlags()) {
    [applicationFlags addObject:ReadBooleanCapability(application, flag, applicationNames)];
    [windowFlags addObject:ReadBooleanCapability(gameWindow, flag, windowNames)];
  }
  NSDictionary *activationPoint = ReadAXActivationPoint(gameWindow,
    CGRectMake(x, y, width, height));
  NSMutableDictionary *limits = NewLimits();
  NSDictionary *tree = ReadAXTreeNode(gameWindow, 0, limits, NO);
  CGFloat hitX = x + 430, hitY = y + 700;
  AXUIElementRef hitElement = NULL;
  AXError hitTestError = AXUIElementCopyElementAtPosition(application, (float)hitX, (float)hitY, &hitElement);
  pid_t hitPID = -1;
  AXError hitPIDError = hitElement == NULL ? kAXErrorFailure : AXUIElementGetPid(hitElement, &hitPID);
  CGWindowID hitWindowID = 0;
  AXGetWindowFunction getWindow = ResolveAXGetWindow();
  AXError hitWindowError = hitElement == NULL || getWindow == NULL
    ? kAXErrorFailure : getWindow(hitElement, &hitWindowID);
  BOOL hitIdentityVerified = hitTestError == kAXErrorSuccess && hitPIDError == kAXErrorSuccess &&
    hitWindowError == kAXErrorSuccess && hitPID == pid && hitWindowID == (CGWindowID)windowID;
  NSDictionary *hitTree = hitIdentityVerified ? ReadAXTreeNode(hitElement, 0, limits, NO) : nil;
  NSDictionary *hitTestReport = @{
    @"attempted": @YES, @"point": @{ @"x": @(hitX), @"y": @(hitY) },
    @"copy_element_error": @(hitTestError), @"pid_error": @(hitPIDError),
    @"window_id_error": @(hitWindowError),
    @"element_pid": hitPIDError == kAXErrorSuccess ? @(hitPID) : (id)[NSNull null],
    @"element_window_id": hitWindowError == kAXErrorSuccess ? @(hitWindowID) : (id)[NSNull null],
    @"identity_verified": @(hitIdentityVerified),
    @"error": hitIdentityVerified ? (id)[NSNull null] : @"hit-test element identity did not match explicit WeChat target",
    @"tree": hitIdentityVerified ? (hitTree ?: (id)[NSNull null]) : (id)[NSNull null]
  };
  BOOL scrollAreaFound = NO, scrollActionFound = NO;
  NSMutableArray *pending = [NSMutableArray array];
  if (tree != nil) [pending addObject:tree];
  if (hitTree != nil) [pending addObject:hitTree];
  while (pending.count > 0) {
    NSDictionary *node = pending.lastObject;
    [pending removeLastObject];
    scrollAreaFound = scrollAreaFound || [node[@"role"] isEqual:@"AXScrollArea"];
    for (NSString *action in node[@"available_action_names"] ?: @[]) {
      if ([action containsString:@"Scroll"]) scrollActionFound = YES;
    }
    [pending addObjectsFromArray:node[@"children"] ?: @[]];
    [pending addObjectsFromArray:node[@"children_in_navigation_order"] ?: @[]];
  }
  NSDictionary *result = @{
    @"mode": @"ax-capability-inspect", @"read_only": @YES, @"target": validated.report,
    @"application_flags": applicationFlags, @"window_flags": windowFlags,
    @"activation_point": activationPoint,
    @"tree_limits": @{
      @"max_nodes": @(kMaximumTreeNodes), @"max_depth": @(kMaximumTreeDepth),
      @"nodes_reported": limits[@"visited"], @"deepest_depth": limits[@"deepest_depth"],
      @"budget_used": limits[@"budget_used"],
      @"node_limit_reached": limits[@"node_limit_reached"],
      @"depth_limit_reached": limits[@"depth_limit_reached"]
    },
    @"tree": tree ?: [NSNull null], @"hit_test": hitTestReport,
    @"scroll_capability_candidates": @{
      @"ax_scroll_area_role_seen": @(scrollAreaFound),
      @"scroll_action_name_seen": @(scrollActionFound),
      @"actions_performed": @NO
    },
    @"content_values_read_by_tree_walk": @NO
  };
  if (hitElement != NULL) CFRelease(hitElement);
  CFRelease(gameWindow);
  CFRelease(application);
  return result;
}

// 中文 CLI：离线 self-test 只处理 fixture；读取模式必须显式声明 currentWeChat 与 PID、窗口 ID 和边界。
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc == 2 && strcmp(argv[1], "--self-test") == 0) {
      NSDictionary *result = RunOfflineSelfTest();
      WriteJSON(result);
      return [result[@"passed"] boolValue] ? 0 : 1;
    }
    if (argc == 9 && strcmp(argv[1], "inspect") == 0 && strcmp(argv[2], "currentWeChat") == 0) {
      int values[6] = { 0 };
      for (int index = 0; index < 6; index++) {
        if (!ParseInt(argv[index + 3], &values[index])) {
          WriteJSON(Failure(@"ax-capability-inspect", @"参数格式错误；未查询 AX"));
          return 2;
        }
      }
      NSDictionary *result = InspectTarget(values[0], values[1], values[2], values[3], values[4], values[5]);
      WriteJSON(result);
      return result[@"error"] == nil ? 0 : 1;
    }
    if (argc == 11 && strcmp(argv[1], "runtime-hit") == 0 && strcmp(argv[2], "currentWeChat") == 0) {
      int values[8] = { 0 };
      for (int index = 0; index < 8; index++) {
        if (!ParseInt(argv[index + 3], &values[index])) {
          WriteJSON(Failure(@"ax-runtime-hit-inspect", @"参数格式错误；未查询 AX"));
          return 2;
        }
      }
      NSDictionary *result = InspectRuntimeHit(values[0], values[1], values[2], values[3],
        values[4], values[5], values[6], values[7]);
      WriteJSON(result);
      return result[@"error"] == nil && result[@"association_error"] == nil &&
        result[@"identity_error"] == nil ? 0 : 1;
    }
    if (argc == 11 && strcmp(argv[1], "runtime-references") == 0 && strcmp(argv[2], "currentWeChat") == 0) {
      int values[8] = { 0 };
      for (int index = 0; index < 8; index++) {
        if (!ParseInt(argv[index + 3], &values[index])) {
          WriteJSON(Failure(@"ax-runtime-references-inspect", @"参数格式错误；未查询 AX"));
          return 2;
        }
      }
      NSDictionary *result = InspectRuntimeReferences(values[0], values[1], values[2], values[3],
        values[4], values[5], values[6], values[7]);
      WriteJSON(result);
      return result[@"error"] == nil ? 0 : 1;
    }
    WriteJSON(Failure(@"usage", @"用法：--self-test | inspect currentWeChat pid window_id bounds_x bounds_y bounds_width bounds_height | runtime-hit currentWeChat outer_pid outer_window_id bounds_x bounds_y bounds_width bounds_height expected_runtime_pid expected_runtime_window_id | runtime-references currentWeChat outer_pid outer_window_id bounds_x bounds_y bounds_width bounds_height expected_runtime_pid expected_runtime_window_id"));
    return 2;
  }
}
