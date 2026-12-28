#pragma once

#include <cstdint>

#include <absl/status/status.h>

namespace fasterswiper {

// Exposes absl::StatusCode cleanly to Swift without inline-namespace issues.
using DisplayLinkStatusCode = absl::StatusCode;

// Wraps C++ tick/stop function pointers into a C++ struct because Swift's
// generated C++ header does not yet represent raw @convention(c) parameters.
struct DisplayLinkCallbacks {
  using TickFn = bool (*)(void* ctx, int64_t elapsed_ns);
  using StoppedFn = void (*)(void* ctx, bool finished);

  void* ctx = nullptr;
  TickFn on_tick = nullptr;
  StoppedFn on_stopped = nullptr;

  bool IsValid() const { return on_tick != nullptr && on_stopped != nullptr; }
  bool CallTick(int64_t elapsed_ns) const { return on_tick(ctx, elapsed_ns); }
  void CallStopped(bool finished) const { on_stopped(ctx, finished); }
};

}  // namespace fasterswiper
