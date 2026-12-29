#ifdef ESP_PLATFORM
#include "signature.h"

#include <mbedtls/pk.h>
#include <mbedtls/sha256.h>
#include <string.h>

namespace wcue {

bool verifySignature(const char *keyPem, const uint8_t *data, size_t len, const uint8_t *sig, size_t sigLen) {
  if (!keyPem || !*keyPem || !data || !sig || !sigLen) return false;
  uint8_t hash[32];
  if (mbedtls_sha256(data, len, hash, 0) != 0) return false;
  mbedtls_pk_context pk;
  mbedtls_pk_init(&pk);
  bool ok = mbedtls_pk_parse_public_key(&pk, (const uint8_t *)keyPem, strlen(keyPem) + 1) == 0 &&
            mbedtls_pk_can_do(&pk, MBEDTLS_PK_ECDSA) && mbedtls_pk_get_bitlen(&pk) == 256 &&
            mbedtls_pk_verify(&pk, MBEDTLS_MD_SHA256, hash, sizeof(hash), sig, sigLen) == 0;
  mbedtls_pk_free(&pk);
  return ok;
}

}  // namespace wcue
#endif
