#include "window_bridge.h"

#include <windows.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <propkey.h>
#include <propvarutil.h>
#include <shlobj.h>
#include <shobjidl.h>

#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#include "flutter_window.h"
#include "instance_bridge.h"
#include "resource.h"

namespace dacx {

using ::FlutterWindow;
using MethodChannel = flutter::MethodChannel<flutter::EncodableValue>;
using MethodCall = flutter::MethodCall<flutter::EncodableValue>;
using MethodResult = flutter::MethodResult<flutter::EncodableValue>;

namespace {

constexpr const char kWindowMethodChannel[] = "run.rosie.dacx/window/methods";
constexpr const wchar_t kAppUserModelId[] = L"run.rosie.dacx";
constexpr size_t kMaxArgumentChars = 32768;

std::mutex g_mutex;
FlutterWindow* g_primary_window = nullptr;

std::mutex g_channel_mutex;
std::unordered_map<flutter::BinaryMessenger*, std::unique_ptr<MethodChannel>>
    g_channels;

ITaskbarList3* g_taskbar = nullptr;

int g_idle_inhibit_count = 0;

void SetIdleInhibit(bool inhibit) {
  if (inhibit) {
    g_idle_inhibit_count++;
    if (g_idle_inhibit_count == 1) {
      SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED |
                              ES_DISPLAY_REQUIRED);
    }
  } else if (g_idle_inhibit_count > 0) {
    g_idle_inhibit_count--;
    if (g_idle_inhibit_count == 0) {
      SetThreadExecutionState(ES_CONTINUOUS);
    }
  }
}

void ClearLayeredWindowStyle(HWND hwnd) {
  if (hwnd == nullptr) return;
  LONG ex_style = ::GetWindowLong(hwnd, GWL_EXSTYLE);
  if ((ex_style & WS_EX_LAYERED) == 0) return;
  ex_style &= ~(WS_EX_LAYERED | WS_EX_TRANSPARENT);
  ::SetWindowLong(hwnd, GWL_EXSTYLE, ex_style);
  ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED);
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  int size = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                   static_cast<int>(utf8.size()), nullptr, 0);
  if (size <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(size), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        out.data(), size);
  return out;
}

std::wstring QuoteArgument(const std::wstring& value) {
  std::wstring escaped = L"\"";
  for (wchar_t ch : value) {
    if (ch == L'"') {
      escaped += L"\\\"";
    } else {
      escaped += ch;
    }
  }
  escaped += L'"';
  return escaped;
}

std::wstring Basename(const std::wstring& path) {
  const size_t slash = path.find_last_of(L"\\/");
  if (slash == std::wstring::npos) return path;
  return path.substr(slash + 1);
}

void ApplyWindowAppIdentity(HWND hwnd) {
  if (hwnd == nullptr) return;

  wchar_t exe_path[MAX_PATH] = {};
  const DWORD n = ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  if (n == 0 || n >= MAX_PATH) return;

  IPropertyStore* store = nullptr;
  HRESULT hr = ::SHGetPropertyStoreForWindow(hwnd, IID_PPV_ARGS(&store));
  if (SUCCEEDED(hr) && store != nullptr) {
    PROPVARIANT pv;
    if (SUCCEEDED(::InitPropVariantFromString(kAppUserModelId, &pv))) {
      store->SetValue(PKEY_AppUserModel_ID, pv);
      ::PropVariantClear(&pv);
    }
    const std::wstring command = QuoteArgument(exe_path);
    if (SUCCEEDED(::InitPropVariantFromString(command.c_str(), &pv))) {
      store->SetValue(PKEY_AppUserModel_RelaunchCommand, pv);
      ::PropVariantClear(&pv);
    }
    if (SUCCEEDED(::InitPropVariantFromString(L"Dacx", &pv))) {
      store->SetValue(PKEY_AppUserModel_RelaunchDisplayNameResource, pv);
      ::PropVariantClear(&pv);
    }
    const std::wstring icon =
        std::wstring(exe_path) + L",-" + std::to_wstring(IDI_APP_ICON);
    if (SUCCEEDED(::InitPropVariantFromString(icon.c_str(), &pv))) {
      store->SetValue(PKEY_AppUserModel_RelaunchIconResource, pv);
      ::PropVariantClear(&pv);
    }
    store->Commit();
    store->Release();
  }

  const HINSTANCE inst = ::GetModuleHandle(nullptr);
  const auto big = ::LoadImage(
      inst, MAKEINTRESOURCE(IDI_APP_ICON), IMAGE_ICON,
      ::GetSystemMetrics(SM_CXICON), ::GetSystemMetrics(SM_CYICON),
      LR_DEFAULTCOLOR | LR_SHARED);
  const auto small_icon = ::LoadImage(
      inst, MAKEINTRESOURCE(IDI_APP_ICON), IMAGE_ICON,
      ::GetSystemMetrics(SM_CXSMICON), ::GetSystemMetrics(SM_CYSMICON),
      LR_DEFAULTCOLOR | LR_SHARED);
  if (big != nullptr) {
    ::SendMessage(hwnd, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(big));
  }
  if (small_icon != nullptr) {
    ::SendMessage(hwnd, WM_SETICON, ICON_SMALL,
                  reinterpret_cast<LPARAM>(small_icon));
  }

  ::SHChangeNotify(SHCNE_UPDATEITEM, SHCNF_PATHW | SHCNF_FLUSHNOWAIT, exe_path,
                   nullptr);
}

bool EnsureTaskbar() {
  if (g_taskbar != nullptr) return true;
  HRESULT hr = ::CoCreateInstance(CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&g_taskbar));
  if (FAILED(hr) || g_taskbar == nullptr) {
    g_taskbar = nullptr;
    return false;
  }
  hr = g_taskbar->HrInit();
  if (FAILED(hr)) {
    g_taskbar->Release();
    g_taskbar = nullptr;
    return false;
  }
  return true;
}

void SetTaskbarProgress(HWND hwnd, double progress, bool paused) {
  if (hwnd == nullptr || !EnsureTaskbar()) return;
  if (progress < 0.0) {
    g_taskbar->SetProgressState(hwnd, TBPF_NOPROGRESS);
    return;
  }
  const ULONGLONG total = 1000;
  double clamped = progress;
  if (clamped > 1.0) clamped = 1.0;
  const ULONGLONG completed = static_cast<ULONGLONG>(clamped * total);
  g_taskbar->SetProgressState(hwnd, paused ? TBPF_PAUSED : TBPF_NORMAL);
  g_taskbar->SetProgressValue(hwnd, completed, total);
}

// Link arguments of the items the user removed from the jump list.
std::vector<std::wstring> RemovedArguments(IObjectArray* removed) {
  std::vector<std::wstring> out;
  if (removed == nullptr) return out;
  UINT count = 0;
  if (FAILED(removed->GetCount(&count))) return out;
  std::vector<wchar_t> buffer(kMaxArgumentChars);
  for (UINT i = 0; i < count; ++i) {
    IShellLinkW* link = nullptr;
    if (FAILED(removed->GetAt(i, IID_PPV_ARGS(&link))) || link == nullptr) {
      continue;
    }
    buffer[0] = L'\0';
    if (SUCCEEDED(link->GetArguments(buffer.data(),
                                     static_cast<int>(buffer.size())))) {
      out.emplace_back(buffer.data());
    }
    link->Release();
  }
  return out;
}

bool IsRemovedArgument(const std::vector<std::wstring>& removed_args,
                       const std::wstring& arguments) {
  for (const auto& removed : removed_args) {
    if (::CompareStringOrdinal(removed.c_str(), -1, arguments.c_str(), -1,
                               TRUE) == CSTR_EQUAL) {
      return true;
    }
  }
  return false;
}

// Windows takes the visible name of an entry from its title property only.
void SetLinkTitle(IShellLinkW* link, const std::wstring& title) {
  IPropertyStore* store = nullptr;
  if (FAILED(link->QueryInterface(IID_PPV_ARGS(&store)))) return;
  PROPVARIANT value;
  if (SUCCEEDED(::InitPropVariantFromString(title.c_str(), &value))) {
    if (SUCCEEDED(store->SetValue(PKEY_Title, value))) store->Commit();
    ::PropVariantClear(&value);
  }
  store->Release();
}

bool UpdateJumpList(const std::vector<std::string>& paths) {
  ICustomDestinationList* list = nullptr;
  HRESULT hr = ::CoCreateInstance(CLSID_DestinationList, nullptr,
                                  CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&list));
  if (FAILED(hr) || list == nullptr) return false;

  list->SetAppID(kAppUserModelId);

  UINT max_slots = 0;
  IObjectArray* removed = nullptr;
  hr = list->BeginList(&max_slots, IID_PPV_ARGS(&removed));
  const std::vector<std::wstring> removed_args = RemovedArguments(removed);
  if (removed != nullptr) removed->Release();
  if (FAILED(hr)) {
    list->Release();
    return false;
  }

  IObjectCollection* collection = nullptr;
  hr = ::CoCreateInstance(CLSID_EnumerableObjectCollection, nullptr,
                          CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&collection));
  if (FAILED(hr) || collection == nullptr) {
    list->AbortList();
    list->Release();
    return false;
  }

  wchar_t exe_path[MAX_PATH] = {};
  ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);

  size_t added = 0;
  const size_t limit =
      paths.size() < 12 ? paths.size() : static_cast<size_t>(12);
  for (size_t i = 0; i < limit; ++i) {
    const std::wstring wide = Utf8ToWide(paths[i]);
    if (wide.empty()) continue;
    const std::wstring arguments = QuoteArgument(wide);
    if (IsRemovedArgument(removed_args, arguments)) continue;

    IShellLinkW* link = nullptr;
    hr = ::CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                            IID_PPV_ARGS(&link));
    if (FAILED(hr) || link == nullptr) continue;

    link->SetPath(exe_path);
    link->SetArguments(arguments.c_str());
    const std::wstring title = Basename(wide);
    if (!title.empty()) {
      link->SetDescription(title.c_str());
      SetLinkTitle(link, title);
    }

    if (SUCCEEDED(collection->AddObject(link))) ++added;
    link->Release();
  }

  if (added == 0) {
    // Windows refuses an empty category and would keep the old list.
    collection->Release();
    list->AbortList();
    hr = list->DeleteList(kAppUserModelId);
    list->Release();
    return SUCCEEDED(hr);
  }

  IObjectArray* items = nullptr;
  hr = collection->QueryInterface(IID_PPV_ARGS(&items));
  collection->Release();
  if (FAILED(hr) || items == nullptr) {
    list->AbortList();
    list->Release();
    return false;
  }

  hr = list->AppendCategory(L"Recent", items);
  items->Release();
  if (FAILED(hr)) {
    list->AbortList();
    list->Release();
    return false;
  }
  hr = list->CommitList();
  list->Release();
  return SUCCEEDED(hr);
}

std::vector<std::string> ReadStringList(const flutter::EncodableValue* args) {
  std::vector<std::string> out;
  if (args == nullptr) return out;
  const auto* list = std::get_if<flutter::EncodableList>(args);
  if (list == nullptr) return out;
  for (const auto& entry : *list) {
    const auto* s = std::get_if<std::string>(&entry);
    if (s != nullptr && !s->empty()) out.push_back(*s);
  }
  return out;
}

}  // namespace

void RegisterPrimaryWindow(FlutterWindow* window) {
  HWND hwnd = nullptr;
  {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_primary_window = window;
    if (window != nullptr) {
      hwnd = window->GetHandle();
    }
  }
  if (hwnd != nullptr) {
    ApplyWindowAppIdentity(hwnd);
  }
}

void ActivatePrimaryWindow() {
  HWND hwnd = nullptr;
  {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_primary_window != nullptr) {
      hwnd = g_primary_window->GetHandle();
    }
  }
  if (hwnd == nullptr) return;
  DWORD pid = 0;
  ::GetWindowThreadProcessId(hwnd, &pid);
  if (pid != 0) {
    ::AllowSetForegroundWindow(pid);
  }
  if (::IsIconic(hwnd)) {
    ::ShowWindow(hwnd, SW_RESTORE);
  } else {
    ::ShowWindow(hwnd, SW_SHOW);
  }
  ::BringWindowToTop(hwnd);
  ::SetForegroundWindow(hwnd);
}

void NotifyWindowDestroyed(FlutterWindow* window) {
  bool should_quit = false;
  {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (window == g_primary_window) {
      should_quit = true;
      if (g_taskbar != nullptr && window != nullptr) {
        g_taskbar->SetProgressState(window->GetHandle(), TBPF_NOPROGRESS);
      }
    }
  }
  if (should_quit) {
    PostQuitMessage(0);
  }
}

void RegisterWindowMethodsChannel(flutter::BinaryMessenger* messenger,
                                  FlutterWindow* window) {
  if (messenger == nullptr || window == nullptr) return;

  auto channel = std::make_unique<MethodChannel>(
      messenger, kWindowMethodChannel,
      &flutter::StandardMethodCodec::GetInstance());

  channel->SetMethodCallHandler(
      [window](const MethodCall& call,
               std::unique_ptr<MethodResult> result) {
        const std::string& method = call.method_name();
        if (method == "clearLayeredStyle") {
          ClearLayeredWindowStyle(window->GetHandle());
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "beginExit") {
          StopInstanceHandoff();
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "updateJumpList") {
          const auto paths = ReadStringList(call.arguments());
          result->Success(flutter::EncodableValue(UpdateJumpList(paths)));
          return;
        }
        if (method == "setTaskbarProgress") {
          double progress = -1.0;
          bool paused = false;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            const auto progressIt =
                map->find(flutter::EncodableValue("progress"));
            if (progressIt != map->end()) {
              if (const auto* value = std::get_if<double>(&progressIt->second)) {
                progress = *value;
              } else if (const auto* intValue =
                             std::get_if<int32_t>(&progressIt->second)) {
                progress = static_cast<double>(*intValue);
              }
            }
            const auto pausedIt = map->find(flutter::EncodableValue("paused"));
            if (pausedIt != map->end()) {
              if (const auto* value = std::get_if<bool>(&pausedIt->second)) {
                paused = *value;
              }
            }
          }
          SetTaskbarProgress(window->GetHandle(), progress, paused);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "setIdleInhibit") {
          bool inhibit = false;
          if (const auto* value = std::get_if<bool>(call.arguments())) {
            inhibit = *value;
          }
          SetIdleInhibit(inhibit);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        result->NotImplemented();
      });

  std::lock_guard<std::mutex> lock(g_channel_mutex);
  g_channels[messenger] = std::move(channel);
}

}  // namespace dacx
