#include "src/swift/log-bridge.h"

#include <cstdint>

#include <absl/base/log_severity.h>
#include <absl/log/log.h>
#include <absl/log/vlog_is_on.h>
#include <absl/strings/string_view.h>

namespace fasterswiper::swift_log {

bool VLogIsOn(int32_t level, absl::string_view file) {
  return level <= absl::log_internal::VLogLevel(file);
}

void LogMessage(absl::LogSeverity severity, int32_t verbosity,
                absl::string_view file, int32_t line,
                absl::string_view message) {
  if (verbosity >= 0) {
    LOG(LEVEL(severity)).AtLocation(file, line).WithVerbosity(verbosity)
        << message;
  } else {
    LOG(LEVEL(severity)).AtLocation(file, line) << message;
  }
}

}  // namespace fasterswiper::swift_log
