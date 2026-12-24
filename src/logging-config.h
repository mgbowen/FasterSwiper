#pragma once

#include <cstddef>
#include <cstdint>
#include <deque>
#include <optional>
#include <string>

#include <absl/base/thread_annotations.h>
#include <absl/log/log_entry.h>
#include <absl/log/log_sink.h>
#include <absl/status/status.h>
#include <absl/status/statusor.h>
#include <absl/strings/cord.h>
#include <absl/strings/string_view.h>
#include <absl/synchronization/mutex.h>
#include <absl/time/time.h>

namespace fasterswiper {

inline constexpr absl::string_view kDefaultVModule =
    "space-state=1,physical-event-handler=1,space-switch-operation=1,"
    "swipe-animator=1,axis-adapter=1,DisplayLinkTimer=1,display-link-timer=1";

inline constexpr auto kMaxDiagnosticLogBytes = size_t{10} * 1024 * 1024;

struct DiagnosticLogStats {
  bool enabled = false;
  size_t buffered_bytes = 0;
  size_t dropped_bytes = 0;
  std::optional<absl::Time> earliest_timestamp;
  std::optional<absl::Time> latest_timestamp;
};

struct DiagnosticLogSnapshot {
  absl::Cord data;
  size_t dropped_bytes = 0;
  size_t max_bytes = 0;
  uint64_t last_seq = 0;
  uint64_t end_offset = 0;
  std::string options_summary;
  std::optional<absl::Time> earliest_timestamp;
  std::optional<absl::Time> latest_timestamp;
};

absl::StatusOr<std::string> NormalizeAndValidateVModule(
    absl::string_view vmodule);

class RingBufferLogSink final : public absl::LogSink {
public:
  explicit RingBufferLogSink(size_t max_bytes = kMaxDiagnosticLogBytes);
  ~RingBufferLogSink() override = default;

  RingBufferLogSink(const RingBufferLogSink&) = delete;
  RingBufferLogSink& operator=(const RingBufferLogSink&) = delete;
  RingBufferLogSink(RingBufferLogSink&&) = delete;
  RingBufferLogSink& operator=(RingBufferLogSink&&) = delete;

  void Send(const absl::LogEntry& entry) override;

  // Appends raw log bytes to the ring buffer (exposed for unit tests).
  void Append(absl::string_view data, absl::Time timestamp);

  DiagnosticLogSnapshot Snapshot() const;
  DiagnosticLogStats GetStats() const;
  void ClearUpTo(uint64_t max_seq, uint64_t end_offset);

private:
  struct EntryMeta {
    uint64_t seq = 0;
    size_t size = 0;
    absl::Time timestamp;
  };

  size_t DroppedBytesLocked() const ABSL_EXCLUSIVE_LOCKS_REQUIRED(mutex_) {
    const uint64_t retained_start = total_appended_bytes_ - buffer_.size();
    return retained_start > cleared_through_offset_
               ? static_cast<size_t>(retained_start - cleared_through_offset_)
               : 0;
  }

  const size_t max_bytes_;
  mutable absl::Mutex mutex_;
  absl::Cord buffer_ ABSL_GUARDED_BY(mutex_);
  std::deque<EntryMeta> entries_ ABSL_GUARDED_BY(mutex_);
  uint64_t next_seq_ ABSL_GUARDED_BY(mutex_) = 1;
  uint64_t total_appended_bytes_ ABSL_GUARDED_BY(mutex_) = 0;
  uint64_t cleared_through_offset_ ABSL_GUARDED_BY(mutex_) = 0;
};

absl::StatusOr<size_t> SaveSnapshotToFile(const DiagnosticLogSnapshot& snapshot,
                                          absl::string_view vmodule,
                                          absl::string_view path);

absl::Status SetDiagnosticLogging(bool enabled, absl::string_view vmodule);
void SetDiagnosticOptionsSummary(absl::string_view summary);
absl::Status SetVModule(absl::string_view vmodule);
std::string GetVModule();
DiagnosticLogStats GetDiagnosticLogStats();
absl::StatusOr<size_t> SaveDiagnosticLogs(absl::string_view path);

}  // namespace fasterswiper
