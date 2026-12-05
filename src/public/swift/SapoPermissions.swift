import ApplicationServices
import Darwin
import Foundation

public enum SapoPermissionStatus: Equatable, Sendable {
    case granted
    case perAppOnly
    case denied
}

public enum SapoPermissions {
    /// Dynamically look up macOS 27.3+ `AXUIElement` `CFStringRef` constants so
    /// this file compiles with macOS < 27.3 SDKs while still using the official
    /// OS symbols at runtime on macOS 27.3+.
    private static func lookupAXStringConstant(_ symbol: String) -> CFString? {
        // RTLD_DEFAULT is `((void *) -2)` in <dlfcn.h>, which Swift cannot
        // import as a C macro.
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbolPtr = dlsym(rtldDefault, symbol) else {
            return nil
        }
        return symbolPtr
            .load(as: Unmanaged<CFString>?.self)?
            .takeUnretainedValue()
    }

    public static func currentStatus(
        prompt: Bool = false
    ) -> SapoPermissionStatus {
        if #available(macOS 27.3, *),
            let targetBundleIdKey = lookupAXStringConstant(
                "kAXTrustedCheckOptionTargetBundleIdentifier"
            ),
            let targetAllApplications = lookupAXStringConstant(
                "kAXTrustedCheckTargetAllApplications"
            )
        {
            let fullOverrideOptions: [NSString: Any] = [
                targetBundleIdKey as NSString: targetAllApplications,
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
