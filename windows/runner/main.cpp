#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <cstring>
#include <functional>
#include <string>
#include <vector>

#include "app_links/app_links_plugin_c_api.h"

#include "flutter_window.h"
#include "utils.h"

namespace {

// What app_links marks its messages with (APPLINK_MSG_ID).
constexpr ULONG_PTR kLinkMessage = WM_USER + 2;

// [path] as a file: link; empty when it isn't a file.
std::string FileLink(const wchar_t* argument) {
  std::wstring path(32768, L'\0');
  DWORD length = ::GetFullPathNameW(
      argument, static_cast<DWORD>(path.size()), path.data(), nullptr);
  path.resize(length < path.size() ? length : 0);
  if (path.empty()) return std::string();
  DWORD attributes = ::GetFileAttributesW(path.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES ||
      (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
    return std::string();
  }

  // file:///C:/... or, on a network share, file://server/...
  std::string link = path.rfind(L"\\\\", 0) == 0 ? "file:" : "file:///";
  const char* hex = "0123456789ABCDEF";
  for (char c : Utf8FromUtf16(path.c_str())) {
    if (c == '\\') {
      link += '/';
    } else if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
               (c >= '0' && c <= '9') || strchr("-._~/:", c) != nullptr) {
      link += c;
    } else {
      const auto byte = static_cast<unsigned char>(c);
      link += '%';
      link += hex[byte >> 4];
      link += hex[byte & 15];
    }
  }
  return link;
}

// The files Arion was started with, as file: links. app_links takes only
// links: a path such as C:\Music\song.mp3 isn't one.
std::vector<std::string> OpenedFileLinks() {
  std::vector<std::string> links;
  int argc = 0;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) return links;
  for (int i = 1; i < argc; i++) {
    std::string link = FileLink(argv[i]);
    if (!link.empty()) links.push_back(link);
  }
  ::LocalFree(argv);
  return links;
}

// Has an Arion that is running already open [link]; false when there is none
// or it doesn't answer.
bool SendToInstance(const std::string& link) {
  struct State {
    HWND found;
    wchar_t exe[MAX_PATH];
  };
  State state = {};
  ::GetModuleFileNameW(nullptr, state.exe, MAX_PATH);
  ::EnumWindows(
      [](HWND hwnd, LPARAM param) -> BOOL {
        auto* state = reinterpret_cast<State*>(param);
        wchar_t name[64] = {};
        ::GetClassNameW(hwnd, name, 64);
        if (::_wcsicmp(name, L"FLUTTER_RUNNER_WIN32_WINDOW") != 0) return TRUE;
        DWORD pid = 0;
        ::GetWindowThreadProcessId(hwnd, &pid);
        HANDLE process =
            ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
        if (!process) return TRUE;
        wchar_t exe[MAX_PATH] = {};
        DWORD length = MAX_PATH;
        ::QueryFullProcessImageNameW(process, 0, exe, &length);
        ::CloseHandle(process);
        if (::_wcsicmp(exe, state->exe) != 0) return TRUE;
        state->found = hwnd;
        return FALSE;
      },
      reinterpret_cast<LPARAM>(&state));
  if (!state.found) return false;

  COPYDATASTRUCT data = {};
  data.dwData = kLinkMessage;
  data.cbData = static_cast<DWORD>(link.size() + 1);
  data.lpData = const_cast<char*>(link.c_str());
  DWORD_PTR result = FALSE;
  return ::SendMessageTimeoutW(state.found, WM_COPYDATA, 0,
                               reinterpret_cast<LPARAM>(&data),
                               SMTO_ABORTIFHUNG, 5000, &result) != 0 &&
         result == TRUE;
}

// The same for every start of this copy of Arion.
std::wstring InstanceName() {
  wchar_t exe[MAX_PATH] = {};
  ::GetModuleFileNameW(nullptr, exe, MAX_PATH);
  ::CharLowerW(exe);
  return L"Local\\Arion." +
         std::to_wstring(std::hash<std::wstring>{}(exe));
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // A file or an arion: link opened while Arion is already running goes to
  // that window, also when it was closed to the tray, instead of starting a
  // second Arion. A file that starts Arion is read in Dart (launchFiles).
  // Explorer starts one Arion for each file opened together: all but the first
  // wait for its window.
  HANDLE mutex = ::CreateMutexW(nullptr, TRUE, InstanceName().c_str());
  const bool first =
      mutex == nullptr || ::GetLastError() != ERROR_ALREADY_EXISTS;
  bool owner = first;
  const std::vector<std::string> files = OpenedFileLinks();
  size_t sent = 0;
  for (int attempt = 0; attempt < 150; attempt++) {
    while (sent < files.size() && SendToInstance(files[sent])) sent++;
    if (sent == files.size() && SendAppLinkToInstance()) {
      return EXIT_SUCCESS;
    }
    if (first) break;
    // The one that was starting is gone: this one takes its place.
    const DWORD wait = ::WaitForSingleObject(mutex, 200);
    if (wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED) {
      owner = true;
      break;
    }
  }
  // Another Arion is there but doesn't answer: two would write over each
  // other's library.
  if (!owner) return EXIT_FAILURE;

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Arion", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
