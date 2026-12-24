#pragma once

#include <cstddef>
#include <memory>

#include <absl/status/status.h>
#include <absl/status/statusor.h>
#include <absl/strings/cord.h>
#include <absl/strings/string_view.h>

namespace fasterswiper {

// Streams gzip-compressed data into a private (0600) sibling temporary file
// and atomically renames it to the target path on Finish().
//
// If destroyed without a successful Finish(), cleans up zlib state, closes the
// file descriptor, and unlinks only the temporary file.
class GzipFileWriter {
public:
  // Opens a sibling temp file for atomic replacement of `path`. Rejects empty,
  // whitespace-only, trailing-slash, ".", "..", and existing-directory paths
  // before creating parent directories.
  static absl::StatusOr<GzipFileWriter> Create(absl::string_view path);

  ~GzipFileWriter();

  GzipFileWriter(const GzipFileWriter&) = delete;
  GzipFileWriter& operator=(const GzipFileWriter&) = delete;
  GzipFileWriter(GzipFileWriter&&) noexcept;
  GzipFileWriter& operator=(GzipFileWriter&&) noexcept;

  absl::Status Write(absl::string_view data);
  absl::Status Write(const absl::Cord& data);

  // Finalizes the gzip stream, checks close(), and atomically renames the temp
  // file into place. Returns total compressed bytes written.
  absl::StatusOr<size_t> Finish();

private:
  struct Impl;
  explicit GzipFileWriter(std::unique_ptr<Impl> impl);

  std::unique_ptr<Impl> impl_;
};

}  // namespace fasterswiper
