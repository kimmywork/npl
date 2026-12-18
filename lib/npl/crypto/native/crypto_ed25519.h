#ifndef NPL_CRYPTO_ED25519_H
#define NPL_CRYPTO_ED25519_H

#include <stddef.h>
#include <stdint.h>

/* RFC 8032 Ed25519 (pure Ed25519, SHA-512) */
void npl_ed25519_publickey(const uint8_t seed[32], uint8_t pk[32]);
void npl_ed25519_sign(const uint8_t *msg, size_t mlen,
                      const uint8_t seed[32], const uint8_t pk[32],
                      uint8_t sig[64]);
int  npl_ed25519_verify(const uint8_t *msg, size_t mlen,
                        const uint8_t pk[32], const uint8_t sig[64]);

#endif
