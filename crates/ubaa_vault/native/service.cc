#include <libsecret/secret.h>

// 只连接 Secret Service。任何需要 Prompt 的操作都直接失败。
struct UbaaCommandService { SecretService parent; };
struct UbaaCommandServiceClass { SecretServiceClass parent; };
G_DEFINE_TYPE(UbaaCommandService, ubaa_command_service, SECRET_TYPE_SERVICE)

static GVariant* reject_prompt(SecretService*, SecretPrompt*, GCancellable*,
                              const GVariantType*, GError** error) {
  g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_PERMISSION_DENIED,
                      "安全材料需要先在当前系统会话解锁");
  return nullptr;
}
static void reject_prompt_async(SecretService* service, SecretPrompt*,
                                const GVariantType*, GCancellable* cancel,
                                GAsyncReadyCallback callback, gpointer data) {
  GTask* task=g_task_new(service,cancel,callback,data);
  g_task_return_new_error(task,G_IO_ERROR,G_IO_ERROR_PERMISSION_DENIED,
                         "安全材料需要先在当前系统会话解锁");
  g_object_unref(task);
}
static GVariant* reject_prompt_finish(SecretService*,GAsyncResult* result,GError** error) {
  return static_cast<GVariant*>(g_task_propagate_pointer(G_TASK(result),error));
}
static void ubaa_command_service_class_init(UbaaCommandServiceClass* klass) {
  auto* service=SECRET_SERVICE_CLASS(klass);
  service->prompt_sync=reject_prompt;
  service->prompt_async=reject_prompt_async;
  service->prompt_finish=reject_prompt_finish;
}
static void ubaa_command_service_init(UbaaCommandService*) {}

__attribute__((constructor)) static void register_command_service() {
  g_type_ensure(ubaa_command_service_get_type());
}
