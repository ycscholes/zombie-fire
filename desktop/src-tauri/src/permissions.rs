use serde::Serialize;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum PermissionState {
    Granted,
    Denied,
    NeedsAuthorization,
    NotChecked,
    TimedOut,
    Unavailable,
    Unsupported,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct PermissionStatus {
    pub platform: &'static str,
    pub accessibility: PermissionState,
    pub automation: PermissionState,
}

/// macOS 的原生辅助功能权限查询与请求；其他平台只返回不支持状态。
#[cfg(target_os = "macos")]
mod platform {
    use super::{PermissionState, PermissionStatus};
    use std::{
        ffi::c_void,
        process::{Command, Stdio},
    };

    const ACCESSIBILITY_SETTINGS_URL: &str =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility";

    #[link(name = "ApplicationServices", kind = "framework")]
    extern "C" {
        static kAXTrustedCheckOptionPrompt: *const c_void;
        fn AXIsProcessTrustedWithOptions(options: *const c_void) -> u8;
    }

    #[link(name = "CoreFoundation", kind = "framework")]
    extern "C" {
        static kCFBooleanTrue: *const c_void;
        fn CFDictionaryCreate(
            allocator: *const c_void,
            keys: *const *const c_void,
            values: *const *const c_void,
            count: isize,
            key_callbacks: *const c_void,
            value_callbacks: *const c_void,
        ) -> *const c_void;
        fn CFRelease(value: *const c_void);
    }

    fn accessibility_trusted(prompt: bool) -> Result<bool, String> {
        if !prompt {
            return Ok(unsafe { AXIsProcessTrustedWithOptions(std::ptr::null()) != 0 });
        }

        unsafe {
            let keys = [kAXTrustedCheckOptionPrompt];
            let values = [kCFBooleanTrue];
            let options = CFDictionaryCreate(
                std::ptr::null(),
                keys.as_ptr(),
                values.as_ptr(),
                1,
                std::ptr::null(),
                std::ptr::null(),
            );
            if options.is_null() {
                return Err("无法创建辅助功能权限请求参数".to_string());
            }
            let trusted = AXIsProcessTrustedWithOptions(options) != 0;
            CFRelease(options);
            Ok(trusted)
        }
    }

    fn open_settings(url: &str) -> Result<(), String> {
        let status = Command::new("/usr/bin/open")
            .arg(url)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .map_err(|error| format!("无法打开 macOS 授权设置：{error}"))?;
        if !status.success() {
            return Err("无法打开 macOS 授权设置".to_string());
        }
        Ok(())
    }

    fn permission_status() -> PermissionStatus {
        let accessibility = match accessibility_trusted(false) {
            Ok(true) => PermissionState::Granted,
            Ok(false) => PermissionState::Denied,
            Err(_) => PermissionState::Unavailable,
        };
        PermissionStatus {
            platform: "macos",
            accessibility,
            automation: PermissionState::NotChecked,
        }
    }

    pub fn status(_check_automation: bool) -> PermissionStatus {
        permission_status()
    }

    pub fn request_accessibility() -> Result<PermissionStatus, String> {
        // 仅由显式授权按钮调用；系统提示异步出现，应用不能代替用户打开开关。
        if !accessibility_trusted(true)? {
            open_settings(ACCESSIBILITY_SETTINGS_URL)?;
            return Ok(status(false));
        }
        Ok(status(false))
    }

    pub fn live_preflight() -> Result<(), String> {
        let accessibility = accessibility_trusted(false)
            .map_err(|error| format!("无法读取辅助功能权限：{error}"))?;
        if !accessibility {
            request_accessibility()?;
            return Err(
                "辅助功能尚未授权。已请求 macOS 权限提示并打开设置；请手动开启后重试。".to_string(),
            );
        }

        super::check_live_permissions(false, PermissionState::Granted)
    }
}

#[cfg(target_os = "windows")]
mod platform {
    use super::{PermissionState, PermissionStatus};

    pub fn status(_check_automation: bool) -> PermissionStatus {
        PermissionStatus {
            platform: "windows",
            accessibility: PermissionState::Unsupported,
            automation: PermissionState::Unsupported,
        }
    }

    pub fn request_accessibility() -> Result<PermissionStatus, String> {
        Ok(status(false))
    }

    pub fn live_preflight() -> Result<(), String> {
        Err("Windows 实时输入尚未实现；当前只能运行模拟流程".to_string())
    }
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
mod platform {
    use super::{PermissionState, PermissionStatus};

    pub fn status(_check_automation: bool) -> PermissionStatus {
        PermissionStatus {
            platform: "other",
            accessibility: PermissionState::Unsupported,
            automation: PermissionState::Unsupported,
        }
    }

    pub fn request_accessibility() -> Result<PermissionStatus, String> {
        Ok(status(false))
    }

    pub fn live_preflight() -> Result<(), String> {
        Err("当前平台不支持实时输入".to_string())
    }
}

pub use platform::{live_preflight, request_accessibility, status};

pub fn check_live_permissions(
    dry_run: bool,
    accessibility: PermissionState,
) -> Result<(), String> {
    if dry_run {
        return Ok(());
    }
    if accessibility != PermissionState::Granted {
        return Err("辅助功能尚未授权；实时任务未启动".to_string());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{check_live_permissions, PermissionState};

    #[test]
    fn dry_run_is_not_blocked_by_missing_macos_permissions() {
        assert!(check_live_permissions(true, PermissionState::Denied).is_ok());
    }

    #[test]
    fn live_run_requires_accessibility() {
        let error = check_live_permissions(false, PermissionState::Denied).unwrap_err();
        assert!(error.contains("辅助功能"));
    }

    #[test]
    fn live_run_needs_only_accessibility() {
        assert!(check_live_permissions(false, PermissionState::Granted).is_ok());
    }
}
