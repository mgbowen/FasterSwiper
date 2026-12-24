#include "src/public/fasterswiper.h"

#include "src/cf-util.h"
#include "src/compatibility.h"
#include "src/easing.h"
#include "src/engine/physical-event-handler.h"
#include "src/event-tap-manager.h"
#include "src/logging-config.h"
#include "src/macos-private.h"
#include "src/proto-util.h"
#include "src/public/fasterswiper.pb.h"
#include "src/version.h"

#include <cstring>

#include <ApplicationServices/ApplicationServices.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CGEventTypes.h>
#include <IOKit/IOTypes.h>
#include <absl/debugging/failure_signal_handler.h>
#include <absl/debugging/symbolize.h>
#include <absl/flags/parse.h>
#include <absl/log/globals.h>
#include <absl/log/initialize.h>
#include <absl/log/log.h>
#include <absl/status/status.h>
#include <absl/status/status_macros.h>
#include <absl/status/statusor.h>
#include <absl/strings/str_cat.h>
#include <absl/strings/string_view.h>

namespace {

using ::fasterswiper::CFUniquePtr;
using ::fasterswiper::EasingFunction;
using ::fasterswiper::EventTapManager;
using ::fasterswiper::kCGSEventDockControl;
using ::fasterswiper::PhysicalEventHandler;
using ::fasterswiper::ToProtoDuration;
using ::fasterswiper::WrapCFUnique;

namespace proto = fasterswiper::proto;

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

std::string& LastError() {
  thread_local std::string last_error;
  return last_error;
}

bool CopyBytesToBuffer(absl::string_view src, char* out_data, size_t* out_len) {
  if (out_len == nullptr) {
    return false;
  }
  if (out_data != nullptr) {
    if (*out_len < src.size()) {
      *out_len = src.size();
      return false;
    }
    if (!src.empty()) {
      // NOLINTNEXTLINE(bugprone-not-null-terminated-result)
      std::memcpy(out_data, src.data(), src.size());
    }
  }
  *out_len = src.size();
  return true;
}

bool CopyBytesToBufferWithError(absl::string_view src, char* out_data,
                                size_t* out_len) {
  if (out_len == nullptr) {
    LastError() = "out_len must not be null";
    return false;
  }
  const size_t provided_len = out_data != nullptr ? *out_len : 0;
  if (!CopyBytesToBuffer(src, out_data, out_len)) {
    LastError() = absl::StrCat("Output buffer too small: need ", src.size(),
                               " bytes, got ", provided_len);
    return false;
  }
  return true;
}

}  // namespace

extern "C" {

void FS_Init(int argc, char** argv) {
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

struct FS_Daemon {
  absl::Mutex mutex;

  std::unique_ptr<FS_DaemonOptions> options;
  std::shared_ptr<PhysicalEventHandler> physical_event_handler;
  std::unique_ptr<EventTapManager> tap_manager;
  CFUniquePtr<CFRunLoopSourceRef> run_loop_source;

  std::unique_ptr<std::thread> interceptor;

  bool is_running = false;
};

struct FS_DaemonOptions {
  proto::DaemonOptions options;
};

bool FS_LoadDefaultDaemonOptions(FS_DaemonOptions** out_daemon_options) {
  LastError().clear();
  if (out_daemon_options == nullptr) {
    LastError() = "out_daemon_options must not be null";
    return false;
  }

  auto daemon_options = new FS_DaemonOptions;
  daemon_options->options = GetDefaultDaemonOptions();
  *out_daemon_options = daemon_options;
  return true;
}

bool FS_HydrateDaemonOptions(FS_DaemonOptions* daemon_options) {
  LastError().clear();
  if (daemon_options == nullptr) {
    LastError() = "daemon_options must not be null";
    return false;
  }

  proto::DaemonOptions default_options = GetDefaultDaemonOptions();

  // 1. Migrate legacy fields if present.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  const bool has_legacy_duration =
      daemon_options->options.has_animation_duration_per_space();
  const bool has_legacy_easing = daemon_options->options.has_easing_function();
  const bool has_legacy_bezier =
      daemon_options->options.has_cubic_bezier_curve();

  if (has_legacy_duration || has_legacy_easing || has_legacy_bezier) {
    const google::protobuf::Duration legacy_default_duration =
        ToProtoDuration(absl::Milliseconds(200));

    auto* horizontal = daemon_options->options.mutable_horizontal_settings();
    auto* vertical = daemon_options->options.mutable_vertical_settings();

    if (has_legacy_duration) {
      const auto& legacy_duration =
          daemon_options->options.animation_duration_per_space();
      if (legacy_duration.seconds() != legacy_default_duration.seconds() ||
          legacy_duration.nanos() != legacy_default_duration.nanos()) {
        *horizontal->mutable_duration() = legacy_duration;
        *vertical->mutable_duration() = legacy_duration;
      }
      daemon_options->options.clear_animation_duration_per_space();
    }

    if (has_legacy_easing) {
      auto legacy_easing = daemon_options->options.easing_function();
      if (legacy_easing != proto::EASING_FUNCTION_QUADRATIC_EASE_OUT) {
        horizontal->set_easing_function(legacy_easing);
        vertical->set_easing_function(legacy_easing);
      }
      daemon_options->options.clear_easing_function();
    }

    if (has_legacy_bezier) {
      *horizontal->mutable_cubic_bezier_curve() =
          daemon_options->options.cubic_bezier_curve();
      *vertical->mutable_cubic_bezier_curve() =
          daemon_options->options.cubic_bezier_curve();
      daemon_options->options.clear_cubic_bezier_curve();
    }
  }
#pragma clang diagnostic pop

  // Clear legacy fields from unknown fields if present.
  daemon_options->options.mutable_unknown_fields()->DeleteByNumber(1);
  daemon_options->options.mutable_unknown_fields()->DeleteByNumber(2);
  daemon_options->options.mutable_unknown_fields()->DeleteByNumber(3);

  // 2. Hydrate missing fields on horizontal_settings.
  auto* horizontal = daemon_options->options.mutable_horizontal_settings();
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
  auto* vertical = daemon_options->options.mutable_vertical_settings();
  if (!vertical->has_enabled()) {
    vertical->set_enabled(true);
  }
  if (!vertical->has_duration()) {
    *vertical->mutable_duration() = ToProtoDuration(absl::Milliseconds(200));
  }
  if (!vertical->has_easing_function()) {
    vertical->set_easing_function(proto::EASING_FUNCTION_QUINTIC_EASE_OUT);
  }

  if (!daemon_options->options.has_frames_per_second()) {
    daemon_options->options.set_frames_per_second(
        default_options.frames_per_second());
  }

  if (!daemon_options->options.has_intercept_mission_control_shortcuts()) {
    daemon_options->options.set_intercept_mission_control_shortcuts(
        default_options.intercept_mission_control_shortcuts());
  }

  if (!daemon_options->options.has_enable_jump_to_space_shortcuts()) {
    daemon_options->options.set_enable_jump_to_space_shortcuts(
        default_options.enable_jump_to_space_shortcuts());
  }

  if (!daemon_options->options.has_enable_vertical_spring_compensation()) {
    daemon_options->options.set_enable_vertical_spring_compensation(
        default_options.enable_vertical_spring_compensation());
  }

  if (!daemon_options->options.has_sync_to_display_refresh_rate()) {
    daemon_options->options.set_sync_to_display_refresh_rate(
        default_options.sync_to_display_refresh_rate());
  }

  return true;
}

bool FS_LoadDaemonOptionsFromBinaryProto(
    const char* data, size_t len, FS_DaemonOptions** out_daemon_options) {
  LastError().clear();
  if (out_daemon_options == nullptr) {
    LastError() = "out_daemon_options must not be null";
    return false;
  }
  if (data == nullptr && len > 0) {
    LastError() = "data must not be null when len is non-zero";
    return false;
  }

  const absl::string_view binary_proto_data =
      len == 0 ? absl::string_view() : absl::string_view(data, len);
  auto options = std::make_unique<FS_DaemonOptions>();
  if (!options->options.ParseFromString(binary_proto_data)) {
    LastError() = "Failed to parse DaemonOptions from binary proto";
    LOG(ERROR) << LastError();
    return false;
  }

  *out_daemon_options = options.release();
  return true;
}

bool FS_SaveDaemonOptionsToBinaryProto(const FS_DaemonOptions* daemon_options,
                                       char* out_data, size_t* out_len) {
  LastError().clear();
  if (daemon_options == nullptr) {
    LastError() = "daemon_options must not be null";
    return false;
  }

  if (out_len == nullptr) {
    LastError() = "out_len must not be null";
    return false;
  }

  std::string binary_proto;
  if (!daemon_options->options.SerializeToString(&binary_proto)) {
    LastError() = "Failed to serialize DaemonOptions to binary proto";
    return false;
  }

  return CopyBytesToBufferWithError(binary_proto, out_data, out_len);
}

FS_Daemon* FS_Create(FS_DaemonOptions* options) {
  LastError().clear();
  if (options == nullptr) {
    LastError() = "options must not be null";
    return nullptr;
  }

  absl::StatusOr<std::shared_ptr<PhysicalEventHandler>>
      maybe_physical_event_handler =
          PhysicalEventHandler::Create(options->options);

  if (!maybe_physical_event_handler.ok()) {
    LastError() =
        absl::StrCat("Failed to create PhysicalEventHandler: ",
                     maybe_physical_event_handler.status().ToString());
    LOG(ERROR) << LastError();
    return nullptr;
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
      options->options.has_horizontal_settings()
          ? options->options.horizontal_settings().enabled()
          : true;
  const bool jump_to_space_enabled =
      options->options.enable_jump_to_space_shortcuts() && horizontal_enabled;

  if (options->options.intercept_mission_control_shortcuts() ||
      jump_to_space_enabled) {
    event_types.push_back(kCGEventKeyDown);
  }

  auto maybe_tap_manager = EventTapManager::Create(
      kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
      event_types, std::move(callback));
  if (!maybe_tap_manager.ok()) {
    LastError() = absl::StrCat("Failed to create EventTapManager: ",
                               maybe_tap_manager.status().ToString());
    LOG(ERROR) << LastError();
    return nullptr;
  }

  std::unique_ptr<EventTapManager> tap_manager = std::move(*maybe_tap_manager);

  CFUniquePtr<CFRunLoopSourceRef> run_loop_source = WrapCFUnique(
      CFMachPortCreateRunLoopSource(nullptr, tap_manager->get(), 0));
  if (!run_loop_source) {
    LastError() = "Failed to create CFRunLoopSource for event tap";
    LOG(ERROR) << LastError();
    return nullptr;
  }

  const std::string options_summary = options->options.ShortDebugString();
  fasterswiper::SetDiagnosticOptionsSummary(options_summary);
  LOG(INFO) << "Daemon created with options: " << options_summary;

  return new FS_Daemon{
      .options = absl::WrapUnique(options),
      .physical_event_handler = std::move(physical_event_handler),
      .tap_manager = std::move(tap_manager),
      .run_loop_source = std::move(run_loop_source),
  };
}

bool FS_Destroy(FS_Daemon* state) {
  LastError().clear();
  if (state == nullptr) {
    LastError() = "state must not be null";
    return false;
  }

  delete state;
  return true;
}

bool FS_DestroyDaemonOptions(FS_DaemonOptions* options) {
  LastError().clear();
  if (options == nullptr) {
    LastError() = "options must not be null";
    return false;
  }

  delete options;
  return true;
}

bool FS_Start(FS_Daemon* state) {
  LastError().clear();
  if (state == nullptr) {
    LastError() = "state must not be null";
    LOG(ERROR) << "FS_Start: " << LastError();
    return false;
  }

  absl::MutexLock lock(state->mutex);

  if (state->is_running) {
    LastError() = "Daemon is already running";
    LOG(ERROR) << "FS_Start: " << LastError();
    return false;
  }

  CFRunLoopAddSource(CFRunLoopGetMain(), state->run_loop_source.get(),
                     kCFRunLoopCommonModes);
  state->tap_manager->SetEnabled(true);
  state->is_running = true;

  return true;
}

bool FS_Stop(FS_Daemon* state) {
  LastError().clear();
  if (state == nullptr) {
    LastError() = "state must not be null";
    LOG(ERROR) << "FS_Stop: " << LastError();
    return false;
  }

  absl::MutexLock lock(state->mutex);

  if (!state->is_running) {
    return true;
  }

  state->tap_manager->SetEnabled(false);
  CFRunLoopRemoveSource(CFRunLoopGetMain(), state->run_loop_source.get(),
                        kCFRunLoopCommonModes);
  state->is_running = false;

  return true;
}

void FS_GetVersionInfo(FS_VersionInfo* info) {
  if (info == nullptr) {
    return;
  }

  info->version =
      fasterswiper::kVersion ? fasterswiper::kVersion->data() : nullptr;
  info->git_hash = fasterswiper::kGitCommitHash.data();
  info->is_dirty = fasterswiper::kGitIsDirty;
}

const char* FS_GetDefaultVModule(void) {
  return fasterswiper::kDefaultVModule.data();
}

bool FS_GetVModule(char* out_vmodule, size_t* out_len) {
  LastError().clear();
  return CopyBytesToBufferWithError(fasterswiper::GetVModule(), out_vmodule,
                                    out_len);
}

bool FS_GetLastError(char* out_error, size_t* out_len) {
  return CopyBytesToBuffer(LastError(), out_error, out_len);
}

bool FS_SetDiagnosticLogging(bool enabled, const char* vmodule) {
  LastError().clear();
  const absl::string_view vmodule_view(vmodule != nullptr ? vmodule : "");
  const absl::Status status =
      fasterswiper::SetDiagnosticLogging(enabled, vmodule_view);
  if (!status.ok()) {
    LastError() = std::string(status.message());
    return false;
  }
  return true;
}

bool FS_SetVModule(const char* vmodule) {
  LastError().clear();
  const absl::string_view vmodule_view(vmodule != nullptr ? vmodule : "");
  const absl::Status status = fasterswiper::SetVModule(vmodule_view);
  if (!status.ok()) {
    LastError() = std::string(status.message());
    return false;
  }
  return true;
}

void FS_GetDiagnosticLogStats(FS_DiagnosticLogStats* out_stats) {
  if (out_stats == nullptr) {
    return;
  }
  *out_stats = FS_DiagnosticLogStats{};
  const fasterswiper::DiagnosticLogStats stats =
      fasterswiper::GetDiagnosticLogStats();
  out_stats->enabled = stats.enabled;
  out_stats->buffered_bytes = stats.buffered_bytes;
  out_stats->dropped_bytes = stats.dropped_bytes;
  if (stats.earliest_timestamp.has_value() &&
      stats.latest_timestamp.has_value()) {
    out_stats->has_timestamps = true;
    out_stats->earliest_unix_nanos =
        absl::ToUnixNanos(*stats.earliest_timestamp);
    out_stats->latest_unix_nanos = absl::ToUnixNanos(*stats.latest_timestamp);
  }
}

bool FS_SaveDiagnosticLogs(const char* path, size_t* out_bytes_written) {
  LastError().clear();
  if (out_bytes_written != nullptr) {
    *out_bytes_written = 0;
  }
  if (path == nullptr) {
    LastError() = "Diagnostic log path must not be null";
    return false;
  }
  const absl::StatusOr<size_t> bytes_written =
      fasterswiper::SaveDiagnosticLogs(path);
  if (!bytes_written.ok()) {
    LastError() = std::string(bytes_written.status().message());
    return false;
  }
  if (out_bytes_written != nullptr) {
    *out_bytes_written = *bytes_written;
  }
  return true;
}
}
