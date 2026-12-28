#include "src/public/fasterswiper.h"

#include "src/proto-util.h"
#include "src/public/fasterswiper.pb.h"

#include <string>

#include <absl/status/status.h>
#include <absl/status/statusor.h>
#include <absl/time/time.h>
#include <gtest/gtest.h>

namespace fasterswiper {
namespace {

proto::DaemonOptions HydrateAndExtract(const proto::DaemonOptions& input) {
  const std::string serialized = input.SerializeAsString();
  const absl::StatusOr<std::string> hydrated =
      HydrateDaemonOptionsProto(serialized);
  EXPECT_TRUE(hydrated.ok()) << hydrated.status();

  proto::DaemonOptions result;
  if (hydrated.ok()) {
    EXPECT_TRUE(result.ParseFromString(*hydrated));
  }
  return result;
}

TEST(FasterSwiperTest, DefaultDaemonOptions) {
  const std::string output_data = DefaultDaemonOptionsProto();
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

TEST(FasterSwiperTest, HydrateEmptyProtoPopulatesDefaults) {
  const absl::StatusOr<std::string> hydrated = HydrateDaemonOptionsProto("");
  ASSERT_TRUE(hydrated.ok()) << hydrated.status();

  proto::DaemonOptions result;
  ASSERT_TRUE(result.ParseFromString(*hydrated));
  EXPECT_EQ(result.frames_per_second(), 240);
  EXPECT_TRUE(result.horizontal_settings().enabled());
  EXPECT_TRUE(result.vertical_settings().enabled());
  EXPECT_TRUE(result.enable_vertical_spring_compensation());
  EXPECT_TRUE(result.sync_to_display_refresh_rate());
}

TEST(FasterSwiperTest, HydrateInvalidProtoReturnsInvalidArgument) {
  const absl::StatusOr<std::string> hydrated =
      HydrateDaemonOptionsProto("\xff\xff\xff");
  EXPECT_FALSE(hydrated.ok());
  EXPECT_EQ(hydrated.status().code(), absl::StatusCode::kInvalidArgument);
}

TEST(FasterSwiperTest, DaemonCreateInvalidProtoReturnsInvalidArgument) {
  const absl::StatusOr<Daemon> daemon = Daemon::Create("\xff\xff\xff");
  EXPECT_FALSE(daemon.ok());
  EXPECT_EQ(daemon.status().code(), absl::StatusCode::kInvalidArgument);
}

}  // namespace
}  // namespace fasterswiper
