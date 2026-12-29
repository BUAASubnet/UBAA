import Cocoa
import Darwin

let commandArguments = Array(CommandLine.arguments.dropFirst())
let invokedAsCommand = (CommandLine.arguments.first! as NSString).lastPathComponent == "ubaa-cli"
if invokedAsCommand || commandArguments.first == "--command" {
  runCommand(invokedAsCommand: invokedAsCommand)
}

// 只有同包 CLI 可以唤起验证窗口。窗口不访问图形端的角色目录和锁。
let commandAuth = commandArguments.first == "--cli-auth"
if commandAuth {
  var path = [CChar](repeating: 0, count: 4096)
  let length = UInt32(path.count)
  guard commandArguments.count == 1,
        proc_pidpath(getppid(), &path, length) > 0,
        let executable = Bundle.main.executableURL else { exit(7) }
  let command = executable.resolvingSymlinksInPath().deletingLastPathComponent()
    .appendingPathComponent("ubaa-cli")
  guard command.path == String(cString: path) else { exit(7) }
  exit(NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv))
}

// GUI 独占角色锁；命令消费者不参与 GUI 单实例判断。
let user = getpwuid(geteuid())!
let userHome = String(cString: user.pointee.pw_dir)
let roleDirectory = userHome + "/Library/Application Support/UBAA"
try FileManager.default.createDirectory(atPath: roleDirectory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
let roleLock = open(roleDirectory + "/gui_role.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
if roleLock < 0 { exit(7) }
if flock(roleLock, LOCK_EX | LOCK_NB) != 0 {
  DistributedNotificationCenter.default().postNotificationName(
    Notification.Name("cn.edu.ubaa.activate_gui"), object: String(geteuid()),
    userInfo: nil, deliverImmediately: true)
  exit(0)
}
_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
