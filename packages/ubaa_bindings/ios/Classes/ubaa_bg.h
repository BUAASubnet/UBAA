#ifndef UBAA_BG_H
#define UBAA_BG_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// 字符串使用 UTF-8。授权字节由调用方管理，仅在调用期间借用。
// expected_grant_sha256_hex 为本次解密前完整密文的 SHA-256（64 位小写十六进制）。
// 轮询与确认传入相同摘要。NULL 或空串跳过与宿主摘要的比对。
// 轮询结果须调用 ubaa_bg_free_string 释放。仅在系统接受通知后确认对应标识。
char *ubaa_bg_run_poll(const char *config_dir, const uint8_t *grant_json,
                       size_t grant_json_len, const char *expected_grant_sha256_hex,
                       int64_t now_ms, uint64_t budget_ms, bool allow_ocr);
bool ubaa_bg_ack_deliveries(const char *config_dir, const uint8_t *grant_json,
                            size_t grant_json_len, const char *expected_grant_sha256_hex,
                            const char *ids_json);
bool ubaa_bg_revoke_account(const char *config_dir, const char *account_id);
void ubaa_bg_free_string(char *ptr);

#ifdef __cplusplus
}
#endif
#endif
