import ApplicationServices
import Foundation

public enum SapoPermissionStatus: Equatable, Sendable {
    case granted
    case perAppOnly
    case denied
}

public enum SapoPermissions {
    public static func currentStatus(
        prompt: Bool = false
    ) -> SapoPermissionStatus {
        if #available(macOS 27.3, *) {
            let fullOverrideOptions: [NSString: Any] = [
                kAXTrustedCheckOptionTargetBundleIdentifier as NSString:
                    kAXTrustedCheckTargetAllApplications,
                kAXTrustedCheckOptionPrompt.takeUnretainedValue() as NSString:
                    prompt,
            ]

            if AXIsProcessTrustedWithOptions(fullOverrideOptions as CFDictionary)
            {
                return .granted
            }

            if AXIsProcessTrusted() {
                return .perAppOnly
            }

            return .denied
        } else {
            let options: [NSString: Any] = [
                kAXTrustedCheckOptionPrompt.takeUnretainedValue() as NSString:
                    prompt
            ]

            return AXIsProcessTrustedWithOptions(options as CFDictionary)
                ? .granted : .denied
        }
    }

    @discardableResult
    public static func requestFullOverride() -> SapoPermissionStatus {
        currentStatus(prompt: true)
    }
}
