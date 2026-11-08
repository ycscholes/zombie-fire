// 独立研究入口：仅本文件可将 raw HID mirror 事件投到 session tap，不进入生产 helper 或打包流程。
#define main zombie_background_input_embedded_main
#include "zombie_background_input.m"
#undef main

// 只比较前台身份与物理光标；这些采样用于及时中止实验，不负责恢复用户状态。
static BOOL SessionFrontOrCursorChanged(NSDictionary *baseline, NSDictionary *sample) {
  if ([baseline[@"frontmost_pid"] intValue] != [sample[@"frontmost_pid"] intValue] ||
      ![baseline[@"frontmost_bundle"] isEqual:sample[@"frontmost_bundle"]]) return YES;
  NSDictionary *firstCursor = baseline[@"cursor"];
  NSDictionary *nextCursor = sample[@"cursor"];
  return fabs([firstCursor[@"x"] doubleValue] - [nextCursor[@"x"] doubleValue]) > 0.5 ||
    fabs([firstCursor[@"y"] doubleValue] - [nextCursor[@"y"] doubleValue]) > 0.5;
}

// 用户已按下任一左键状态时拒绝实验，避免与物理或合并会话输入重叠。
static BOOL LeftButtonAlreadyDown(NSDictionary *sample) {
  return [sample[@"left_button_hid_system_state_read_only"] boolValue] ||
    [sample[@"left_button_combined_session_state_read_only"] boolValue];
}

// 只在 session tap 插入单个事件，并记录明确的全局 session route 与事件字段。
// Apple SDK 将 session tap 描述为 HID/remote-control 事件进入 login session 的位置；
// annotated tap 则处于 session event 已标注并流向应用的位置。本候选只检验插入点差异，
// 不能据此保证光标、前台或游戏行为不受影响。
static BOOL PostSessionEvent(pid_t pid, int windowID, CGEventRef event, NSString *name,
                             NSMutableArray *routes, CGEventTimestamp *lastTimestamp,
                             BOOL *timestampAdjusted) {
  CGEventTimestamp timestamp = CurrentMonotonicTimestampNanoseconds();
  if (timestamp == 0 && *lastTimestamp == 0) return NO;
  if (timestamp == 0 || timestamp <= *lastTimestamp) {
    timestamp = *lastTimestamp + 1;
    *timestampAdjusted = YES;
  }
  CGEventSetTimestamp(event, timestamp);
  CGEventPost(kCGSessionEventTap, event);
  *lastTimestamp = timestamp;
  NSMutableDictionary *route = [MouseRoute(name, pid, windowID, event) mutableCopy];
  route[@"post_route"] = @"CGEventPost(kCGSessionEventTap)";
  route[@"session_tap_route"] = @YES;
  route[@"timestamp_set_immediately_before_post"] = @YES;
  [routes addObject:route];
  return YES;
}

// 每个 down/drag/up 发送后立即采样，再等 16ms 复采；首个变化即回报中断。
static NSDictionary *ObserveSessionEvent(NSDictionary *baseline, NSString *eventName,
                                          NSMutableArray *samples) {
  NSString *immediatePhase = [eventName stringByAppendingString:@"_immediate"];
  NSDictionary *immediate = Sample(immediatePhase);
  [samples addObject:immediate];
  if (SessionFrontOrCursorChanged(baseline, immediate)) {
    return @{ @"changed": @YES, @"phase": immediatePhase };
  }
  usleep(16000);
  NSString *delayedPhase = [eventName stringByAppendingString:@"_after_16ms"];
  NSDictionary *delayed = Sample(delayedPhase);
  [samples addObject:delayed];
  return @{
    @"changed": @(SessionFrontOrCursorChanged(baseline, delayed)),
    @"phase": delayedPhase
  };
}

// 离线构造 session 候选元数据；该模式不找窗口、不采样、不向任何事件流投递。
static NSDictionary *SessionOfflineSelfTest(void) {
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return Failure(@"session-offline-self-test", @"CGEventSetWindowLocation 不可用");
  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (source == NULL) return Failure(@"session-offline-self-test", @"无法创建离线 HID source");
  const int fakePID = 424242, fakeWindowID = 424242, fakeOwnerConnection = 525252;
  CGEventRef event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseDown,
    fakePID, fakeWindowID, fakeOwnerConnection, 432, 833, 2, 33, 60, setLocation);
  if (event == NULL) {
    CFRelease(source);
    return Failure(@"session-offline-self-test", @"无法构造离线 session candidate event");
  }
  CGEventTimestamp timestamp = CurrentMonotonicTimestampNanoseconds();
  if (timestamp > 0) CGEventSetTimestamp(event, timestamp);
  int64_t field101Readback = CGEventGetIntegerValueField(event, (CGEventField)101);
  BOOL passed = timestamp > 0 && CGEventGetTimestamp(event) == timestamp &&
    CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID) == fakePID &&
    CGEventGetIntegerValueField(event, (CGEventField)51) == fakeWindowID &&
    CGEventGetIntegerValueField(event, (CGEventField)52) == fakeOwnerConnection &&
    CGEventGetIntegerValueField(event, kCGMouseEventSubtype) == 0 &&
    CGEventGetFlags(event) == 0;
  NSDictionary *result = @{
    @"mode": @"session-offline-self-test", @"offline": @YES, @"passed": @(passed),
    @"candidate_route": @"CGEventPost(kCGSessionEventTap)",
    @"session_tap_route": @YES, @"annotated_tap_route": @NO,
    @"window_discovery_called": @NO, @"screen_sampling_called": @NO,
    @"post_called": @NO, @"input_post_called": @NO, @"post_to_pid_called": @NO,
    @"timestamp_ns": @(CGEventGetTimestamp(event)),
    @"field_40_pid": @(CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID)),
    @"field_51_window_id": @(CGEventGetIntegerValueField(event, (CGEventField)51)),
    @"field_52_owner_connection": @(CGEventGetIntegerValueField(event, (CGEventField)52)),
    @"field_101_requested_opaque_sample": @60,
    @"field_101_readback_after_window_local_tagging": @(field101Readback),
    @"field_101_readback_matches_request": @(field101Readback == 60),
    @"field_101_note": @"opaque readback only; CGEventSetWindowLocation may rewrite it",
    @"subtype": @(CGEventGetIntegerValueField(event, kCGMouseEventSubtype)),
    @"flags": @(CGEventGetFlags(event))
  };
  CFRelease(event);
  CFRelease(source);
  return result;
}

// 只为一次中断后的唯一释放事件赋予 timestamp 并投递，不重复拖动或重试业务输入。
static BOOL SessionSafetyRelease(pid_t pid, int windowID, CGEventRef releaseEvent,
                                 NSMutableArray *routes, CGEventTimestamp *lastTimestamp,
                                 BOOL *timestampAdjusted) {
  return PostSessionEvent(pid, windowID, releaseEvent, @"unique_safety_release",
    routes, lastTimestamp, timestampAdjusted);
}

// 在严格绑定的游戏窗口内只运行一次 session-tap drag；首个前台/光标变化即停止。
static NSDictionary *SessionDragProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                                      int bx, int by, int bw, int bh, int field101Value) {
  NSDictionary *target = ValidateTarget(pid, windowID, bx, by, bw, bh);
  if (target == nil) return Failure(@"session-drag-probe", @"游戏窗身份、几何或最小化状态已变化/不唯一");
  if (x1 < bx || x1 >= bx + bw || y1 < by || y1 >= by + bh ||
      x2 < bx || x2 >= bx + bw || y2 < by || y2 >= by + bh)
    return Failure(@"session-drag-probe", @"拖动端点超出目标窗口");
  if (field101Value <= 0)
    return Failure(@"session-drag-probe", @"field101 必须显式指定当前 HID tap 样本值");
  NSDictionary *owner = ResolveWindowOwner(windowID);
  if (![owner[@"owner_lookup_succeeded"] boolValue] || [owner[@"owner_pid"] intValue] != pid)
    return Failure(@"session-drag-probe", @"无法确认动态窗口 owner 属于目标 PID；没有 post");
  int ownerConnection = [owner[@"owner_connection_id"] intValue];
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return Failure(@"session-drag-probe", @"CGEventSetWindowLocation 不可用；没有 post");
  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (source == NULL) return Failure(@"session-drag-probe", @"无法创建 HID event source；没有 post");

  NSMutableArray<NSValue *> *events = [NSMutableArray arrayWithCapacity:15];
  NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:15];
  CGEventRef event = CreateHIDMirrorWindowMouseEvent(source, kCGEventMouseMoved, pid,
    windowID, ownerConnection, x1, y1, bx, by, field101Value, setLocation);
  BOOL created = event != NULL;
  if (created) { StoreOwnedEvent(events, event); [names addObject:@"mouse_moved_prime"]; }
  if (created) {
    event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseDown, pid,
      windowID, ownerConnection, x1, y1, bx, by, field101Value, setLocation);
    created = event != NULL;
    if (created) { StoreOwnedEvent(events, event); [names addObject:@"left_mouse_down"]; }
  }
  for (int step = 1; created && step <= 12; step++) {
    double fraction = (double)step / 12.0;
    int x = (int)llround(x1 + (x2 - x1) * fraction);
    int y = (int)llround(y1 + (y2 - y1) * fraction);
    event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseDragged, pid,
      windowID, ownerConnection, x, y, bx, by, field101Value, setLocation);
    created = event != NULL;
    if (created) StoreOwnedEvent(events, event);
    if (created) [names addObject:@"left_mouse_dragged"];
  }
  if (created) {
    event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseUp, pid,
      windowID, ownerConnection, x2, y2, bx, by, field101Value, setLocation);
    created = event != NULL;
    if (created) { StoreOwnedEvent(events, event); [names addObject:@"left_mouse_up"]; }
  }
  if (!created) {
    ReleaseStoredEvents(events);
    CFRelease(source);
    return Failure(@"session-drag-probe", @"raw HID 事件预构造失败；没有 post");
  }

  NSDictionary *before = Sample(@"before");
  NSMutableArray *samples = [NSMutableArray arrayWithObject:before];
  NSMutableArray *routes = [NSMutableArray arrayWithCapacity:15];
  CGEventTimestamp lastTimestamp = 0;
  BOOL timestampAdjusted = NO, buttonDownPosted = NO, buttonDownEventWasPosted = NO;
  BOOL safetyReleaseAttempted = NO, safetyReleasePosted = NO, normalReleasePosted = NO;
  BOOL releaseRequiredAfterError = NO;
  BOOL abortForObservedChange = NO;
  NSUInteger posts = 0;
  NSString *stopReason = @"completed";
  NSString *changePhase = @"";

  if (LeftButtonAlreadyDown(before)) {
    stopReason = @"user input is already active; refused before session post";
  } else if (!PostSessionEvent(pid, windowID, StoredEvent(events, 0), names[0], routes,
      &lastTimestamp, &timestampAdjusted)) {
    stopReason = @"monotonic timestamp unavailable before first post";
  } else {
    posts++;
    usleep(30000);
    NSDictionary *afterPrime = Sample(@"after_mouse_moved_prime_30ms");
    [samples addObject:afterPrime];
    if (SessionFrontOrCursorChanged(before, afterPrime)) {
      abortForObservedChange = YES;
      changePhase = @"after_mouse_moved_prime_30ms";
      stopReason = @"frontmost application or physical cursor changed after session prime; stopped before down";
    } else if (LeftButtonAlreadyDown(afterPrime)) {
      abortForObservedChange = YES;
      changePhase = @"left_button_state_after_mouse_moved_prime_30ms";
      stopReason = @"left button state became active after session prime; stopped before down";
    } else if (!PostSessionEvent(pid, windowID, StoredEvent(events, 1), names[1], routes,
        &lastTimestamp, &timestampAdjusted)) {
      stopReason = @"timestamp unavailable before down; no button-down post";
    } else {
      posts++;
      buttonDownPosted = YES;
      buttonDownEventWasPosted = YES;
      NSDictionary *observation = ObserveSessionEvent(before, @"after_left_mouse_down", samples);
      if ([observation[@"changed"] boolValue]) {
        abortForObservedChange = YES;
        changePhase = observation[@"phase"];
      }
      if (!abortForObservedChange) {
        usleep(64000);
        NSDictionary *hold80 = Sample(@"after_left_mouse_down_80ms");
        [samples addObject:hold80];
        if (SessionFrontOrCursorChanged(before, hold80)) {
          abortForObservedChange = YES;
          changePhase = @"after_left_mouse_down_80ms";
        }
      }
      if (abortForObservedChange) {
        stopReason = [NSString stringWithFormat:@"frontmost application or physical cursor changed at %@", changePhase];
      } else {
        for (NSUInteger index = 2; index < 14; index++) {
          if (!PostSessionEvent(pid, windowID, StoredEvent(events, index), names[index], routes,
              &lastTimestamp, &timestampAdjusted)) {
            stopReason = @"timestamp unavailable during drag";
            releaseRequiredAfterError = YES;
            break;
          }
          posts++;
          observation = ObserveSessionEvent(before,
            [NSString stringWithFormat:@"drag_%lu", (unsigned long)(index - 1)], samples);
          if ([observation[@"changed"] boolValue]) {
            abortForObservedChange = YES;
            changePhase = observation[@"phase"];
            stopReason = [NSString stringWithFormat:@"frontmost application or physical cursor changed at %@", changePhase];
            break;
          }
        }
      }
      if (buttonDownPosted) {
        if (abortForObservedChange || releaseRequiredAfterError) {
          safetyReleaseAttempted = YES;
          if (SessionSafetyRelease(pid, windowID, StoredEvent(events, 14), routes,
              &lastTimestamp, &timestampAdjusted)) {
            posts++;
            safetyReleasePosted = YES;
            buttonDownPosted = NO;
            NSDictionary *releaseObservation = ObserveSessionEvent(before,
              @"after_unique_safety_release", samples);
            if ([releaseObservation[@"changed"] boolValue]) {
              abortForObservedChange = YES;
              if (changePhase.length == 0) changePhase = releaseObservation[@"phase"];
            }
          } else {
            [samples addObject:Sample(@"after_unique_safety_release_attempt_failed")];
          }
        } else if (PostSessionEvent(pid, windowID, StoredEvent(events, 14), names[14], routes,
            &lastTimestamp, &timestampAdjusted)) {
          posts++;
          normalReleasePosted = YES;
          buttonDownPosted = NO;
          observation = ObserveSessionEvent(before, @"after_left_mouse_up", samples);
          if ([observation[@"changed"] boolValue]) {
            abortForObservedChange = YES;
            changePhase = observation[@"phase"];
            stopReason = [NSString stringWithFormat:@"frontmost application or physical cursor changed at %@", changePhase];
          }
        } else {
          stopReason = @"timestamp unavailable before up; using one unique safety release";
          safetyReleaseAttempted = YES;
          if (SessionSafetyRelease(pid, windowID, StoredEvent(events, 14), routes,
              &lastTimestamp, &timestampAdjusted)) {
            posts++;
            safetyReleasePosted = YES;
            buttonDownPosted = NO;
            NSDictionary *releaseObservation = ObserveSessionEvent(before,
              @"after_unique_safety_release", samples);
            if ([releaseObservation[@"changed"] boolValue]) {
              abortForObservedChange = YES;
              if (changePhase.length == 0) changePhase = releaseObservation[@"phase"];
            }
          } else {
            [samples addObject:Sample(@"after_unique_safety_release_attempt_failed")];
          }
        }
      }
    }
  }

  ReleaseStoredEvents(events);
  CFRelease(source);
  NSMutableDictionary *result = [@{
    @"mode": @"session-drag-probe", @"target": target, @"samples": samples,
    @"routes": routes, @"post_route": @"CGEventPost(kCGSessionEventTap)",
    @"session_tap_route": @YES, @"annotated_tap_route": @NO,
    @"post_count": @(posts), @"post_to_pid_called": @NO,
    @"global_hid_post_called": @NO, @"global_session_post_called": @YES,
    @"activation_called": @NO, @"physical_cursor_warp_called": @NO,
    @"field_52_source": @"dynamic_sls_window_owner_connection",
    @"field_101_value": @(field101Value), @"field_101_semantics": @"opaque current-run HID sample",
    @"timestamp_source": @"mach_absolute_time converted to nanoseconds",
    @"timestamp_adjusted_for_strict_order": @(timestampAdjusted),
    @"front_or_cursor_change_detected": @(abortForObservedChange),
    @"possible_physical_input_interaction_observed": @(abortForObservedChange),
    @"button_down_posted": @(buttonDownEventWasPosted),
    @"safety_release_attempted": @(safetyReleaseAttempted),
    @"safety_release_posted": @(safetyReleasePosted),
    @"normal_release_posted": @(normalReleasePosted),
    @"button_down_may_remain_active": @(buttonDownPosted),
    @"stop_reason": stopReason,
    @"business_response": @"requires visible UI verification"
  } mutableCopy];
  [result addEntriesFromDictionary:owner];
  return result;
}

// 中文 CLI 仅暴露一个有界单次 session 实验和无投递自测，不进入生产 helper。
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc == 2 && strcmp(argv[1], "--self-test") == 0) {
      NSDictionary *result = SessionOfflineSelfTest();
      WriteJSON(result);
      return [result[@"passed"] boolValue] ? 0 : 1;
    }
    if (argc == 13 && strcmp(argv[1], "--session") == 0) {
      int values[11] = { 0 };
      for (int index = 0; index < 11; index++) {
        if (!ParseInt(argv[index + 2], &values[index])) {
          WriteJSON(Failure(@"session-drag-probe", @"参数格式错误；没有 post"));
          return 2;
        }
      }
      NSDictionary *result = SessionDragProbe(values[0], values[1], values[2], values[3],
        values[4], values[5], values[6], values[7], values[8], values[9], values[10]);
      WriteJSON(result);
      return result[@"error"] == nil ? 0 : 1;
    }
    WriteJSON(Failure(@"session-drag-probe", @"用法：zombie_session_probe --self-test | --session pid window_id x1 y1 x2 y2 bounds_x bounds_y bounds_width bounds_height field101_value"));
    return 2;
  }
}
