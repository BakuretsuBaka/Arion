#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "app_links/app_links_plugin_c_api.h"

#include "flutter_window.h"
#include "utils.h"

namespace {

// Shows another Arion whose window is hidden; false when there is none.
bool ShowHiddenInstance() {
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
        if (::_wcsicmp(name, L"FLUTTER_RUNNER_WIN32_WINDOW") != 0 ||
            ::IsWindowVisible(hwnd)) {
          return TRUE;
        }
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
  ::ShowWindow(state.found, SW_SHOW);
  ::SetForegroundWindow(state.found);
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // An arion: link opened while Arion is already running goes to that
  // window instead of starting a second Arion.
  if (SendAppLinkToInstance()) {
    return EXIT_SUCCESS;
  }

  // Closed to the tray: starting Arion again shows that window.
  if (wcslen(command_line) == 0 && ShowHiddenInstance()) {
    return EXIT_SUCCESS;
  }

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
