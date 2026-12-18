#ifndef NPL_CRYPTO_ARGON2ID_H
#define NPL_CRYPTO_ARGON2ID_H

#include <stddef.h>
#include <stdint.h>

/* RFC 9106 Argon2id (version 0x13). Returns 0 on success, < 0 on error. */
int npl_argon2id_hash(const uint8_t *pwd, size_t pwdlen,
                      const uint8_t *salt, size_t saltlen,
                      uint32_t m_cost_kib, uint32_t t_cost,
                      uint32_t parallelism,
                      uint8_t *out, size_t outlen);

#endif
