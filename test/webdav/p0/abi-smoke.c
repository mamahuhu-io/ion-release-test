#include "ion_webdav.h"
#include <stddef.h>
#ifdef __cplusplus
#define CHECK static_assert
#else
#define CHECK _Static_assert
#endif
CHECK(sizeof(void *) == 8, "supported hosts are 64-bit");
CHECK(sizeof(ion_dav_bytes) == 16, "byte view layout");
CHECK(sizeof(ion_dav_range) == 16, "range layout");
CHECK(sizeof(ion_dav_options) == 104, "options layout");
CHECK(offsetof(ion_dav_options, nonce) == 64, "nonce offset");
CHECK(offsetof(ion_dav_options, started_ms) == 96, "timestamp offset");
CHECK(sizeof(ion_dav_action) == 128, "action layout");
CHECK(offsetof(ion_dav_action, url) == 48, "range offset");
CHECK(sizeof(ion_dav_response) == 64, "response layout");
/* Type-check every declaration. No test implementation or fake successful ABI. */
static uint32_t (*const create_api)(const ion_dav_options *, ion_dav_operation **) = ion_dav_create;
static uint32_t (*const target_info_api)(const ion_dav_operation *, uint8_t *, uint64_t, uint64_t *) = ion_dav_target_info;
static uint32_t (*const next_api)(ion_dav_operation *, uint64_t, ion_dav_action *, uint8_t *, uint64_t, uint64_t *) = ion_dav_next;
static uint32_t (*const supply_api)(ion_dav_operation *, const ion_dav_response *) = ion_dav_supply;
static uint32_t (*const cancel_api)(ion_dav_operation *) = ion_dav_cancel;
static void (*const destroy_api)(ion_dav_operation *) = ion_dav_destroy;
void ion_dav_contract_typecheck(void) {
    (void)create_api; (void)target_info_api; (void)next_api; (void)supply_api; (void)cancel_api; (void)destroy_api;
}
