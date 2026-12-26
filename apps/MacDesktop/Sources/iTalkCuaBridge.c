#include "../CuaDriver/iTalkCuaBridge.h"
#include "../CuaDriver/cua_driver_abi.h"
#include <dlfcn.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <string.h>

struct ITalkCuaRuntime {
    void *library;
    CuaDriverHandle *driver;
    __typeof__(&cua_driver_destroy_v1) destroy;
    __typeof__(&cua_driver_buffer_free_v1) free_buffer;
    __typeof__(&cua_driver_metadata_json_v1) metadata;
    __typeof__(&cua_driver_invoke_v1) invoke;
    __typeof__(&cua_driver_operation_cancel_v1) cancel;
    __typeof__(&cua_driver_operation_release_v1) release;
};
struct ITalkCuaRequest {
    ITalkCuaRuntime *runtime;
    pthread_mutex_t lock;
    dispatch_semaphore_t finished;
    CuaDriverOperation *operation;
    bool cancelled;
    bool started;
    char *result;
    char *error;
    int32_t status;
};

static char *copy_buffer(CuaDriverBuffer value) {
    if (!value.data || !value.len || value.len > 12000000 || memchr(value.data, 0, value.len)) return NULL;
    char *out = malloc(value.len + 1);
    if (out) { memcpy(out, value.data, value.len); out[value.len] = 0; }
    return out;
}

ITalkCuaRuntime *italk_cua_open(const char *path) {
    if (!path || path[0] != '/') return NULL;
    ITalkCuaRuntime *r = calloc(1, sizeof(*r));
    if (!r) return NULL;
    r->library = dlopen(path, RTLD_LOCAL | RTLD_NOW | RTLD_NODELETE);
    if (!r->library) { free(r); return NULL; }
#define LOAD(member, name) r->member = (__typeof__(r->member))dlsym(r->library, #name); if (!r->member) goto failed
    LOAD(destroy, cua_driver_destroy_v1);
    LOAD(free_buffer, cua_driver_buffer_free_v1);
    LOAD(metadata, cua_driver_metadata_json_v1);
    LOAD(invoke, cua_driver_invoke_v1);
    LOAD(cancel, cua_driver_operation_cancel_v1);
    LOAD(release, cua_driver_operation_release_v1);
#undef LOAD
    __typeof__(&cua_driver_abi_is_compatible_v1) compatible = dlsym(r->library, "cua_driver_abi_is_compatible_v1");
    __typeof__(&cua_driver_create_v1) create = dlsym(r->library, "cua_driver_create_v1");
    if (!compatible || !create || !compatible(CUA_DRIVER_ABI_MAJOR, CUA_DRIVER_ABI_MINOR)) goto failed;
    // Explicit immutable Standard ceiling. No inherited unrestricted mode.
    const char options[] = "{\"claude_code_compatibility\":false,\"authorization\":{\"allowed_modes\":[\"standard\"],\"compatibility_mode\":\"standard\",\"unrestricted_acknowledged\":false,\"max_session_ttl_seconds\":300,\"max_idle_ttl_seconds\":60}}";
    CuaDriverBuffer error = {0};
    CuaDriverStatus status = create((const uint8_t *)options, strlen(options), &r->driver, &error);
    r->free_buffer(&error);
    if (status != CUA_DRIVER_STATUS_OK || !r->driver) goto failed;
    return r;
failed:
    if (r->driver && r->destroy) r->destroy(&r->driver);
    dlclose(r->library); free(r); return NULL;
}
char *italk_cua_metadata(ITalkCuaRuntime *r) {
    if (!r) return NULL;
    CuaDriverBuffer json = {0}, error = {0};
    int status = r->metadata(r->driver, &json, &error);
    char *out = status == CUA_DRIVER_STATUS_OK ? copy_buffer(json) : NULL;
    r->free_buffer(&json); r->free_buffer(&error); return out;
}
void italk_cua_close(ITalkCuaRuntime *r) {
    if (!r) return;
    r->destroy(&r->driver); dlclose(r->library); free(r);
}
ITalkCuaRequest *italk_cua_request_new(ITalkCuaRuntime *r) {
    if (!r) return NULL;
    ITalkCuaRequest *q = calloc(1, sizeof(*q));
    if (!q) return NULL;
    q->runtime = r;
    if (pthread_mutex_init(&q->lock, NULL) != 0) { free(q); return NULL; }
    q->finished = dispatch_semaphore_create(0);
    return q;
}
static void completed(void *context, CuaDriverStatus status, CuaDriverBuffer result, CuaDriverBuffer error) {
    ITalkCuaRequest *q = context;
    q->status = status;
    if (status == CUA_DRIVER_STATUS_OK) q->result = copy_buffer(result);
    if (status != CUA_DRIVER_STATUS_OK && error.len <= 8192) q->error = copy_buffer(error);
    q->runtime->free_buffer(&result); q->runtime->free_buffer(&error);
    dispatch_semaphore_signal(q->finished);
}
char *italk_cua_request_run(ITalkCuaRequest *q, const char *tool, const char *args, int32_t *status) {
    if (!q || !tool || !args || !status) return NULL;
    pthread_mutex_lock(&q->lock);
    if (q->cancelled || q->started) { *status = CUA_DRIVER_STATUS_CANCELLED; pthread_mutex_unlock(&q->lock); return NULL; }
    q->started = true;
    CuaDriverBuffer error = {0};
    int start = q->runtime->invoke(q->runtime->driver, (const uint8_t *)tool, strlen(tool), (const uint8_t *)args, strlen(args), completed, q, &q->operation, &error);
    if (start != CUA_DRIVER_STATUS_OK && error.len <= 8192) q->error = copy_buffer(error);
    q->runtime->free_buffer(&error);
    pthread_mutex_unlock(&q->lock);
    if (start != CUA_DRIVER_STATUS_OK) { *status = start; return NULL; }
    // The ABI guarantees one completion. Do not free the token or context
    // on timeout before it has actually completed.
    if (dispatch_semaphore_wait(q->finished, dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC)) != 0) {
        italk_cua_request_cancel(q);
        dispatch_semaphore_wait(q->finished, DISPATCH_TIME_FOREVER);
    }
    pthread_mutex_lock(&q->lock);
    q->runtime->release(&q->operation);
    *status = q->cancelled ? CUA_DRIVER_STATUS_CANCELLED : q->status;
    char *out = q->result; q->result = NULL;
    pthread_mutex_unlock(&q->lock);
    if (*status != CUA_DRIVER_STATUS_OK) { free(out); return NULL; }
    return out;
}
char *italk_cua_request_take_error(ITalkCuaRequest *q) {
    if (!q) return NULL;
    pthread_mutex_lock(&q->lock);
    char *out = q->error; q->error = NULL;
    pthread_mutex_unlock(&q->lock);
    return out;
}
void italk_cua_request_cancel(ITalkCuaRequest *q) {
    if (!q) return;
    pthread_mutex_lock(&q->lock); q->cancelled = true;
    if (q->operation) q->runtime->cancel(q->operation);
    pthread_mutex_unlock(&q->lock);
}
void italk_cua_request_free(ITalkCuaRequest *q) {
    if (!q) return;
    q->runtime->release(&q->operation); free(q->result); free(q->error);
    dispatch_release(q->finished); pthread_mutex_destroy(&q->lock); free(q);
}
void italk_cua_string_free(char *value) { free(value); }
