// dacx-update-helper.exe: post-exit Windows MSI installer watchdog.
//
// Spawned outside Dacx's Job Object (via WMI from Dart) so it survives
// Process Lifetime Management when the app calls exit(0) after starting an update.
//
// Usage:
//   dacx-update-helper.exe --pid <dacxPid> --msi <path> --sha256 <64hex>
//                          [--thumbprint <hex>] [--publisher <name>]
//                          [--exe <dacx.exe>] [--relaunch 0|1]
//
// After a successful msiexec, relaunches Dacx (default) like the macOS updater.
//
// Exit codes (aligned with the former PowerShell watchdog):
//   0    success
//   2    wait/OpenProcess error
//   5    timeout waiting for Dacx
//  10    Authenticode status not Valid
//  11    Authenticode thumbprint mismatch
//  12    SHA-256 mismatch
//  13    bad/missing arguments
//  99    fatal / unexpected
// 1223   msiexec / UAC launch failed

#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
// NOMINMAX comes from target_compile_definitions in CMakeLists.txt (same as runner).

#include <windows.h>
#include <bcrypt.h>
#include <knownfolders.h>
#include <objbase.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wincrypt.h>
#include <wintrust.h>
#include <softpub.h>

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#pragma comment(lib, "bcrypt.lib")
#pragma comment(lib, "crypt32.lib")
#pragma comment(lib, "wintrust.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "user32.lib")

namespace {

constexpr DWORD kWaitTimeoutMs = 600000;  // 10 minutes

std::wstring ToHexLower(const BYTE* data, size_t len) {
  static const wchar_t* kHex = L"0123456789abcdef";
  std::wstring out;
  out.resize(len * 2);
  for (size_t i = 0; i < len; ++i) {
    out[i * 2] = kHex[(data[i] >> 4) & 0xF];
    out[i * 2 + 1] = kHex[data[i] & 0xF];
  }
  return out;
}

std::string NarrowUtf8(const std::wstring& s) {
  if (s.empty()) return {};
  const int n = WideCharToMultiByte(CP_UTF8, 0, s.data(),
                                    static_cast<int>(s.size()), nullptr, 0,
                                    nullptr, nullptr);
  if (n <= 0) return {};
  std::string out(static_cast<size_t>(n), '\0');
  WideCharToMultiByte(CP_UTF8, 0, s.data(), static_cast<int>(s.size()),
                      out.data(), n, nullptr, nullptr);
  return out;
}

std::wstring LocalAppData() {
  wchar_t buf[MAX_PATH];
  const DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", buf, MAX_PATH);
  if (n == 0 || n >= MAX_PATH) return {};
  return std::wstring(buf, n);
}

void LogLine(const std::wstring& msg) {
  const std::wstring base = LocalAppData();
  if (base.empty()) return;
  const std::wstring dir = base + L"\\Dacx\\updates";
  CreateDirectoryW((base + L"\\Dacx").c_str(), nullptr);
  CreateDirectoryW(dir.c_str(), nullptr);
  const std::wstring file = dir + L"\\helper.log";

  SYSTEMTIME st{};
  GetSystemTime(&st);
  wchar_t ts[64];
  swprintf_s(ts, L"%04u-%02u-%02uT%02u:%02u:%02uZ", st.wYear, st.wMonth,
             st.wDay, st.wHour, st.wMinute, st.wSecond);

  const std::wstring line = std::wstring(ts) + L" " + msg + L"\r\n";
  HANDLE h =
      CreateFileW(file.c_str(), FILE_APPEND_DATA, FILE_SHARE_READ, nullptr,
                  OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h == INVALID_HANDLE_VALUE) return;
  DWORD written = 0;
  const std::string utf8 = NarrowUtf8(line);
  WriteFile(h, utf8.data(), static_cast<DWORD>(utf8.size()), &written, nullptr);
  CloseHandle(h);
}

std::wstring NormalizeThumbprint(std::wstring value) {
  std::wstring out;
  out.reserve(value.size());
  for (wchar_t c : value) {
    if ((c >= L'0' && c <= L'9') || (c >= L'a' && c <= L'f') ||
        (c >= L'A' && c <= L'F')) {
      if (c >= L'a' && c <= L'f') c = static_cast<wchar_t>(c - L'a' + L'A');
      out.push_back(c);
    }
  }
  return out;
}

// Opens the MSI for reading and denies write and delete sharing, so the file
// cannot be swapped between verification and msiexec while the handle stays
// open. Read sharing stays on for WinVerifyTrust and msiexec.
HANDLE OpenLockedForRead(const std::wstring& path) {
  return CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                     OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
}

bool Sha256Handle(HANDLE file, std::wstring* out_hex) {
  BCRYPT_ALG_HANDLE alg = nullptr;
  BCRYPT_HASH_HANDLE hash = nullptr;
  NTSTATUS st =
      BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0);
  if (st < 0) return false;

  DWORD hash_len = 0;
  DWORD cb = 0;
  st = BCryptGetProperty(alg, BCRYPT_HASH_LENGTH,
                         reinterpret_cast<PUCHAR>(&hash_len), sizeof(hash_len),
                         &cb, 0);
  if (st < 0 || hash_len == 0) {
    BCryptCloseAlgorithmProvider(alg, 0);
    return false;
  }

  st = BCryptCreateHash(alg, &hash, nullptr, 0, nullptr, 0, 0);
  if (st < 0) {
    BCryptCloseAlgorithmProvider(alg, 0);
    return false;
  }

  LARGE_INTEGER start{};
  if (!SetFilePointerEx(file, start, nullptr, FILE_BEGIN)) {
    BCryptDestroyHash(hash);
    BCryptCloseAlgorithmProvider(alg, 0);
    return false;
  }

  std::vector<BYTE> buf(1 << 16);
  for (;;) {
    DWORD read = 0;
    if (!ReadFile(file, buf.data(), static_cast<DWORD>(buf.size()), &read,
                  nullptr)) {
      BCryptDestroyHash(hash);
      BCryptCloseAlgorithmProvider(alg, 0);
      return false;
    }
    if (read == 0) break;
    st = BCryptHashData(hash, buf.data(), read, 0);
    if (st < 0) {
      BCryptDestroyHash(hash);
      BCryptCloseAlgorithmProvider(alg, 0);
      return false;
    }
  }

  std::vector<BYTE> digest(hash_len);
  st = BCryptFinishHash(hash, digest.data(), hash_len, 0);
  BCryptDestroyHash(hash);
  BCryptCloseAlgorithmProvider(alg, 0);
  if (st < 0) return false;

  *out_hex = ToHexLower(digest.data(), digest.size());
  return true;
}

LONG RunWinVerifyTrust(const std::wstring& path, bool check_revocation) {
  WINTRUST_FILE_INFO file_info{};
  file_info.cbStruct = sizeof(file_info);
  file_info.pcwszFilePath = path.c_str();

  GUID action = WINTRUST_ACTION_GENERIC_VERIFY_V2;
  WINTRUST_DATA data{};
  data.cbStruct = sizeof(data);
  data.dwUIChoice = WTD_UI_NONE;
  data.fdwRevocationChecks =
      check_revocation ? WTD_REVOKE_WHOLECHAIN : WTD_REVOKE_NONE;
  data.dwUnionChoice = WTD_CHOICE_FILE;
  data.pFile = &file_info;
  data.dwStateAction = WTD_STATEACTION_VERIFY;
  data.dwProvFlags =
      check_revocation
          ? (WTD_SAFER_FLAG | WTD_REVOCATION_CHECK_CHAIN_EXCLUDE_ROOT)
          : (WTD_SAFER_FLAG | WTD_REVOCATION_CHECK_NONE);

  const LONG status = WinVerifyTrust(nullptr, &action, &data);
  data.dwStateAction = WTD_STATEACTION_CLOSE;
  WinVerifyTrust(nullptr, &action, &data);
  return status;
}

bool IsRevocationUnavailable(LONG status) {
  return status == static_cast<LONG>(CRYPT_E_REVOCATION_OFFLINE) ||
         status == static_cast<LONG>(CRYPT_E_NO_REVOCATION_CHECK) ||
         status == static_cast<LONG>(CERT_E_REVOCATION_FAILURE);
}

bool VerifyAuthenticode(const std::wstring& path,
                        const std::wstring& expected_thumbprint,
                        const std::wstring& expected_publisher,
                        int* exit_code) {
  LONG status = RunWinVerifyTrust(path, true);
  if (IsRevocationUnavailable(status)) {
    LogLine(L"revocation server unreachable; verifying without revocation");
    status = RunWinVerifyTrust(path, false);
  }

  if (status != ERROR_SUCCESS) {
    LogLine(L"authenticode status not Valid");
    *exit_code = 10;
    return false;
  }

  HCERTSTORE store = nullptr;
  HCRYPTMSG msg = nullptr;
  if (!CryptQueryObject(CERT_QUERY_OBJECT_FILE, path.c_str(),
                        CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED_EMBED,
                        CERT_QUERY_FORMAT_FLAG_BINARY, 0, nullptr, nullptr,
                        nullptr, &store, &msg, nullptr)) {
    LogLine(L"CryptQueryObject failed");
    *exit_code = 10;
    return false;
  }

  DWORD signer_info_size = 0;
  CryptMsgGetParam(msg, CMSG_SIGNER_INFO_PARAM, 0, nullptr, &signer_info_size);
  std::vector<BYTE> signer_info_buf(signer_info_size);
  auto* signer_info =
      reinterpret_cast<CMSG_SIGNER_INFO*>(signer_info_buf.data());
  if (!CryptMsgGetParam(msg, CMSG_SIGNER_INFO_PARAM, 0, signer_info,
                        &signer_info_size)) {
    CryptMsgClose(msg);
    CertCloseStore(store, 0);
    LogLine(L"CryptMsgGetParam failed");
    *exit_code = 10;
    return false;
  }

  CERT_INFO cert_info{};
  cert_info.Issuer = signer_info->Issuer;
  cert_info.SerialNumber = signer_info->SerialNumber;
  PCCERT_CONTEXT cert =
      CertFindCertificateInStore(store, X509_ASN_ENCODING, 0,
                                 CERT_FIND_SUBJECT_CERT, &cert_info, nullptr);
  if (cert == nullptr) {
    CryptMsgClose(msg);
    CertCloseStore(store, 0);
    LogLine(L"signer certificate not found");
    *exit_code = 10;
    return false;
  }

  bool identity_matches = true;
  bool checked_identity = false;
  if (!expected_publisher.empty()) {
    checked_identity = true;
    const DWORD name_len = CertGetNameStringW(
        cert, CERT_NAME_SIMPLE_DISPLAY_TYPE, 0, nullptr, nullptr, 0);
    std::vector<wchar_t> name(name_len);
    if (name_len <= 1 ||
        CertGetNameStringW(cert, CERT_NAME_SIMPLE_DISPLAY_TYPE, 0, nullptr,
                           name.data(), name_len) == 0) {
      LogLine(L"publisher read failed");
      identity_matches = false;
    } else {
      const std::wstring actual_publisher(name.data());
      identity_matches =
          _wcsicmp(actual_publisher.c_str(), expected_publisher.c_str()) == 0;
      if (!identity_matches) {
        LogLine(L"authenticode publisher mismatch expected=" +
                expected_publisher + L" actual=" + actual_publisher);
      }
    }
  }
  if (identity_matches && !expected_thumbprint.empty()) {
    checked_identity = true;
    DWORD hash_len = 0;
    CertGetCertificateContextProperty(cert, CERT_SHA1_HASH_PROP_ID, nullptr,
                                      &hash_len);
    std::vector<BYTE> hash(hash_len);
    if (hash_len == 0 ||
        !CertGetCertificateContextProperty(cert, CERT_SHA1_HASH_PROP_ID,
                                           hash.data(), &hash_len)) {
      LogLine(L"thumbprint read failed");
      identity_matches = false;
    } else {
      const std::wstring actual =
          NormalizeThumbprint(ToHexLower(hash.data(), hash.size()));
      identity_matches =
          _wcsicmp(actual.c_str(), expected_thumbprint.c_str()) == 0;
      if (!identity_matches) {
        LogLine(L"authenticode thumbprint mismatch expected=" +
                expected_thumbprint + L" actual=" + actual);
      }
    }
  }
  if (!checked_identity) identity_matches = false;
  CertFreeCertificateContext(cert);
  CryptMsgClose(msg);
  CertCloseStore(store, 0);
  if (!identity_matches) {
    *exit_code = 11;
    return false;
  }
  return true;
}

int WaitForPid(DWORD pid) {
  HANDLE proc =
      OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (proc == nullptr) {
    const DWORD err = GetLastError();
    if (err == ERROR_INVALID_PARAMETER || err == ERROR_INVALID_HANDLE) {
      LogLine(L"pid already gone");
      return 0;
    }
    LogLine(L"OpenProcess failed");
    return 2;
  }
  const DWORD wait = WaitForSingleObject(proc, kWaitTimeoutMs);
  CloseHandle(proc);
  if (wait == WAIT_TIMEOUT) {
    LogLine(L"timeout waiting for pid");
    return 5;
  }
  if (wait != WAIT_OBJECT_0) {
    LogLine(L"WaitForSingleObject failed");
    return 2;
  }
  return 0;
}

int LaunchMsiexec(const std::wstring& msi_path) {
  wchar_t system_root[MAX_PATH];
  const DWORD n = GetEnvironmentVariableW(L"SystemRoot", system_root, MAX_PATH);
  std::wstring msiexec = (n > 0 && n < MAX_PATH)
                             ? (std::wstring(system_root) + L"\\System32\\msiexec.exe")
                             : L"C:\\Windows\\System32\\msiexec.exe";

  std::wstring params = L"/i \"" + msi_path + L"\" /passive /norestart";
  SHELLEXECUTEINFOW sei{};
  sei.cbSize = sizeof(sei);
  sei.fMask = SEE_MASK_NOCLOSEPROCESS;
  sei.lpVerb = L"runas";
  sei.lpFile = msiexec.c_str();
  sei.lpParameters = params.c_str();
  sei.nShow = SW_SHOW;

  if (!ShellExecuteExW(&sei)) {
    LogLine(L"msiexec launch failed");
    return 1223;
  }
  if (sei.hProcess == nullptr) {
    LogLine(L"msiexec process was null");
    return 1;
  }
  WaitForSingleObject(sei.hProcess, INFINITE);
  DWORD code = 1;
  GetExitCodeProcess(sei.hProcess, &code);
  CloseHandle(sei.hProcess);
  LogLine(L"msiexec exited code=" + std::to_wstring(code));
  return static_cast<int>(code);
}

bool MsiexecSucceeded(int code) {
  // 0 = success; 3010 = success, reboot required (we still relaunch the app).
  return code == 0 || code == 3010;
}

std::wstring DefaultExeBesideHelper() {
  wchar_t module[MAX_PATH];
  const DWORD n = GetModuleFileNameW(nullptr, module, MAX_PATH);
  if (n == 0 || n >= MAX_PATH) return {};
  std::wstring path(module, n);
  const size_t slash = path.find_last_of(L"\\/");
  if (slash == std::wstring::npos) return {};
  return path.substr(0, slash + 1) + L"dacx.exe";
}

std::wstring CanonicalPath(const std::wstring& path) {
  wchar_t full[MAX_PATH];
  const DWORD n = GetFullPathNameW(path.c_str(), MAX_PATH, full, nullptr);
  if (n == 0 || n >= MAX_PATH) return path;
  wchar_t lng[MAX_PATH];
  const DWORD m = GetLongPathNameW(full, lng, MAX_PATH);
  if (m == 0 || m >= MAX_PATH) return std::wstring(full);
  return std::wstring(lng);
}

bool SamePath(const std::wstring& a, const std::wstring& b) {
  return _wcsicmp(CanonicalPath(a).c_str(), CanonicalPath(b).c_str()) == 0;
}

void NotifyShellExeChanged(const std::wstring& exe_path) {
  if (exe_path.empty()) return;
  SHChangeNotify(SHCNE_UPDATEITEM, SHCNF_PATHW | SHCNF_FLUSHNOWAIT,
                 exe_path.c_str(), nullptr);
}

void RefreshLinksInDir(const std::wstring& dir, const std::wstring& exe_path) {
  const std::wstring glob = dir + L"\\*.lnk";
  WIN32_FIND_DATAW fd{};
  HANDLE find = FindFirstFileW(glob.c_str(), &fd);
  if (find == INVALID_HANDLE_VALUE) return;

  do {
    if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) continue;
    const std::wstring lnk = dir + L"\\" + fd.cFileName;

    IShellLinkW* link = nullptr;
    HRESULT hr = CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&link));
    if (FAILED(hr) || link == nullptr) continue;

    IPersistFile* persist = nullptr;
    hr = link->QueryInterface(IID_PPV_ARGS(&persist));
    if (FAILED(hr) || persist == nullptr) {
      link->Release();
      continue;
    }
    hr = persist->Load(lnk.c_str(), STGM_READWRITE);
    if (FAILED(hr)) {
      persist->Release();
      link->Release();
      continue;
    }

    wchar_t target[MAX_PATH] = {};
    hr = link->GetPath(target, MAX_PATH, nullptr, SLGP_RAWPATH);
    if (FAILED(hr) || target[0] == L'\0' || !SamePath(target, exe_path)) {
      persist->Release();
      link->Release();
      continue;
    }

    link->SetIconLocation(exe_path.c_str(), -101);
    hr = persist->Save(nullptr, TRUE);
    persist->Release();
    link->Release();
    if (SUCCEEDED(hr)) {
      SHChangeNotify(SHCNE_UPDATEITEM, SHCNF_PATHW | SHCNF_FLUSHNOWAIT,
                     lnk.c_str(), nullptr);
      LogLine(L"refreshed pin icon " + lnk);
    }
  } while (FindNextFileW(find, &fd));
  FindClose(find);
}

void RefreshChildShortcutDirs(const std::wstring& dir,
                              const std::wstring& exe_path) {
  WIN32_FIND_DATAW fd{};
  HANDLE find = FindFirstFileW((dir + L"\\*").c_str(), &fd);
  if (find == INVALID_HANDLE_VALUE) return;
  do {
    if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0) continue;
    if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) {
      continue;
    }
    RefreshLinksInDir(dir + L"\\" + fd.cFileName, exe_path);
  } while (FindNextFileW(find, &fd));
  FindClose(find);
}

void RefreshPinnedShortcuts(const std::wstring& exe_path) {
  if (exe_path.empty()) return;
  PWSTR appdata = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr,
                                  &appdata)) ||
      appdata == nullptr) {
    return;
  }
  const std::wstring root = std::wstring(appdata) +
                            L"\\Microsoft\\Internet Explorer\\Quick Launch\\"
                            L"User Pinned";
  CoTaskMemFree(appdata);
  RefreshLinksInDir(root + L"\\TaskBar", exe_path);
  const std::wstring implicit = root + L"\\ImplicitAppShortcuts";
  RefreshLinksInDir(implicit, exe_path);
  RefreshChildShortcutDirs(implicit, exe_path);
}

void RelaunchDacx(const std::wstring& exe_path) {
  if (exe_path.empty()) {
    LogLine(L"relaunch skipped: empty exe path");
    return;
  }
  if (GetFileAttributesW(exe_path.c_str()) == INVALID_FILE_ATTRIBUTES) {
    LogLine(L"relaunch target missing: " + exe_path);
    return;
  }

  SHELLEXECUTEINFOW sei{};
  sei.cbSize = sizeof(sei);
  sei.fMask = SEE_MASK_FLAG_NO_UI;
  sei.lpVerb = L"open";
  sei.lpFile = exe_path.c_str();
  sei.nShow = SW_SHOWNORMAL;

  if (!ShellExecuteExW(&sei)) {
    LogLine(L"relaunch failed err=" + std::to_wstring(GetLastError()) +
            L" path=" + exe_path);
    return;
  }
  LogLine(L"relaunched " + exe_path);
}

struct Args {
  DWORD pid = 0;
  std::wstring msi;
  std::wstring sha256;
  std::wstring thumbprint;
  std::wstring publisher;
  std::wstring exe;
  bool relaunch = true;
};

bool ParseArgs(int argc, wchar_t** argv, Args* out) {
  for (int i = 1; i < argc; ++i) {
    const std::wstring key = argv[i];
    if (i + 1 >= argc) return false;
    const std::wstring value = argv[++i];
    if (key == L"--pid") {
      out->pid = static_cast<DWORD>(_wtoi(value.c_str()));
    } else if (key == L"--msi") {
      out->msi = value;
    } else if (key == L"--sha256") {
      out->sha256 = value;
      for (auto& c : out->sha256) {
        if (c >= L'A' && c <= L'F') c = static_cast<wchar_t>(c - L'A' + L'a');
      }
    } else if (key == L"--thumbprint") {
      out->thumbprint = NormalizeThumbprint(value);
    } else if (key == L"--publisher") {
      out->publisher = value;
    } else if (key == L"--exe") {
      out->exe = value;
    } else if (key == L"--relaunch") {
      out->relaunch = value != L"0" && value != L"false" && value != L"False";
    } else {
      return false;
    }
  }
  if (out->pid == 0 || out->msi.empty() || out->sha256.size() != 64) {
    return false;
  }
  for (wchar_t c : out->sha256) {
    if (!((c >= L'0' && c <= L'9') || (c >= L'a' && c <= L'f'))) return false;
  }
  return true;
}

// Hashes, verifies, and installs through one locked handle; see
// OpenLockedForRead. Returns the msiexec exit code or a helper exit code.
int VerifyAndInstall(const Args& args) {
  LogLine(L"dacx exited, verifying sha256");
  HANDLE msi = OpenLockedForRead(args.msi);
  if (msi == INVALID_HANDLE_VALUE) {
    LogLine(L"msi open failed err=" + std::to_wstring(GetLastError()));
    return 12;
  }
  int rc = 0;
  std::wstring actual;
  if (!Sha256Handle(msi, &actual)) {
    LogLine(L"sha256 compute failed");
    rc = 12;
  } else if (_wcsicmp(actual.c_str(), args.sha256.c_str()) != 0) {
    LogLine(L"sha256 mismatch expected=" + args.sha256 + L" actual=" + actual);
    rc = 12;
  } else if ((!args.thumbprint.empty() || !args.publisher.empty()) &&
             !VerifyAuthenticode(args.msi, args.thumbprint, args.publisher,
                                 &rc)) {
    // rc set by VerifyAuthenticode.
  } else {
    LogLine(L"launching msiexec");
    rc = LaunchMsiexec(args.msi);
  }
  CloseHandle(msi);
  return rc;
}

int Run(int argc, wchar_t** argv) {
  Args args;
  if (!ParseArgs(argc, argv, &args)) {
    LogLine(L"bad arguments");
    return 13;
  }

  LogLine(L"started pid=" + std::to_wstring(args.pid) + L" msi=" + args.msi +
          L" publisher=" + args.publisher + L" thumb=" + args.thumbprint +
          L" sha=" + args.sha256 +
          L" relaunch=" + (args.relaunch ? L"1" : L"0"));

  const int wait_rc = WaitForPid(args.pid);
  if (wait_rc != 0) return wait_rc;

  std::wstring exe = args.exe;
  if (exe.empty()) exe = DefaultExeBesideHelper();
  const int rc = VerifyAndInstall(args);
  if (MsiexecSucceeded(rc)) {
    NotifyShellExeChanged(exe);
    RefreshPinnedShortcuts(exe);
  } else {
    // Dacx already quit for the update. Bring the installed version back so a
    // cancelled UAC prompt or failed install does not leave the user with no app.
    LogLine(L"update not installed rc=" + std::to_wstring(rc) +
            L"; relaunching current version");
    if (!args.exe.empty() &&
        GetFileAttributesW(exe.c_str()) == INVALID_FILE_ATTRIBUTES) {
      // The installer could not put the old version back either.
      LogLine(L"no installed version left: " + exe);
      MessageBoxW(nullptr,
                  L"The Dacx update failed, and Dacx is no longer installed.\n\n"
                  L"Download the installer from:\n"
                  L"https://github.com/BurntToasters/Dacx/releases/latest",
                  L"Dacx", MB_OK | MB_ICONERROR | MB_SETFOREGROUND);
      return rc;
    }
  }
  if (args.relaunch) {
    RelaunchDacx(exe);
  }
  return rc;
}

}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
  const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  int argc = 0;
  LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  if (argv == nullptr) {
    if (SUCCEEDED(com)) CoUninitialize();
    return 99;
  }
  int rc = 99;
  try {
    rc = Run(argc, argv);
  } catch (...) {
    LogLine(L"fatal unhandled exception");
    rc = 99;
  }
  LocalFree(argv);
  if (SUCCEEDED(com)) CoUninitialize();
  return rc;
}
