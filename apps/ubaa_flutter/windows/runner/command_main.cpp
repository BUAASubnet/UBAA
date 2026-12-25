#include <windows.h>

#include <string>
#include <vector>

// 控制台事件同时发送给父子进程，由 Rust 执行取消，转发进程等待真实退出码。
static BOOL WINAPI WaitForCommand(DWORD event) {
  return event == CTRL_C_EVENT || event == CTRL_BREAK_EVENT;
}

int RunCommand(const wchar_t* arguments) {
  std::vector<wchar_t> buffer(32768);
  const DWORD length = ::GetModuleFileNameW(nullptr, buffer.data(),
                                            static_cast<DWORD>(buffer.size()));
  if (length == 0 || length >= buffer.size()) return 7;
  std::wstring executable(buffer.data(), length);
  const auto slash = executable.find_last_of(L"\\/");
  if (slash == std::wstring::npos) return 7;
  executable.resize(slash + 1);
  executable += L"ubaa-cli.exe";

  // 保留标记之后的原始 UTF-16 文本，不经 shell、代码页转换或逐项重引号。
  std::wstring command = L"ubaa-cli.exe";
  command += arguments;
  ::AttachConsole(ATTACH_PARENT_PROCESS);
  ::SetConsoleCtrlHandler(WaitForCommand, TRUE);
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  STARTUPINFOW parent{};
  ::GetStartupInfoW(&parent);
  if (parent.dwFlags & STARTF_USESTDHANDLES) {
    startup.dwFlags = STARTF_USESTDHANDLES;
    startup.hStdInput = parent.hStdInput;
    startup.hStdOutput = parent.hStdOutput;
    startup.hStdError = parent.hStdError;
  }
  PROCESS_INFORMATION child{};
  if (!::CreateProcessW(executable.c_str(), command.data(), nullptr, nullptr,
                        TRUE, 0, nullptr, nullptr, &startup, &child)) {
    return 7;
  }
  ::CloseHandle(child.hThread);
  DWORD status = 7;
  if (::WaitForSingleObject(child.hProcess, INFINITE) == WAIT_OBJECT_0) {
    ::GetExitCodeProcess(child.hProcess, &status);
  }
  ::CloseHandle(child.hProcess);
  return static_cast<int>(status);
}
