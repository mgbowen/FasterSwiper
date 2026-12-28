#pragma once

#include <cstdint>

#include <absl/base/log_severity.h>
#include <absl/strings/string_view.h>

namespace fasterswiper::swift_log {

// Alias exposes absl::LogSeverity cleanly to Swift without inline-namespace
// lookup issues.
using LogSeverity = absl::LogSeverity;

// Returns true if VLOG(level) is enabled for `file` under Abseil's current
// --v and --vmodule configuration.
bool VLogIsOn(int32_t level, absl::string_view file);

// Emits a log entry through Abseil's logging pipeline attributed to
// `file`:`line`. Pass a negative `verbosity` for non-VLOG messages.
void LogMessage(LogSeverity severity, int32_t verbosity,
                absl::string_view file, int32_t line,
                absl::string_view message);

}  // namespace fasterswiper::swift_log
