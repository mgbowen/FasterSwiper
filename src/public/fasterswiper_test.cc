#include "src/public/fasterswiper.h"

#include "src/proto-util.h"
#include "src/public/fasterswiper.pb.h"

#include <filesystem>
#include <string>
#include <thread>

#include <absl/cleanup/cleanup.h>
#include <absl/time/clock.h>
#include <absl/time/time.h>
#include <gmock/gmock.h>
#include <gtest/gtest.h>

namespace fasterswiper {
namespace {

using ::testing::Eq;

std::string ReadCApiString(bool (*getter)(char*, size_t*)) {
  size_t len = 0;
  EXPECT_TRUE(getter(nullptr, &len));
  std::string out(len, '\0');
  EXPECT_TRUE(getter(out.data(), &len));
  out.resize(len);
  return out;
}

proto::DaemonOptions HydrateAndExtract(const proto::DaemonOptions& input) {
  std::string serialized = input.SerializeAsString();
  FS_DaemonOptions* options = nullptr;
  EXPECT_TRUE(FS_LoadDaemonOptionsFromBinaryProto(serialized.data(),
                                                  serialized.size(), &options));
  EXPECT_NE(options, nullptr);

  EXPECT_TRUE(FS_HydrateDaemonOptions(options));

  size_t out_len = 0;
  EXPECT_TRUE(FS_SaveDaemonOptionsToBinaryProto(options, nullptr, &out_len));
  std::string output_data(out_len, '\0');
  EXPECT_TRUE(
      FS_SaveDaemonOptionsToBinaryProto(options, output_data.data(), &out_len));
  EXPECT_TRUE(FS_DestroyDaemonOptions(options));

  proto::DaemonOptions result;
  EXPECT_TRUE(result.ParseFromString(output_data));
  return result;
}

TEST(FasterSwiperTest, DefaultDaemonOptions) {
  FS_DaemonOptions* options = nullptr;
  ASSERT_TRUE(FS_LoadDefaultDaemonOptions(&options));
  ASSERT_NE(options, nullptr);

  size_t out_len = 0;
  ASSERT_TRUE(FS_SaveDaemonOptionsToBinaryProto(options, nullptr, &out_len));
  std::string output_data(out_len, '\0');
  ASSERT_TRUE(
      FS_SaveDaemonOptionsToBinaryProto(options, output_data.data(), &out_len));
  ASSERT_TRUE(FS_DestroyDaemonOptions(options));

  proto::DaemonOptions result;
  ASSERT_TRUE(result.ParseFromString(output_data));

  EXPECT_TRUE(result.horizontal_settings().enabled());
  EXPECT_EQ(FromProtoDuration(result.horizontal_settings().duration()),
            absl::Milliseconds(200));
  EXPECT_EQ(result.horizontal_settings().easing_function(),
            proto::EASING_FUNCTION_QUADRATIC_EASE_OUT);

  EXPECT_TRUE(result.vertical_settings().enabled());
  EXPECT_EQ(FromProtoDuration(result.vertical_settings().duration()),
            absl::Milliseconds(200));
  EXPECT_EQ(result.vertical_settings().easing_function(),
            proto::EASING_FUNCTION_QUINTIC_EASE_OUT);

  EXPECT_EQ(result.frames_per_second(), 240);
  EXPECT_TRUE(result.intercept_mission_control_shortcuts());
  EXPECT_TRUE(result.enable_jump_to_space_shortcuts());
  EXPECT_TRUE(result.enable_vertical_spring_compensation());
  EXPECT_TRUE(result.sync_to_display_refresh_rate());
}

TEST(FasterSwiperTest, MigrateLegacyDefaultsNotCopied) {
  proto::DaemonOptions input;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  *input.mutable_animation_duration_per_space() =
      ToProtoDuration(absl::Milliseconds(200));
  input.set_easing_function(proto::EASING_FUNCTION_QUADRATIC_EASE_OUT);
#pragma clang diagnostic pop

  proto::DaemonOptions output = HydrateAndExtract(input);

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  EXPECT_FALSE(output.has_animation_duration_per_space());
  EXPECT_FALSE(output.has_easing_function());
  EXPECT_FALSE(output.has_cubic_bezier_curve());
#pragma clang diagnostic pop

  EXPECT_TRUE(output.horizontal_settings().enabled());
  EXPECT_EQ(FromProtoDuration(output.horizontal_settings().duration()),
            absl::Milliseconds(200));
  EXPECT_EQ(output.horizontal_settings().easing_function(),
            proto::EASING_FUNCTION_QUADRATIC_EASE_OUT);

  EXPECT_TRUE(output.vertical_settings().enabled());
  EXPECT_EQ(FromProtoDuration(output.vertical_settings().duration()),
            absl::Milliseconds(200));
  EXPECT_EQ(output.vertical_settings().easing_function(),
            proto::EASING_FUNCTION_QUINTIC_EASE_OUT);
  EXPECT_TRUE(output.enable_vertical_spring_compensation());
}

TEST(FasterSwiperTest, MigrateLegacyCustomValuesCopied) {
  proto::DaemonOptions input;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  *input.mutable_animation_duration_per_space() =
      ToProtoDuration(absl::Milliseconds(450));
  input.set_easing_function(proto::EASING_FUNCTION_QUINTIC_EASE_OUT);
  input.mutable_cubic_bezier_curve()->set_p1x(0.1);
  input.mutable_cubic_bezier_curve()->set_p1y(0.2);
  input.mutable_cubic_bezier_curve()->set_p2x(0.3);
  input.mutable_cubic_bezier_curve()->set_p2y(0.4);
#pragma clang diagnostic pop

  proto::DaemonOptions output = HydrateAndExtract(input);

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  EXPECT_FALSE(output.has_animation_duration_per_space());
  EXPECT_FALSE(output.has_easing_function());
  EXPECT_FALSE(output.has_cubic_bezier_curve());
#pragma clang diagnostic pop

  EXPECT_TRUE(output.horizontal_settings().enabled());
  EXPECT_EQ(FromProtoDuration(output.horizontal_settings().duration()),
            absl::Milliseconds(450));
  EXPECT_EQ(output.horizontal_settings().easing_function(),
            proto::EASING_FUNCTION_QUINTIC_EASE_OUT);
  EXPECT_DOUBLE_EQ(output.horizontal_settings().cubic_bezier_curve().p1x(),
                   0.1);
  EXPECT_DOUBLE_EQ(output.horizontal_settings().cubic_bezier_curve().p1y(),
                   0.2);
  EXPECT_DOUBLE_EQ(output.horizontal_settings().cubic_bezier_curve().p2x(),
                   0.3);
  EXPECT_DOUBLE_EQ(output.horizontal_settings().cubic_bezier_curve().p2y(),
                   0.4);

  EXPECT_TRUE(output.vertical_settings().enabled());
  EXPECT_EQ(FromProtoDuration(output.vertical_settings().duration()),
            absl::Milliseconds(450));
  EXPECT_EQ(output.vertical_settings().easing_function(),
            proto::EASING_FUNCTION_QUINTIC_EASE_OUT);
  EXPECT_DOUBLE_EQ(output.vertical_settings().cubic_bezier_curve().p1x(), 0.1);
  EXPECT_DOUBLE_EQ(output.vertical_settings().cubic_bezier_curve().p1y(), 0.2);
  EXPECT_DOUBLE_EQ(output.vertical_settings().cubic_bezier_curve().p2x(), 0.3);
  EXPECT_DOUBLE_EQ(output.vertical_settings().cubic_bezier_curve().p2y(), 0.4);
}

TEST(FasterSwiperTest, PreserveExistingSettings) {
  proto::DaemonOptions input;
  input.mutable_horizontal_settings()->set_enabled(false);
  *input.mutable_horizontal_settings()->mutable_duration() =
      ToProtoDuration(absl::Milliseconds(120));

  proto::DaemonOptions output = HydrateAndExtract(input);

  EXPECT_FALSE(output.horizontal_settings().enabled());
  EXPECT_EQ(FromProtoDuration(output.horizontal_settings().duration()),
            absl::Milliseconds(120));
  EXPECT_EQ(output.horizontal_settings().easing_function(),
            proto::EASING_FUNCTION_QUADRATIC_EASE_OUT);

  EXPECT_TRUE(output.vertical_settings().enabled());
  EXPECT_EQ(FromProtoDuration(output.vertical_settings().duration()),
            absl::Milliseconds(200));
  EXPECT_EQ(output.vertical_settings().easing_function(),
            proto::EASING_FUNCTION_QUINTIC_EASE_OUT);
  EXPECT_TRUE(output.enable_vertical_spring_compensation());
}

TEST(FasterSwiperTest, PreserveExplicitFalseVerticalSpringCompensation) {
  proto::DaemonOptions input;
  input.set_enable_vertical_spring_compensation(false);

  proto::DaemonOptions output = HydrateAndExtract(input);
  EXPECT_TRUE(output.has_enable_vertical_spring_compensation());
  EXPECT_FALSE(output.enable_vertical_spring_compensation());
}

TEST(FasterSwiperTest, PreserveExplicitFalseSyncToDisplayRefreshRate) {
  proto::DaemonOptions input;
  input.set_sync_to_display_refresh_rate(false);
  input.set_frames_per_second(144);

  proto::DaemonOptions output = HydrateAndExtract(input);
  EXPECT_TRUE(output.has_sync_to_display_refresh_rate());
  EXPECT_FALSE(output.sync_to_display_refresh_rate());
  EXPECT_EQ(output.frames_per_second(), 144);
}

TEST(FasterSwiperTest, DiagnosticLoggingCApiRoundTrip) {
  const absl::Cleanup cleanup = [&] { FS_SetDiagnosticLogging(false, ""); };

  EXPECT_FALSE(FS_GetVModule(nullptr, nullptr));
  const std::string null_vmodule_error = ReadCApiString(FS_GetLastError);
  EXPECT_FALSE(null_vmodule_error.empty());

  // FS_GetLastError must never modify the stored error.
  EXPECT_FALSE(FS_GetLastError(nullptr, nullptr));
  EXPECT_EQ(ReadCApiString(FS_GetLastError), null_vmodule_error);

  const char* default_vmodule = FS_GetDefaultVModule();
  ASSERT_NE(default_vmodule, nullptr);
  EXPECT_NE(std::string(default_vmodule).find("space-state=1"),
            std::string::npos);

  FS_DiagnosticLogStats stats{};
  FS_GetDiagnosticLogStats(&stats);
  EXPECT_FALSE(stats.enabled);
  EXPECT_EQ(stats.buffered_bytes, 0U);

  EXPECT_FALSE(FS_SetDiagnosticLogging(true, "bad_entry"));
  const std::string bad_entry_error = ReadCApiString(FS_GetLastError);
  EXPECT_FALSE(bad_entry_error.empty());

  // Too-small buffer returns false and updates *out_len to the required size.
  size_t small_len = 1;
  std::string small_buf(small_len, '\0');
  EXPECT_FALSE(FS_GetLastError(small_buf.data(), &small_len));
  EXPECT_EQ(small_len, bad_entry_error.size());

  ASSERT_TRUE(FS_SetDiagnosticLogging(true, default_vmodule));
  EXPECT_EQ(ReadCApiString(FS_GetLastError), "");

  const std::string active_default = ReadCApiString(FS_GetVModule);
  EXPECT_EQ(active_default, std::string(default_vmodule));

  small_len = 1;
  small_buf.assign(small_len, '\0');
  EXPECT_FALSE(FS_GetVModule(small_buf.data(), &small_len));
  EXPECT_EQ(small_len, active_default.size());
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());

  ASSERT_TRUE(FS_SetVModule("space-state=2"));
  EXPECT_EQ(ReadCApiString(FS_GetVModule), "space-state=2");
  EXPECT_EQ(ReadCApiString(FS_GetLastError), "");

  FS_GetDiagnosticLogStats(&stats);
  EXPECT_TRUE(stats.enabled);
  EXPECT_GT(stats.buffered_bytes, 0U);
  EXPECT_TRUE(stats.has_timestamps);
  EXPECT_LE(stats.earliest_unix_nanos, stats.latest_unix_nanos);

  const std::filesystem::path log_path =
      std::filesystem::temp_directory_path() /
      ("fasterswiper_capi_log_test_" +
       std::to_string(absl::ToUnixNanos(absl::Now())) + ".log.gz");
  const absl::Cleanup remove_file = [&] {
    std::error_code ec;
    std::filesystem::remove(log_path, ec);
  };

  size_t bytes_written = 0;
  // Failed save leaves buffered logs intact and records an error message.
  EXPECT_FALSE(FS_SaveDiagnosticLogs(
      std::filesystem::temp_directory_path().string().c_str(), &bytes_written));
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());
  FS_GetDiagnosticLogStats(&stats);
  EXPECT_GT(stats.buffered_bytes, 0U);

  ASSERT_TRUE(FS_SaveDiagnosticLogs(log_path.string().c_str(), &bytes_written));
  EXPECT_EQ(ReadCApiString(FS_GetLastError), "");
  EXPECT_GT(bytes_written, 0U);
  EXPECT_TRUE(std::filesystem::exists(log_path));

  // Successful save clears buffered logs while keeping logging enabled.
  FS_GetDiagnosticLogStats(&stats);
  EXPECT_TRUE(stats.enabled);
  EXPECT_EQ(stats.buffered_bytes, 0U);
  EXPECT_EQ(stats.dropped_bytes, 0U);
  EXPECT_FALSE(stats.has_timestamps);

  ASSERT_TRUE(FS_SetDiagnosticLogging(false, ""));
  EXPECT_EQ(ReadCApiString(FS_GetLastError), "");

  FS_GetDiagnosticLogStats(&stats);
  EXPECT_FALSE(stats.enabled);
  EXPECT_EQ(stats.buffered_bytes, 0U);
  EXPECT_FALSE(stats.has_timestamps);
}

TEST(FasterSwiperTest, LastErrorAcrossDaemonAndOptionsCApi) {
  // FS_LoadDefaultDaemonOptions
  EXPECT_FALSE(FS_LoadDefaultDaemonOptions(nullptr));
  const std::string null_options_error = ReadCApiString(FS_GetLastError);
  EXPECT_FALSE(null_options_error.empty());

  // FS_GetLastError must never modify the stored error.
  EXPECT_FALSE(FS_GetLastError(nullptr, nullptr));
  EXPECT_EQ(ReadCApiString(FS_GetLastError), null_options_error);

  // Too-small buffer returns false, updates *out_len, and preserves last error.
  size_t small_err_len = 1;
  std::string small_err_buf(small_err_len, '\0');
  EXPECT_FALSE(FS_GetLastError(small_err_buf.data(), &small_err_len));
  EXPECT_EQ(small_err_len, null_options_error.size());
  EXPECT_EQ(ReadCApiString(FS_GetLastError), null_options_error);

  FS_DaemonOptions* options = nullptr;
  ASSERT_TRUE(FS_LoadDefaultDaemonOptions(&options));
  ASSERT_NE(options, nullptr);
  EXPECT_EQ(ReadCApiString(FS_GetLastError), "");

  // FS_HydrateDaemonOptions
  EXPECT_FALSE(FS_HydrateDaemonOptions(nullptr));
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());

  ASSERT_TRUE(FS_HydrateDaemonOptions(options));
  EXPECT_EQ(ReadCApiString(FS_GetLastError), "");

  // FS_LoadDaemonOptionsFromBinaryProto
  EXPECT_FALSE(FS_LoadDaemonOptionsFromBinaryProto(nullptr, 0, nullptr));
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());

  FS_DaemonOptions* loaded = nullptr;
  EXPECT_FALSE(FS_LoadDaemonOptionsFromBinaryProto(nullptr, 4, &loaded));
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());
  EXPECT_EQ(loaded, nullptr);

  const std::string invalid_proto = "\xff\xff\xff";
  EXPECT_FALSE(FS_LoadDaemonOptionsFromBinaryProto(
      invalid_proto.data(), invalid_proto.size(), &loaded));
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());
  EXPECT_EQ(loaded, nullptr);

  FS_DaemonOptions* empty_options = nullptr;
  ASSERT_TRUE(FS_LoadDaemonOptionsFromBinaryProto(nullptr, 0, &empty_options));
  ASSERT_NE(empty_options, nullptr);
  EXPECT_EQ(ReadCApiString(FS_GetLastError), "");
  ASSERT_TRUE(FS_DestroyDaemonOptions(empty_options));

  // FS_SaveDaemonOptionsToBinaryProto
  size_t out_len = 0;
  EXPECT_FALSE(FS_SaveDaemonOptionsToBinaryProto(nullptr, nullptr, &out_len));
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());

  EXPECT_FALSE(FS_SaveDaemonOptionsToBinaryProto(options, nullptr, nullptr));
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());

  ASSERT_TRUE(FS_SaveDaemonOptionsToBinaryProto(options, nullptr, &out_len));
  EXPECT_EQ(ReadCApiString(FS_GetLastError), "");
  ASSERT_GT(out_len, 1U);

  size_t small_len = 1;
  std::string small_buf(small_len, '\0');
  EXPECT_FALSE(
      FS_SaveDaemonOptionsToBinaryProto(options, small_buf.data(), &small_len));
  EXPECT_EQ(small_len, out_len);
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());

  std::string full_buf(out_len, '\0');
  ASSERT_TRUE(
      FS_SaveDaemonOptionsToBinaryProto(options, full_buf.data(), &out_len));
  EXPECT_EQ(ReadCApiString(FS_GetLastError), "");

  // FS_Create, FS_Destroy, FS_Start, FS_Stop
  EXPECT_EQ(FS_Create(nullptr), nullptr);
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());

  EXPECT_FALSE(FS_Destroy(nullptr));
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());

  EXPECT_FALSE(FS_Start(nullptr));
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());

  EXPECT_FALSE(FS_Stop(nullptr));
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());

  // Non-fallible functions must not clear the last error.
  const std::string saved_error = ReadCApiString(FS_GetLastError);
  FS_VersionInfo version_info{};
  FS_GetVersionInfo(&version_info);
  EXPECT_NE(FS_GetDefaultVModule(), nullptr);
  FS_DiagnosticLogStats stats{};
  FS_GetDiagnosticLogStats(&stats);
  EXPECT_EQ(ReadCApiString(FS_GetLastError), saved_error);

  // FS_DestroyDaemonOptions
  EXPECT_FALSE(FS_DestroyDaemonOptions(nullptr));
  EXPECT_FALSE(ReadCApiString(FS_GetLastError).empty());

  ASSERT_TRUE(FS_DestroyDaemonOptions(options));
  EXPECT_EQ(ReadCApiString(FS_GetLastError), "");
}

TEST(FasterSwiperTest, LastErrorIsThreadLocal) {
  EXPECT_FALSE(FS_Destroy(nullptr));
  const std::string main_error = ReadCApiString(FS_GetLastError);
  EXPECT_FALSE(main_error.empty());

  std::string worker_initial;
  std::string worker_error;
  std::thread worker([&] {
    worker_initial = ReadCApiString(FS_GetLastError);
    EXPECT_FALSE(FS_Start(nullptr));
    worker_error = ReadCApiString(FS_GetLastError);
  });
  worker.join();

  EXPECT_EQ(worker_initial, "");
  EXPECT_FALSE(worker_error.empty());
  EXPECT_EQ(ReadCApiString(FS_GetLastError), main_error);
}

TEST(FasterSwiperTest, SizeQueryAcceptsUninitializedLength) {
  const absl::Cleanup cleanup = [&] { FS_SetDiagnosticLogging(false, ""); };
  ASSERT_TRUE(FS_SetDiagnosticLogging(true, "space-state=1"));

  // NOLINTNEXTLINE(cppcoreguidelines-init-variables)
  size_t uninit_vmodule_len;
  ASSERT_TRUE(FS_GetVModule(nullptr, &uninit_vmodule_len));
  EXPECT_EQ(uninit_vmodule_len, std::string("space-state=1").size());

  FS_DaemonOptions* options = nullptr;
  ASSERT_TRUE(FS_LoadDefaultDaemonOptions(&options));
  ASSERT_NE(options, nullptr);
  const absl::Cleanup destroy_options = [&] {
    FS_DestroyDaemonOptions(options);
  };

  // NOLINTNEXTLINE(cppcoreguidelines-init-variables)
  size_t uninit_proto_len;
  ASSERT_TRUE(
      FS_SaveDaemonOptionsToBinaryProto(options, nullptr, &uninit_proto_len));
  EXPECT_GT(uninit_proto_len, 0U);
}

}  // namespace
}  // namespace fasterswiper
