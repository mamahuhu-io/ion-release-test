#ifndef ION_PRODUCT_H
#define ION_PRODUCT_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
uint32_t ion_product_policy_version(void);
/* UTF-8 projection: {version:1,groups:[{id,parent?}],hosts:[{alias,jumps:[]}]};
   0 valid, 1 rejected, 2 invalid arguments/short buffer. No secrets in messages. */
int ion_product_validate(const uint8_t *json, size_t length, uint8_t *message, size_t capacity, size_t *written);
/* v1 metadata-only revision decisions. Input entries contain id, base/local/
   remote/pending {revision,body?,previous?} where body/previous are SHA-256 hex,
   optional current body fingerprint (stage), optional bool choice (merge).
   Output {version:1,decisions:[{id,side}]}; stage side=base/pending/fresh,
   merge side=local/remote/conflict. No plaintext/credentials cross this API.
   0 success, 1 malformed/unsupported, 2 args or short buffer; written required.
   Bounded at 50,000 rows / 64 MiB input. No allocation crosses ABI. */
int ion_product_sync_merge(const uint8_t *json, size_t length, uint8_t *output, size_t capacity, size_t *written);
int ion_product_sync_stage(const uint8_t *json, size_t length, uint8_t *output, size_t capacity, size_t *written);
#ifdef __cplusplus
}
#endif
#endif
