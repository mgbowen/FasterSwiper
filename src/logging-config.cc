#include "src/logging-config.h"

#include "src/cf-util.h"
#include "src/compatibility.h"
#include "src/gzip.h"
#include "src/version.h"

#include <algorithm>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include <absl/base/no_destructor.h>
#include <absl/base/thread_annotations.h>
#include <absl/flags/reflection.h>
#include <absl/log/flags.h>
#include <absl/log/log.h>
#include <absl/log/log_sink_registry.h>
#include <absl/status/status.h>
#include <absl/status/status_macros.h>
#include <absl/strings/ascii.h>
#include <absl/strings/numbers.h>
#include <absl/strings/str_cat.h>
#include <absl/strings/str_format.h>
#include <absl/strings/str_join.h>
#include <absl/strings/str_split.h>
#include <absl/synchronization/mutex.h>
#include <absl/time/time.h>
#include <sys/sysctl.h>

namespace fasterswiper {
namespace {

struct ControllerState {
  absl::Mutex mutex;
  std::unique_ptr<RingBufferLogSink> sink ABSL_GUARDED_BY(mutex);
  uint64_t sink_generation ABSL_GUARDED_BY(mutex) = 0;
  std::string options_summary ABSL_GUARDED_BY(mutex);
};

ControllerState& GetController() {
  static absl::NoDestructor<ControllerState> controller;
  return *controller;
}

absl::Status ApplyVModuleFlag(absl::string_view normalized_vmodule) {
  absl::CommandLineFlag* flag = absl::FindCommandLineFlag("vmodule");
  if (flag == nullptr) {
    return absl::InternalError("Abseil --vmodule flag is not registered");
  }
  std::string error;
  if (!flag->ParseFrom(normalized_vmodule, &error)) {
    return absl::InvalidArgumentError(absl::StrCat(
        "Failed to apply vmodule '", normalized_vmodule, "': ", error));
  }
  return absl::OkStatus();
}

std::string ReadVModuleFlag() {
  absl::CommandLineFlag* flag = absl::FindCommandLineFlag("vmodule");
  if (flag == nullptr) {
    return "";
  }
  return flag->CurrentValue();
}

std::string FormatTimestampPair(absl::Time ts) {
  const std::string local =
      absl::FormatTime("%Y-%m-%d %H:%M:%S %z", ts, absl::LocalTimeZone());
  const std::string utc = absl::FormatTime(
      static_cast<const char*>(absl::RFC3339_sec), ts, absl::UTCTimeZone());
  return absl::StrFormat("%s (%s)", local, utc);
}

std::string ReadSysctlString(const char* name) {
  size_t len = 0;
  if (::sysctlbyname(name, nullptr, &len, nullptr, 0) != 0 || len == 0) {
    return "";
  }
  std::string value(len, '\0');
  if (::sysctlbyname(name, value.data(), &len, nullptr, 0) != 0) {
    return "";
  }
  while (!value.empty() && value.back() == '\0') {
    value.pop_back();
  }
  return value;
}

std::string GetMacOSVersionString() {
  std::string product = ReadSysctlString("kern.osproductversion");
  std::string build = ReadSysctlString("kern.osversion");
  if (product.empty() && build.empty()) {
    return "unknown";
  }
  if (build.empty()) {
    return product;
  }
  if (product.empty()) {
    return build;
  }
  return absl::StrFormat("%s (%s)", product, build);
}

std::string BuildSnapshotHeader(const DiagnosticLogSnapshot& snapshot,
                                absl::string_view vmodule) {
  const absl::string_view version = kVersion.value_or("HEAD");
  const absl::string_view short_hash = kGitCommitHash.substr(0, 7);
  const absl::string_view dirty_suffix = kGitIsDirty ? ", dirty" : "";
  const std::string macos_version = GetMacOSVersionString();
  const absl::string_view is_macos_27 = IsMacOS27() ? "true" : "false";
  const absl::string_view natural_scrolling =
      IsNaturalScrollingEnabled() ? "true" : "false";
  const absl::string_view active_options =
      snapshot.options_summary.empty()
          ? absl::string_view("none")
          : absl::string_view(snapshot.options_summary);

  std::string span = "none";
  if (snapshot.earliest_timestamp.has_value() &&
      snapshot.latest_timestamp.has_value()) {
    span = absl::StrFormat("%s to %s",
                           FormatTimestampPair(*snapshot.earliest_timestamp),
                           FormatTimestampPair(*snapshot.latest_timestamp));
  }

  std::string header = absl::StrFormat(
      "=== FasterSwiper Diagnostic Log ===\n"
      "Version: %s (%s%s)\n"
      "macOS: %s (IsMacOS27=%s)\n"
      "Natural scrolling: %s\n"
      "Active options: %s\n"
      "Active vmodule: %s\n"
      "Log span: %s\n"
      "Buffered bytes: %zu\n"
      "Evicted bytes: %zu\n"
      "Max buffer bytes: %zu\n"
      "===================================\n",
      version, short_hash, dirty_suffix, macos_version, is_macos_27,
      natural_scrolling, active_options, vmodule, span, snapshot.data.size(),
      snapshot.dropped_bytes, snapshot.max_bytes);

  if (snapshot.dropped_bytes > 0) {
    absl::StrAppendFormat(
        &header,
        "--- [Older logs trimmed: %zu bytes evicted due to %zu byte buffer "
        "limit] ---\n",
        snapshot.dropped_bytes, snapshot.max_bytes);
  }

  return header;
}

}  // namespace

absl::StatusOr<std::string> NormalizeAndValidateVModule(
    absl::string_view vmodule) {
  if (absl::StripAsciiWhitespace(vmodule).empty()) {
    return std::string("");
  }

  std::vector<std::string> normalized_parts;
  for (absl::string_view segment : absl::StrSplit(vmodule, ',')) {
    const absl::string_view trimmed = absl::StripAsciiWhitespace(segment);
    const size_t eq_pos = trimmed.rfind('=');
    if (eq_pos == absl::string_view::npos) {
      return absl::InvalidArgumentError(
          absl::StrCat("Invalid vmodule entry (missing '='): '", trimmed, "'"));
    }

    const absl::string_view pattern =
        absl::StripAsciiWhitespace(trimmed.substr(0, eq_pos));
    const absl::string_view level_str =
        absl::StripAsciiWhitespace(trimmed.substr(eq_pos + 1));

    if (pattern.empty()) {
      return absl::InvalidArgumentError(absl::StrCat(
          "Invalid vmodule entry (empty pattern): '", trimmed, "'"));
    }
    if (std::any_of(pattern.begin(), pattern.end(),
                    [](unsigned char c) { return absl::ascii_isspace(c); })) {
      return absl::InvalidArgumentError(absl::StrCat(
          "Invalid vmodule pattern (contains whitespace): '", pattern, "'"));
    }

    int level = 0;
    if (!absl::SimpleAtoi(level_str, &level)) {
      return absl::InvalidArgumentError(
          absl::StrCat("Invalid vmodule level in entry '", trimmed, "'"));
    }

    normalized_parts.push_back(absl::StrCat(pattern, "=", level));
  }

  return absl::StrJoin(normalized_parts, ",");
}

RingBufferLogSink::RingBufferLogSink(size_t max_bytes)
    : max_bytes_(std::max<size_t>(1, max_bytes)) {}

void RingBufferLogSink::Send(const absl::LogEntry& entry) {
  const absl::string_view data =
      !entry.stacktrace().empty()
          ? entry.stacktrace()
          : entry.text_message_with_prefix_and_newline();
  Append(data, entry.timestamp());
}

void RingBufferLogSink::Append(absl::string_view data, absl::Time timestamp) {
  if (data.empty()) {
    return;
  }

  absl::MutexLock lock(mutex_);
  const uint64_t seq = next_seq_++;
  total_appended_bytes_ += data.size();
  if (data.size() > max_bytes_) {
    buffer_.Clear();
    entries_.clear();
    const absl::string_view tail = data.substr(data.size() - max_bytes_);
    buffer_.Append(tail);
    entries_.push_back(
        EntryMeta{.seq = seq, .size = tail.size(), .timestamp = timestamp});
    return;
  }

  buffer_.Append(data);
  entries_.push_back(
      EntryMeta{.seq = seq, .size = data.size(), .timestamp = timestamp});

  size_t bytes_to_drop = 0;
  while (buffer_.size() - bytes_to_drop > max_bytes_ && entries_.size() > 1) {
    bytes_to_drop += entries_.front().size;
    entries_.pop_front();
  }
  if (bytes_to_drop > 0) {
    buffer_.RemovePrefix(bytes_to_drop);
  }
}

DiagnosticLogSnapshot RingBufferLogSink::Snapshot() const {
  absl::MutexLock lock(mutex_);
  DiagnosticLogSnapshot snapshot;
  snapshot.data = buffer_;
  snapshot.dropped_bytes = DroppedBytesLocked();
  snapshot.max_bytes = max_bytes_;
  snapshot.end_offset = total_appended_bytes_;
  if (!entries_.empty()) {
    snapshot.last_seq = entries_.back().seq;
    snapshot.earliest_timestamp = entries_.front().timestamp;
    snapshot.latest_timestamp = entries_.back().timestamp;
  }
  return snapshot;
}

void RingBufferLogSink::ClearUpTo(uint64_t max_seq, uint64_t end_offset) {
  absl::MutexLock lock(mutex_);
  size_t bytes_to_drop = 0;
  while (!entries_.empty() && entries_.front().seq <= max_seq) {
    bytes_to_drop += entries_.front().size;
    entries_.pop_front();
  }
  if (bytes_to_drop > 0) {
    buffer_.RemovePrefix(bytes_to_drop);
  }
  cleared_through_offset_ = std::max(cleared_through_offset_, end_offset);
}

DiagnosticLogStats RingBufferLogSink::GetStats() const {
  absl::MutexLock lock(mutex_);
  DiagnosticLogStats stats;
  stats.enabled = true;
  stats.buffered_bytes = buffer_.size();
  stats.dropped_bytes = DroppedBytesLocked();
  if (!entries_.empty()) {
    stats.earliest_timestamp = entries_.front().timestamp;
    stats.latest_timestamp = entries_.back().timestamp;
  }
  return stats;
}

absl::StatusOr<size_t> SaveSnapshotToFile(const DiagnosticLogSnapshot& snapshot,
                                          absl::string_view vmodule,
                                          absl::string_view path) {
  ASSIGN_OR_RETURN(GzipFileWriter writer, GzipFileWriter::Create(path));
  RETURN_IF_ERROR(writer.Write(BuildSnapshotHeader(snapshot, vmodule)));
  RETURN_IF_ERROR(writer.Write(snapshot.data));
  return writer.Finish();
}

absl::Status SetDiagnosticLogging(bool enabled, absl::string_view vmodule) {
  if (enabled) {
    ASSIGN_OR_RETURN(std::string normalized,
                     NormalizeAndValidateVModule(vmodule));
    {
      ControllerState& controller = GetController();
      absl::MutexLock lock(controller.mutex);
      RETURN_IF_ERROR(ApplyVModuleFlag(normalized));
      if (controller.sink == nullptr) {
        auto sink = std::make_unique<RingBufferLogSink>(kMaxDiagnosticLogBytes);
        absl::AddLogSink(sink.get());
        controller.sink = std::move(sink);
        ++controller.sink_generation;
      }
    }
    LOG(INFO) << "Diagnostic logging enabled (vmodule=\"" << normalized
              << "\")";
    return absl::OkStatus();
  }

  std::unique_ptr<RingBufferLogSink> old_sink;
  absl::Status flag_status = absl::OkStatus();
  {
    ControllerState& controller = GetController();
    absl::MutexLock lock(controller.mutex);
    old_sink = std::move(controller.sink);
    if (old_sink != nullptr) {
      absl::RemoveLogSink(old_sink.get());
    }
    flag_status = ApplyVModuleFlag("");
  }
  return flag_status;
}

void SetDiagnosticOptionsSummary(absl::string_view summary) {
  ControllerState& controller = GetController();
  absl::MutexLock lock(controller.mutex);
  controller.options_summary = std::string(summary);
}

absl::Status SetVModule(absl::string_view vmodule) {
  ASSIGN_OR_RETURN(std::string normalized,
                   NormalizeAndValidateVModule(vmodule));
  bool is_enabled = false;
  {
    ControllerState& controller = GetController();
    absl::MutexLock lock(controller.mutex);
    RETURN_IF_ERROR(ApplyVModuleFlag(normalized));
    is_enabled = controller.sink != nullptr;
  }
  if (is_enabled) {
    LOG(INFO) << "Updated vmodule: \"" << normalized << "\"";
  }
  return absl::OkStatus();
}

std::string GetVModule() {
  ControllerState& controller = GetController();
  absl::MutexLock lock(controller.mutex);
  return ReadVModuleFlag();
}

DiagnosticLogStats GetDiagnosticLogStats() {
  ControllerState& controller = GetController();
  absl::MutexLock lock(controller.mutex);
  if (controller.sink == nullptr) {
    return DiagnosticLogStats{};
  }
  return controller.sink->GetStats();
}

absl::StatusOr<size_t> SaveDiagnosticLogs(absl::string_view path) {
  DiagnosticLogSnapshot snapshot;
  std::string vmodule;
  uint64_t saved_generation = 0;
  {
    ControllerState& controller = GetController();
    absl::MutexLock lock(controller.mutex);
    if (controller.sink == nullptr) {
      return absl::FailedPreconditionError("Diagnostic logging is not enabled");
    }
    saved_generation = controller.sink_generation;
    snapshot = controller.sink->Snapshot();
    snapshot.options_summary = controller.options_summary;
    vmodule = ReadVModuleFlag();
  }
  ASSIGN_OR_RETURN(const size_t bytes_written,
                   SaveSnapshotToFile(snapshot, vmodule, path));
  {
    ControllerState& controller = GetController();
    absl::MutexLock lock(controller.mutex);
    if (controller.sink != nullptr &&
        controller.sink_generation == saved_generation) {
      controller.sink->ClearUpTo(snapshot.last_seq, snapshot.end_offset);
    }
  }
  return bytes_written;
}

}  // namespace fasterswiper
