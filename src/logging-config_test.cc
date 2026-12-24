#include "src/logging-config.h"

#include "src/gzip-test-util.h"

#include <atomic>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include <absl/flags/reflection.h>
#include <absl/log/log.h>
#include <absl/log/vlog_is_on.h>
#include <absl/status/status.h>
#include <absl/time/clock.h>
#include <absl/time/time.h>
#include <gmock/gmock.h>
#include <gtest/gtest.h>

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

std::string MustGunzip(absl::string_view compressed) {
  auto res = GunzipForTesting(compressed);
  EXPECT_TRUE(res.ok()) << res.status();
  return res.ok() ? *std::move(res) : "";
}

class LoggingConfigTest : public ::testing::Test {
protected:
  void SetUp() override {
    temp_dir_ = std::filesystem::temp_directory_path() /
                ("fasterswiper_logging_test_" +
                 std::to_string(absl::ToUnixNanos(absl::Now())));
    std::filesystem::create_directories(temp_dir_);
    SetDiagnosticOptionsSummary("");
    ASSERT_TRUE(SetDiagnosticLogging(false, "").ok());
  }

  void TearDown() override {
    (void)SetDiagnosticLogging(false, "");
    SetDiagnosticOptionsSummary("");
    std::error_code ec;
    std::filesystem::remove_all(temp_dir_, ec);
  }

  std::filesystem::path temp_dir_;
  absl::FlagSaver flag_saver_;
};

TEST_F(LoggingConfigTest, NormalizeAndValidateVModuleValid) {
  auto empty = NormalizeAndValidateVModule("");
  ASSERT_TRUE(empty.ok());
  EXPECT_EQ(*empty, "");

  auto whitespace = NormalizeAndValidateVModule("   \t\n ");
  ASSERT_TRUE(whitespace.ok());
  EXPECT_EQ(*whitespace, "");

  auto single = NormalizeAndValidateVModule("  space-state = 2  ");
  ASSERT_TRUE(single.ok());
  EXPECT_EQ(*single, "space-state=2");

  auto multi = NormalizeAndValidateVModule(" foo = 1 , bar = -1 , baz=0 ");
  ASSERT_TRUE(multi.ok());
  EXPECT_EQ(*multi, "foo=1,bar=-1,baz=0");

  auto def = NormalizeAndValidateVModule(kDefaultVModule);
  ASSERT_TRUE(def.ok());
  EXPECT_EQ(*def, kDefaultVModule);
}

TEST_F(LoggingConfigTest, NormalizeAndValidateVModuleInvalid) {
  const std::vector<absl::string_view> invalid_inputs = {
      "foo:1",     "=1",   "foo=bar", "foo=1,", ",foo=1", "foo=1,,bar=1",
      "foo bar=1", "foo=", "foo=1a",  "foo",    ",",
  };

  for (absl::string_view input : invalid_inputs) {
    auto result = NormalizeAndValidateVModule(input);
    EXPECT_FALSE(result.ok())
        << "Expected invalid for input: '" << input << "'";
    EXPECT_EQ(result.status().code(), absl::StatusCode::kInvalidArgument)
        << "Input: '" << input << "'";
  }
}

TEST_F(LoggingConfigTest, LiveVLogTogglingPreservesAndClearsLogs) {
  EXPECT_FALSE(SetDiagnosticLogging(true, "bad_entry").ok());
  EXPECT_FALSE(GetDiagnosticLogStats().enabled);

  SetDiagnosticOptionsSummary("frames_per_second: 120");
  ASSERT_TRUE(SetDiagnosticLogging(true, "logging-config_test=1").ok());
  EXPECT_TRUE(GetDiagnosticLogStats().enabled);
  EXPECT_EQ(GetVModule(), "logging-config_test=1");
  EXPECT_TRUE(VLOG_IS_ON(1));
  EXPECT_FALSE(VLOG_IS_ON(2));

  VLOG(1) << "MARKER_V1_BEFORE_UPDATE";
  VLOG(2) << "MARKER_V2_SHOULD_NOT_APPEAR";

  EXPECT_FALSE(SetVModule("invalid").ok());
  EXPECT_EQ(GetVModule(), "logging-config_test=1");

  ASSERT_TRUE(SetVModule("logging-config_test=2").ok());
  EXPECT_EQ(GetVModule(), "logging-config_test=2");
  EXPECT_TRUE(VLOG_IS_ON(2));

  VLOG(2) << "MARKER_V2_AFTER_UPDATE";

  const auto out_path = temp_dir_ / "live.log.gz";
  auto bytes = SaveDiagnosticLogs(out_path.string());
  ASSERT_TRUE(bytes.ok()) << bytes.status();

  const std::string content = MustGunzip(ReadFile(out_path));
  EXPECT_THAT(content, HasSubstr("macOS: "));
  EXPECT_THAT(content, HasSubstr("IsMacOS27="));
  EXPECT_THAT(content, HasSubstr("Natural scrolling: "));
  EXPECT_THAT(content, HasSubstr("Active options: frames_per_second: 120"));
  EXPECT_THAT(content, HasSubstr("Diagnostic logging enabled"));
  EXPECT_THAT(content, HasSubstr("MARKER_V1_BEFORE_UPDATE"));
  EXPECT_THAT(content, Not(HasSubstr("MARKER_V2_SHOULD_NOT_APPEAR")));
  EXPECT_THAT(content, HasSubstr("Updated vmodule: \"logging-config_test=2\""));
  EXPECT_THAT(content, HasSubstr("MARKER_V2_AFTER_UPDATE"));

  // Successful save clears buffered logs while keeping logging enabled.
  const DiagnosticLogStats after_save = GetDiagnosticLogStats();
  EXPECT_TRUE(after_save.enabled);
  EXPECT_EQ(after_save.buffered_bytes, 0U);
  EXPECT_EQ(after_save.dropped_bytes, 0U);
  EXPECT_FALSE(after_save.earliest_timestamp.has_value());
  EXPECT_FALSE(after_save.latest_timestamp.has_value());

  VLOG(2) << "MARKER_AFTER_SAVE";
  EXPECT_GT(GetDiagnosticLogStats().buffered_bytes, 0U);
  const auto after_save_path = temp_dir_ / "after_save.log.gz";
  ASSERT_TRUE(SaveDiagnosticLogs(after_save_path.string()).ok());
  const std::string after_save_content = MustGunzip(ReadFile(after_save_path));
  EXPECT_THAT(after_save_content, HasSubstr("MARKER_AFTER_SAVE"));
  EXPECT_THAT(after_save_content, Not(HasSubstr("MARKER_V1_BEFORE_UPDATE")));
  EXPECT_THAT(after_save_content, Not(HasSubstr("MARKER_V2_AFTER_UPDATE")));

  ASSERT_TRUE(SetDiagnosticLogging(false, "").ok());
  const DiagnosticLogStats disabled_stats = GetDiagnosticLogStats();
  EXPECT_FALSE(disabled_stats.enabled);
  EXPECT_EQ(disabled_stats.buffered_bytes, 0U);
  EXPECT_EQ(disabled_stats.dropped_bytes, 0U);
  EXPECT_FALSE(disabled_stats.earliest_timestamp.has_value());
  EXPECT_FALSE(disabled_stats.latest_timestamp.has_value());
  EXPECT_EQ(GetVModule(), "");
  EXPECT_FALSE(VLOG_IS_ON(1));

  // Re-enabling starts with a clean ring buffer.
  ASSERT_TRUE(SetDiagnosticLogging(true, "").ok());
  const auto out_path2 = temp_dir_ / "after_reenable.log.gz";
  ASSERT_TRUE(SaveDiagnosticLogs(out_path2.string()).ok());
  const std::string content2 = MustGunzip(ReadFile(out_path2));
  EXPECT_THAT(content2, Not(HasSubstr("MARKER_V1_BEFORE_UPDATE")));
  EXPECT_THAT(content2, Not(HasSubstr("MARKER_V2_AFTER_UPDATE")));
}

TEST_F(LoggingConfigTest, RingBufferWrapPreservesEntryBoundariesAndTimestamps) {
  RingBufferLogSink sink(128);
  const absl::Time t0 = absl::FromUnixSeconds(1700000000);

  sink.Append("", t0);
  EXPECT_EQ(sink.GetStats().buffered_bytes, 0U);
  EXPECT_FALSE(sink.GetStats().earliest_timestamp.has_value());

  const std::string e1(50, 'A');
  const std::string e2(50, 'B');
  const std::string e3(50, 'C');
  sink.Append(e1, t0 + absl::Seconds(1));
  sink.Append(e2, t0 + absl::Seconds(2));
  sink.Append(e3, t0 + absl::Seconds(3));

  const DiagnosticLogSnapshot snap = sink.Snapshot();
  EXPECT_EQ(std::string(snap.data), e2 + e3);
  EXPECT_EQ(snap.dropped_bytes, 50U);
  EXPECT_EQ(snap.max_bytes, 128U);
  EXPECT_EQ(snap.earliest_timestamp, t0 + absl::Seconds(2));
  EXPECT_EQ(snap.latest_timestamp, t0 + absl::Seconds(3));

  // Oversized single entry drops previous buffer + excess prefix of new entry.
  std::string huge(200, 'X');
  huge.replace(100, 4, "TAIL");
  sink.Append(huge, t0 + absl::Seconds(10));

  const DiagnosticLogSnapshot huge_snap = sink.Snapshot();
  EXPECT_EQ(huge_snap.data.size(), 128U);
  EXPECT_EQ(std::string(huge_snap.data), huge.substr(200 - 128));
  EXPECT_EQ(huge_snap.dropped_bytes, 50U + 100U + (200U - 128U));
  EXPECT_EQ(huge_snap.earliest_timestamp, t0 + absl::Seconds(10));
  EXPECT_EQ(huge_snap.latest_timestamp, t0 + absl::Seconds(10));

  // Zero capacity is clamped to 1 byte.
  RingBufferLogSink tiny(0);
  tiny.Append("ab", t0);
  EXPECT_EQ(std::string(tiny.Snapshot().data), "b");
  EXPECT_EQ(tiny.Snapshot().dropped_bytes, 1U);
  EXPECT_EQ(tiny.Snapshot().max_bytes, 1U);
}

TEST_F(LoggingConfigTest, ClearUpToPreservesEntriesAfterSnapshot) {
  RingBufferLogSink sink(128);
  const absl::Time t1 = absl::FromUnixSeconds(1700000001);
  const absl::Time t2 = absl::FromUnixSeconds(1700000002);
  const absl::Time t3 = absl::FromUnixSeconds(1700000003);
  const std::string e1(50, 'A');
  const std::string e2(50, 'B');
  const std::string e3(50, 'C');

  sink.Append(e1, t1);
  sink.Append(e2, t2);
  sink.Append(e3, t3);
  const DiagnosticLogSnapshot snap = sink.Snapshot();
  ASSERT_EQ(snap.dropped_bytes, 50U);

  const std::string e4 = "AFTER_SNAPSHOT\n";
  const absl::Time t4 = absl::FromUnixSeconds(1700000004);
  sink.Append(e4, t4);

  sink.ClearUpTo(snap.last_seq, snap.end_offset);

  const DiagnosticLogSnapshot after = sink.Snapshot();
  EXPECT_EQ(std::string(after.data), e4);
  EXPECT_EQ(after.dropped_bytes, 0U);
  EXPECT_EQ(after.earliest_timestamp, t4);
  EXPECT_EQ(after.latest_timestamp, t4);
}

TEST_F(LoggingConfigTest, ClearUpToPreservesPostSnapshotDroppedBytes) {
  const absl::Time t0 = absl::FromUnixSeconds(1700000000);

  // (a) Post-snapshot wrap evicting unsaved entries preserves exact unsaved
  // evicted byte count.
  {
    RingBufferLogSink sink(128);
    const std::string a(50, 'A');
    const std::string b(50, 'B');
    const std::string c(50, 'C');
    sink.Append(a, t0);
    sink.Append(b, t0 + absl::Seconds(1));
    sink.Append(c, t0 + absl::Seconds(2));
    const DiagnosticLogSnapshot snap = sink.Snapshot();
    ASSERT_EQ(snap.dropped_bytes, 50U);

    // Append unsaved entries that evict b, c, and then d (60 bytes unsaved).
    const std::string d(60, 'D');
    const std::string e(60, 'E');
    const std::string f(60, 'F');
    sink.Append(d, t0 + absl::Seconds(3));
    sink.Append(e, t0 + absl::Seconds(4));
    sink.Append(f, t0 + absl::Seconds(5));

    sink.ClearUpTo(snap.last_seq, snap.end_offset);
    const DiagnosticLogSnapshot after = sink.Snapshot();
    EXPECT_EQ(std::string(after.data), e + f);
    EXPECT_EQ(after.dropped_bytes, 60U);
  }

  // (b) Overlapping snapshots S1/S2 cleared in reverse order preserve exact
  // dropped_bytes.
  {
    RingBufferLogSink sink(128);
    const std::string a(50, 'A');
    const std::string b(50, 'B');
    const std::string c(50, 'C');
    const std::string d(60, 'D');
    const std::string e(60, 'E');
    const std::string f(60, 'F');

    sink.Append(a, t0);
    sink.Append(b, t0 + absl::Seconds(1));
    const DiagnosticLogSnapshot s1 = sink.Snapshot();

    sink.Append(c, t0 + absl::Seconds(2));
    const DiagnosticLogSnapshot s2 = sink.Snapshot();

    sink.Append(d, t0 + absl::Seconds(3));
    sink.Append(e, t0 + absl::Seconds(4));
    sink.Append(f, t0 + absl::Seconds(5));

    sink.ClearUpTo(s2.last_seq, s2.end_offset);
    EXPECT_EQ(sink.GetStats().dropped_bytes, 60U);
    sink.ClearUpTo(s1.last_seq, s1.end_offset);
    const DiagnosticLogSnapshot after = sink.Snapshot();
    EXPECT_EQ(std::string(after.data), e + f);
    EXPECT_EQ(after.dropped_bytes, 60U);
  }

  // (c) Empty snapshot cleared after subsequent wrap does not zero
  // dropped_bytes.
  {
    RingBufferLogSink sink(128);
    const DiagnosticLogSnapshot empty_snap = sink.Snapshot();
    ASSERT_EQ(empty_snap.last_seq, 0U);
    ASSERT_EQ(empty_snap.end_offset, 0U);

    sink.Append(std::string(50, 'A'), t0);
    sink.Append(std::string(50, 'B'), t0 + absl::Seconds(1));
    sink.Append(std::string(50, 'C'), t0 + absl::Seconds(2));
    ASSERT_EQ(sink.GetStats().dropped_bytes, 50U);

    sink.ClearUpTo(empty_snap.last_seq, empty_snap.end_offset);
    EXPECT_EQ(sink.GetStats().dropped_bytes, 50U);
  }
}

TEST_F(LoggingConfigTest, SaveSnapshotCompressed) {
  RingBufferLogSink sink(128);
  const absl::Time t1 = absl::FromUnixSeconds(1700000100);
  const absl::Time t2 = absl::FromUnixSeconds(1700000200);
  const absl::Time t3 = absl::FromUnixSeconds(1700000300);
  const std::string line1 = std::string(49, '1') + "\n";
  const std::string line2 = std::string(49, '2') + "\n";
  const std::string line3 = std::string(49, '3') + "\n";
  sink.Append(line1, t1);
  sink.Append(line2, t2);
  sink.Append(line3, t3);
  const DiagnosticLogSnapshot snapshot = sink.Snapshot();
  ASSERT_EQ(snapshot.dropped_bytes, 50U);

  const auto gz_path = temp_dir_ / "nested" / "dir" / "diag.log.gz";
  auto gz_bytes =
      SaveSnapshotToFile(snapshot, "space-state=1", gz_path.string());
  ASSERT_TRUE(gz_bytes.ok()) << gz_bytes.status();
  EXPECT_GT(*gz_bytes, 0U);

  const std::string raw_gz = ReadFile(gz_path);
  EXPECT_EQ(raw_gz.size(), *gz_bytes);
  const std::string inflated = MustGunzip(raw_gz);

  const std::string expected_local_t2 =
      absl::FormatTime("%Y-%m-%d %H:%M:%S %z", t2, absl::LocalTimeZone());
  const std::string expected_local_t3 =
      absl::FormatTime("%Y-%m-%d %H:%M:%S %z", t3, absl::LocalTimeZone());

  EXPECT_THAT(inflated, HasSubstr("macOS: "));
  EXPECT_THAT(inflated, HasSubstr("IsMacOS27="));
  EXPECT_THAT(inflated, HasSubstr("Natural scrolling: "));
  EXPECT_THAT(inflated, HasSubstr("Active options: none"));
  EXPECT_THAT(inflated, HasSubstr("Active vmodule: space-state=1"));
  EXPECT_THAT(inflated, HasSubstr(expected_local_t2));
  EXPECT_THAT(inflated, HasSubstr("2023-11-14T22:16:40+00:00"));
  EXPECT_THAT(inflated, HasSubstr(expected_local_t3));
  EXPECT_THAT(inflated, HasSubstr("2023-11-14T22:18:20+00:00"));
  EXPECT_THAT(inflated, HasSubstr("Older logs trimmed: 50 bytes evicted"));
  EXPECT_THAT(inflated, HasSubstr("128 byte buffer limit"));
  EXPECT_THAT(inflated, HasSubstr(line2 + line3));
  EXPECT_THAT(inflated, Not(HasSubstr(line1)));
}

TEST_F(LoggingConfigTest, SaveDiagnosticLogsErrors) {
  auto disabled_res =
      SaveDiagnosticLogs((temp_dir_ / "disabled.log.gz").string());
  EXPECT_FALSE(disabled_res.ok());
  EXPECT_EQ(disabled_res.status().code(),
            absl::StatusCode::kFailedPrecondition);

  ASSERT_TRUE(SetDiagnosticLogging(true, "").ok());
  const size_t buffered_before = GetDiagnosticLogStats().buffered_bytes;
  ASSERT_GT(buffered_before, 0U);

  auto empty_res = SaveDiagnosticLogs("   ");
  EXPECT_FALSE(empty_res.ok());
  EXPECT_EQ(empty_res.status().code(), absl::StatusCode::kInvalidArgument);

  auto dir_res = SaveDiagnosticLogs(temp_dir_.string());
  EXPECT_FALSE(dir_res.ok());
  EXPECT_EQ(dir_res.status().code(), absl::StatusCode::kInvalidArgument);

  // Failed saves must preserve buffered logs intact.
  EXPECT_EQ(GetDiagnosticLogStats().buffered_bytes, buffered_before);
}

TEST_F(LoggingConfigTest, MultiThreadedStress) {
  SetDiagnosticOptionsSummary("frames_per_second: 120");
  ASSERT_TRUE(SetDiagnosticLogging(true, "logging-config_test=1").ok());

  std::atomic<bool> stop{false};
  std::vector<std::thread> writers;
  writers.reserve(4);
  for (int i = 0; i < 4; ++i) {
    writers.emplace_back([i, &stop] {
      int count = 0;
      while (!stop.load(std::memory_order_relaxed)) {
        LOG(INFO) << "stress writer=" << i << " seq=" << count++;
      }
    });
  }

  for (int i = 0; i < 20; ++i) {
    (void)GetDiagnosticLogStats();
    ASSERT_TRUE(SetVModule(i % 2 == 0 ? "logging-config_test=1"
                                      : "logging-config_test=2")
                    .ok());
    const auto out_path =
        temp_dir_ / ("stress_" + std::to_string(i) + ".log.gz");
    auto saved = SaveDiagnosticLogs(out_path.string());
    ASSERT_TRUE(saved.ok()) << saved.status();
  }

  stop.store(true, std::memory_order_relaxed);
  for (std::thread& writer : writers) {
    writer.join();
  }

  ASSERT_TRUE(SetDiagnosticLogging(false, "").ok());
  EXPECT_FALSE(GetDiagnosticLogStats().enabled);
}

}  // namespace
}  // namespace fasterswiper
