#include "instance_bridge.h"
#include "window_bridge.h"

#include <flutter/event_channel.h>
#include <flutter/event_sink.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <accctrl.h>
#include <aclapi.h>
#include <sddl.h>

#include <atomic>
#include <algorithm>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace dacx {

namespace {

constexpr const wchar_t* kSingletonMutexName =
    L"Local\\run.rosie.dacx.singleton";
constexpr const wchar_t* kOpenFilePipeBaseName =
    L"\\\\.\\pipe\\run.rosie.dacx.openfile";
constexpr const char kOpenFileMethodChannel[] =
    "run.rosie.dacx/open_file/methods";
constexpr const char kOpenFileEventChannel[] =
    "run.rosie.dacx/open_file/events";
constexpr const char kNewInstanceFlag[] = "--new-instance";
constexpr const wchar_t kFlutterWindowClass[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr DWORD kPipeBufferSize = 1024 * 1024;
constexpr DWORD kClientReadTimeoutMs = 5000;
constexpr DWORD kPipeWaitMs = 1000;
constexpr uint32_t kMaxMessageBytes = 1024 * 1024;
std::atomic_bool g_pipe_started{false};
std::atomic_bool g_pipe_stopping{false};
HANDLE g_pipe_stop = nullptr;  // Manual-reset; wakes the pipe thread to quit.
HANDLE g_pipe_done = nullptr;  // Manual-reset; set when the thread has quit.

HANDLE g_singleton_mutex = nullptr;

std::mutex g_pending_mutex;
std::vector<std::string> g_pending_paths;
// Each Flutter engine registers an event sink. Most-recently-installed sink
// drains the pending queue.
std::vector<flutter::EventSink<flutter::EncodableValue>*> g_event_sinks;
HWND g_dispatch_window = nullptr;

constexpr UINT WM_DACX_DELIVER_PATH = WM_USER + 0x42;
constexpr UINT WM_DACX_ACTIVATE = WM_USER + 0x43;
constexpr const char kActivateSentinel[] = "__DACX_ACTIVATE__";

#ifndef PIPE_REJECT_REMOTE_CLIENTS
#define PIPE_REJECT_REMOTE_CLIENTS 0x00000008
#endif

std::wstring CurrentUserSuffix() {
  wchar_t buf[256];
  DWORD len = static_cast<DWORD>(sizeof(buf) / sizeof(buf[0]));
  if (!GetUserNameW(buf, &len) || len == 0) return std::wstring();
  // GetUserNameW returns length including the trailing NUL.
  std::wstring out(buf, len > 0 ? len - 1 : 0);
  for (auto& c : out) {
    if (c == L'\\' || c == L'/' || c == L':' || c == L' ') c = L'_';
  }
  return out;
}

const std::wstring& PipeName() {
  static const std::wstring name = []() {
    std::wstring n = kOpenFilePipeBaseName;
    auto user = CurrentUserSuffix();
    if (!user.empty()) {
      n.push_back(L'.');
      n.append(user);
    }
    return n;
  }();
  return name;
}

std::wstring ResolveFlagFilePath() {
  wchar_t buf[MAX_PATH];
  DWORD len = GetEnvironmentVariableW(L"LOCALAPPDATA", buf, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) return std::wstring();
  std::wstring path(buf, len);
  path += L"\\Dacx\\allow_multi_instance";
  return path;
}

void EnqueuePath(const std::string& path) {
  std::lock_guard<std::mutex> lock(g_pending_mutex);
  g_pending_paths.push_back(path);
}

// Runs on the platform thread (driven by WM_DACX_DELIVER_PATH).
void DispatchQueuedToSink() {
  std::vector<std::string> drained;
  flutter::EventSink<flutter::EncodableValue>* target = nullptr;
  {
    std::lock_guard<std::mutex> lock(g_pending_mutex);
    if (g_event_sinks.empty()) return;
    target = g_event_sinks.back();
    drained.swap(g_pending_paths);
  }
  for (const auto& path : drained) {
    target->Success(flutter::EncodableValue(path));
  }
}

LRESULT CALLBACK DispatchWndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  if (msg == WM_DACX_DELIVER_PATH) {
    DispatchQueuedToSink();
    return 0;
  }
  if (msg == WM_DACX_ACTIVATE) {
    ActivatePrimaryWindow();
    return 0;
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

void EnsureDispatchWindow() {
  if (g_dispatch_window != nullptr) return;
  static const wchar_t* kClassName = L"DacxInstanceBridgeWindow";
  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = DispatchWndProc;
  wc.hInstance = GetModuleHandleW(nullptr);
  wc.lpszClassName = kClassName;
  RegisterClassExW(&wc);
  g_dispatch_window = CreateWindowExW(0, kClassName, L"", 0, 0, 0, 0, 0,
                                      HWND_MESSAGE, nullptr, wc.hInstance,
                                      nullptr);
  if (g_dispatch_window == nullptr) {
    ::OutputDebugStringW(
        L"[Dacx] Failed to create instance dispatch window.\n");
  }
}

// Reads exactly [len] bytes from an overlapped pipe handle, giving up at
// [deadline] (GetTickCount64 time). Cancels the pending read on timeout.
bool ReadWithDeadline(HANDLE pipe, char* dst, DWORD len, ULONGLONG deadline) {
  HANDLE event = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (event == nullptr) return false;
  bool ok = true;
  DWORD total = 0;
  while (total < len) {
    OVERLAPPED ov{};
    ov.hEvent = event;
    ResetEvent(event);
    if (!ReadFile(pipe, dst + total, len - total, nullptr, &ov) &&
        GetLastError() != ERROR_IO_PENDING) {
      ok = false;
      break;
    }
    const ULONGLONG now = GetTickCount64();
    const DWORD wait =
        now >= deadline ? 0 : static_cast<DWORD>(deadline - now);
    DWORD got = 0;
    if (WaitForSingleObject(event, wait) != WAIT_OBJECT_0) {
      CancelIoEx(pipe, &ov);
      GetOverlappedResult(pipe, &ov, &got, TRUE);  // Wait for the cancel.
      ok = false;
      break;
    }
    if (!GetOverlappedResult(pipe, &ov, &got, FALSE) || got == 0) {
      ok = false;
      break;
    }
    total += got;
  }
  CloseHandle(event);
  return ok;
}

void HandlePipeClient(HANDLE pipe) {
  // One deadline for the whole message: the server handles clients one at a
  // time, so a client that connects and never writes must not stall it.
  const ULONGLONG deadline = GetTickCount64() + kClientReadTimeoutMs;
  uint32_t length = 0;
  if (!ReadWithDeadline(pipe, reinterpret_cast<char*>(&length), sizeof(length),
                        deadline) ||
      length == 0 || length > kMaxMessageBytes) {
    DisconnectNamedPipe(pipe);
    CloseHandle(pipe);
    return;
  }
  std::string buffer(length, '\0');
  const bool complete = ReadWithDeadline(pipe, buffer.data(), length, deadline);
  // Wait for the client to close. Disconnecting earlier can fail its flush, and
  // it would then send the same files again.
  char end = 0;
  if (complete) ReadWithDeadline(pipe, &end, 1, deadline);
  DisconnectNamedPipe(pipe);
  CloseHandle(pipe);
  if (!complete) return;

  size_t start = 0;
  for (size_t i = 0; i <= buffer.size(); i++) {
    if (i == buffer.size() || buffer[i] == '\0') {
      if (i > start) {
        std::string path = buffer.substr(start, i - start);
        if (path == kActivateSentinel) {
          if (g_dispatch_window != nullptr) {
            PostMessageW(g_dispatch_window, WM_DACX_ACTIVATE, 0, 0);
          }
        } else if (path.rfind("\\\\", 0) != 0 && path.rfind("//", 0) != 0) {
          EnqueuePath(path);
        }
      }
      start = i + 1;
    }
  }
  // Always restore the primary window: Open With / file payloads used to
  // enqueue without activating, so tray-hidden Dacx stayed hidden.
  if (g_dispatch_window != nullptr) {
    PostMessageW(g_dispatch_window, WM_DACX_ACTIVATE, 0, 0);
    PostMessageW(g_dispatch_window, WM_DACX_DELIVER_PATH, 0, 0);
  }
}

struct PrimaryWindowSearch {
  DWORD pid = 0;
  HWND found = nullptr;
};

// Matches the unowned top-level Flutter window of the process in |lparam|.
// Hidden windows match too: a tray-hidden primary is restored by the caller.
BOOL CALLBACK FindPrimaryWindowProc(HWND hwnd, LPARAM lparam) {
  auto* search = reinterpret_cast<PrimaryWindowSearch*>(lparam);
  DWORD owner_pid = 0;
  ::GetWindowThreadProcessId(hwnd, &owner_pid);
  if (owner_pid != search->pid || ::GetWindow(hwnd, GW_OWNER) != nullptr) {
    return TRUE;
  }
  wchar_t class_name[256] = {};
  if (::GetClassNameW(hwnd, class_name, 256) == 0) return TRUE;
  if (std::wstring(class_name) != kFlutterWindowClass) return TRUE;
  search->found = hwnd;
  return FALSE;
}

HWND FindPrimaryWindow(DWORD pid) {
  PrimaryWindowSearch search;
  search.pid = pid;
  ::EnumWindows(FindPrimaryWindowProc, reinterpret_cast<LPARAM>(&search));
  return search.found;
}

// Restores |hwnd| and brings it to the front. The caller must have granted
// its process the foreground right with AllowSetForegroundWindow.
void RestoreAndForeground(HWND hwnd) {
  const DWORD tid = ::GetWindowThreadProcessId(hwnd, nullptr);
  if (::IsIconic(hwnd)) {
    ::ShowWindow(hwnd, SW_RESTORE);
  } else {
    ::ShowWindow(hwnd, SW_SHOW);
  }
  HWND fg = ::GetForegroundWindow();
  const DWORD fgTid = ::GetWindowThreadProcessId(fg, nullptr);
  if (fgTid != 0 && tid != 0 && fgTid != tid) {
    ::AttachThreadInput(fgTid, tid, TRUE);
  }
  ::BringWindowToTop(hwnd);
  ::SetForegroundWindow(hwnd);
  if (fgTid != 0 && tid != 0 && fgTid != tid) {
    ::AttachThreadInput(fgTid, tid, FALSE);
  }
}

void PipeServerLoop() {
  const std::wstring& name = PipeName();
  while (!g_pipe_stopping) {
    // Restrict named-pipe DACL to the current user; the default would let
    // other local users connect and inject paths into this process.
    SECURITY_ATTRIBUTES sa{};
    PSECURITY_DESCRIPTOR sd = nullptr;
    PACL acl = nullptr;
    PSID user_sid = nullptr;
    HANDLE token = nullptr;
    bool restricted = false;
    if (OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) {
      DWORD info_len = 0;
      GetTokenInformation(token, TokenUser, nullptr, 0, &info_len);
      if (info_len > 0) {
        std::vector<BYTE> info_buf(info_len);
        if (GetTokenInformation(token, TokenUser, info_buf.data(), info_len,
                                &info_len)) {
          PTOKEN_USER tu = reinterpret_cast<PTOKEN_USER>(info_buf.data());
          DWORD sid_len = GetLengthSid(tu->User.Sid);
          user_sid = static_cast<PSID>(LocalAlloc(LMEM_FIXED, sid_len));
          if (user_sid && CopySid(sid_len, user_sid, tu->User.Sid)) {
            EXPLICIT_ACCESSW ea{};
            ea.grfAccessPermissions = GENERIC_READ | GENERIC_WRITE | SYNCHRONIZE;
            ea.grfAccessMode = SET_ACCESS;
            ea.grfInheritance = NO_INHERITANCE;
            ea.Trustee.TrusteeForm = TRUSTEE_IS_SID;
            ea.Trustee.TrusteeType = TRUSTEE_IS_USER;
            ea.Trustee.ptstrName = static_cast<LPWSTR>(user_sid);
            if (SetEntriesInAclW(1, &ea, nullptr, &acl) == ERROR_SUCCESS) {
              sd = LocalAlloc(LPTR, SECURITY_DESCRIPTOR_MIN_LENGTH);
              if (sd && InitializeSecurityDescriptor(
                            sd, SECURITY_DESCRIPTOR_REVISION) &&
                  SetSecurityDescriptorDacl(sd, TRUE, acl, FALSE)) {
                sa.nLength = sizeof(sa);
                sa.lpSecurityDescriptor = sd;
                sa.bInheritHandle = FALSE;
                restricted = true;
              }
            }
          }
        }
      }
      CloseHandle(token);
    }
    HANDLE pipe = CreateNamedPipeW(
        name.c_str(),
        PIPE_ACCESS_INBOUND | FILE_FLAG_OVERLAPPED,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT |
            PIPE_REJECT_REMOTE_CLIENTS,
        PIPE_UNLIMITED_INSTANCES, kPipeBufferSize, kPipeBufferSize, 0,
        restricted ? &sa : nullptr);
    if (acl) LocalFree(acl);
    if (sd) LocalFree(sd);
    if (user_sid) LocalFree(user_sid);
    if (!restricted) {
      if (pipe != INVALID_HANDLE_VALUE) CloseHandle(pipe);
      Sleep(1000);
      continue;
    }
    if (pipe == INVALID_HANDLE_VALUE) {
      Sleep(250);
      continue;
    }
    // Overlapped handle (for read timeouts), so connect is overlapped too.
    // Waiting here without a timeout is fine: no client is attached yet, and
    // StopInstanceHandoff() wakes it.
    BOOL connected = FALSE;
    OVERLAPPED connect_ov{};
    connect_ov.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (connect_ov.hEvent != nullptr) {
      const BOOL immediate = ConnectNamedPipe(pipe, &connect_ov);
      const DWORD err = immediate ? ERROR_SUCCESS : GetLastError();
      if (immediate || err == ERROR_PIPE_CONNECTED) {
        connected = TRUE;
      } else if (err == ERROR_IO_PENDING) {
        const HANDLE waits[] = {connect_ov.hEvent, g_pipe_stop};
        WaitForMultipleObjects(2, waits, FALSE, INFINITE);
        if (g_pipe_stopping) CancelIoEx(pipe, &connect_ov);
        DWORD unused = 0;
        connected = GetOverlappedResult(pipe, &connect_ov, &unused, TRUE);
      }
      CloseHandle(connect_ov.hEvent);
    }
    // While quitting, drop a client unread: its flush fails, so it retries and
    // starts normally instead of handing its files to this process.
    if (!connected || g_pipe_stopping) {
      CloseHandle(pipe);
      continue;
    }
    HandlePipeClient(pipe);
  }
  SetEvent(g_pipe_done);
}

}  // namespace

bool AllowMultipleInstancesEnabled() {
  std::wstring path = ResolveFlagFilePath();
  if (path.empty()) return false;
  DWORD attrs = GetFileAttributesW(path.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES) return false;
  return (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

bool ConsumeNewInstanceFlag(std::vector<std::string>& args) {
  bool found = false;
  for (auto it = args.begin(); it != args.end();) {
    if (*it == kNewInstanceFlag) {
      it = args.erase(it);
      found = true;
    } else {
      ++it;
    }
  }
  return found;
}

bool ForwardToRunningInstance(const std::vector<std::string>& file_paths) {
  if (file_paths.empty()) return false;

  std::string payload;
  for (const auto& path : file_paths) {
    if (path.empty()) continue;
    if (!payload.empty()) payload.push_back('\0');
    payload.append(path);
  }
  if (payload.empty() || payload.size() > kMaxMessageBytes) return false;

  const std::wstring& name = PipeName();
  if (!WaitNamedPipeW(name.c_str(), kPipeWaitMs)) {
    return false;
  }
  HANDLE pipe = CreateFileW(name.c_str(), GENERIC_WRITE, 0, nullptr,
                            OPEN_EXISTING, 0, nullptr);
  if (pipe == INVALID_HANDLE_VALUE) return false;

  // The secondary process still owns the foreground lock. Vouch for the
  // pipe's server process and restore its window, found by pid, not by title.
  ULONG pid = 0;
  if (::GetNamedPipeServerProcessId(pipe, &pid) && pid != 0) {
    ::AllowSetForegroundWindow(pid);
    const HWND hwnd = FindPrimaryWindow(pid);
    if (hwnd != nullptr) RestoreAndForeground(hwnd);
  }

  uint32_t length = static_cast<uint32_t>(payload.size());
  DWORD written = 0;
  bool ok = WriteFile(pipe, &length, sizeof(length), &written, nullptr) &&
            written == sizeof(length) &&
            WriteFile(pipe, payload.data(),
                      static_cast<DWORD>(payload.size()), &written, nullptr) &&
            written == payload.size() &&
            // Returns once the server has read everything. Fails when a closing
            // server drops the pipe with the message still in its buffer.
            FlushFileBuffers(pipe);
  CloseHandle(pipe);
  return ok;
}

bool AcquireSingletonMutex() {
  HANDLE handle = CreateMutexW(nullptr, FALSE, kSingletonMutexName);
  if (handle == nullptr) {
    // Treat creation failure as "no contention" so the app still launches.
    return true;
  }
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
    CloseHandle(handle);
    return false;
  }
  g_singleton_mutex = handle;  // Held until StopInstanceHandoff().
  return true;
}

void StartOpenFilePipe() {
  bool expected = false;
  if (!g_pipe_started.compare_exchange_strong(expected, true)) return;
  EnsureDispatchWindow();
  g_pipe_stop = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  g_pipe_done = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  std::thread(PipeServerLoop).detach();
}

void StopInstanceHandoff() {
  // Pipe first: once the mutex is free, a new instance opens the same pipe name
  // and a third launch must not reach this process.
  if (g_pipe_started && !g_pipe_stopping.exchange(true)) {
    SetEvent(g_pipe_stop);
    // Normally immediate. Bounded because a slow client can hold the thread.
    WaitForSingleObject(g_pipe_done, 200);
  }
  if (g_singleton_mutex != nullptr) {
    CloseHandle(g_singleton_mutex);
    g_singleton_mutex = nullptr;
  }
}

void StartOpenFileServer(flutter::BinaryMessenger* messenger) {
  StartOpenFilePipe();

  // Method/event channels register per engine. Dedupe by messenger pointer.
  static std::mutex registry_mutex;
  static std::vector<flutter::BinaryMessenger*> registered_messengers;
  static std::vector<
      std::shared_ptr<flutter::MethodChannel<flutter::EncodableValue>>>
      method_channels;
  static std::vector<
      std::shared_ptr<flutter::EventChannel<flutter::EncodableValue>>>
      event_channels;
  {
    std::lock_guard<std::mutex> lock(registry_mutex);
    for (auto* m : registered_messengers) {
      if (m == messenger) return;
    }
    registered_messengers.push_back(messenger);
  }

  auto method_channel =
      std::make_shared<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, kOpenFileMethodChannel,
          &flutter::StandardMethodCodec::GetInstance());
  method_channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "getPendingFiles") {
          flutter::EncodableList list;
          {
            std::lock_guard<std::mutex> lock(g_pending_mutex);
            for (const auto& path : g_pending_paths) {
              list.push_back(flutter::EncodableValue(path));
            }
            g_pending_paths.clear();
          }
          result->Success(flutter::EncodableValue(list));
        } else {
          result->NotImplemented();
        }
      });

  auto event_channel =
      std::make_shared<flutter::EventChannel<flutter::EncodableValue>>(
          messenger, kOpenFileEventChannel,
          &flutter::StandardMethodCodec::GetInstance());

  // Per-registration state so OnListen/OnCancel can identify which sink to
  // add/remove.
  struct RegistrationState {
    std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> sink;
  };
  auto state = std::make_shared<RegistrationState>();

  auto handler = std::make_unique<
      flutter::StreamHandlerFunctions<flutter::EncodableValue>>(
      [state](const flutter::EncodableValue* /*arguments*/,
              std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>&&
                  events)
          -> std::unique_ptr<
              flutter::StreamHandlerError<flutter::EncodableValue>> {
        state->sink = std::move(events);
        auto* raw = state->sink.get();
        {
          std::lock_guard<std::mutex> lock(g_pending_mutex);
          g_event_sinks.push_back(raw);
        }
        DispatchQueuedToSink();
        return nullptr;
      },
      [state](const flutter::EncodableValue* /*arguments*/)
          -> std::unique_ptr<
              flutter::StreamHandlerError<flutter::EncodableValue>> {
        auto* raw = state->sink.get();
        if (raw != nullptr) {
          std::lock_guard<std::mutex> lock(g_pending_mutex);
          g_event_sinks.erase(
              std::remove(g_event_sinks.begin(), g_event_sinks.end(), raw),
              g_event_sinks.end());
        }
        state->sink.reset();
        return nullptr;
      });
  event_channel->SetStreamHandler(std::move(handler));

  {
    std::lock_guard<std::mutex> lock(registry_mutex);
    method_channels.push_back(method_channel);
    event_channels.push_back(event_channel);
  }
}

}  // namespace dacx
