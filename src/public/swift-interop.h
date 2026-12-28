#pragma once

#include "src/public/fasterswiper.h"

#include <cstddef>
#include <string>

#include <absl/status/status.h>
#include <absl/status/statusor.h>

namespace fasterswiper {

// Swift interop helpers: returns Status by value since absl::StatusOr::status()
// returns const Status& without SWIFT_RETURNS_INDEPENDENT_VALUE.
inline absl::Status GetStatus(const absl::StatusOr<std::string>& sor) {
  return sor.status();
}
inline absl::Status GetStatus(const absl::StatusOr<size_t>& sor) {
  return sor.status();
}
inline absl::Status GetStatus(const absl::StatusOr<Daemon>& sor) {
  return sor.status();
}

}  // namespace fasterswiper
