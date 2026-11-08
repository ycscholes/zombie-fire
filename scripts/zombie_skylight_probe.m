// 独立研究入口：复用严格窗口身份检查，只验证 SkyLight 单一 PID 投递路线。
#define main zombie_background_input_embedded_main
#include "zombie_background_input.m"
#undef main

typedef void (*SkyLightPostToPidFunction)(pid_t, CGEventRef);

typedef struct {
  void *handle;
  SkyLightPostToPidFunction post;
} SkyLightPostRoute;

// 只解析已核验的 SkyLight SPI；符号缺失时关闭句柄并拒绝，不切换其他投递路线。
static SkyLightPostRoute ResolveSkyLightPost(void) {
  SkyLightPostRoute route = { NULL, NULL };
  void *handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
    RTLD_LAZY | RTLD_LOCAL);
  if (handle == NULL) return route;
  void *symbol = dlsym(handle, "SLEventPostToPid");
  if (symbol == NULL) {
    dlclose(handle);
    return route;
  }
  memcpy(&route.post, &symbol, sizeof(route.post));
  if (route.post == NULL) {
    dlclose(handle);
    return (SkyLightPostRoute){ NULL, NULL };
  }
  route.handle = handle;
  return route;
}

// 本次候选只在 SkyLight 函数指针存在时投递一次，并记录完整目标路由元数据。
static BOOL PostSkyLightEvent(pid_t pid, int windowID, SkyLightPostToPidFunction postFunction,
                              CGEventRef event, NSString *name, NSMutableArray *routes,
                              BOOL useScreenSpaceWindowLocation, int boundsX, int boundsY,
                              CGEventSetWindowLocationFunction setLocation,
                              CGEventTimestamp *lastTimestamp, BOOL *timestampAdjusted) {
  CGPoint globalPoint = CGEventGetLocation(event);
  CGPoint windowLocationArgument = useScreenSpaceWindowLocation
    ? globalPoint : CGPointMake(globalPoint.x - boundsX, globalPoint.y - boundsY);
  if (useScreenSpaceWindowLocation)
    setLocation((const void *)event, globalPoint);
  CGEventTimestamp timestamp = CurrentMonotonicTimestampNanoseconds();
  if (timestamp == 0 && *lastTimestamp == 0) return NO;
  if (timestamp == 0 || timestamp <= *lastTimestamp) {
    timestamp = *lastTimestamp + 1;
    *timestampAdjusted = YES;
  }
  CGEventSetTimestamp(event, timestamp);
  postFunction(pid, event);
  *lastTimestamp = timestamp;
  NSMutableDictionary *route = [MouseRoute(name, pid, windowID, event) mutableCopy];
  route[@"post_route"] = @"SkyLight SLEventPostToPid(pid, event)";
  route[@"window_location_policy"] = useScreenSpaceWindowLocation ? @"screen_space" : @"previous_local_space";
  route[@"window_location_argument"] = @{
    @"x": @(windowLocationArgument.x), @"y": @(windowLocationArgument.y)
  };
  route[@"timestamp_set_immediately_before_post"] = @YES;
  [routes addObject:route];
  return YES;
}

// 仅比较前台身份与物理光标；任何变化都停止实验且不恢复用户状态。
static BOOL SkyLightFrontOrCursorChanged(NSDictionary *baseline, NSDictionary *sample) {
  if ([baseline[@"frontmost_pid"] intValue] != [sample[@"frontmost_pid"] intValue] ||
      ![baseline[@"frontmost_bundle"] isEqual:sample[@"frontmost_bundle"]]) return YES;
  NSDictionary *firstCursor = baseline[@"cursor"];
  NSDictionary *nextCursor = sample[@"cursor"];
  return fabs([firstCursor[@"x"] doubleValue] - [nextCursor[@"x"] doubleValue]) > 0.5 ||
    fabs([firstCursor[@"y"] doubleValue] - [nextCursor[@"y"] doubleValue]) > 0.5;
}

// 用户已按下物理或合并会话左键时拒绝，避免与正在进行的操作重叠。
static BOOL SkyLightLeftButtonAlreadyDown(NSDictionary *sample) {
  return [sample[@"left_button_hid_system_state_read_only"] boolValue] ||
    [sample[@"left_button_combined_session_state_read_only"] boolValue];
}

// 离线检查只解析 SkyLight 符号并构造一个事件，不枚举窗口、采样桌面或投递输入。
static NSDictionary *SkyLightOfflineSelfTest(void) {
  SkyLightPostRoute route = ResolveSkyLightPost();
  if (route.post == NULL)
    return Failure(@"skylight-offline-self-test", @"SLEventPostToPid 未导出；未查询窗口或投递输入");
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (setLocation == NULL || source == NULL) {
    if (source != NULL) CFRelease(source);
    dlclose(route.handle);
    return Failure(@"skylight-offline-self-test", @"离线事件构造所需 API 不可用");
  }
  CGEventRef event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseDown,
    424242, 424242, 525252, 432, 833, 12, 33, 60, setLocation);
  CGEventTimestamp timestamp = CurrentMonotonicTimestampNanoseconds();
  if (event != NULL && timestamp > 0) CGEventSetTimestamp(event, timestamp);
  BOOL passed = event != NULL && timestamp > 0 && CGEventGetTimestamp(event) == timestamp &&
    CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID) == 424242 &&
    CGEventGetIntegerValueField(event, (CGEventField)51) == 424242 &&
    CGEventGetIntegerValueField(event, (CGEventField)52) == 525252 &&
    CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer) == 424242 &&
    CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent) == 424242;
  NSDictionary *result = @{
    @"mode": @"skylight-offline-self-test", @"offline": @YES, @"passed": @(passed),
    @"candidate_route": @"SkyLight SLEventPostToPid(pid, event)",
    @"symbol_resolved_read_only": @YES, @"window_discovery_called": @NO,
    @"screen_sampling_called": @NO, @"input_post_called": @NO,
    @"post_to_pid_called": @NO, @"global_post_called": @NO,
    @"field_40_pid": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID)),
    @"field_51_window_id": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, (CGEventField)51)),
    @"field_52_owner_connection": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, (CGEventField)52)),
    @"field_101_opaque_sample": @60,
    @"field_101_readback": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, (CGEventField)101)),
    @"field_91_window_under_pointer": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer)),
    @"field_92_window_under_pointer_handled": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent)),
    @"timestamp_ns": event == NULL ? @0 : @(CGEventGetTimestamp(event))
  };
  if (event != NULL) CFRelease(event);
  CFRelease(source);
  dlclose(route.handle);
  return result;
}

// 在严格绑定的游戏窗执行一次 raw HID mirror 拖动；首个前台/光标变化即中止并释放。
static NSDictionary *SkyLightDragProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                                        int bx, int by, int bw, int bh, int field101Value,
                                        BOOL useScreenSpaceWindowLocation) {
  NSString *mode = useScreenSpaceWindowLocation
    ? @"skylight-drag-screen-location-probe" : @"skylight-drag-probe";
  NSDictionary *target = ValidateTarget(pid, windowID, bx, by, bw, bh);
  if (target == nil) return Failure(mode, @"游戏窗身份、几何或最小化状态已变化/不唯一");
  if (x1 < bx || x1 >= bx + bw || y1 < by || y1 >= by + bh ||
      x2 < bx || x2 >= bx + bw || y2 < by || y2 >= by + bh)
    return Failure(mode, @"拖动端点超出目标窗口");
  if (field101Value <= 0)
    return Failure(mode, @"field101 必须显式指定本轮 HID tap 样本值");
  NSDictionary *owner = ResolveWindowOwner(windowID);
  if (![owner[@"owner_lookup_succeeded"] boolValue] || [owner[@"owner_pid"] intValue] != pid)
    return Failure(mode, @"无法确认动态窗口 owner 属于目标 PID；没有 post");
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL)
    return Failure(mode, @"CGEventSetWindowLocation 不可用；没有 post");
  SkyLightPostRoute route = ResolveSkyLightPost();
  if (route.post == NULL)
    return Failure(mode, @"SLEventPostToPid 不可用；没有 post 或 fallback");
  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (source == NULL) {
    dlclose(route.handle);
    return Failure(mode, @"无法创建 HID event source；没有 post");
  }

  NSMutableArray<NSValue *> *events = [NSMutableArray arrayWithCapacity:15];
  NSMutableArray<NSValue *> *releaseEvents = [NSMutableArray arrayWithCapacity:13];
  NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:15];
  CGEventRef event = CreateHIDMirrorWindowMouseEvent(source, kCGEventMouseMoved, pid,
    windowID, [owner[@"owner_connection_id"] intValue], x1, y1, bx, by, field101Value, setLocation);
  BOOL created = event != NULL;
  if (created) { StoreOwnedEvent(events, event); [names addObject:@"mouse_moved_prime"]; }
  if (created) {
    event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseDown, pid,
      windowID, [owner[@"owner_connection_id"] intValue], x1, y1, bx, by, field101Value, setLocation);
    created = event != NULL;
    if (created) { StoreOwnedEvent(events, event); [names addObject:@"left_mouse_down"]; }
  }
  event = created ? CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseUp, pid,
    windowID, [owner[@"owner_connection_id"] intValue], x1, y1, bx, by, field101Value, setLocation) : NULL;
  created = created && event != NULL;
  if (created) StoreOwnedEvent(releaseEvents, event);
  for (int step = 1; created && step <= 12; step++) {
    double fraction = (double)step / 12.0;
    int x = (int)llround(x1 + (x2 - x1) * fraction);
    int y = (int)llround(y1 + (y2 - y1) * fraction);
    event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseDragged, pid,
      windowID, [owner[@"owner_connection_id"] intValue], x, y, bx, by, field101Value, setLocation);
    created = event != NULL;
    if (created) {
      StoreOwnedEvent(events, event);
      [names addObject:@"left_mouse_dragged"];
      event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseUp, pid,
        windowID, [owner[@"owner_connection_id"] intValue], x, y, bx, by, field101Value, setLocation);
      created = event != NULL;
      if (created) StoreOwnedEvent(releaseEvents, event);
    }
  }
  if (created) {
    event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseUp, pid,
      windowID, [owner[@"owner_connection_id"] intValue], x2, y2, bx, by, field101Value, setLocation);
    created = event != NULL;
    if (created) { StoreOwnedEvent(events, event); [names addObject:@"left_mouse_up"]; }
  }
  if (!created) {
    ReleaseStoredEvents(events);
    ReleaseStoredEvents(releaseEvents);
    CFRelease(source);
    dlclose(route.handle);
    return Failure(mode, @"raw HID mirror 事件预构造失败；没有 post");
  }

  NSDictionary *before = Sample(@"before");
  NSMutableArray *samples = [NSMutableArray arrayWithObject:before];
  NSMutableArray *routes = [NSMutableArray array];
  CGEventTimestamp lastTimestamp = 0;
  BOOL timestampAdjusted = NO, downPosted = NO, downWasPosted = NO, safetyReleasePosted = NO;
  BOOL frontOrCursorChanged = NO, aborted = NO;
  NSUInteger posts = 0;
  NSString *stopReason = @"completed";
  if (SkyLightLeftButtonAlreadyDown(before)) {
    stopReason = @"physical or combined left button was already down; refused before first post";
  } else if (!PostSkyLightEvent(pid, windowID, route.post, StoredEvent(events, 0), names[0],
      routes, useScreenSpaceWindowLocation, bx, by, setLocation, &lastTimestamp, &timestampAdjusted)) {
    stopReason = @"monotonic timestamp unavailable before first post";
  } else {
    posts++;
    usleep(30000);
    NSDictionary *afterPrime = Sample(@"after_mouse_moved_prime_30ms");
    [samples addObject:afterPrime];
    if (SkyLightFrontOrCursorChanged(before, afterPrime)) {
      aborted = YES;
      frontOrCursorChanged = YES;
      stopReason = @"frontmost application or physical cursor changed after prime; stopped before down";
    } else if (SkyLightLeftButtonAlreadyDown(afterPrime)) {
      aborted = YES;
      stopReason = @"physical or combined left button became active after prime; stopped before down";
    } else if (!PostSkyLightEvent(pid, windowID, route.post, StoredEvent(events, 1), names[1],
        routes, useScreenSpaceWindowLocation, bx, by, setLocation, &lastTimestamp, &timestampAdjusted)) {
      stopReason = @"timestamp unavailable before down; no button-down post";
    } else {
      posts++;
      downPosted = YES;
      downWasPosted = YES;
      NSDictionary *immediateDown = Sample(@"after_left_mouse_down_immediate");
      [samples addObject:immediateDown];
      if (SkyLightFrontOrCursorChanged(before, immediateDown) || SkyLightLeftButtonAlreadyDown(immediateDown)) {
        aborted = YES;
        frontOrCursorChanged = SkyLightFrontOrCursorChanged(before, immediateDown);
        stopReason = frontOrCursorChanged ? @"frontmost application or physical cursor changed after down" :
          @"physical or combined left button became active during down";
      }
      if (!aborted) {
        usleep(16000);
        NSDictionary *afterDown = Sample(@"after_left_mouse_down_16ms");
        [samples addObject:afterDown];
        if (SkyLightFrontOrCursorChanged(before, afterDown) || SkyLightLeftButtonAlreadyDown(afterDown)) {
          aborted = YES;
          frontOrCursorChanged = SkyLightFrontOrCursorChanged(before, afterDown);
          stopReason = frontOrCursorChanged ? @"frontmost application or physical cursor changed after down" :
            @"physical or combined left button became active during down";
        }
      }
      if (!aborted) {
        usleep(64000);
        NSDictionary *holding = Sample(@"holding_80ms");
        [samples addObject:holding];
        if (SkyLightFrontOrCursorChanged(before, holding) || SkyLightLeftButtonAlreadyDown(holding)) {
          aborted = YES;
          frontOrCursorChanged = SkyLightFrontOrCursorChanged(before, holding);
          stopReason = frontOrCursorChanged ? @"frontmost application or physical cursor changed while holding" :
            @"physical or combined left button became active while holding";
        }
      }
      for (NSUInteger index = 2; !aborted && index < 14; index++) {
        if (!PostSkyLightEvent(pid, windowID, route.post, StoredEvent(events, index), names[index],
            routes, useScreenSpaceWindowLocation, bx, by, setLocation, &lastTimestamp, &timestampAdjusted)) {
          stopReason = @"timestamp unavailable during drag";
          aborted = YES;
          break;
        }
        posts++;
        usleep(16000);
        NSString *phase = [NSString stringWithFormat:@"after_drag_%lu", (unsigned long)(index - 1)];
        NSDictionary *sample = Sample(phase);
        [samples addObject:sample];
        if (SkyLightFrontOrCursorChanged(before, sample) || SkyLightLeftButtonAlreadyDown(sample)) {
          aborted = YES;
          frontOrCursorChanged = SkyLightFrontOrCursorChanged(before, sample);
          stopReason = frontOrCursorChanged ? [NSString stringWithFormat:@"frontmost application or physical cursor changed at %@", phase] :
            @"physical or combined left button became active during drag";
        }
      }
      if (aborted && downPosted) {
        NSUInteger releaseIndex = MIN((NSUInteger)(posts > 2 ? posts - 2 : 0), releaseEvents.count - 1);
        if (PostSkyLightEvent(pid, windowID, route.post, StoredEvent(releaseEvents, releaseIndex),
            @"unique_safety_release", routes, useScreenSpaceWindowLocation, bx, by, setLocation,
            &lastTimestamp, &timestampAdjusted)) {
          posts++;
          safetyReleasePosted = YES;
          downPosted = NO;
          NSDictionary *releaseSample = Sample(@"after_unique_safety_release");
          [samples addObject:releaseSample];
          if (SkyLightFrontOrCursorChanged(before, releaseSample)) frontOrCursorChanged = YES;
        } else {
          [samples addObject:Sample(@"after_unique_safety_release_attempt_failed")];
          stopReason = [stopReason stringByAppendingString:@"; safety release could not be timestamped"];
        }
      } else if (!aborted && !PostSkyLightEvent(pid, windowID, route.post,
          StoredEvent(events, 14), names[14], routes, useScreenSpaceWindowLocation, bx, by,
          setLocation, &lastTimestamp, &timestampAdjusted)) {
        if (PostSkyLightEvent(pid, windowID, route.post, StoredEvent(releaseEvents, 12),
            @"unique_safety_release", routes, useScreenSpaceWindowLocation, bx, by, setLocation,
            &lastTimestamp, &timestampAdjusted)) {
          posts++;
          safetyReleasePosted = YES;
          downPosted = NO;
        }
        stopReason = @"timestamp unavailable before normal up; attempted one safety release";
      } else if (!aborted) {
        posts++;
        downPosted = NO;
        NSDictionary *after = Sample(@"after");
        [samples addObject:after];
        if (SkyLightFrontOrCursorChanged(before, after)) {
          frontOrCursorChanged = YES;
          stopReason = @"frontmost application or physical cursor changed after release";
        }
      }
    }
  }

  NSMutableDictionary *result = [@{
    @"mode": mode, @"target": target, @"owner": owner,
    @"samples": samples, @"routes": routes, @"post_route": @"SkyLight SLEventPostToPid(pid, event)",
    @"window_location_policy": useScreenSpaceWindowLocation ? @"screen_space" : @"previous_local_space",
    @"skylight_post_calls": @(posts), @"button_down_posted": @(downWasPosted),
    @"button_still_held_at_exit": @(downPosted),
    @"safety_release_posted": @(safetyReleasePosted), @"post_to_pid_called": @NO,
    @"global_post_called": @NO, @"activation_called": @NO,
    @"physical_cursor_warp_called": @NO, @"field_52_source": @"dynamic_sls_window_owner_connection",
    @"field_101_value": @(field101Value), @"field_101_semantics": @"opaque current-run HID reference value",
    @"timestamp_source": @"mach_absolute_time converted to nanoseconds",
    @"timestamp_adjusted_for_strict_order": @(timestampAdjusted),
    @"front_or_cursor_change_detected": @(frontOrCursorChanged),
    @"stop_reason": stopReason, @"business_response": @"requires visible UI verification"
  } mutableCopy];
  [result addEntriesFromDictionary:owner];
  ReleaseStoredEvents(events);
  ReleaseStoredEvents(releaseEvents);
  CFRelease(source);
  dlclose(route.handle);
  return result;
}

// 中文 CLI 只提供离线自测与单次 drag；不进入默认后台输入 helper 或打包资源。
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc == 2 && strcmp(argv[1], "--self-test") == 0) {
      NSDictionary *result = SkyLightOfflineSelfTest();
      WriteJSON(result);
      return [result[@"passed"] boolValue] ? 0 : 1;
    }
    if (argc == 12 || argc == 13) {
      BOOL useScreenSpaceWindowLocation = argc == 13 &&
        strcmp(argv[argc - 1], "--screen-location") == 0;
      if (argc == 13 && !useScreenSpaceWindowLocation) {
        WriteJSON(Failure(@"skylight-drag-probe", @"未知参数；没有 post"));
        return 2;
      }
      int values[11] = { 0 };
      for (int index = 0; index < 11; index++) {
        if (!ParseInt(argv[index + 1], &values[index])) {
          WriteJSON(Failure(@"skylight-drag-probe", @"参数格式错误；没有 post"));
          return 2;
        }
      }
      NSDictionary *result = SkyLightDragProbe(values[0], values[1], values[2], values[3],
        values[4], values[5], values[6], values[7], values[8], values[9], values[10],
        useScreenSpaceWindowLocation);
      WriteJSON(result);
      return result[@"error"] == nil ? 0 : 1;
    }
    WriteJSON(Failure(@"skylight-drag-probe", @"用法：zombie_skylight_probe --self-test | pid window_id x1 y1 x2 y2 bounds_x bounds_y bounds_width bounds_height field101_value [--screen-location]"));
    return 2;
  }
}
