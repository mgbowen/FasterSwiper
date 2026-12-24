#include "src/gzip.h"

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <fcntl.h>
#include <filesystem>
#include <memory>
#include <string>
#include <system_error>
#include <unistd.h>
#include <utility>
#include <vector>
#include <zlib.h>

#include <absl/status/status.h>
#include <absl/status/status_macros.h>
#include <absl/strings/ascii.h>
#include <absl/strings/str_cat.h>
#include <sys/stat.h>

namespace fasterswiper {
namespace {

constexpr size_t kMaxZlibChunkBytes = size_t{1024} * 1024;
constexpr size_t kZlibOutputBufferBytes = size_t{64} * 1024;

class ScopedFd {
public:
  explicit ScopedFd(int fd) : fd_(fd) {}
  ~ScopedFd() { (void)Close(); }

  ScopedFd(const ScopedFd&) = delete;
  ScopedFd& operator=(const ScopedFd&) = delete;
  ScopedFd(ScopedFd&&) = delete;
  ScopedFd& operator=(ScopedFd&&) = delete;

  [[nodiscard]] int get() const { return fd_; }

  absl::Status Close() {
    if (fd_ >= 0) {
      const int fd = fd_;
      fd_ = -1;
      if (::close(fd) != 0) {
        return absl::ErrnoToStatus(errno, "Failed to close gzip output file");
      }
    }
    return absl::OkStatus();
  }

private:
  int fd_ = -1;
};

absl::Status WriteAll(int fd, absl::string_view data) {
  size_t offset = 0;
  while (offset < data.size()) {
    const ssize_t written =
        ::write(fd, data.data() + offset, data.size() - offset);
    if (written < 0) {
      if (errno == EINTR) {
        continue;
      }
      return absl::ErrnoToStatus(errno, "Failed to write gzip output file");
    }
    if (written == 0) {
      return absl::InternalError(
          "Failed to write gzip output file: write returned 0 bytes");
    }
    offset += static_cast<size_t>(written);
  }
  return absl::OkStatus();
}

absl::Status DeflateChunk(z_stream& zs, int fd,
                          std::vector<unsigned char>& out_buf,
                          absl::string_view data, size_t& total_written) {
  size_t offset = 0;
  while (offset < data.size()) {
    const size_t chunk_len = std::min(kMaxZlibChunkBytes, data.size() - offset);
    zs.next_in = reinterpret_cast<Bytef*>(
        // NOLINTNEXTLINE(cppcoreguidelines-pro-type-const-cast)
        const_cast<char*>(data.data() + offset));
    zs.avail_in = static_cast<uInt>(chunk_len);

    while (zs.avail_in > 0) {
      zs.next_out = out_buf.data();
      zs.avail_out = static_cast<uInt>(out_buf.size());
      const int ret = ::deflate(&zs, Z_NO_FLUSH);
      if (ret != Z_OK) {
        return absl::InternalError(
            absl::StrCat("zlib deflate failed with code ", ret));
      }
      const size_t produced = out_buf.size() - zs.avail_out;
      if (produced > 0) {
        RETURN_IF_ERROR(WriteAll(
            fd, absl::string_view(reinterpret_cast<const char*>(out_buf.data()),
                                  produced)));
        total_written += produced;
      }
    }
    offset += chunk_len;
  }
  return absl::OkStatus();
}

absl::Status FinishDeflate(z_stream& zs, int fd,
                           std::vector<unsigned char>& out_buf,
                           size_t& total_written) {
  zs.next_in = nullptr;
  zs.avail_in = 0;
  while (true) {
    zs.next_out = out_buf.data();
    zs.avail_out = static_cast<uInt>(out_buf.size());
    const int ret = ::deflate(&zs, Z_FINISH);
    if (ret != Z_OK && ret != Z_STREAM_END) {
      return absl::InternalError(
          absl::StrCat("zlib deflate finish failed with code ", ret));
    }
    const size_t produced = out_buf.size() - zs.avail_out;
    if (produced > 0) {
      RETURN_IF_ERROR(WriteAll(
          fd, absl::string_view(reinterpret_cast<const char*>(out_buf.data()),
                                produced)));
      total_written += produced;
    }
    if (ret == Z_STREAM_END) {
      break;
    }
  }
  return absl::OkStatus();
}

}  // namespace

struct GzipFileWriter::Impl {
  Impl(std::string target, std::string temp, int raw_fd)
      : target_path(std::move(target)),
        tmp_path(std::move(temp)),
        fd(raw_fd),
        out_buf(kZlibOutputBufferBytes) {}

  ~Impl() {
    if (zlib_initialized) {
      ::deflateEnd(&zs);
    }
    if (!committed) {
      (void)fd.Close();
      ::unlink(tmp_path.c_str());
    }
  }

  Impl(const Impl&) = delete;
  Impl& operator=(const Impl&) = delete;
  Impl(Impl&&) = delete;
  Impl& operator=(Impl&&) = delete;

  std::string target_path;
  std::string tmp_path;
  ScopedFd fd;
  z_stream zs{};
  bool zlib_initialized = false;
  std::vector<unsigned char> out_buf;
  size_t total_written = 0;
  bool finished = false;
  bool committed = false;
  absl::Status error = absl::OkStatus();
};

GzipFileWriter::GzipFileWriter(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}

GzipFileWriter::~GzipFileWriter() = default;
GzipFileWriter::GzipFileWriter(GzipFileWriter&&) noexcept = default;
GzipFileWriter& GzipFileWriter::operator=(GzipFileWriter&&) noexcept = default;

absl::StatusOr<GzipFileWriter> GzipFileWriter::Create(absl::string_view path) {
  if (absl::StripAsciiWhitespace(path).empty()) {
    return absl::InvalidArgumentError("Gzip output path must not be empty");
  }

  const std::string path_str(path);
  const std::filesystem::path fs_path(path_str);
  const std::filesystem::path filename = fs_path.filename();
  if (path_str.back() == '/' || filename.empty() || filename == "." ||
      filename == "..") {
    return absl::InvalidArgumentError(
        absl::StrCat("Gzip output path is a directory: ", path_str));
  }

  struct stat target_st{};
  if (::stat(path_str.c_str(), &target_st) == 0 && S_ISDIR(target_st.st_mode)) {
    return absl::InvalidArgumentError(
        absl::StrCat("Gzip output path is a directory: ", path_str));
  }

  const std::filesystem::path parent_dir =
      fs_path.has_parent_path() && !fs_path.parent_path().empty()
          ? fs_path.parent_path()
          : std::filesystem::path(".");
  if (fs_path.has_parent_path() && !fs_path.parent_path().empty()) {
    std::error_code ec;
    std::filesystem::create_directories(parent_dir, ec);
    if (ec) {
      return absl::InternalError(
          absl::StrCat("Failed to create parent directory '",
                       parent_dir.string(), "': ", ec.message()));
    }
  }

  std::string tmp_path =
      (parent_dir / absl::StrCat(".", filename.string(), ".tmp.XXXXXX"))
          .string();
  const int raw_fd = ::mkstemp(tmp_path.data());
  if (raw_fd < 0) {
    return absl::ErrnoToStatus(errno, "Failed to create temporary gzip file");
  }

  auto impl = std::make_unique<Impl>(path_str, std::move(tmp_path), raw_fd);

  // NOLINTNEXTLINE(cppcoreguidelines-pro-type-vararg)
  if (::fcntl(impl->fd.get(), F_SETFD, FD_CLOEXEC) != 0) {
    return absl::ErrnoToStatus(
        errno, "Failed to set FD_CLOEXEC on temporary gzip file");
  }

  const int init_ret =
      ::deflateInit2(&impl->zs, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8,
                     Z_DEFAULT_STRATEGY);
  if (init_ret != Z_OK) {
    return absl::InternalError(
        absl::StrCat("zlib deflateInit2 failed with code ", init_ret));
  }
  impl->zlib_initialized = true;

  return GzipFileWriter(std::move(impl));
}

absl::Status GzipFileWriter::Write(absl::string_view data) {
  if (impl_ == nullptr || impl_->finished) {
    return absl::FailedPreconditionError(
        "GzipFileWriter is already finished or moved-from");
  }
  if (!impl_->error.ok()) {
    return impl_->error;
  }
  absl::Status status = DeflateChunk(impl_->zs, impl_->fd.get(), impl_->out_buf,
                                     data, impl_->total_written);
  if (!status.ok()) {
    impl_->error = status;
  }
  return status;
}

absl::Status GzipFileWriter::Write(const absl::Cord& data) {
  if (impl_ == nullptr || impl_->finished) {
    return absl::FailedPreconditionError(
        "GzipFileWriter is already finished or moved-from");
  }
  if (!impl_->error.ok()) {
    return impl_->error;
  }
  for (absl::string_view chunk : data.Chunks()) {
    RETURN_IF_ERROR(Write(chunk));
  }
  return absl::OkStatus();
}

absl::StatusOr<size_t> GzipFileWriter::Finish() {
  if (impl_ == nullptr || impl_->finished) {
    return absl::FailedPreconditionError(
        "GzipFileWriter is already finished or moved-from");
  }
  impl_->finished = true;
  if (!impl_->error.ok()) {
    return impl_->error;
  }

  RETURN_IF_ERROR(FinishDeflate(impl_->zs, impl_->fd.get(), impl_->out_buf,
                                impl_->total_written));
  ::deflateEnd(&impl_->zs);
  impl_->zlib_initialized = false;

  RETURN_IF_ERROR(impl_->fd.Close());

  if (::rename(impl_->tmp_path.c_str(), impl_->target_path.c_str()) != 0) {
    if (errno == EISDIR) {
      return absl::InvalidArgumentError(absl::StrCat(
          "Gzip output path is a directory: ", impl_->target_path));
    }
    return absl::ErrnoToStatus(errno, "Failed to rename gzip output file");
  }

  impl_->committed = true;
  return impl_->total_written;
}

}  // namespace fasterswiper
