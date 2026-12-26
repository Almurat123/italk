#ifndef ITALK_CUA_BRIDGE_H
#define ITALK_CUA_BRIDGE_H
#include <stdint.h>
// Opaque, process-local host API. No external listener or model-visible FFI.
typedef struct ITalkCuaRuntime ITalkCuaRuntime;
typedef struct ITalkCuaRequest ITalkCuaRequest;
ITalkCuaRuntime *italk_cua_open(const char *absolute_path);
char *italk_cua_metadata(ITalkCuaRuntime *runtime);
void italk_cua_close(ITalkCuaRuntime *runtime);
ITalkCuaRequest *italk_cua_request_new(ITalkCuaRuntime *runtime);
char *italk_cua_request_run(ITalkCuaRequest *request, const char *tool, const char *arguments, int32_t *status);
// Bounded diagnostic buffer for the completed request. The Swift host only
// exports validated machine codes, never arbitrary driver or UI text.
char *italk_cua_request_take_error(ITalkCuaRequest *request);
void italk_cua_request_cancel(ITalkCuaRequest *request);
void italk_cua_request_free(ITalkCuaRequest *request);
void italk_cua_string_free(char *value);
#endif
