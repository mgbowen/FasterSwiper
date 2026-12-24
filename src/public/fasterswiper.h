#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

void FS_Init(int argc, char** argv);

// Copies the calling thread's last error message (not NUL-terminated) into
// out_error. Call with out_error == NULL to query the required length in
// *out_len, then again with a buffer of at least *out_len bytes. If out_error
// is too small, updates *out_len to the required length and returns false.
//
// All fallible FS_* functions (those returning bool or a pointer, except
// FS_GetLastError itself) clear the calling thread's last error on entry and
// populate it on failure. FS_GetLastError never modifies the last error.
// Non-fallible functions (FS_Init, FS_GetVersionInfo, FS_GetDefaultVModule,
// FS_GetDiagnosticLogStats) do not modify the last error.
bool FS_GetLastError(char* out_error, size_t* out_len);

typedef struct FS_DaemonOptions FS_DaemonOptions;

bool FS_LoadDefaultDaemonOptions(FS_DaemonOptions** out_daemon_options);

bool FS_HydrateDaemonOptions(FS_DaemonOptions* daemon_options);

bool FS_LoadDaemonOptionsFromBinaryProto(const char* data, size_t len,
                                         FS_DaemonOptions** out_daemon_options);

// Serializes daemon_options into out_data using the same two-call sizing
// protocol as FS_GetLastError (updating *out_len to the required length and
// returning false if out_data is too small).
bool FS_SaveDaemonOptionsToBinaryProto(const FS_DaemonOptions* daemon_options,
                                       char* out_data, size_t* out_len);

typedef struct FS_Daemon FS_Daemon;

// Creates a new FasterSwiper with the given options. On success, ownership of
// the passed FS_DaemonOptions is transferred to FS_Daemon. On failure, returns
// NULL.
FS_Daemon* FS_Create(FS_DaemonOptions* options);

// Destroys the given FasterSwiper. Returns true on success, false otherwise.
bool FS_Destroy(FS_Daemon* state);

bool FS_DestroyDaemonOptions(FS_DaemonOptions* options);

// Starts FasterSwiper. Returns true on success, false otherwise.
bool FS_Start(FS_Daemon* state);

// Stops FasterSwiper. Returns true on success, false otherwise.
bool FS_Stop(FS_Daemon* state);

typedef struct {
  const char* version;
  const char* git_hash;
  bool is_dirty;
} FS_VersionInfo;

// Gets the version information for FasterSwiper.
void FS_GetVersionInfo(FS_VersionInfo* info);

typedef struct {
  bool enabled;
  size_t buffered_bytes;
  size_t dropped_bytes;
  bool has_timestamps;
  int64_t earliest_unix_nanos;
  int64_t latest_unix_nanos;
} FS_DiagnosticLogStats;

const char* FS_GetDefaultVModule(void);

// Copies the active --vmodule string (not NUL-terminated) into out_vmodule.
// Uses the same two-call sizing protocol as FS_GetLastError.
bool FS_GetVModule(char* out_vmodule, size_t* out_len);

bool FS_SetDiagnosticLogging(bool enabled, const char* vmodule);
bool FS_SetVModule(const char* vmodule);
void FS_GetDiagnosticLogStats(FS_DiagnosticLogStats* out_stats);
bool FS_SaveDiagnosticLogs(const char* path, size_t* out_bytes_written);

#ifdef __cplusplus
}
#endif
