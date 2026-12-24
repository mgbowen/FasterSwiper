#include "src/gzip-test-util.h"

#include <algorithm>
#include <string>
#include <vector>
#include <zlib.h>

#include <absl/cleanup/cleanup.h>
#include <absl/status/status.h>
#include <absl/strings/str_cat.h>

namespace fasterswiper {
namespace {

constexpr size_t kMaxInflateChunkBytes = size_t{1024} * 1024;
constexpr size_t kInflateOutputBufferBytes = size_t{64} * 1024;

}  // namespace

absl::StatusOr<std::string> GunzipForTesting(absl::string_view compressed) {
  if (compressed.empty()) {
    return absl::InvalidArgumentError("Compressed gzip input is empty");
  }

  z_stream zs{};
  const int init_ret = ::inflateInit2(&zs, 15 + 32);
  if (init_ret != Z_OK) {
    return absl::InternalError(
        absl::StrCat("zlib inflateInit2 failed with code ", init_ret));
  }
  const absl::Cleanup cleanup = [&] { ::inflateEnd(&zs); };

  std::string out;
  std::vector<char> out_buf(kInflateOutputBufferBytes);
  size_t offset = 0;
  bool stream_ended = false;

  while (!stream_ended) {
    if (zs.avail_in == 0 && offset < compressed.size()) {
      const size_t chunk_len =
          std::min(kMaxInflateChunkBytes, compressed.size() - offset);
      zs.next_in = reinterpret_cast<Bytef*>(
          // NOLINTNEXTLINE(cppcoreguidelines-pro-type-const-cast)
          const_cast<char*>(compressed.data() + offset));
      zs.avail_in = static_cast<uInt>(chunk_len);
      offset += chunk_len;
    }

    zs.next_out = reinterpret_cast<Bytef*>(out_buf.data());
    zs.avail_out = static_cast<uInt>(out_buf.size());
    const int ret = ::inflate(&zs, Z_NO_FLUSH);
    out.append(out_buf.data(), out_buf.size() - zs.avail_out);

    if (ret == Z_STREAM_END) {
      stream_ended = true;
    } else if (ret == Z_DATA_ERROR || ret == Z_BUF_ERROR) {
      return absl::InvalidArgumentError(
          absl::StrCat("Invalid or truncated gzip data (code ", ret, ")"));
    } else if (ret != Z_OK) {
      return absl::InternalError(
          absl::StrCat("zlib inflate failed with code ", ret));
    }
  }

  return out;
}

}  // namespace fasterswiper
