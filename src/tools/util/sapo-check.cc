#include "src/tools/util/sapo-check.h"

#include "src/cf-util.h"

#include <array>
#include <dlfcn.h>

#include <ApplicationServices/ApplicationServices.h>
#include <CoreFoundation/CoreFoundation.h>
#include <absl/status/status.h>

namespace fasterswiper {
namespace {

// Dynamically look up macOS 27.3+ AXUIElement CFStringRef constants so this
// file compiles with macOS < 27.3 SDKs while still using the official OS
// symbols at runtime on macOS 27.3+.
CFStringRef LookupAXStringConstant(const char* symbol_name) {
  const auto* symbol =
      static_cast<const CFStringRef*>(dlsym(RTLD_DEFAULT, symbol_name));
  return symbol != nullptr ? *symbol : nullptr;
}

}  // namespace

absl::Status CheckForSapoPermissions() {
  if (__builtin_available(macOS 27.3, *)) {
    const CFStringRef target_bundle_id_key =
        LookupAXStringConstant("kAXTrustedCheckOptionTargetBundleIdentifier");
    const CFStringRef target_all_apps =
        LookupAXStringConstant("kAXTrustedCheckTargetAllApplications");
    if (target_bundle_id_key != nullptr && target_all_apps != nullptr) {
      std::array<const void*, 2> keys{
          kAXTrustedCheckOptionPrompt,
          target_bundle_id_key,
      };
      std::array<const void*, 2> values{
          kCFBooleanTrue,
          target_all_apps,
      };
      const auto opts = WrapCFUnique(CFDictionaryCreate(
          nullptr, keys.data(), values.data(),
          static_cast<CFIndex>(keys.size()), &kCFTypeDictionaryKeyCallBacks,
          &kCFTypeDictionaryValueCallBacks));
      const bool ok = AXIsProcessTrustedWithOptions(opts.get());
      if (!ok) {
        if (AXIsProcessTrusted()) {
          return absl::PermissionDeniedError(
              "Only per-app System & App Protection Override access is "
              "granted, which is insufficient. Please enable full System & "
              "App Protection Override (\"Control Your Entire Mac and All "
              "Apps\") in System Settings -> Privacy & Security -> System & "
              "App Protection Override.");
        }
        return absl::PermissionDeniedError(
            "System & App Protection Override permission not granted. Please "
            "enable \"Control Your Entire Mac and All Apps\" in System "
            "Settings -> Privacy & Security -> System & App Protection "
            "Override.");
      }

      return absl::OkStatus();
    }
  }

  std::array<const void*, 1> keys{kAXTrustedCheckOptionPrompt};
  std::array<const void*, 1> values{kCFBooleanTrue};
  const auto opts = WrapCFUnique(CFDictionaryCreate(
      nullptr, keys.data(), values.data(), static_cast<CFIndex>(keys.size()),
      &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks));
  const bool ok = AXIsProcessTrustedWithOptions(opts.get());
  if (!ok) {
    return absl::PermissionDeniedError(
        "macOS accessibility permissions not granted.");
  }

  return absl::OkStatus();
}

}  // namespace fasterswiper
