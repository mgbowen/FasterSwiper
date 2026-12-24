#include "src/gzip.h"

#include "src/gzip-test-util.h"

#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>
#include <utility>

#include <absl/status/status.h>
#include <absl/strings/cord.h>
#include <absl/time/clock.h>
#include <absl/time/time.h>
#include <gmock/gmock.h>
#include <gtest/gtest.h>
#include <sys/stat.h>

namespace fasterswiper {
namespace {

using ::testing::HasSubstr;
using ::testing::Not;

std::string ReadFile(const std::filesystem::path& path) {
  std::ifstream in(path, std::ios::binary);
  std::ostringstream ss;
  ss << in.rdbuf();
  return ss.str();
}

class GzipTest : public ::testing::Test {
protected:
  void SetUp() override {
    temp_dir_ = std::filesystem::temp_directory_path() /
                ("fasterswiper_gzip_test_" +
                 std::to_string(absl::ToUnixNanos(absl::Now())));
    std::filesystem::create_directories(temp_dir_);
  }

  void TearDown() override {
    std::error_code ec;
    std::filesystem::remove_all(temp_dir_, ec);
  }

  std::filesystem::path temp_dir_;
};

TEST_F(GzipTest, RoundTripStringAndCord) {
  // Empty gzip file (no writes).
  {
    const auto empty_path = temp_dir_ / "empty.gz";
    auto writer = GzipFileWriter::Create(empty_path.string());
    ASSERT_TRUE(writer.ok()) << writer.status();
    auto bytes = writer->Finish();
    ASSERT_TRUE(bytes.ok()) << bytes.status();
    const std::string raw = ReadFile(empty_path);
    EXPECT_EQ(raw.size(), *bytes);
    auto inflated = GunzipForTesting(raw);
    ASSERT_TRUE(inflated.ok()) << inflated.status();
    EXPECT_EQ(*inflated, "");
  }

  // Small string + multi-chunk Cord + large (> 2 MiB) payload.
  {
    const auto out_path = temp_dir_ / "combined.gz";
    auto writer = GzipFileWriter::Create(out_path.string());
    ASSERT_TRUE(writer.ok()) << writer.status();

    const std::string header = "header line\n";
    absl::Cord cord;
    cord.Append("chunk-one ");
    cord.Append(std::string(5000, 'A'));
    cord.Append(" chunk-two\n");

    std::string large(size_t{2} * 1024 * 1024 + 12345, 'x');
    for (size_t i = 0; i < large.size(); i += 97) {
      large[i] = static_cast<char>('a' + (i % 26));
    }

    ASSERT_TRUE(writer->Write(header).ok());
    ASSERT_TRUE(writer->Write(cord).ok());
    ASSERT_TRUE(writer->Write(large).ok());

    auto bytes = writer->Finish();
    ASSERT_TRUE(bytes.ok()) << bytes.status();

    const std::string raw = ReadFile(out_path);
    EXPECT_EQ(raw.size(), *bytes);
    auto inflated = GunzipForTesting(raw);
    ASSERT_TRUE(inflated.ok()) << inflated.status();
    EXPECT_EQ(*inflated, header + std::string(cord) + large);
  }
}

TEST_F(GzipTest, AtomicPermissionsAndErrorSafety) {
  // (a) Created file mode is 0600 and nested parent directories are created.
  const auto nested_path = temp_dir_ / "nested" / "dir" / "private.gz";
  {
    auto writer = GzipFileWriter::Create(nested_path.string());
    ASSERT_TRUE(writer.ok()) << writer.status();
    ASSERT_TRUE(writer->Write("first payload\n").ok());
    ASSERT_TRUE(writer->Finish().ok());
  }
  struct stat st{};
  ASSERT_EQ(::stat(nested_path.c_str(), &st), 0);
  EXPECT_EQ(st.st_mode & 0777, 0600);

  // (b) Empty / whitespace-only paths return kInvalidArgument.
  EXPECT_EQ(GzipFileWriter::Create("").status().code(),
            absl::StatusCode::kInvalidArgument);
  EXPECT_EQ(GzipFileWriter::Create("   ").status().code(),
            absl::StatusCode::kInvalidArgument);

  // (c) Trailing-slash, ".", and ".." paths return kInvalidArgument without
  // creating directories.
  const auto trailing_dir = temp_dir_ / "should_not_exist";
  EXPECT_EQ(GzipFileWriter::Create(trailing_dir.string() + "/").status().code(),
            absl::StatusCode::kInvalidArgument);
  EXPECT_FALSE(std::filesystem::exists(trailing_dir));
  EXPECT_EQ(GzipFileWriter::Create((temp_dir_ / ".").string()).status().code(),
            absl::StatusCode::kInvalidArgument);
  EXPECT_EQ(GzipFileWriter::Create((temp_dir_ / "..").string()).status().code(),
            absl::StatusCode::kInvalidArgument);

  // (d) Existing directory target returns kInvalidArgument and leaves contents
  // untouched.
  const auto existing_dir = temp_dir_ / "existing_dir";
  std::filesystem::create_directories(existing_dir);
  const auto sentinel = existing_dir / "keep.txt";
  {
    std::ofstream out(sentinel, std::ios::binary);
    out << "keep-content";
  }
  EXPECT_EQ(GzipFileWriter::Create(existing_dir.string()).status().code(),
            absl::StatusCode::kInvalidArgument);
  EXPECT_EQ(ReadFile(sentinel), "keep-content");

  // (e) Replacing a symlink replaces the symlink itself with a 0600 regular
  // file while preserving the symlink target's contents.
  const auto target_path = temp_dir_ / "symlink_target.txt";
  {
    std::ofstream out(target_path, std::ios::binary);
    out << "preserve-me";
  }
  const auto symlink_path = temp_dir_ / "link.gz";
  std::filesystem::create_symlink(target_path, symlink_path);
  {
    auto writer = GzipFileWriter::Create(symlink_path.string());
    ASSERT_TRUE(writer.ok()) << writer.status();
    ASSERT_TRUE(writer->Write("new-content").ok());
    ASSERT_TRUE(writer->Finish().ok());
  }
  struct stat link_st{};
  ASSERT_EQ(::lstat(symlink_path.c_str(), &link_st), 0);
  EXPECT_FALSE(S_ISLNK(link_st.st_mode));
  EXPECT_TRUE(S_ISREG(link_st.st_mode));
  EXPECT_EQ(link_st.st_mode & 0777, 0600);
  EXPECT_EQ(ReadFile(target_path), "preserve-me");

  // (f) Overwriting an existing file succeeds with no leftover .tmp.* siblings.
  {
    auto writer = GzipFileWriter::Create(nested_path.string());
    ASSERT_TRUE(writer.ok()) << writer.status();
    ASSERT_TRUE(writer->Write("second payload\n").ok());
    ASSERT_TRUE(writer->Finish().ok());
  }
  auto inflated = GunzipForTesting(ReadFile(nested_path));
  ASSERT_TRUE(inflated.ok()) << inflated.status();
  EXPECT_EQ(*inflated, "second payload\n");
  for (const auto& entry :
       std::filesystem::directory_iterator(nested_path.parent_path())) {
    EXPECT_THAT(entry.path().filename().string(), Not(HasSubstr(".tmp.")));
  }
}

TEST_F(GzipTest, DestructorCleansUpUnfinishedTempFile) {
  const auto new_path = temp_dir_ / "unfinished.gz";
  {
    auto writer = GzipFileWriter::Create(new_path.string());
    ASSERT_TRUE(writer.ok()) << writer.status();
    ASSERT_TRUE(writer->Write("discarded").ok());
  }
  EXPECT_FALSE(std::filesystem::exists(new_path));

  const auto existing_path = temp_dir_ / "existing.gz";
  {
    std::ofstream out(existing_path, std::ios::binary);
    out << "original";
  }
  {
    auto writer = GzipFileWriter::Create(existing_path.string());
    ASSERT_TRUE(writer.ok()) << writer.status();
    ASSERT_TRUE(writer->Write("partial").ok());
  }
  EXPECT_EQ(ReadFile(existing_path), "original");

  for (const auto& entry : std::filesystem::directory_iterator(temp_dir_)) {
    EXPECT_THAT(entry.path().filename().string(), Not(HasSubstr(".tmp.")));
  }
}

TEST_F(GzipTest, OperationsAfterFinishOrMoveFail) {
  const auto out_path = temp_dir_ / "moved.gz";
  auto writer = GzipFileWriter::Create(out_path.string());
  ASSERT_TRUE(writer.ok()) << writer.status();

  GzipFileWriter moved = std::move(*writer);
  EXPECT_EQ(writer->Write("nope").code(),
            absl::StatusCode::kFailedPrecondition);
  EXPECT_EQ(writer->Write(absl::Cord("nope")).code(),
            absl::StatusCode::kFailedPrecondition);
  EXPECT_EQ(writer->Finish().status().code(),
            absl::StatusCode::kFailedPrecondition);

  ASSERT_TRUE(moved.Write("hello").ok());
  ASSERT_TRUE(moved.Finish().ok());

  EXPECT_EQ(moved.Write("after").code(), absl::StatusCode::kFailedPrecondition);
  EXPECT_EQ(moved.Write(absl::Cord("after")).code(),
            absl::StatusCode::kFailedPrecondition);
  EXPECT_EQ(moved.Finish().status().code(),
            absl::StatusCode::kFailedPrecondition);
}

}  // namespace
}  // namespace fasterswiper
