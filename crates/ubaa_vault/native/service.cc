// 复用 GUI 在同步与异步路径都拒绝 Prompt 的 SecretService 子类。
// 只注册类型，实际连接由 Rust 的 libsecret 安全绑定按需建立。
#include "../../../packages/ubaa_platform/native/linux/command_materials.cc"

__attribute__((constructor)) static void register_command_service() {
  g_type_ensure(ubaa_command_service_get_type());
}
