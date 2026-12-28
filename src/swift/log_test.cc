#include "src/swift/log_test_helper-Swift.h"

#include <cstdint>

#include <absl/base/log_severity.h>
#include <absl/log/globals.h>
#include <absl/log/scoped_mock_log.h>
#include <gmock/gmock.h>
#include <gtest/gtest.h>

namespace fasterswiper {
namespace {

using ::testing::EndsWith;

TEST(SwiftLogTest, EmitsSeveritiesWithSwiftFileAttribution) {
  absl::ScopedMockLog log(absl::MockLogDefault::kIgnoreUnexpected);
  EXPECT_CALL(log, Log(absl::LogSeverity::kInfo,
                       EndsWith("LogTestHelper.swift"), "swift info message"));
  EXPECT_CALL(log,
              Log(absl::LogSeverity::kWarning, EndsWith("LogTestHelper.swift"),
                  "swift warning message"));
  EXPECT_CALL(log, Log(absl::LogSeverity::kError,
                       EndsWith("LogTestHelper.swift"), "swift error message"));

  log.StartCapturingLogs();
  FasterSwiper_LogTestHelper::emitSeverities();
}

TEST(SwiftLogTest, VlogRespectsGlobalAndModuleLevelsAndIsLazy) {
  const int prev_global = absl::SetGlobalVLogLevel(0);
  const int prev_module = absl::SetVLogLevel("LogTestHelper", 0);

  EXPECT_FALSE(FasterSwiper_LogTestHelper::vlogIsOn(1));
  {
    absl::ScopedMockLog log(absl::MockLogDefault::kDisallowUnexpected);
    log.StartCapturingLogs();
    EXPECT_EQ(FasterSwiper_LogTestHelper::vlog(1), 0);
  }

  // Per-file --vmodule matching strips the ".swift" suffix.
  absl::SetVLogLevel("LogTestHelper", 2);
  EXPECT_TRUE(FasterSwiper_LogTestHelper::vlogIsOn(1));
  EXPECT_TRUE(FasterSwiper_LogTestHelper::vlogIsOn(2));
  EXPECT_FALSE(FasterSwiper_LogTestHelper::vlogIsOn(3));
  {
    absl::ScopedMockLog log(absl::MockLogDefault::kDisallowUnexpected);
    EXPECT_CALL(log,
                Log(absl::LogSeverity::kInfo, EndsWith("LogTestHelper.swift"),
                    "swift vlog level 2"));
    log.StartCapturingLogs();
    EXPECT_EQ(FasterSwiper_LogTestHelper::vlog(2), 1);
    EXPECT_EQ(FasterSwiper_LogTestHelper::vlog(3), 0);
  }

  // Restore previous levels.
  absl::SetVLogLevel("LogTestHelper", prev_module);
  absl::SetGlobalVLogLevel(prev_global);
}

TEST(SwiftLogDeathTest, FatalLogsMessageAndAborts) {
  EXPECT_DEATH(FasterSwiper_LogTestHelper::emitFatal(),
               "LogTestHelper\\.swift.*swift fatal message");
}

}  // namespace
}  // namespace fasterswiper
