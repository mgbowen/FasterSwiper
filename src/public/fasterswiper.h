#pragma once

#include <memory>
#include <string>

#include <absl/status/status.h>
#include <absl/status/statusor.h>
#include <absl/strings/string_view.h>

namespace fasterswiper {

// Initializes Abseil flags, logging, symbolizer, and failure signal handler
// once per process.
void Init(int argc, char** argv);

// Returns a binary-serialized fasterswiper.proto.DaemonOptions containing all
// default settings.
std::string DefaultDaemonOptionsProto();

// Parses a binary-serialized DaemonOptions proto, migrates legacy fields, fills
// in missing defaults, and returns the hydrated binary-serialized proto.
absl::StatusOr<std::string> HydrateDaemonOptionsProto(
    absl::string_view serialized_options);

// Reference-counted Pimpl handle owning the event tap and PhysicalEventHandler.
// Automatically stops the event tap when the last handle is destroyed.
class Daemon {
public:
  static absl::StatusOr<Daemon> Create(absl::string_view serialized_options);

  Daemon(const Daemon&);
  Daemon& operator=(const Daemon&);
  Daemon(Daemon&&) noexcept;
  Daemon& operator=(Daemon&&) noexcept;
  ~Daemon();

  absl::Status Start();
  absl::Status Stop();
  bool IsRunning() const;

private:
  struct Impl;
  explicit Daemon(std::shared_ptr<Impl> impl);
  std::shared_ptr<Impl> impl_;
};

}  // namespace fasterswiper
