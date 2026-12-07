#ifndef ION_WEBDAV_H
#define ION_WEBDAV_H
/* WebDAV ABI v2, implemented in src/webdav/runtime.zig.
 * Network execution, credentials and application lifecycle belong to the host.
 * No password, plaintext vault record, key, filesystem or network enters here.
 * uint64 lengths are checked before conversion. All supported hosts are 64-bit.
 * All structs are zero-initialized; struct_size/version must match this header.
 */
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
#define ION_DAV_ABI_VERSION 2u
#define ION_DAV_MAX_CIPHERTEXT (32ull * 1024ull * 1024ull)
#define ION_DAV_MAX_HEADERS (64ull * 1024ull)
#define ION_DAV_MAX_METADATA (256ull * 1024ull)

typedef struct ion_dav_operation ion_dav_operation;
typedef struct { const uint8_t *data; uint64_t length; } ion_dav_bytes;
typedef struct { uint64_t offset; uint64_t length; } ion_dav_range;
/* ABI errors, not server/protocol outcomes. Short buffers never issue requests. */
#define ION_DAV_OK 0u
#define ION_DAV_ARGUMENT 1u
#define ION_DAV_SHORT_BUFFER 2u
#define ION_DAV_VERSION 3u
#define ION_DAV_OUT_OF_MEMORY 4u
#define ION_DAV_SEQUENCE 5u
#define ION_DAV_KIND_PROBE 1u
#define ION_DAV_KIND_FETCH 2u
#define ION_DAV_KIND_SAVE 3u
#define ION_DAV_ACTION_REQUEST 1u
#define ION_DAV_ACTION_DONE 2u
#define ION_DAV_ACTION_ERROR 3u
#define ION_DAV_METHOD_PROPFIND 1u
#define ION_DAV_METHOD_MKCOL 2u
#define ION_DAV_METHOD_GET 3u
#define ION_DAV_METHOD_PUT 4u
#define ION_DAV_METHOD_MOVE 5u
#define ION_DAV_METHOD_DELETE 6u
#define ION_DAV_METHOD_LOCK 7u
#define ION_DAV_METHOD_UNLOCK 8u
/* Independent flags: a fetch may finish without an existing remote object;
 * a failed/cancelled mutating request may have committed remotely. Cleanup-incomplete can
 * indicate a non-expiring collection lock retained for manual recovery. */
#define ION_DAV_FLAG_REMOTE_PRESENT 1u
#define ION_DAV_FLAG_REMOTE_WRITE_UNCERTAIN 2u
#define ION_DAV_FLAG_CLEANUP 4u
#define ION_DAV_FLAG_CLEANUP_INCOMPLETE 8u
/* This operation may have left a lock; distinct from contention on another lock. */
#define ION_DAV_FLAG_LOCK_MAY_REMAIN 16u
#define ION_DAV_TRANSPORT_NONE 0u
#define ION_DAV_TRANSPORT_OFFLINE 1u
#define ION_DAV_TRANSPORT_TIMEOUT 2u
#define ION_DAV_TRANSPORT_TLS 3u
#define ION_DAV_TRANSPORT_CANCELLED 4u
#define ION_DAV_TRANSPORT_LIMIT 5u
#define ION_DAV_TRANSPORT_OTHER 6u

typedef struct {
    uint32_t struct_size;
    uint32_t abi_version;
    uint32_t kind;
    uint32_t reserved;
    ion_dav_bytes target_json; /* v1 schema in docs/webdav-shared-core-contract-v1.md */
    ion_dav_bytes ciphertext; /* copied on create; empty except for SAVE */
    ion_dav_bytes revision; /* empty means create-only, never unconditional */
    uint8_t nonce[32]; /* host CSPRNG; nonzero, unique per operation; no credentials */
    uint64_t started_ms; /* monotonic timestamp supplied by host */
} ion_dav_options;

typedef struct {
    uint32_t struct_size;
    uint32_t abi_version;
    uint32_t kind;
    uint32_t method;
    uint32_t flags;
    uint32_t retry_after_seconds; /* 0 means unspecified; ERROR only */
    uint64_t request_id;
    uint64_t deadline_ms; /* absolute monotonic, includes transaction limit */
    uint64_t response_limit;
    /* Ranges refer solely to caller-owned storage filled by next().
     * Empty range has offset 0. No core pointers escape this API. */
    ion_dav_range url;
    ion_dav_range headers_json; /* ordered [[name,value]] array; no Authorization */
    ion_dav_range body; /* HTTP request or fetched ciphertext */
    ion_dav_range revision; /* completed fetch/save revision; opaque v1 token */
    ion_dav_range error_code; /* UTF-8 stable code, never server response text */
} ion_dav_action;

typedef struct {
    uint32_t struct_size;
    uint32_t abi_version;
    uint32_t status_code; /* HTTP 100..599, or 0 with transport_error */
    uint32_t transport_error;
    uint64_t request_id;
    uint64_t now_ms;
    ion_dav_bytes headers_json; /* ordered pairs, duplicates retained if visible */
    ion_dav_bytes body; /* borrowed only for synchronous supply() duration */
} ion_dav_response;

uint32_t ion_dav_abi_version(void);
uint32_t ion_dav_create(const ion_dav_options *options, ion_dav_operation **output);
/* Copy the resolved base URL followed by the 64 ASCII bytes of its binding.
 * Neither field is NUL-terminated. Query with NULL/0 to get base_length and
 * SHORT_BUFFER. Allocate base_length + 64 bytes. Does not advance the operation. */
uint32_t ion_dav_target_info(const ion_dav_operation *operation, uint8_t *storage,
    uint64_t capacity, uint64_t *base_length);
/* Caller sets struct_size/version. NULL storage + capacity 0 queries required
 * bytes. A query does not issue a request, consume nonce, or change request_id.
 * Repeating next before supply returns the same action. now_ms is monotonic.
 * If a deadline expires, next may return a terminal timeout instead; callers
 * must honor kind from the successful final call, not a prior length query.
 */
uint32_t ion_dav_next(ion_dav_operation *operation, uint64_t now_ms,
    ion_dav_action *action, uint8_t *storage, uint64_t capacity, uint64_t *required);
/* Exactly one response per request. Duplicate/late/out-of-order input is rejected
 * without consuming it; elapsed deadlines may still make the operation terminal.
 * No borrowed response pointers survive the call. */
uint32_t ion_dav_supply(ion_dav_operation *operation, const ion_dav_response *response);
/* Serial call; idempotent terminal cancellation, never initiates cleanup IO.
 * Host first cancels transport, then cancels operation and ignores late replies.
 * Mutating requests already emitted remain possibly committed. */
uint32_t ion_dav_cancel(ion_dav_operation *operation);
void ion_dav_destroy(ion_dav_operation *operation); /* NULL is allowed */
#ifdef __cplusplus
}
#endif
#endif
