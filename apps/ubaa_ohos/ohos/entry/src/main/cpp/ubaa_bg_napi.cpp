#include "ubaa_bg.h"
#include <cmath>
#include <cstring>
#include <dlfcn.h>
#include <memory>
#include <napi/native_api.h>
#include <new>

namespace {
constexpr size_t MaxBytes = 1024 * 1024 + 64;
using Text = std::unique_ptr<char[]>;

// 与 Flutter 共用同一份 Rust 库，句柄在进程内常驻。
struct Bridge {
    void *handle = dlopen("libubaa_flutter_bridge.so", RTLD_LAZY);
    template <typename T> T symbol(const char *name) const {
        return handle ? reinterpret_cast<T>(dlsym(handle, name)) : nullptr;
    }
    decltype(&ubaa_bg_run_poll) poll = symbol<decltype(poll)>("ubaa_bg_run_poll");
    decltype(&ubaa_bg_ack_deliveries) ack = symbol<decltype(ack)>("ubaa_bg_ack_deliveries");
    decltype(&ubaa_bg_revoke_account) revoke = symbol<decltype(revoke)>("ubaa_bg_revoke_account");
    decltype(&ubaa_bg_free_string) release = symbol<decltype(release)>("ubaa_bg_free_string");
};

enum class Operation { Poll, Ack, Revoke };

struct Job {
    napi_deferred deferred = nullptr;
    napi_async_work work = nullptr;
    Operation operation;
    Text dir, digest, argument;
    std::unique_ptr<uint8_t[]> grant;
    size_t length = 0;
    int64_t now = 0;
    int64_t budget = 0;
    const char *error = nullptr;
    bool success = false;
    std::unique_ptr<char, decltype(&ubaa_bg_free_string)> output{nullptr, nullptr};

    void wipe() {
        volatile unsigned char *bytes = grant.get();
        while (length > 0) bytes[--length] = 0;
        grant.reset();
    }
    ~Job() { wipe(); }
};

bool readText(napi_env env, napi_value value, Text &text) {
    size_t length = 0, written = 0;
    if (!value || napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok ||
        length == 0 || length > MaxBytes) return false;
    text.reset(new (std::nothrow) char[length + 1]);
    return text && napi_get_value_string_utf8(env, value, text.get(), length + 1, &written) == napi_ok &&
           written == length && std::strlen(text.get()) == length;
}

bool readTime(napi_env env, napi_value value, int64_t &result) {
    double n = 0;
    if (!value || napi_get_value_double(env, value, &n) != napi_ok ||
        !std::isfinite(n) || n < 0 || n > 9007199254740991.0 || std::trunc(n) != n) return false;
    result = static_cast<int64_t>(n);
    return true;
}

bool copyGrant(napi_env env, napi_value value, Job &job) {
    bool buffer = false, typed = false, detached = false;
    void *data = nullptr;
    size_t length = 0;
    if (!value || napi_is_arraybuffer(env, value, &buffer) != napi_ok) return false;
    if (buffer) {
        if (napi_is_detached_arraybuffer(env, value, &detached) != napi_ok || detached ||
            napi_get_arraybuffer_info(env, value, &data, &length) != napi_ok) return false;
    } else {
        napi_typedarray_type type;
        napi_value backing = nullptr;
        void *base = nullptr;
        size_t offset = 0, total = 0;
        if (napi_is_typedarray(env, value, &typed) != napi_ok || !typed ||
            napi_get_typedarray_info(env, value, &type, &length, &data, &backing, &offset) != napi_ok ||
            !backing || type != napi_uint8_array ||
            napi_is_detached_arraybuffer(env, backing, &detached) != napi_ok || detached ||
            napi_get_arraybuffer_info(env, backing, &base, &total) != napi_ok ||
            !base || offset > total || length > total - offset) return false;
        data = static_cast<uint8_t *>(base) + offset;
    }
    if (!data || length == 0 || length > MaxBytes) return false;
    job.grant.reset(new (std::nothrow) uint8_t[length]);
    if (!job.grant) return false;
    job.length = length;
    std::memcpy(job.grant.get(), data, length);
    return true;
}

bool parse(napi_env env, napi_callback_info info, Job &job) {
    napi_value args[6] = {};
    size_t count = 6;
    if (!info || napi_get_cb_info(env, info, &count, args, nullptr, nullptr) != napi_ok ||
        !readText(env, args[0], job.dir)) return false;
    if (job.operation == Operation::Revoke) return count == 2 && readText(env, args[1], job.argument);
    if (!readText(env, args[2], job.digest) || std::strlen(job.digest.get()) != 64 ||
        std::strspn(job.digest.get(), "0123456789abcdef") != 64) return false;
    if (job.operation == Operation::Poll) {
        if (count != 5 || !readTime(env, args[3], job.now) ||
            !readTime(env, args[4], job.budget) || job.budget == 0) return false;
    } else if (count != 4 || !readText(env, args[3], job.argument)) {
        return false;
    }
    return copyGrant(env, args[1], job);
}

void execute(napi_env, void *data) {
    auto &job = *static_cast<Job *>(data);
    static const Bridge bridge;
    if (!bridge.handle) {
        job.error = "BRIDGE_LOAD_FAILED";
    } else if (!bridge.poll || !bridge.ack || !bridge.revoke || !bridge.release) {
        job.error = "BRIDGE_SYMBOL_MISSING";
    } else if (job.operation == Operation::Poll) {
        // 扩展进程已实测支持离线 OCR（tract-onnx）。
        job.output = {bridge.poll(job.dir.get(), job.grant.get(), job.length, job.digest.get(),
                                  job.now, job.budget, true), bridge.release};
        if (!job.output || strnlen(job.output.get(), MaxBytes + 1) > MaxBytes) job.error = "INVALID_RESULT";
    } else if (job.operation == Operation::Ack) {
        job.success = bridge.ack(job.dir.get(), job.grant.get(), job.length, job.digest.get(), job.argument.get());
    } else {
        job.success = bridge.revoke(job.dir.get(), job.argument.get());
    }
    job.wipe();
}

void reject(napi_env env, napi_deferred deferred, const char *reason) {
    napi_value code = nullptr, message = nullptr, error = nullptr;
    if (napi_create_string_utf8(env, reason, NAPI_AUTO_LENGTH, &code) == napi_ok &&
        napi_create_string_utf8(env, "后台通知操作失败", NAPI_AUTO_LENGTH, &message) == napi_ok &&
        napi_create_error(env, code, message, &error) == napi_ok && error) {
        napi_reject_deferred(env, deferred, error);
    } else if (napi_get_undefined(env, &error) == napi_ok) {
        napi_reject_deferred(env, deferred, error);
    }
}

void complete(napi_env env, napi_status status, void *data) {
    std::unique_ptr<Job> job(static_cast<Job *>(data));
    if (!env) return;
    napi_delete_async_work(env, job->work);
    napi_value result = nullptr;
    if (status == napi_ok && !job->error) {
        status = job->operation == Operation::Poll
            ? napi_create_string_utf8(env, job->output.get(), NAPI_AUTO_LENGTH, &result)
            : napi_get_boolean(env, job->success, &result);
    }
    if (status != napi_ok || job->error || !result) {
        reject(env, job->deferred, job->error ? job->error : "ASYNC_WORK_FAILED");
    } else {
        napi_resolve_deferred(env, job->deferred, result);
    }
}

template <Operation operation> napi_value submit(napi_env env, napi_callback_info info) {
    napi_value promise = nullptr, name = nullptr;
    napi_deferred deferred = nullptr;
    if (!env || napi_create_promise(env, &deferred, &promise) != napi_ok || !promise || !deferred) return nullptr;
    std::unique_ptr<Job> job(new (std::nothrow) Job);
    if (!job) {
        reject(env, deferred, "ALLOCATION_FAILED");
        return promise;
    }
    job->deferred = deferred;
    job->operation = operation;
    if (!parse(env, info, *job)) {
        reject(env, deferred, "INVALID_ARGUMENT");
    } else if (napi_create_string_utf8(env, "ubaa_bg", NAPI_AUTO_LENGTH, &name) != napi_ok || !name ||
               napi_create_async_work(env, nullptr, name, execute, complete, job.get(), &job->work) != napi_ok ||
               !job->work || napi_queue_async_work(env, job->work) != napi_ok) {
        if (job->work) napi_delete_async_work(env, job->work);
        reject(env, deferred, "ASYNC_QUEUE_FAILED");
    } else {
        job.release();
    }
    return promise;
}

napi_value init(napi_env env, napi_value exports) {
    napi_property_descriptor methods[] = {
        {"runPoll", nullptr, submit<Operation::Poll>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"ackDeliveries", nullptr, submit<Operation::Ack>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"revokeAccount", nullptr, submit<Operation::Revoke>, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    return napi_define_properties(env, exports, 3, methods) == napi_ok ? exports : nullptr;
}

napi_module module = {1, 0, nullptr, init, "ubaa_bg_napi", nullptr, {nullptr}};
} // namespace

extern "C" __attribute__((constructor)) void RegisterUbaaBackgroundPoll() {
    napi_module_register(&module);
}
