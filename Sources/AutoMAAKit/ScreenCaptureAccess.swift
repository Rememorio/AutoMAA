import CoreGraphics

/// Check in the process starting maa-cli. Never request access from a scheduled workflow.
public enum ScreenCaptureAccess {
    public static func isGranted() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @MainActor
    public static func request() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    static let guidance = "请在 AutoMAA 的“设置 → MAA 环境 → 录屏权限”中检查授权。更新后若开关已打开仍无法录屏，请在系统设置中移除旧条目，重新添加当前 AutoMAA 并重新打开应用"
}
