#ifndef ION_WINDOWS_CORE_H
#define ION_WINDOWS_CORE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Experimental ABI v1. Serialized calls, 64 opaque handles maximum.
 * DLL must remain loaded until all surfaces are destroyed. No callbacks.
 * Buffers are borrowed only for the duration of each call; none are retained.
 * All text is UTF-8; lengths count bytes; snapshots have no NUL terminator.
 * Live local sessions reply to supported terminal queries; offline feed has no sink.
 * No font/config/resource directory is needed: Unicode tables are embedded.
 */
enum ion_core_status { ION_CORE_OK, ION_CORE_INVALID_ARGUMENT,
    ION_CORE_INVALID_HANDLE, ION_CORE_OUT_OF_MEMORY, ION_CORE_BUFFER_TOO_SMALL,
    ION_CORE_LIMIT, ION_CORE_FAILED, ION_CORE_IO_ERROR, ION_CORE_UNSUPPORTED, ION_CORE_BUSY };
uint32_t ion_core_abi_version(void);
/* Static diagnostic string, valid until DLL unload. Do not free. */
const char *ion_core_status_message(int code);
int ion_core_surface_create(uint32_t cols, uint32_t rows, uint64_t *out);
int ion_core_surface_create_config(uint32_t cols, uint32_t rows, uint32_t scrollback_bytes, uint64_t *out);
int ion_core_surface_destroy(uint64_t handle);
/* At most 1 MiB per call; arbitrary split UTF-8/VT chunks are supported. */
int ion_core_surface_feed(uint64_t handle, const uint8_t *bytes, size_t len);
/* Additive theme v1, sizeof=96; preserves application OSC overrides. */
struct ion_core_theme_v1 {
 uint32_t size, version, foreground, background, cursor_background, cursor_foreground,
 selection_background, selection_foreground, palette[16];
};
int ion_core_surface_theme(uint64_t handle, const struct ion_core_theme_v1 *theme);
int ion_core_surface_resize(uint64_t handle, uint32_t cols, uint32_t rows);
/* Size query: bytes=NULL, capacity=0. Status 4 sets required byte count and
 * writes no bytes. Retry if another thread changes state between calls.
 * Status 6 marks a failed surface; destroy it before continuing.
 */
/* Renderer-neutral viewport: UTF-8 JSON with cols, rows, background,
 * cursorX/Y/Visible and cells[{x,y,width,fg,bg,flags,text}]. Colors are RGB24;
 * flags: bold=1, italic=2, underline=4, strike=8. Spacer tails are omitted.
 * Uses the same bounded-buffer/retry contract as surface_read. <=100000 cells.
 * revision changes on feed, live output, resize, input viewport reset or scroll.
 */
int ion_core_surface_frame(uint64_t handle, uint8_t *bytes, size_t capacity, size_t *written);
/* RGB defaults; preserves screen, explicit ANSI colors and OSC overrides. */
int ion_core_surface_colors(uint64_t handle, uint32_t foreground, uint32_t background);
/* Additive bounded metadata JSON: title, pwd (reported URI), job,
 * commandRunning, integrated. Same copy/retry contract as surface_read.
 * Untrusted display data only; never execute it or use it as a local path. */
int ion_core_surface_metadata(uint64_t handle, uint8_t *bytes, size_t capacity, size_t *written);
/* Cursor defaults: style 0=block, 1=bar, 2=underline. Blink is 0 or 1. */
int ion_core_surface_cursor(uint64_t handle, uint32_t style, uint32_t blink);
/* Bounded host requests, drained on a successful complete copy only. */
int ion_core_surface_events(uint64_t handle, uint8_t *bytes, size_t capacity, size_t *written);
/* Send a response to the active local or host-owned transport. */
int ion_core_surface_reply(uint64_t handle, const uint8_t *bytes, size_t len);
int ion_core_surface_revision(uint64_t handle, uint64_t *revision);
int ion_core_surface_scroll(uint64_t handle, int32_t delta_rows);
/* UTF-8 JSON input <=32 KiB. kind key/paste/focus/mouse. Key names are the
 * shared Ghostty key enum names; text is committed text only, never IME preedit.
 * mods bits shift=1 ctrl=2 alt=4 super=8. Mouse x/y are zero-based cells;
 * pixel_x/pixel_y are zero-based physical surface pixels for SGR pixel mode.
 * button left=0 middle=1 right=2 none=3 wheel-up=64 wheel-down=65.
 * release/motion are booleans. focus uses focused. Returns UNSUPPORTED if no
 * mouse reporting is enabled (host can select/scroll locally).
 */
int ion_core_surface_input(uint64_t handle, const uint8_t *json, size_t len);
int ion_core_surface_read(uint64_t handle, uint8_t *bytes, size_t capacity, size_t *written);
/* Additive local-session API. JSON is UTF-8, <=64 KiB:
 * {"executable":"absolute path", "argv":["args excluding argv0"],
 *  "cwd":"absolute path or null", "env":[{"name":"X","value":"Y"}]}
 * ion-session-launcher.exe must ship beside the host executable. Startup
 * waits at most 10 seconds for a random, short-lived shared-memory handshake
 * confirming that the actual child was created; failure kills the job.
 * Environment overrides merge with the host environment. No shell string eval.
 * write queues at most 64 KiB; BUSY means queue full (no bytes accepted).
 * Ctrl+C is UTF-8 byte 0x03, sent through the same input queue.
 * poll never waits. exit_code is valid only when running==0.
 * close stops/kills the child tree; surface remains readable afterwards.
 * destroy also closes any live session. Release all objects before DLL unload.
 */
typedef struct ion_core_session_state {
    uint32_t running, exit_code, io_error, output_done;
} ion_core_session_state;
int ion_core_session_start(uint64_t handle, const uint8_t *json, size_t len);
int ion_core_session_write(uint64_t handle, const uint8_t *bytes, size_t len);
int ion_core_session_poll(uint64_t handle, ion_core_session_state *state);
/* Caller-owned real process HANDLE (not PID/pseudo handle). Checks membership
 * in this terminal's owned child job; does not transfer handle ownership. */
int ion_core_session_contains_process(uint64_t handle, uintptr_t process, uint32_t *member);
int ion_core_session_close(uint64_t handle);
/* Host-owned transport: encode input and collect byte-exact VT responses. */
int ion_core_surface_external(uint64_t handle);
int ion_core_surface_output(uint64_t handle, uint8_t *bytes, size_t capacity, size_t *written);
#ifdef __cplusplus
}
#endif
#endif
