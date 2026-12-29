// The signature check of a release (release.h) on the box: ECDSA P-256 over
// SHA-256, with the mbedTLS that is in the ESP32's core.
#pragma once

#include <stddef.h>
#include <stdint.h>

namespace wcue {

// [keyPem]: the public key ("-----BEGIN PUBLIC KEY-----..."), as
// tools/release_sign.py keygen prints it. False for anything but a good
// signature by that key (a missing key too).
bool verifySignature(const char *keyPem, const uint8_t *data, size_t len, const uint8_t *sig, size_t sigLen);

}  // namespace wcue
