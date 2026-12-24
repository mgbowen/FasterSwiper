#include "src/space-state.h"

#include <ApplicationServices/ApplicationServices.h>
#include <absl/status/status.h>
#include <absl/strings/str_cat.h>
#include <gmock/gmock.h>
#include <gtest/gtest.h>

namespace fasterswiper {
namespace {

TEST(SpaceStateTest, StoresDirectDisplayId) {
  SpaceState unset_state(kCGNullDirectDisplay,
                         {Space{.id = 101, .is_desktop = true}}, /*index=*/0);
  EXPECT_EQ(unset_state.display_id(), kCGNullDirectDisplay);

  constexpr CGDirectDisplayID kDisplayId = 42;
  SpaceState set_state(kDisplayId, {Space{.id = 101, .is_desktop = true}},
                       /*index=*/0);
  EXPECT_EQ(set_state.display_id(), kDisplayId);
}

TEST(SpaceStateTest, GetCurrentSpaceIdRejectsNullDisplay) {
  auto result = GetCurrentSpaceIdForDisplay(kCGNullDirectDisplay);
  EXPECT_FALSE(result.ok());
  EXPECT_EQ(result.status().code(), absl::StatusCode::kInvalidArgument);
}

TEST(SpaceStateTest, AbslStringifyIncludesIndexUnitFactorAndSpaceTypes) {
  SpaceState state(7,
                   {
                       Space{.id = 101, .is_desktop = true, .type = 0},
                       Space{.id = 102, .is_desktop = false, .type = 4},
                       Space{.id = 103, .is_desktop = false, .type = 4},
                   },
                   /*index=*/1);
  const std::string formatted = absl::StrCat(state);
  EXPECT_THAT(formatted, ::testing::HasSubstr("index=1"));
  EXPECT_THAT(formatted, ::testing::HasSubstr("count=3"));
  EXPECT_THAT(formatted, ::testing::HasSubstr("unit_factor=1.500000"));
  EXPECT_THAT(formatted, ::testing::HasSubstr("101(D:0)"));
  EXPECT_THAT(formatted, ::testing::HasSubstr("102(F:4)"));
  EXPECT_THAT(formatted, ::testing::HasSubstr("103(F:4)"));
}

}  // namespace
}  // namespace fasterswiper
