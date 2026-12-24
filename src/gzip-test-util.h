#pragma once

#include <string>

#include <absl/status/statusor.h>
#include <absl/strings/string_view.h>

namespace fasterswiper {

// Decompresses a gzip-formatted buffer for unit test assertions.
absl::StatusOr<std::string> GunzipForTesting(absl::string_view compressed);

}  // namespace fasterswiper
