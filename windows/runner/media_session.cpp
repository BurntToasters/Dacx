#include "media_session.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>

#include <Windows.Media.h>
#include <SystemMediaTransportControlsInterop.h>
#include <wrl/client.h>
#include <shlwapi.h>
#include <shcore.h>
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#include "win32_window.h"

namespace dacx {

namespace {

using MethodChannel = flutter::MethodChannel<flutter::EncodableValue>;
using MethodCall = flutter::MethodCall<flutter::EncodableValue>;
using MethodResult = flutter::MethodResult<flutter::EncodableValue>;
using flutter::EncodableMap;
using flutter::EncodableValue;

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  int size = MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                                 static_cast<int>(utf8.size()), nullptr, 0);
  std::wstring out(size, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), static_cast<int>(utf8.size()),
                      &out[0], size);
  return out;
}

template <typename T>
T GetOr(const EncodableMap& m, const char* key, T fallback) {
  auto it = m.find(EncodableValue(key));
  if (it == m.end()) return fallback;
  if (auto p = std::get_if<T>(&it->second)) return *p;
  return fallback;
}

std::string GetString(const EncodableMap& m, const char* key) {
  auto it = m.find(EncodableValue(key));
  if (it == m.end()) return std::string();
  if (auto p = std::get_if<std::string>(&it->second)) return *p;
  return std::string();
}

constexpr uint64_t kMaxArtBytes = 32ull * 1024 * 1024;

bool StartsWithIgnoreCase(const std::string& s, const char* prefix) {
  for (size_t i = 0; prefix[i] != '\0'; ++i) {
    if (i >= s.size()) return false;
    char a = s[i];
    char b = prefix[i];
    if (a >= 'A' && a <= 'Z') a = static_cast<char>(a - 'A' + 'a');
    if (b >= 'A' && b <= 'Z') b = static_cast<char>(b - 'A' + 'a');
    if (a != b) return false;
  }
  return true;
}

int HexValue(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

bool PercentDecode(const std::string& in, std::string& out) {
  out.clear();
  out.reserve(in.size());
  for (size_t i = 0; i < in.size(); ++i) {
    if (in[i] != '%') {
      out.push_back(in[i]);
      continue;
    }
    if (i + 2 >= in.size()) return false;
    const int hi = HexValue(in[i + 1]);
    const int lo = HexValue(in[i + 2]);
    if (hi < 0 || lo < 0) return false;
    out.push_back(static_cast<char>((hi << 4) | lo));
    i += 2;
  }
  return true;
}

// Dart sends a percent-encoded file: URI, which may hold non-ASCII characters.
std::wstring FileUriToPath(const std::string& uri) {
  if (!StartsWithIgnoreCase(uri, "file:")) return std::wstring();
  std::string rest = uri.substr(5);
  if (rest.rfind("//", 0) == 0) {
    rest = rest.substr(2);
    if (StartsWithIgnoreCase(rest, "localhost/") ||
        StartsWithIgnoreCase(rest, "localhost\\")) {
      rest = rest.substr(9);
    }
  }
  std::string decoded;
  if (!PercentDecode(rest, decoded) || decoded.empty()) return std::wstring();
  if (decoded.size() >= 3 && decoded[0] == '/' &&
      ((decoded[1] >= 'A' && decoded[1] <= 'Z') ||
       (decoded[1] >= 'a' && decoded[1] <= 'z')) &&
      decoded[2] == ':') {
    decoded.erase(decoded.begin());
  }
  for (char& c : decoded) {
    if (c == '/') c = '\\';
  }
  const int size = MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, decoded.c_str(),
      static_cast<int>(decoded.size()), nullptr, 0);
  if (size <= 0) return std::wstring();
  std::wstring path(static_cast<size_t>(size), L'\0');
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, decoded.c_str(),
                          static_cast<int>(decoded.size()), &path[0],
                          size) != size) {
    return std::wstring();
  }
  return path;
}

bool ReadArtBytes(const std::wstring& path, std::vector<uint8_t>& bytes) {
  HANDLE file = CreateFileW(
      path.c_str(), GENERIC_READ,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return false;
  LARGE_INTEGER size{};
  bool ok = GetFileSizeEx(file, &size) && size.QuadPart > 0 &&
            static_cast<uint64_t>(size.QuadPart) <= kMaxArtBytes;
  if (ok) {
    bytes.resize(static_cast<size_t>(size.QuadPart));
    DWORD got = 0;
    ok = ReadFile(file, bytes.data(), static_cast<DWORD>(bytes.size()), &got,
                  nullptr) &&
         got == bytes.size();
  }
  CloseHandle(file);
  if (!ok) bytes.clear();
  return ok;
}

winrt::Windows::Storage::Streams::RandomAccessStreamReference
ThumbnailFromArtUri(const std::string& artUri) {
  const std::wstring path = FileUriToPath(artUri);
  if (path.empty()) return nullptr;
  std::vector<uint8_t> bytes;
  if (!ReadArtBytes(path, bytes)) return nullptr;
  IStream* raw =
      SHCreateMemStream(bytes.data(), static_cast<UINT>(bytes.size()));
  if (raw == nullptr) return nullptr;
  winrt::com_ptr<IStream> mem;
  mem.attach(raw);
  try {
    winrt::Windows::Storage::Streams::IRandomAccessStream stream{nullptr};
    const HRESULT hr = CreateRandomAccessStreamOverStream(
        mem.get(), BSOS_DEFAULT,
        winrt::guid_of<winrt::Windows::Storage::Streams::IRandomAccessStream>(),
        winrt::put_abi(stream));
    if (FAILED(hr) || !stream) return nullptr;
    return winrt::Windows::Storage::Streams::RandomAccessStreamReference::
        CreateFromStream(stream);
  } catch (...) {
    return nullptr;
  }
}

class MediaSession {
 public:
  static MediaSession& Get() {
    static MediaSession instance;
    return instance;
  }

  void SetWindow(HWND hwnd) {
    hwnd_ = hwnd;
    EnsureCommandWindow();
  }

  void Attach(std::unique_ptr<MethodChannel> channel) {
    std::lock_guard<std::mutex> lock(mutex_);
    auto* raw = channel.get();
    channels_.push_back(std::move(channel));
    active_channel_ = raw;
  }

  void Detach(MethodChannel* channel) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (active_channel_ == channel) {
      active_channel_ = nullptr;
    }
    channels_.erase(
        std::remove_if(channels_.begin(), channels_.end(),
                       [channel](const std::unique_ptr<MethodChannel>& c) {
                         return c.get() == channel;
                       }),
        channels_.end());
    if (active_channel_ == nullptr && !channels_.empty()) {
      active_channel_ = channels_.back().get();
    }
  }

  void HandleCall(MethodChannel* invoking_channel,
                  const MethodCall& call,
                  std::unique_ptr<MethodResult> result) {
    const auto& method = call.method_name();
    const auto* args =
        std::get_if<EncodableMap>(call.arguments());

    try {
      if (method == "setEnabled") {
        bool enabled = args ? GetOr<bool>(*args, "enabled", false) : false;
        if (enabled) {
          std::lock_guard<std::mutex> lock(mutex_);
          active_channel_ = invoking_channel;
        }
        SetEnabled(enabled);
        result->Success();
        return;
      }
      if (method == "update") {
        if (args) {
          // Latest writer wins.
          {
            std::lock_guard<std::mutex> lock(mutex_);
            active_channel_ = invoking_channel;
          }
          Update(*args);
        }
        result->Success();
        return;
      }
      if (method == "clear") {
        // Only the active source may clear.
        bool allow = false;
        {
          std::lock_guard<std::mutex> lock(mutex_);
          allow = (active_channel_ == nullptr ||
                   active_channel_ == invoking_channel);
        }
        if (allow) Clear();
        result->Success();
        return;
      }
      result->NotImplemented();
    } catch (const winrt::hresult_error& e) {
      result->Error("smtc_error", winrt::to_string(e.message()));
    } catch (const std::exception& e) {
      result->Error("smtc_error", e.what());
    } catch (...) {
      result->Error("smtc_error", "unknown");
    }
  }

 private:
  void EnsureInit() {
    if (smtc_) return;
    HWND hwnd = hwnd_;
    if (!hwnd) {
      hwnd = ::GetActiveWindow();
    }
    if (!hwnd) {
      ::OutputDebugStringW(L"[Dacx] SMTC init: no window handle yet.\n");
      return;
    }
    auto interop = winrt::get_activation_factory<
        winrt::Windows::Media::SystemMediaTransportControls,
        ISystemMediaTransportControlsInterop>();
    winrt::Windows::Media::SystemMediaTransportControls controls{nullptr};
    HRESULT hr = interop->GetForWindow(
        hwnd, winrt::guid_of<winrt::Windows::Media::SystemMediaTransportControls>(),
        winrt::put_abi(controls));
    if (FAILED(hr)) {
      wchar_t buf[128];
      swprintf_s(buf, L"[Dacx] SMTC GetForWindow failed: hr=0x%08lX\n",
                 static_cast<unsigned long>(hr));
      ::OutputDebugStringW(buf);
      return;
    }
    smtc_ = controls;
    using namespace winrt::Windows::Media;
    smtc_.IsEnabled(true);
    smtc_.IsPlayEnabled(true);
    smtc_.IsPauseEnabled(true);
    smtc_.IsNextEnabled(true);
    smtc_.IsPreviousEnabled(true);
    smtc_.IsStopEnabled(true);
    smtc_.PlaybackPositionChangeRequested(
        [this](auto&&, PlaybackPositionChangeRequestedEventArgs args) {
          int64_t ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                          args.RequestedPlaybackPosition()).count();
          DispatchPosition(static_cast<int>(ms));
        });
    updater_ = smtc_.DisplayUpdater();
    updater_.Type(MediaPlaybackType::Music);
    button_token_ = smtc_.ButtonPressed(
        [this](auto&&, SystemMediaTransportControlsButtonPressedEventArgs args) {
          DispatchButton(args.Button());
        });
  }

  void SetEnabled(bool enabled) {
    EnsureInit();
    if (!smtc_) return;
    smtc_.IsEnabled(enabled);
    enabled_ = enabled;
  }

  void Update(const EncodableMap& m) {
    EnsureInit();
    if (!smtc_ || !enabled_) return;
    using namespace winrt::Windows::Media;
    using namespace winrt::Windows::Storage::Streams;

    std::string title = GetString(m, "title");
    std::string artist = GetString(m, "artist");
    std::string album = GetString(m, "album");
    const bool replace = GetOr<bool>(m, "replace", false);
    bool changedDisplay = false;
    const std::string mediaType = GetString(m, "mediaType");
    MediaPlaybackType wanted = updater_.Type();
    if (mediaType == "video") {
      wanted = MediaPlaybackType::Video;
    } else if (mediaType == "music") {
      wanted = MediaPlaybackType::Music;
    } else if (wanted != MediaPlaybackType::Video &&
               wanted != MediaPlaybackType::Music) {
      wanted = MediaPlaybackType::Music;
    }
    if (updater_.Type() != wanted) {
      updater_.Type(wanted);
      changedDisplay = true;
    }
    const bool video = updater_.Type() == MediaPlaybackType::Video;
    if (replace) {
      if (video) {
        updater_.VideoProperties().Title(Utf8ToWide(title));
        updater_.VideoProperties().Subtitle(Utf8ToWide(artist));
      } else {
        updater_.MusicProperties().Title(Utf8ToWide(title));
        updater_.MusicProperties().Artist(Utf8ToWide(artist));
        updater_.MusicProperties().AlbumTitle(Utf8ToWide(album));
      }
      changedDisplay = true;
    } else {
      if (!title.empty()) {
        if (video) {
          updater_.VideoProperties().Title(Utf8ToWide(title));
        } else {
          updater_.MusicProperties().Title(Utf8ToWide(title));
        }
        changedDisplay = true;
      }
      if (!artist.empty()) {
        if (video) {
          updater_.VideoProperties().Subtitle(Utf8ToWide(artist));
        } else {
          updater_.MusicProperties().Artist(Utf8ToWide(artist));
        }
        changedDisplay = true;
      }
      if (!video && !album.empty()) {
        updater_.MusicProperties().AlbumTitle(Utf8ToWide(album));
        changedDisplay = true;
      }
    }
    auto artIt = m.find(EncodableValue("artUri"));
    if (replace && artIt == m.end()) {
      ClearThumbnail();
      changedDisplay = true;
    }
    if (artIt != m.end()) {
      std::string artUri;
      if (auto p = std::get_if<std::string>(&artIt->second)) artUri = *p;
      if (artUri.empty()) {
        ClearThumbnail();
        changedDisplay = true;
      } else if (!thumbnail_loaded_ || artUri != last_art_uri_) {
        auto thumbnail = ThumbnailFromArtUri(artUri);
        if (thumbnail) {
          updater_.Thumbnail(thumbnail);
          last_art_uri_ = artUri;
          thumbnail_loaded_ = true;
        } else {
          ClearThumbnail();
        }
        changedDisplay = true;
      }
    }
    if (changedDisplay) updater_.Update();

    auto pi = m.find(EncodableValue("playing"));
    if (pi != m.end()) {
      bool playing = false;
      if (auto p = std::get_if<bool>(&pi->second)) playing = *p;
      smtc_.PlaybackStatus(playing ? MediaPlaybackStatus::Playing
                                   : MediaPlaybackStatus::Paused);
    }

    auto durIt = m.find(EncodableValue("durationMs"));
    auto posIt = m.find(EncodableValue("positionMs"));
    int64_t durMs = -1;
    int64_t posMs = -1;
    if (durIt != m.end()) {
      if (auto pi32 = std::get_if<int>(&durIt->second)) durMs = *pi32;
      else if (auto pi64 = std::get_if<int64_t>(&durIt->second)) durMs = *pi64;
    }
    if (posIt != m.end()) {
      if (auto pi32 = std::get_if<int>(&posIt->second)) posMs = *pi32;
      else if (auto pi64 = std::get_if<int64_t>(&posIt->second)) posMs = *pi64;
    }
    if (durMs >= 0 || posMs >= 0) {
      if (durMs >= 0) last_duration_ms_ = durMs;
      if (posMs >= 0) last_position_ms_ = posMs;
      // SMTC rejects timeline updates where Position > MaxSeekTime; clamp.
      int64_t clampedPos = last_position_ms_;
      if (last_duration_ms_ > 0 && clampedPos > last_duration_ms_) {
        clampedPos = last_duration_ms_;
      }
      if (clampedPos < 0) clampedPos = 0;
      SystemMediaTransportControlsTimelineProperties tl;
      tl.StartTime(std::chrono::milliseconds{0});
      tl.MinSeekTime(std::chrono::milliseconds{0});
      tl.EndTime(std::chrono::milliseconds{last_duration_ms_});
      tl.MaxSeekTime(std::chrono::milliseconds{last_duration_ms_});
      tl.Position(std::chrono::milliseconds{clampedPos});
      smtc_.UpdateTimelineProperties(tl);
    }
  }

  void Clear() {
    if (!smtc_) return;
    using namespace winrt::Windows::Media;
    updater_.ClearAll();
    updater_.Update();
    smtc_.PlaybackStatus(MediaPlaybackStatus::Stopped);
    last_duration_ms_ = 0;
    last_position_ms_ = 0;
    last_art_uri_.clear();
    thumbnail_loaded_ = false;
  }

  void ClearThumbnail() {
    updater_.Thumbnail(nullptr);
    last_art_uri_.clear();
    thumbnail_loaded_ = false;
  }

  void QueueCommand(const EncodableMap& args) {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      pending_commands_.push_back(args);
    }
    EnsureCommandWindow();
    if (command_hwnd_) {
      PostMessageW(command_hwnd_, WM_DACX_SMTC_FLUSH, 0, 0);
    }
  }

  void FlushCommands() {
    std::vector<EncodableMap> drained;
    MethodChannel* target = nullptr;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      drained.swap(pending_commands_);
      target = active_channel_;
      if (target == nullptr && !channels_.empty()) {
        target = channels_.back().get();
      }
    }
    if (target == nullptr) return;
    for (const auto& args : drained) {
      target->InvokeMethod(
          "command",
          std::make_unique<EncodableValue>(EncodableValue(args)));
    }
  }

  void DispatchButton(
      winrt::Windows::Media::SystemMediaTransportControlsButton button) {
    using B = winrt::Windows::Media::SystemMediaTransportControlsButton;
    const char* action = nullptr;
    switch (button) {
      case B::Play: action = "play"; break;
      case B::Pause: action = "pause"; break;
      case B::Stop: action = "stop"; break;
      case B::Next: action = "next"; break;
      case B::Previous: action = "previous"; break;
      default: return;
    }
    EncodableMap args{{EncodableValue("action"), EncodableValue(action)}};
    QueueCommand(args);
  }

  void DispatchPosition(int positionMs) {
    EncodableMap args{
        {EncodableValue("action"), EncodableValue("seek")},
        {EncodableValue("positionMs"), EncodableValue(positionMs)},
    };
    QueueCommand(args);
  }

  static constexpr UINT WM_DACX_SMTC_FLUSH = WM_USER + 0x61;

  static LRESULT CALLBACK CommandWndProc(HWND hwnd, UINT msg, WPARAM wp,
                                         LPARAM lp) {
    if (msg == WM_DACX_SMTC_FLUSH) {
      MediaSession::Get().FlushCommands();
      return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
  }

  void EnsureCommandWindow() {
    if (command_hwnd_) return;
    static const wchar_t* kClassName = L"DacxSmtcDispatchWindow";
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = CommandWndProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = kClassName;
    RegisterClassExW(&wc);
    command_hwnd_ = CreateWindowExW(0, kClassName, L"", 0, 0, 0, 0, 0,
                                    HWND_MESSAGE, nullptr, wc.hInstance,
                                    nullptr);
  }

  std::mutex mutex_;
  std::vector<std::unique_ptr<MethodChannel>> channels_;
  MethodChannel* active_channel_{nullptr};  // non-owning, into channels_
  winrt::Windows::Media::SystemMediaTransportControls smtc_{nullptr};
  winrt::Windows::Media::SystemMediaTransportControlsDisplayUpdater updater_{
      nullptr};
  winrt::event_token button_token_{};
  std::atomic<bool> enabled_{false};
  int64_t last_duration_ms_{0};
  int64_t last_position_ms_{0};
  std::string last_art_uri_;
  bool thumbnail_loaded_{false};
  HWND hwnd_{nullptr};
  HWND command_hwnd_{nullptr};
  std::vector<EncodableMap> pending_commands_;
};

}  // namespace

namespace {
  std::mutex g_reg_mutex;
  std::unordered_map<flutter::BinaryMessenger*, MethodChannel*> g_registered;
}

void RegisterMediaSession(flutter::BinaryMessenger* messenger, HWND hwnd) {
  MediaSession::Get().SetWindow(hwnd);
  auto channel = std::make_unique<MethodChannel>(
      messenger, "run.rosie.dacx/media_session",
      &flutter::StandardMethodCodec::GetInstance());
  auto* raw_channel = channel.get();
  channel->SetMethodCallHandler(
      [raw_channel](const MethodCall& call,
                    std::unique_ptr<MethodResult> result) {
        MediaSession::Get().HandleCall(raw_channel, call, std::move(result));
      });
  {
    std::lock_guard<std::mutex> lock(g_reg_mutex);
    g_registered[messenger] = raw_channel;
  }
  MediaSession::Get().Attach(std::move(channel));
}

void UnregisterMediaSession(flutter::BinaryMessenger* messenger) {
  MethodChannel* raw = nullptr;
  {
    std::lock_guard<std::mutex> lock(g_reg_mutex);
    auto it = g_registered.find(messenger);
    if (it != g_registered.end()) {
      raw = it->second;
      g_registered.erase(it);
    }
  }
  if (raw) {
    MediaSession::Get().Detach(raw);
  }
}

}  // namespace dacx
