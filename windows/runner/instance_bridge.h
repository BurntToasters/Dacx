#ifndef RUNNER_INSTANCE_BRIDGE_H_
#define RUNNER_INSTANCE_BRIDGE_H_

#include <flutter/binary_messenger.h>

#include <string>
#include <vector>

namespace dacx {

bool AllowMultipleInstancesEnabled();

// Returns true if --new-instance was passed and removes that flag from |args|.
bool ConsumeNewInstanceFlag(std::vector<std::string>& args);

// Tries to forward |file_paths| to an already-running primary instance via the
// named pipe IPC. Returns true on success (caller should exit), false if no
// primary instance is running or the send failed.
bool ForwardToRunningInstance(const std::vector<std::string>& file_paths);

// Acquires the named singleton mutex. Returns false if another instance owns
// it. The mutex is held until StopInstanceHandoff() or process exit.
bool AcquireSingletonMutex();

// Serves the open-file pipe. Only the process that owns the singleton mutex
// may call this.
void StartOpenFilePipe();

// Call once quitting is certain. Stops the open-file pipe, then releases the
// singleton mutex, so a launch from now on starts its own window. Idempotent.
// Safe in a process that never started the pipe.
void StopInstanceHandoff();

// Registers the "run.rosie.dacx/open_file" method and event channels on
// |messenger|. Does not start the named-pipe server.
void StartOpenFileServer(flutter::BinaryMessenger* messenger);

}  // namespace dacx

#endif  // RUNNER_INSTANCE_BRIDGE_H_
