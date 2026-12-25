import Darwin
import Foundation

// 原地替换当前进程，保留标准流、工作目录、信号和原始参数字节。
func runCommand(invokedAsCommand: Bool) -> Never {
  guard let executable = Bundle.main.executableURL else { exit(7) }
  let command = executable.resolvingSymlinksInPath().deletingLastPathComponent()
    .appendingPathComponent("ubaa-cli")
  let argv = CommandLine.unsafeArgv.advanced(by: invokedAsCommand ? 0 : 1)
  command.withUnsafeFileSystemRepresentation { path in
    guard let path else { exit(7) }
    argv[0] = UnsafeMutablePointer(mutating: path)
    _ = execv(path, argv)
  }
  exit(7)
}
