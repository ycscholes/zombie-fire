// 独立研究入口：读取系统焦点；可选地只向已验证游戏窗口发送一次 target-only focus record。
#define main zombie_background_input_embedded_main
#include "zombie_background_input.m"
#undef main

// 只把可用于焦点路由判断的标识放进诊断，不复制窗口标题、文本或值。
static id KeyFocusStringOrNull(id value) {
  return [value isKindOfClass:[NSString class]] ? value : [NSNull null];
}

// 读取 AX 窗口的 PID、角色、矩形，并通过只读 CG 窗口表唯一映射 window ID。
static NSDictionary *KeyFocusWindowIdentity(id value, NSDictionary *cgWindowInfo) {
  if (value == nil || CFGetTypeID((__bridge CFTypeRef)value) != AXUIElementGetTypeID()) {
    return @{
      @"present": @(value != nil), @"pid": @0, @"window_id": @0,
      @"cg_match_count": @0, @"role": [NSNull null], @"subrole": [NSNull null],
      @"attribute_errors": @{@"element_type": @(value == nil ? kAXErrorNoValue : kAXErrorIllegalArgument)}
    };
  }

  AXUIElementRef element = (__bridge AXUIElementRef)value;
  AXUIElementSetMessagingTimeout(element, 0.75f);
  pid_t pid = 0;
  AXError pidError = AXUIElementGetPid(element, &pid);
  AXError roleError = kAXErrorSuccess, subroleError = kAXErrorSuccess;
  AXError positionError = kAXErrorSuccess, sizeError = kAXErrorSuccess;
  id role = CopyAXValue(element, kAXRoleAttribute, &roleError);
  id subrole = CopyAXValue(element, kAXSubroleAttribute, &subroleError);
  id positionValue = CopyAXValue(element, kAXPositionAttribute, &positionError);
  id sizeValue = CopyAXValue(element, kAXSizeAttribute, &sizeError);

  CGPoint position = CGPointZero;
  CGSize size = CGSizeZero;
  BOOL positionValid = positionValue != nil &&
    CFGetTypeID((__bridge CFTypeRef)positionValue) == AXValueGetTypeID() &&
    AXValueGetValue((__bridge AXValueRef)positionValue, kAXValueCGPointType, &position);
  BOOL sizeValid = sizeValue != nil &&
    CFGetTypeID((__bridge CFTypeRef)sizeValue) == AXValueGetTypeID() &&
    AXValueGetValue((__bridge AXValueRef)sizeValue, kAXValueCGSizeType, &size);

  NSMutableArray<NSDictionary *> *matches = [NSMutableArray array];
  if (pidError == kAXErrorSuccess && positionValid && sizeValid) {
    for (NSDictionary *info in cgWindowInfo[@"windows"]) {
      if ([info[(id)kCGWindowOwnerPID] intValue] != pid ||
          [info[(id)kCGWindowLayer] intValue] != 0) continue;
      CGRect rect = CGRectZero;
      id bounds = info[(id)kCGWindowBounds];
      if (bounds == nil || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)bounds, &rect)) continue;
      if (!Near(rect.origin.x, position.x) || !Near(rect.origin.y, position.y) ||
          !Near(rect.size.width, size.width) || !Near(rect.size.height, size.height)) continue;
      [matches addObject:info];
    }
  }

  NSMutableDictionary *errors = [@{
    @"pid": @(pidError), @"role": @(roleError), @"subrole": @(subroleError),
    @"position": @(positionError), @"size": @(sizeError)
  } mutableCopy];
  BOOL geometryValid = positionValid && sizeValid;
  return @{
    @"present": @YES, @"pid": @(pidError == kAXErrorSuccess ? pid : 0),
    @"window_id": @(matches.count == 1 ? [matches[0][(id)kCGWindowNumber] intValue] : 0),
    @"cg_match_count": @(matches.count), @"geometry_valid": @(geometryValid),
    @"x": @(position.x), @"y": @(position.y), @"width": @(size.width), @"height": @(size.height),
    @"role": KeyFocusStringOrNull(role), @"subrole": KeyFocusStringOrNull(subrole),
    @"attribute_errors": errors
  };
}

// 读取 AXWindow 快捷属性并返回安全的身份摘要；没有读取任何用户内容字段。
static NSDictionary *KeyFocusElementIdentity(id value, NSDictionary *cgWindowInfo) {
  if (value == nil || CFGetTypeID((__bridge CFTypeRef)value) != AXUIElementGetTypeID()) {
    return @{
      @"present": @(value != nil), @"pid": @0, @"role": [NSNull null],
      @"subrole": [NSNull null], @"window": KeyFocusWindowIdentity(nil, cgWindowInfo),
      @"attribute_errors": @{@"element_type": @(value == nil ? kAXErrorNoValue : kAXErrorIllegalArgument)}
    };
  }

  AXUIElementRef element = (__bridge AXUIElementRef)value;
  AXUIElementSetMessagingTimeout(element, 0.75f);
  pid_t pid = 0;
  AXError pidError = AXUIElementGetPid(element, &pid);
  AXError roleError = kAXErrorSuccess, subroleError = kAXErrorSuccess, windowError = kAXErrorSuccess;
  id role = CopyAXValue(element, kAXRoleAttribute, &roleError);
  id subrole = CopyAXValue(element, kAXSubroleAttribute, &subroleError);
  id windowValue = CopyAXValue(element, kAXWindowAttribute, &windowError);
  NSMutableDictionary *errors = [@{
    @"pid": @(pidError), @"role": @(roleError), @"subrole": @(subroleError), @"window": @(windowError)
  } mutableCopy];
  return @{
    @"present": @YES, @"pid": @(pidError == kAXErrorSuccess ? pid : 0),
    @"role": KeyFocusStringOrNull(role), @"subrole": KeyFocusStringOrNull(subrole),
    @"window": KeyFocusWindowIdentity(windowValue, cgWindowInfo), @"attribute_errors": errors
  };
}

// 收集公开 AX system-wide 焦点属性；查询失败时保留错误码并继续输出其它状态。
static NSDictionary *KeyFocusGlobalSnapshot(AXUIElementRef systemWide, NSDictionary *cgWindowInfo,
                                             id *appElementOut, id *focusedElementOut,
                                             id *appWindowOut, id *focusedWindowOut) {
  AXError appError = kAXErrorSuccess, elementError = kAXErrorSuccess;
  id focusedApp = CopyAXValue(systemWide, kAXFocusedApplicationAttribute, &appError);
  id focusedElement = CopyAXValue(systemWide, kAXFocusedUIElementAttribute, &elementError);
  id focusedAppWindow = nil;
  AXError appWindowError = kAXErrorNoValue;
  if (focusedApp != nil && CFGetTypeID((__bridge CFTypeRef)focusedApp) == AXUIElementGetTypeID()) {
    AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)focusedApp, 0.75f);
    focusedAppWindow = CopyAXValue((__bridge AXUIElementRef)focusedApp, kAXFocusedWindowAttribute, &appWindowError);
  }

  pid_t appPID = 0;
  AXError appPIDError = focusedApp != nil &&
    CFGetTypeID((__bridge CFTypeRef)focusedApp) == AXUIElementGetTypeID()
      ? AXUIElementGetPid((__bridge AXUIElementRef)focusedApp, &appPID) : kAXErrorNoValue;
  NSDictionary *appWindow = KeyFocusWindowIdentity(focusedAppWindow, cgWindowInfo);
  NSDictionary *focusedIdentity = KeyFocusElementIdentity(focusedElement, cgWindowInfo);
  id focusedElementWindow = nil;
  AXError elementWindowError = kAXErrorNoValue;
  if (focusedElement != nil && CFGetTypeID((__bridge CFTypeRef)focusedElement) == AXUIElementGetTypeID()) {
    focusedElementWindow = CopyAXValue((__bridge AXUIElementRef)focusedElement, kAXWindowAttribute, &elementWindowError);
  }
  BOOL comparable = focusedAppWindow != nil && focusedElementWindow != nil &&
    CFGetTypeID((__bridge CFTypeRef)focusedAppWindow) == AXUIElementGetTypeID() &&
    CFGetTypeID((__bridge CFTypeRef)focusedElementWindow) == AXUIElementGetTypeID();
  id windowEqual = comparable ? @((BOOL)CFEqual((__bridge CFTypeRef)focusedAppWindow,
    (__bridge CFTypeRef)focusedElementWindow)) : [NSNull null];

  if (appElementOut != NULL) *appElementOut = focusedApp;
  if (focusedElementOut != NULL) *focusedElementOut = focusedElement;
  if (appWindowOut != NULL) *appWindowOut = focusedAppWindow;
  if (focusedWindowOut != NULL) *focusedWindowOut = focusedElementWindow;
  return @{
    @"focused_application": @{
      @"pid": @(appPIDError == kAXErrorSuccess ? appPID : 0),
      @"focused_window": appWindow,
      @"attribute_errors": @{@"application": @(appError), @"pid": @(appPIDError), @"focused_window": @(appWindowError)}
    },
    @"focused_element": focusedIdentity,
    @"focused_element_window_matches_application_focused_window": windowEqual,
    @"attribute_errors": @{
      @"focused_application": @(appError), @"focused_element": @(elementError),
      @"focused_element_window": @(elementWindowError)
    }
  };
}

// 只读读取当前游戏应用报告的 AXFocusedWindow 与 AXFocusedUIElement；不写 AX 属性。
static NSDictionary *KeyFocusTargetSnapshot(int pid, int windowID, NSDictionary *cgWindowInfo) {
  AXUIElementRef application = AXUIElementCreateApplication(pid);
  if (application == NULL) return @{
    @"available": @NO, @"target_window_id": @(windowID),
    @"attribute_errors": @{@"application": @(kAXErrorFailure)}
  };
  AXUIElementSetMessagingTimeout(application, 0.75f);
  AXError windowError = kAXErrorSuccess, elementError = kAXErrorSuccess;
  id focusedWindow = CopyAXValue(application, kAXFocusedWindowAttribute, &windowError);
  id focusedElement = CopyAXValue(application, kAXFocusedUIElementAttribute, &elementError);
  NSDictionary *windowIdentity = KeyFocusWindowIdentity(focusedWindow, cgWindowInfo);
  NSDictionary *elementIdentity = KeyFocusElementIdentity(focusedElement, cgWindowInfo);
  BOOL windowMatches = [windowIdentity[@"cg_match_count"] intValue] == 1 &&
    [windowIdentity[@"pid"] intValue] == pid && [windowIdentity[@"window_id"] intValue] == windowID;
  BOOL elementWindowMatches = [elementIdentity[@"window"][@"cg_match_count"] intValue] == 1 &&
    [elementIdentity[@"window"][@"pid"] intValue] == pid &&
    [elementIdentity[@"window"][@"window_id"] intValue] == windowID;
  CFRelease(application);
  return @{
    @"available": @YES, @"target_window_id": @(windowID),
    @"focused_window": windowIdentity, @"focused_window_matches_target": @(windowMatches),
    @"focused_element": elementIdentity, @"focused_element_window_matches_target": @(elementWindowMatches),
    @"attribute_errors": @{@"focused_window": @(windowError), @"focused_element": @(elementError)}
  };
}

// 按固定 trycua 来源构造单一 target focus record；不创建 defocus 或 make-key 记录。
static void BuildTargetFocusRecord(uint32_t windowID, uint8_t record[0xF8]) {
  memset(record, 0, 0xF8);
  record[0x04] = 0xF8;
  record[0x08] = 0x0D;
  record[0x3C] = (uint8_t)(windowID & 0xFF);
  record[0x3D] = (uint8_t)((windowID >> 8) & 0xFF);
  record[0x3E] = (uint8_t)((windowID >> 16) & 0xFF);
  record[0x3F] = (uint8_t)((windowID >> 24) & 0xFF);
  record[0x8A] = 0x01;
}

// 纯内存验证 focus record 长度、目标 window 字段和零填充，不调用系统 API。
static NSDictionary *FocusRecordLayoutSelfTest(void) {
  const uint32_t fakeWindowID = 0x1234ABCD;
  uint8_t record[0xF8];
  BuildTargetFocusRecord(fakeWindowID, record);
  BOOL zeroPadding = YES;
  for (NSUInteger index = 0; index < sizeof(record); index++) {
    if (index == 0x04 || index == 0x08 || (index >= 0x3C && index <= 0x3F) || index == 0x8A) continue;
    if (record[index] != 0) zeroPadding = NO;
  }
  BOOL passed = sizeof(record) == 248 && record[0x04] == 0xF8 && record[0x08] == 0x0D &&
    record[0x3C] == 0xCD && record[0x3D] == 0xAB && record[0x3E] == 0x34 &&
    record[0x3F] == 0x12 && record[0x8A] == 0x01 && zeroPadding;
  return @{
    @"record_length": @(sizeof(record)), @"fake_window_id": @(fakeWindowID),
    @"record_window_id_bytes_le": @[@(record[0x3C]), @(record[0x3D]), @(record[0x3E]), @(record[0x3F])],
    @"record_type": @(record[0x08]), @"record_focus_marker": @(record[0x8A]),
    @"zero_padding": @(zeroPadding), @"passed": @(passed),
    @"post_to_psn_called": @NO, @"window_discovery_called": @NO,
    @"screen_sampling_called": @NO, @"systemwide_ax_query_called": @NO
  };
}

// 只允许 system-wide AX app 与 NSWorkspace 前台一致、且窗口/焦点元素可唯一映射时继续。
static BOOL GlobalFocusSnapshotIsCoherent(NSDictionary *sample, NSDictionary *globalFocus) {
  NSDictionary *app = globalFocus[@"focused_application"];
  NSDictionary *appWindow = app[@"focused_window"];
  NSDictionary *element = globalFocus[@"focused_element"];
  NSDictionary *elementWindow = element[@"window"];
  NSDictionary *globalErrors = globalFocus[@"attribute_errors"];
  NSDictionary *appErrors = app[@"attribute_errors"];
  NSDictionary *elementErrors = element[@"attribute_errors"];
  return [sample[@"frontmost_pid"] intValue] > 0 &&
    [[sample[@"frontmost_bundle"] description] length] > 0 &&
    [app[@"pid"] intValue] == [sample[@"frontmost_pid"] intValue] &&
    [element[@"present"] boolValue] &&
    [element[@"pid"] intValue] == [sample[@"frontmost_pid"] intValue] &&
    [element[@"role"] isKindOfClass:[NSString class]] &&
    [appWindow[@"cg_match_count"] intValue] == 1 &&
    [elementWindow[@"cg_match_count"] intValue] == 1 &&
    [appWindow[@"window_id"] intValue] > 0 &&
    [elementWindow[@"window_id"] intValue] == [appWindow[@"window_id"] intValue] &&
    [globalFocus[@"focused_element_window_matches_application_focused_window"] boolValue] &&
    [globalErrors[@"focused_application"] intValue] == kAXErrorSuccess &&
    [globalErrors[@"focused_element"] intValue] == kAXErrorSuccess &&
    [globalErrors[@"focused_element_window"] intValue] == kAXErrorSuccess &&
    [appErrors[@"pid"] intValue] == kAXErrorSuccess &&
    [appErrors[@"focused_window"] intValue] == kAXErrorSuccess &&
    [elementErrors[@"pid"] intValue] == kAXErrorSuccess &&
    [elementErrors[@"role"] intValue] == kAXErrorSuccess &&
    [elementErrors[@"window"] intValue] == kAXErrorSuccess;
}

// 比较用户的前台应用、AX 窗口与 focused element 身份；不采集 AX 内容字段。
static NSDictionary *SameGlobalFocusIdentity(NSDictionary *beforeSample, NSDictionary *afterSample,
                                              NSDictionary *beforeFocus, NSDictionary *afterFocus,
                                              id beforeAppElement, id afterAppElement,
                                              id beforeAppWindow, id afterAppWindow,
                                              id beforeFocusedElement, id afterFocusedElement,
                                              id beforeElementWindow, id afterElementWindow) {
  NSDictionary *beforeApp = beforeFocus[@"focused_application"];
  NSDictionary *afterApp = afterFocus[@"focused_application"];
  NSDictionary *beforeAppWindowSummary = beforeApp[@"focused_window"];
  NSDictionary *afterAppWindowSummary = afterApp[@"focused_window"];
  NSDictionary *beforeElement = beforeFocus[@"focused_element"];
  NSDictionary *afterElement = afterFocus[@"focused_element"];
  NSDictionary *beforeElementWindowSummary = beforeElement[@"window"];
  NSDictionary *afterElementWindowSummary = afterElement[@"window"];
  BOOL frontmostSame = [beforeSample[@"frontmost_pid"] intValue] > 0 &&
    [beforeSample[@"frontmost_pid"] intValue] == [afterSample[@"frontmost_pid"] intValue] &&
    [beforeSample[@"frontmost_bundle"] isEqual:afterSample[@"frontmost_bundle"]];
  BOOL appSame = beforeAppElement != nil && afterAppElement != nil &&
    CFEqual((__bridge CFTypeRef)beforeAppElement, (__bridge CFTypeRef)afterAppElement) &&
    [beforeApp[@"pid"] intValue] == [afterApp[@"pid"] intValue];
  BOOL appWindowSame = beforeAppWindow != nil && afterAppWindow != nil &&
    CFEqual((__bridge CFTypeRef)beforeAppWindow, (__bridge CFTypeRef)afterAppWindow) &&
    [beforeAppWindowSummary[@"window_id"] intValue] == [afterAppWindowSummary[@"window_id"] intValue];
  BOOL elementSame = beforeFocusedElement != nil && afterFocusedElement != nil &&
    CFEqual((__bridge CFTypeRef)beforeFocusedElement, (__bridge CFTypeRef)afterFocusedElement) &&
    [beforeElement[@"pid"] intValue] == [afterElement[@"pid"] intValue] &&
    [beforeElement[@"role"] isEqual:afterElement[@"role"]] &&
    [beforeElement[@"subrole"] isEqual:afterElement[@"subrole"]];
  BOOL elementWindowSame = beforeElementWindow != nil && afterElementWindow != nil &&
    CFEqual((__bridge CFTypeRef)beforeElementWindow, (__bridge CFTypeRef)afterElementWindow) &&
    [beforeElementWindowSummary[@"window_id"] intValue] == [afterElementWindowSummary[@"window_id"] intValue];
  return @{
    @"frontmost_app_unchanged": @(frontmostSame),
    @"system_focused_application_unchanged": @(appSame),
    @"system_focused_application_window_unchanged": @(appWindowSame),
    @"system_focused_element_unchanged": @(elementSame),
    @"system_focused_element_window_unchanged": @(elementWindowSame),
    @"user_global_focus_unchanged": @(frontmostSame && appSame && appWindowSame && elementSame && elementWindowSame)
  };
}

typedef OSStatus (*SLPSPostEventRecordToFunction)(const void *processSerialNumber, const uint8_t *record);

// 单次 target-only focus record；失败时不切换到其它 SPI、鼠标或全局事件路由。
static NSDictionary *FocusOnly(int pid, int windowID, int x, int y, int width, int height) {
  NSMutableDictionary *result = [@{
    @"mode": @"focus-only", @"route": @"SLPSPostEventRecordTo(target_psn, target_focus_record)",
    @"post_called": @NO, @"post_status": [NSNull null],
    @"mouse_post_called": @NO, @"defocus_record_posted": @NO,
    @"frontmost_activation_called": @NO, @"ax_write_called": @NO,
    @"focus_mutation_called": @NO, @"target_focused_ui_element_present": @NO,
    @"target_focused_ui_element_error": @(kAXErrorNoValue),
    @"interpretation": @"仅表示 focus-record post 状态与用户全局焦点保护结果；不证明游戏窗口成为 key window"
  } mutableCopy];

  NSDictionary *target = ValidateTarget(pid, windowID, x, y, width, height);
  if (target == nil) {
    result[@"error"] = @"游戏 PID/window/geometry/minimized 身份未唯一确认；没有发 focus record";
    return result;
  }
  result[@"target"] = target;

  NSDictionary *owner = ResolveWindowOwner(windowID);
  result[@"window_owner"] = owner;
  if (![owner[@"owner_lookup_succeeded"] boolValue] || [owner[@"owner_pid"] intValue] != pid) {
    result[@"error"] = @"动态窗口 owner 未确认属于目标 PID；没有发 focus record";
    return result;
  }

  ProcessSerialNumber processSerialNumber = { 0, 0 };
  pid_t roundtripPID = -1;
  OSStatus lookupStatus = GetProcessForPID(pid, &processSerialNumber);
  OSStatus roundtripStatus = lookupStatus == noErr
    ? GetProcessPID(&processSerialNumber, &roundtripPID) : lookupStatus;
  result[@"process_serial_number"] = @{
    @"lookup_status": @(lookupStatus), @"roundtrip_status": @(roundtripStatus),
    @"roundtrip_pid": @(roundtripPID),
    @"high_long_of_psn": @(processSerialNumber.highLongOfPSN),
    @"low_long_of_psn": @(processSerialNumber.lowLongOfPSN)
  };
  if (lookupStatus != noErr || roundtripStatus != noErr || roundtripPID != pid) {
    result[@"error"] = @"目标 PID 与 ProcessSerialNumber 往返不一致；没有发 focus record";
    return result;
  }

  NSDictionary *beforeSample = Sample(@"before");
  CFArrayRef beforeRawWindowInfo = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
  NSDictionary *beforeCGWindowInfo = @{
    @"windows": beforeRawWindowInfo == NULL ? @[] : CFBridgingRelease(beforeRawWindowInfo)
  };
  AXUIElementRef systemWide = AXUIElementCreateSystemWide();
  if (systemWide == NULL) {
    result[@"error"] = @"无法创建 system-wide AX element；没有发 focus record";
    return result;
  }
  AXUIElementSetMessagingTimeout(systemWide, 0.75f);
  id beforeAppElement = nil, beforeFocusedElement = nil;
  id beforeAppWindow = nil, beforeElementWindow = nil;
  NSDictionary *beforeGlobalFocus = KeyFocusGlobalSnapshot(systemWide, beforeCGWindowInfo,
    &beforeAppElement, &beforeFocusedElement, &beforeAppWindow, &beforeElementWindow);
  NSDictionary *beforeTargetFocus = KeyFocusTargetSnapshot(pid, windowID, beforeCGWindowInfo);
  BOOL beforeGlobalCoherent = GlobalFocusSnapshotIsCoherent(beforeSample, beforeGlobalFocus);
  BOOL beforeButtonsClear = ![beforeSample[@"left_button_hid_system_state_read_only"] boolValue] &&
    ![beforeSample[@"left_button_combined_session_state_read_only"] boolValue];
  BOOL beforeTargetWindowMatches = [beforeTargetFocus[@"available"] boolValue] &&
    [beforeTargetFocus[@"focused_window_matches_target"] boolValue] &&
    [beforeTargetFocus[@"attribute_errors"][@"focused_window"] intValue] == kAXErrorSuccess;
  result[@"before"] = @{
    @"sample": beforeSample, @"global_focus": beforeGlobalFocus, @"target_focus": beforeTargetFocus
  };
  result[@"preflight"] = @{
    @"global_focus_coherent_with_frontmost": @(beforeGlobalCoherent),
    @"left_button_states_clear": @(beforeButtonsClear),
    @"target_ax_focused_window_matches": @(beforeTargetWindowMatches),
    @"target_focused_ui_element_is_required": @NO
  };
  result[@"target_focused_ui_element_present"] = beforeTargetFocus[@"focused_element"][@"present"] ?: @NO;
  result[@"target_focused_ui_element_error"] =
    beforeTargetFocus[@"attribute_errors"][@"focused_element"] ?: @(kAXErrorNoValue);
  if (!beforeGlobalCoherent || !beforeButtonsClear || !beforeTargetWindowMatches) {
    result[@"error"] = @"用户全局焦点不完整/与前台不一致、左键已按下，或目标 AXFocusedWindow 不匹配；没有发 focus record";
    CFRelease(systemWide);
    return result;
  }

  NSDictionary *stillBoundTarget = ValidateTarget(pid, windowID, x, y, width, height);
  if (stillBoundTarget == nil) {
    result[@"error"] = @"发记录前游戏窗口身份再次核对失败；没有发 focus record";
    CFRelease(systemWide);
    return result;
  }
  void *skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
    RTLD_LAZY | RTLD_LOCAL);
  void *postSymbol = skyLight == NULL ? NULL : dlsym(skyLight, "SLPSPostEventRecordTo");
  SLPSPostEventRecordToFunction postFunction = NULL;
  if (postSymbol != NULL) memcpy(&postFunction, &postSymbol, sizeof(postFunction));
  if (postFunction == NULL) {
    result[@"error"] = @"无法解析 SLPSPostEventRecordTo；没有发 focus record";
    if (skyLight != NULL) dlclose(skyLight);
    CFRelease(systemWide);
    return result;
  }

  NSDictionary *immediatelyBeforePostSample = Sample(@"immediately_before_post");
  BOOL freshButtonsClear =
    ![immediatelyBeforePostSample[@"left_button_hid_system_state_read_only"] boolValue] &&
    ![immediatelyBeforePostSample[@"left_button_combined_session_state_read_only"] boolValue];
  BOOL freshFrontmostMatchesBaseline =
    [immediatelyBeforePostSample[@"frontmost_pid"] intValue] == [beforeSample[@"frontmost_pid"] intValue] &&
    [immediatelyBeforePostSample[@"frontmost_bundle"] isEqual:beforeSample[@"frontmost_bundle"]];
  result[@"immediately_before_post_sample"] = immediatelyBeforePostSample;
  result[@"pre_post_button_states_clear"] = @(freshButtonsClear);
  result[@"pre_post_frontmost_matches_baseline"] = @(freshFrontmostMatchesBaseline);
  if (!freshButtonsClear || !freshFrontmostMatchesBaseline) {
    result[@"error"] = @"发记录前用户左键状态或前台身份已变化；没有发 focus record";
    dlclose(skyLight);
    CFRelease(systemWide);
    return result;
  }

  uint8_t record[0xF8];
  BuildTargetFocusRecord((uint32_t)windowID, record);
  result[@"post_called"] = @YES;
  result[@"focus_mutation_called"] = @YES;
  OSStatus postStatus = postFunction((const void *)&processSerialNumber, record);
  dlclose(skyLight);
  result[@"post_status"] = @(postStatus);
  usleep(50000);

  NSDictionary *afterSample = Sample(@"after");
  CFArrayRef afterRawWindowInfo = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
  NSDictionary *afterCGWindowInfo = @{
    @"windows": afterRawWindowInfo == NULL ? @[] : CFBridgingRelease(afterRawWindowInfo)
  };
  id afterAppElement = nil, afterFocusedElement = nil;
  id afterAppWindow = nil, afterElementWindow = nil;
  NSDictionary *afterGlobalFocus = KeyFocusGlobalSnapshot(systemWide, afterCGWindowInfo,
    &afterAppElement, &afterFocusedElement, &afterAppWindow, &afterElementWindow);
  NSDictionary *afterTargetFocus = KeyFocusTargetSnapshot(pid, windowID, afterCGWindowInfo);
  NSDictionary *focusIdentityComparison = SameGlobalFocusIdentity(beforeSample, afterSample,
    beforeGlobalFocus, afterGlobalFocus, beforeAppElement, afterAppElement,
    beforeAppWindow, afterAppWindow, beforeFocusedElement, afterFocusedElement,
    beforeElementWindow, afterElementWindow);
  NSDictionary *targetAfterIdentity = ValidateTarget(pid, windowID, x, y, width, height);
  BOOL targetWindowStillFocused = [afterTargetFocus[@"available"] boolValue] &&
    [afterTargetFocus[@"focused_window_matches_target"] boolValue] &&
    [afterTargetFocus[@"attribute_errors"][@"focused_window"] intValue] == kAXErrorSuccess;
  BOOL afterGlobalCoherent = GlobalFocusSnapshotIsCoherent(afterSample, afterGlobalFocus);
  BOOL passed = postStatus == noErr && afterGlobalCoherent &&
    [focusIdentityComparison[@"user_global_focus_unchanged"] boolValue] &&
    targetWindowStillFocused && targetAfterIdentity != nil;
  result[@"after"] = @{
    @"sample": afterSample, @"global_focus": afterGlobalFocus, @"target_focus": afterTargetFocus
  };
  result[@"focus_identity_comparison"] = focusIdentityComparison;
  result[@"after_global_focus_coherent_with_frontmost"] = @(afterGlobalCoherent);
  result[@"target_ax_focused_window_still_matches"] = @(targetWindowStillFocused);
  result[@"target_identity_still_bound"] = @(targetAfterIdentity != nil);
  result[@"passed"] = @(passed);
  if (!passed) result[@"error"] = @"focus post 状态或前后台身份保护未通过；没有恢复、再次投递或发送鼠标输入";
  CFRelease(systemWide);
  return result;
}

// 离线自测验证 record 字节布局；不创建 AX 对象、采样桌面或枚举窗口。
static NSDictionary *OfflineSelfTest(void) {
  NSDictionary *recordLayout = FocusRecordLayoutSelfTest();
  return @{
    @"mode": @"key-focus-offline-self-test", @"offline": @YES,
    @"passed": recordLayout[@"passed"],
    @"window_discovery_called": @NO, @"screen_sampling_called": @NO,
    @"systemwide_ax_query_called": @NO, @"input_post_called": @NO,
    @"post_to_psn_called": @NO, @"focus_mutation_called": @NO, @"ui_content_captured": @NO,
    @"focus_record_layout": recordLayout
  };
}

// 输出全局 AX 与 WeChat 窗口的当前焦点身份；缺失属性只记录错误，不中断只读诊断。
static NSDictionary *InspectFocus(void) {
  NSDictionary *sample = Sample(@"inspect_focus");
  CFArrayRef rawWindowInfo = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
  NSDictionary *cgWindowInfo = @{ @"windows": rawWindowInfo == NULL ? @[] : CFBridgingRelease(rawWindowInfo) };
  AXUIElementRef systemWide = AXUIElementCreateSystemWide();
  NSDictionary *globalFocus = nil;
  AXError systemWideError = systemWide == NULL ? kAXErrorFailure : kAXErrorSuccess;
  if (systemWide != NULL) {
    AXUIElementSetMessagingTimeout(systemWide, 0.75f);
    globalFocus = KeyFocusGlobalSnapshot(systemWide, cgWindowInfo, NULL, NULL, NULL, NULL);
    CFRelease(systemWide);
  } else {
    globalFocus = @{
      @"focused_application": @{@"pid": @0, @"focused_window": [NSNull null]},
      @"focused_element": [NSNull null],
      @"focused_element_window_matches_application_focused_window": [NSNull null],
      @"attribute_errors": @{@"systemwide": @(systemWideError)}
    };
  }

  NSArray *windows = DiscoverGameWindows();
  NSMutableArray *gameFocus = [NSMutableArray array];
  for (NSDictionary *candidate in windows) {
    int pid = [candidate[@"pid"] intValue], windowID = [candidate[@"window_id"] intValue];
    BOOL targetValid = windowID > 0 && [candidate[@"cg_matches"] intValue] == 1 &&
      [candidate[@"minimized_known"] boolValue] && ![candidate[@"minimized"] boolValue];
    NSDictionary *targetFocus = targetValid
      ? KeyFocusTargetSnapshot(pid, windowID, cgWindowInfo)
      : @{@"available": @NO, @"target_window_id": @(windowID), @"error": @"target identity is not uniquely verified"};
    [gameFocus addObject:@{
      @"pid": @(pid), @"bundle": candidate[@"bundle"] ?: @"",
      @"window_id": @(windowID), @"cg_match_count": candidate[@"cg_matches"] ?: @0,
      @"geometry_valid": @YES, @"minimized_known": candidate[@"minimized_known"] ?: @NO,
      @"minimized": candidate[@"minimized"] ?: [NSNull null],
      @"target_identity_verified": @(targetValid), @"focus": targetFocus
    }];
  }
  return @{
    @"mode": @"inspect-focus", @"read_only": @YES, @"window_discovery_called": @YES,
    @"input_post_called": @NO, @"focus_mutation_called": @NO, @"ui_content_captured": @NO,
    @"sample": sample, @"global_focus": globalFocus,
    @"global_focus_matches_frontmost_pid": @(
      [globalFocus[@"focused_application"][@"pid"] intValue] == [sample[@"frontmost_pid"] intValue]),
    @"game_windows_seen": @(windows.count), @"game_windows": gameFocus
  };
}

// 中文 CLI 分离离线布局自测、只读焦点检查与单次 target-only focus-record 模式。
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc == 2 && strcmp(argv[1], "--self-test") == 0) {
      WriteJSON(OfflineSelfTest());
      return 0;
    }
    if (argc == 2 && strcmp(argv[1], "--inspect-focus") == 0) {
      WriteJSON(InspectFocus());
      return 0;
    }
    if (argc == 8 && strcmp(argv[1], "--focus-only") == 0) {
      NSDictionary *result = FocusOnly(atoi(argv[2]), atoi(argv[3]), atoi(argv[4]),
        atoi(argv[5]), atoi(argv[6]), atoi(argv[7]));
      WriteJSON(result);
      return [result[@"passed"] boolValue] ? 0 : 1;
    }
    WriteJSON(Failure(@"key-focus-probe",
      @"用法：zombie_key_focus_probe --self-test | --inspect-focus | --focus-only pid window_id bounds_x bounds_y bounds_width bounds_height"));
    return 2;
  }
}
