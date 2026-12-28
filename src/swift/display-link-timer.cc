#include "src/swift/display-link-timer.h"

#include "src/animation-timer.h"
#include "src/periodic-timer.h"
#include "src/swift/display-link-callbacks.h"
#include "src/swift/display-link-timer-swift-Swift.h"

#include <cstdint>
#include <memory>
#include <optional>
#include <string>
#include <utility>

#include <absl/base/nullability.h>
#include <absl/log/check.h>
#include <absl/log/log.h>
#include <absl/status/status.h>
#include <absl/status/statusor.h>
#include <absl/time/time.h>

namespace fasterswiper {
namespace {

struct DisplayLinkCallbackContext {
  absl::AnyInvocable<AnimationTickResult(int64_t)> tick_callback;
  absl::AnyInvocable<void(AnimationStopReason) &&> stopped_callback;
};

bool OnDisplayLinkTick(void* raw_ctx, int64_t elapsed_ns) {
  auto* ctx = static_cast<DisplayLinkCallbackContext*>(raw_ctx);
  return ctx->tick_callback(elapsed_ns) == AnimationTickResult::kContinue;
}

void OnDisplayLinkStopped(void* raw_ctx, bool finished) {
  auto* ctx = static_cast<DisplayLinkCallbackContext*>(raw_ctx);
  if (ctx->stopped_callback != nullptr) {
    std::move(ctx->stopped_callback)(finished
                                         ? AnimationStopReason::kFinished
                                         : AnimationStopReason::kCancelled);
  }
}

class DisplayLinkTimer final : public AnimationTimer {
public:
  DisplayLinkTimer(std::unique_ptr<DisplayLinkCallbackContext> ctx,
                   FasterSwiper_DisplayLinkTimer::DisplayLinkHandle handle)
      : ctx_(std::move(ctx)), handle_(std::move(handle)) {
    CHECK(ctx_ != nullptr);
  }

  DisplayLinkTimer(const DisplayLinkTimer&) = delete;
  DisplayLinkTimer(DisplayLinkTimer&&) = delete;
  DisplayLinkTimer& operator=(const DisplayLinkTimer&) = delete;
  DisplayLinkTimer& operator=(DisplayLinkTimer&&) = delete;

  ~DisplayLinkTimer() override { CancelImpl(); }

  void Cancel() override { CancelImpl(); }

private:
  void CancelImpl() {
    if (handle_.has_value()) {
      handle_->cancelAndWait();
      handle_.reset();
    }
  }

  // `ctx_` must be declared before `handle_` so it outlives the handle.
  std::unique_ptr<DisplayLinkCallbackContext> ctx_;
  std::optional<FasterSwiper_DisplayLinkTimer::DisplayLinkHandle> handle_;
};

}  // namespace

absl::StatusOr<absl_nonnull std::unique_ptr<AnimationTimer>>
CreateDisplayLinkTimer(AnimationTimerParameters& parameters) {
  if (parameters.tick_callback == nullptr) {
    return absl::InvalidArgumentError(
        "DisplayLinkTimer requires a non-null tick_callback");
  }

  auto ctx =
      std::make_unique<DisplayLinkCallbackContext>(DisplayLinkCallbackContext{
          .tick_callback = std::move(parameters.tick_callback),
          .stopped_callback = std::move(parameters.stopped_callback),
      });

  const uint32_t display_id = parameters.display_id.value_or(0);
  const int64_t duration_ns = absl::ToInt64Nanoseconds(parameters.duration);
  DisplayLinkCallbacks callbacks{
      .ctx = ctx.get(),
      .on_tick = &OnDisplayLinkTick,
      .on_stopped = &OnDisplayLinkStopped,
  };
  const auto result = FasterSwiper_DisplayLinkTimer::startDisplayLink(
      display_id, duration_ns, parameters.fire_immediately, callbacks);
  const auto maybe_handle = result.getHandle();
  if (!maybe_handle.isSome()) {
    parameters.tick_callback = std::move(ctx->tick_callback);
    parameters.stopped_callback = std::move(ctx->stopped_callback);
    return absl::Status(result.getErrorCode(),
                        std::string(result.getErrorMessage()));
  }

  return std::make_unique<DisplayLinkTimer>(std::move(ctx), maybe_handle.get());
}

AnimationTimerFactory MakeDisplayLinkTimerFactory() {
  return [](AnimationTimerParameters params)
             -> std::unique_ptr<AnimationTimer> {
    absl::StatusOr<absl_nonnull std::unique_ptr<AnimationTimer>> maybe_timer =
        CreateDisplayLinkTimer(params);
    if (maybe_timer.ok()) {
      return *std::move(maybe_timer);
    }
    VLOG(1) << "Falling back to PeriodicTimer: " << maybe_timer.status();
    return MakePeriodicTimerFactory()(std::move(params));
  };
}

}  // namespace fasterswiper
