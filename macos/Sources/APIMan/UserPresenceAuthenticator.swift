import AppKit
@preconcurrency import LocalAuthentication

enum UserPresenceError: Error, LocalizedError {
    case unavailable
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "当前 Mac 无法使用 Touch ID 或登录密码认证"
        case .cancelled:
            return "用户取消了认证"
        case .failed(let message):
            return "用户认证失败：\(message)"
        }
    }
}

enum UserPresenceAuthenticator {
    /// Uses the system's device-owner policy. On Macs with Touch ID this
    /// prompts for Touch ID and falls back to the macOS login password; on
    /// Macs without biometrics it prompts for the password directly.
    @discardableResult
    static func authenticate(reason: String) async throws -> LAContext {
        let context = LAContext()
        context.localizedReason = reason
        context.localizedCancelTitle = "拒绝"

        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw UserPresenceError.unavailable
        }

        return try await withCheckedThrowingContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, error in
                if success {
                    continuation.resume(returning: context)
                    return
                }
                if let error = error as? LAError, error.code == .userCancel {
                    continuation.resume(throwing: UserPresenceError.cancelled)
                    return
                }
                continuation.resume(throwing: UserPresenceError.failed(
                    error?.localizedDescription ?? "未知错误"))
            }
        }
    }
}
