#pragma once

#include <cstdint>
#include <optional>
#include <vector>

#include <ApplicationServices/ApplicationServices.h>
#include <absl/status/statusor.h>
#include <absl/strings/str_format.h>
#include <absl/strings/str_join.h>

namespace fasterswiper {

struct Space {
  int64_t id = 0;
  bool is_desktop = false;
  int64_t type = 0;

  template <typename Sink>
  friend void AbslStringify(Sink& sink, const Space& space) {
    absl::Format(&sink, "Space{id=%d, is_desktop=%s, type=%d}", space.id,
                 space.is_desktop ? "true" : "false", space.type);
  }
};

class SpaceState {
public:
  SpaceState(CGDirectDisplayID display_id, std::vector<Space> spaces,
             int64_t index);

  SpaceState(const SpaceState& other) noexcept = default;
  SpaceState(SpaceState&&) = default;
  SpaceState& operator=(const SpaceState& other) noexcept = default;
  SpaceState& operator=(SpaceState&&) = default;

  ~SpaceState() = default;

  CGDirectDisplayID display_id() const { return display_id_; }

  int64_t index() const { return index_; }

  const Space& current_space() const { return spaces_[index_]; }

  const std::vector<Space>& spaces() const { return spaces_; }

  std::vector<int64_t> space_ids() const;

  int64_t count() const { return static_cast<int64_t>(spaces_.size()); }

  double unit_factor() const { return unit_factor_; }

  [[nodiscard]] int64_t ProgressToSwipes(double progress) const;
  [[nodiscard]] double SwipesToProgress(int64_t nanoswipes) const;

  template <typename Sink>
  friend void AbslStringify(Sink& sink, const SpaceState& space_state) {
    absl::Format(
        &sink,
        "SpaceState{display_id=%u, index=%d, count=%d, unit_factor=%.6f, "
        "current_space=%v, spaces=[%s]}",
        space_state.display_id(), space_state.index(), space_state.count(),
        space_state.unit_factor(), space_state.current_space(),
        absl::StrJoin(space_state.spaces(), ", ",
                      [](std::string* out, const Space& space) {
                        absl::StrAppendFormat(out, "%d(%s:%d)", space.id,
                                              space.is_desktop ? "D" : "F",
                                              space.type);
                      }));
  }

private:
  CGDirectDisplayID display_id_ = kCGNullDirectDisplay;
  std::vector<Space> spaces_;
  int64_t index_ = 0;
  double unit_factor_ = 0;
};

absl::StatusOr<SpaceState> LoadSpaceStateForActiveDisplay();

absl::StatusOr<int64_t> GetCurrentSpaceIdForDisplay(
    CGDirectDisplayID display_id);

std::optional<CGDirectDisplayID> GetPrimaryDisplayUnderMouse();

}  // namespace fasterswiper
