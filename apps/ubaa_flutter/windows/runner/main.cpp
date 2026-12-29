#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <filesystem>
#include <string_view>

#include "flutter_window.h"
#include "utils.h"

int RunCommand(const wchar_t* arguments);

namespace {

constexpr const wchar_t kSingleInstanceMutex[] = L"Local\\cn.edu.ubaa.single_instance";
constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr const wchar_t kWindowTitle[] = L"UBAA";

// 验证窗口只接受同目录 CLI 创建的一对管道，拒绝手工启动或输出重定向。
bool IsCommandPipePair() {
  ULONG input_pid = 0, output_pid = 0;
  if (!::GetNamedPipeServerProcessId(::GetStdHandle(STD_INPUT_HANDLE), &input_pid) ||
      !::GetNamedPipeServerProcessId(::GetStdHandle(STD_OUTPUT_HANDLE), &output_pid) ||
      input_pid != output_pid) {
    return false;
  }
  HANDLE command = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, input_pid);
  if (!command) return false;
  std::wstring path(32768, L'\0');
  DWORD length = static_cast<DWORD>(path.size());
  const BOOL ok = ::QueryFullProcessImageNameW(command, 0, path.data(), &length);
  ::CloseHandle(command);
  if (!ok) return false;
  path.resize(length);
  std::wstring app(32768, L'\0');
  length = ::GetModuleFileNameW(nullptr, app.data(), static_cast<DWORD>(app.size()));
  if (length == 0 || length >= app.size()) return false;
  app.resize(length);
  std::error_code error;
  return std::filesystem::equivalent(
      std::filesystem::path(app).replace_filename(L"ubaa-cli.exe"), path, error);
}

// 已有实例时唤起它的窗口；窗口尚未创建时只退出当前进程。
void ActivateRunningInstance() {
  HWND existing = ::FindWindow(kWindowClassName, kWindowTitle);
  if (existing == nullptr) {
    return;
  }
  if (::IsIconic(existing)) {
    ::ShowWindow(existing, SW_RESTORE);
  }
  ::SetForegroundWindow(existing);
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // wWinMain 的参数不含程序名。只消费第一个角色标记，GUI 不参与命令等待。
  const std::wstring_view tail(command_line);
  const auto marker = tail.substr(0, tail.find_first_of(L" \t"));
  if (marker == L"--command" || marker == L"\"--command\"") {
    return RunCommand(command_line + marker.size());
  }

  auto arguments = GetCommandLineArguments();
  const bool auth = !arguments.empty() && arguments.front() == "--cli-auth";
  if (auth && (arguments.size() != 1 || !IsCommandPipePair())) return EXIT_FAILURE;

  // 验证窗口有独立的引擎，不参与主应用的单实例互斥。
  HANDLE single_instance = auth ? nullptr : ::CreateMutex(nullptr, TRUE, kSingleInstanceMutex);
  if (single_instance != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    ActivateRunningInstance();
    ::CloseHandle(single_instance);
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!auth && !::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(arguments));

  FlutterWindow window(project, auth);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(auth ? 520 : 1280, auth ? 650 : 720);
  if (!window.Create(auth ? L"UBAA 命令验证" : kWindowTitle, origin, size)) {
    return EXIT_FAILURE;
  }
  if (auth) {
    RECT bounds{}, work{};
    if (::GetWindowRect(window.GetHandle(), &bounds) &&
        ::SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0)) {
      const int width = std::min(bounds.right - bounds.left, work.right - work.left);
      const int height = std::min(bounds.bottom - bounds.top, work.bottom - work.top);
      ::SetWindowPos(window.GetHandle(), nullptr,
                     (work.left + work.right - width) / 2,
                     (work.top + work.bottom - height) / 2, width, height,
                     SWP_NOZORDER | SWP_NOACTIVATE);
    }
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single_instance != nullptr) {
    ::CloseHandle(single_instance);
  }
  return EXIT_SUCCESS;
}
