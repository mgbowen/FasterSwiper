#include "src/public/fasterswiper.h"

#include "src/cf-util.h"
#include "src/engine/physical-event-handler.h"
#include "src/event-tap-manager.h"
#include "src/logging-config.h"
#include "src/macos-private.h"
#include "src/proto-util.h"
#include "src/public/fasterswiper.pb.h"

#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CGEventTypes.h>
#include <absl/base/thread_annotations.h>
#include <absl/debugging/failure_signal_handler.h>
#include <absl/debugging/symbolize.h>
#include <absl/flags/parse.h>
#include <absl/log/globals.h>
#include <absl/log/initialize.h>
#include <absl/log/log.h>
#include <absl/status/status.h>
#include <absl/status/statusor.h>
#include <absl/strings/str_cat.h>
#include <absl/strings/string_view.h>
#include <absl/synchronization/mutex.h>
#include <absl/time/time.h>

namespace fasterswiper {
namespace {

proto::DaemonOptions GetDefaultDaemonOptions() {
  proto::DaemonOptions options;

  auto* horizontal = options.mutable_horizontal_settings();
  horizontal->set_enabled(true);
  *horizontal->mutable_duration() = ToProtoDuration(absl::Milliseconds(200));
  horizontal->set_easing_function(proto::EASING_FUNCTION_QUADRATIC_EASE_OUT);

  auto* vertical = options.mutable_vertical_settings();
  vertical->set_enabled(true);
  *vertical->mutable_duration() = ToProtoDuration(absl::Milliseconds(200));
  vertical->set_easing_function(proto::EASING_FUNCTION_QUINTIC_EASE_OUT);

  options.set_frames_per_second(240);
  options.set_intercept_mission_control_shortcuts(true);
  options.set_enable_jump_to_space_shortcuts(true);
  options.set_enable_vertical_spring_compensation(true);
  options.set_sync_to_display_refresh_rate(true);
  return options;
}

void MigrateAndHydrateDaemonOptions(proto::DaemonOptions& options) {
  const proto::DaemonOptions default_options = GetDefaultDaemonOptions();

  // 1. Migrate legacy fields if present.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  const bool has_legacy_duration = options.has_animation_duration_per_space();
  const bool has_legacy_easing = options.has_easing_function();
  const bool has_legacy_bezier = options.has_cubic_bezier_curve();

  if (has_legacy_duration || has_legacy_easing || has_legacy_bezier) {
    const google::protobuf::Duration legacy_default_duration =
        ToProtoDuration(absl::Milliseconds(200));

    auto* horizontal = options.mutable_horizontal_settings();
    auto* vertical = options.mutable_vertical_settings();

    if (has_legacy_duration) {
      const auto& legacy_duration = options.animation_duration_per_space();
      if (legacy_duration.seconds() != legacy_default_duration.seconds() ||
          legacy_duration.nanos() != legacy_default_duration.nanos()) {
        *horizontal->mutable_duration() = legacy_duration;
        *vertical->mutable_duration() = legacy_duration;
      }
      options.clear_animation_duration_per_space();
    }

    if (has_legacy_easing) {
      auto legacy_easing = options.easing_function();
      if (legacy_easing != proto::EASING_FUNCTION_QUADRATIC_EASE_OUT) {
        horizontal->set_easing_function(legacy_easing);
        vertical->set_easing_function(legacy_easing);
      }
      options.clear_easing_function();
    }

    if (has_legacy_bezier) {
      *horizontal->mutable_cubic_bezier_curve() = options.cubic_bezier_curve();
      *vertical->mutable_cubic_bezier_curve() = options.cubic_bezier_curve();
      options.clear_cubic_bezier_curve();
    }
  }
#pragma clang diagnostic pop

  // Clear legacy fields from unknown fields if present.
  options.mutable_unknown_fields()->DeleteByNumber(1);
  options.mutable_unknown_fields()->DeleteByNumber(2);
  options.mutable_unknown_fields()->DeleteByNumber(3);

  // 2. Hydrate missing fields on horizontal_settings.
  auto* horizontal = options.mutable_horizontal_settings();
  if (!horizontal->has_enabled()) {
    horizontal->set_enabled(true);
  }
  if (!horizontal->has_duration()) {
    *horizontal->mutable_duration() = ToProtoDuration(absl::Milliseconds(200));
  }
  if (!horizontal->has_easing_function()) {
    horizontal->set_easing_function(proto::EASING_FUNCTION_QUADRATIC_EASE_OUT);
  }

  // 3. Hydrate missing fields on vertical_settings.
  auto* vertical = options.mutable_vertical_settings();
  if (!vertical->has_enabled()) {
    vertical->set_enabled(true);
  }
  if (!vertical->has_duration()) {
    *vertical->mutable_duration() = ToProtoDuration(absl::Milliseconds(200));
  }
  if (!vertical->has_easing_function()) {
    vertical->set_easing_function(proto::EASING_FUNCTION_QUINTIC_EASE_OUT);
  }

  if (!options.has_frames_per_second()) {
    options.set_frames_per_second(default_options.frames_per_second());
  }

  if (!options.has_intercept_mission_control_shortcuts()) {
    options.set_intercept_mission_control_shortcuts(
        default_options.intercept_mission_control_shortcuts());
  }

  if (!options.has_enable_jump_to_space_shortcuts()) {
    options.set_enable_jump_to_space_shortcuts(
        default_options.enable_jump_to_space_shortcuts());
  }

  if (!options.has_enable_vertical_spring_compensation()) {
    options.set_enable_vertical_spring_compensation(
        default_options.enable_vertical_spring_compensation());
  }

  if (!options.has_sync_to_display_refresh_rate()) {
    options.set_sync_to_display_refresh_rate(
        default_options.sync_to_display_refresh_rate());
  }
}

}  // namespace

void Init(int argc, char** argv) {
  static std::once_flag init_flag;
  std::call_once(init_flag, [&] {
    std::vector<char*> positional_args;
    std::vector<absl::UnrecognizedFlag> unrecognized_flags;
    absl::ParseAbseilFlagsOnly(argc, argv, positional_args, unrecognized_flags);

    absl::InitializeLog();
    absl::SetStderrThreshold(absl::LogSeverityAtLeast::kInfo);

    absl::InitializeSymbolizer(argv[0]);
    absl::InstallFailureSignalHandler(absl::FailureSignalHandlerOptions());

    LOG(INFO) << "FasterSwiper initialized";
  });
}

std::string DefaultDaemonOptionsProto() {
  return GetDefaultDaemonOptions().SerializeAsString();
}

absl::StatusOr<std::string> HydrateDaemonOptionsProto(
    absl::string_view serialized_options) {
  proto::DaemonOptions options;
  if (!options.ParseFromString(serialized_options)) {
    const std::string message =
        "Failed to parse DaemonOptions from binary proto";
    LOG(ERROR) << message;
    return absl::InvalidArgumentError(message);
  }

  MigrateAndHydrateDaemonOptions(options);

  std::string output;
  if (!options.SerializeToString(&output)) {
    return absl::InternalError(
        "Failed to serialize DaemonOptions to binary proto");
  }
  return output;
}

struct Daemon::Impl {
  mutable absl::Mutex mutex;
  std::shared_ptr<PhysicalEventHandler> physical_event_handler;
  std::unique_ptr<EventTapManager> tap_manager;
  CFUniquePtr<CFRunLoopSourceRef> run_loop_source;
  bool is_running ABSL_GUARDED_BY(mutex) = false;

  Impl(std::shared_ptr<PhysicalEventHandler> handler,
       std::unique_ptr<EventTapManager> tap,
       CFUniquePtr<CFRunLoopSourceRef> source)
      : physical_event_handler(std::move(handler)),
        tap_manager(std::move(tap)),
        run_loop_source(std::move(source)) {}

  Impl(const Impl&) = delete;
  Impl& operator=(const Impl&) = delete;
  Impl(Impl&&) = delete;
  Impl& operator=(Impl&&) = delete;

  ~Impl() { (void)Stop(); }

  absl::Status Start() {
    absl::MutexLock lock(mutex);
    if (is_running) {
      return absl::FailedPreconditionError("Daemon is already running");
    }

    CFRunLoopAddSource(CFRunLoopGetMain(), run_loop_source.get(),
                       kCFRunLoopCommonModes);
    tap_manager->SetEnabled(true);
    is_running = true;
    return absl::OkStatus();
  }

  absl::Status Stop() {
    absl::MutexLock lock(mutex);
    if (!is_running) {
      return absl::OkStatus();
    }

    tap_manager->SetEnabled(false);
    CFRunLoopRemoveSource(CFRunLoopGetMain(), run_loop_source.get(),
                          kCFRunLoopCommonModes);
    is_running = false;
    return absl::OkStatus();
  }

  bool IsRunning() const {
    absl::MutexLock lock(mutex);
    return is_running;
  }
};

Daemon::Daemon(std::shared_ptr<Impl> impl) : impl_(std::move(impl)) {}
Daemon::Daemon(const Daemon&) = default;
Daemon& Daemon::operator=(const Daemon&) = default;
Daemon::Daemon(Daemon&&) noexcept = default;
Daemon& Daemon::operator=(Daemon&&) noexcept = default;
Daemon::~Daemon() = default;

absl::StatusOr<Daemon> Daemon::Create(absl::string_view serialized_options) {
  proto::DaemonOptions options;
  if (!options.ParseFromString(serialized_options)) {
    const std::string message =
        "Failed to parse DaemonOptions from binary proto";
    LOG(ERROR) << message;
    return absl::InvalidArgumentError(message);
  }

  absl::StatusOr<std::shared_ptr<PhysicalEventHandler>>
      maybe_physical_event_handler = PhysicalEventHandler::Create(options);
  if (!maybe_physical_event_handler.ok()) {
    const std::string message =
        absl::StrCat("Failed to create PhysicalEventHandler: ",
                     maybe_physical_event_handler.status().ToString());
    LOG(ERROR) << message;
    return absl::Status(maybe_physical_event_handler.status().code(), message);
  }

  std::shared_ptr<PhysicalEventHandler> physical_event_handler =
      *std::move(maybe_physical_event_handler);

  EventTapManager::Callback callback =
      [physical_event_handler](CGEventTapProxy proxy, CGEventType event_type,
                               CGEventRef event) -> CGEventRef {
    return physical_event_handler->HandleEvent(proxy, event_type, event);
  };

  std::vector<CGEventType> event_types;
  event_types.push_back(kCGSEventDockControl);

  const bool horizontal_enabled =
      options.has_horizontal_settings() ? options.horizontal_settings().enabled()
                                        : true;
  const bool jump_to_space_enabled =
      options.enable_jump_to_space_shortcuts() && horizontal_enabled;

  if (options.intercept_mission_control_shortcuts() || jump_to_space_enabled) {
    event_types.push_back(kCGEventKeyDown);
  }

  auto maybe_tap_manager = EventTapManager::Create(
      kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
      event_types, std::move(callback));
  if (!maybe_tap_manager.ok()) {
    const std::string message =
        absl::StrCat("Failed to create EventTapManager: ",
                     maybe_tap_manager.status().ToString());
    LOG(ERROR) << message;
    return absl::Status(maybe_tap_manager.status().code(), message);
  }

  std::unique_ptr<EventTapManager> tap_manager = std::move(*maybe_tap_manager);

  CFUniquePtr<CFRunLoopSourceRef> run_loop_source = WrapCFUnique(
      CFMachPortCreateRunLoopSource(nullptr, tap_manager->get(), 0));
  if (!run_loop_source) {
    const std::string message =
        "Failed to create CFRunLoopSource for event tap";
    LOG(ERROR) << message;
    return absl::InternalError(message);
  }

  const std::string options_summary = options.ShortDebugString();
  SetDiagnosticOptionsSummary(options_summary);
  LOG(INFO) << "Daemon created with options: " << options_summary;

  return Daemon(std::make_shared<Impl>(std::move(physical_event_handler),
                                       std::move(tap_manager),
                                       std::move(run_loop_source)));
}

absl::Status Daemon::Start() {
  if (!impl_) {
    return absl::FailedPreconditionError("Daemon handle is empty");
  }
  return impl_->Start();
}

absl::Status Daemon::Stop() {
  if (!impl_) {
    return absl::OkStatus();
  }
  return impl_->Stop();
}

bool Daemon::IsRunning() const {
  return impl_ != nullptr && impl_->IsRunning();
}

}  // namespace fasterswiper
