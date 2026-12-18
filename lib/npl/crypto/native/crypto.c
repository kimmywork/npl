/* (npl crypto) native backend — Mbed TLS 3.6 + RFC 8032 Ed25519 + RFC 9106 Argon2id.
 * Thread-safe per-thread CTR-DRBG, GC-safe blocking sections for KDF/keygen,
 * zero key leakage in errors/logs, key material zeroization on exit. */
#include "npl.h"
#include "crypto_ed25519.h"
#include "crypto_argon2id.h"

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "mbedtls/chachapoly.h"
#include "mbedtls/ctr_drbg.h"
#include "mbedtls/ecdsa.h"
#include "mbedtls/ecp.h"
#include "mbedtls/entropy.h"
#include "mbedtls/gcm.h"
#include "mbedtls/hkdf.h"
#include "mbedtls/md.h"
#include "mbedtls/pem.h"
#include "mbedtls/pk.h"
#include "mbedtls/pkcs5.h"
#include "mbedtls/platform_util.h"
#include "mbedtls/rsa.h"
#include "mbedtls/sha256.h"
#include "mbedtls/x509_crt.h"


static inline int is_bv(NplVal v) {
    return npl_is_ptr(v) && npl_header(v)->tag == BOX_BYTEVECTOR;
}

static inline NplBytevector *as_bv(NplVal v) {
    return (NplBytevector *)npl_header(v);
}

/* ---- Per-thread CSPRNG (zero global lock contention) ---- */
typedef struct {
    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context drbg;
} ThreadRng;

static pthread_once_t g_rng_once = PTHREAD_ONCE_INIT;
static pthread_key_t  g_rng_key;

static void rng_destroy(void *p) {
    ThreadRng *r = (ThreadRng *)p;
    if (!r) return;
    mbedtls_ctr_drbg_free(&r->drbg);
    mbedtls_entropy_free(&r->entropy);
    free(r);
}

static void rng_init_key(void) {
    pthread_key_create(&g_rng_key, rng_destroy);
}

static ThreadRng *get_thread_rng(void) {
    pthread_once(&g_rng_once, rng_init_key);
    ThreadRng *r = (ThreadRng *)pthread_getspecific(g_rng_key);
    if (r) return r;
    r = (ThreadRng *)calloc(1, sizeof(ThreadRng));
    if (!r) return NULL;
    mbedtls_entropy_init(&r->entropy);
    mbedtls_ctr_drbg_init(&r->drbg);
    const unsigned char pers[] = "npl-crypto-drbg-v1";
    if (mbedtls_ctr_drbg_seed(&r->drbg, mbedtls_entropy_func, &r->entropy,
                              pers, sizeof(pers) - 1) != 0) {
        mbedtls_ctr_drbg_free(&r->drbg);
        mbedtls_entropy_free(&r->entropy);
        free(r);
        return NULL;
    }
    pthread_setspecific(g_rng_key, r);
    return r;
}

static mbedtls_md_type_t alg_to_md(int64_t alg_id) {
    switch (alg_id) {
        case 1: return MBEDTLS_MD_SHA1;
        case 2: return MBEDTLS_MD_SHA256;
        case 3: return MBEDTLS_MD_SHA384;
        case 4: return MBEDTLS_MD_SHA512;
        default: return MBEDTLS_MD_NONE;
    }
}

/* ---- Ed25519 RFC 8410 PEM helpers ---- */
static const uint8_t ED25519_PKCS8_PREFIX[16] = {
    0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06,
    0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20
};
static const uint8_t ED25519_SPKI_PREFIX[12] = {
    0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65,
    0x70, 0x03, 0x21, 0x00
};

static int parse_ed25519_priv_pem(const uint8_t *pem, size_t pem_len, uint8_t seed[32]) {
    unsigned char *nul_buf = (unsigned char *)malloc(pem_len + 1);
    if (!nul_buf) return -1;
    memcpy(nul_buf, pem, pem_len);
    nul_buf[pem_len] = '\0';
    mbedtls_pem_context ctx;
    mbedtls_pem_init(&ctx);
    size_t use_len = 0;
    int rc = mbedtls_pem_read_buffer(&ctx,
        "-----BEGIN PRIVATE KEY-----", "-----END PRIVATE KEY-----",
        nul_buf, NULL, 0, &use_len);
    mbedtls_platform_zeroize(nul_buf, pem_len + 1);
    free(nul_buf);
    if (rc != 0) {
        mbedtls_pem_free(&ctx);
        return -1;
    }
    size_t dlen = 0;
    const unsigned char *der = mbedtls_pem_get_buffer(&ctx, &dlen);
    int ok = (dlen == 48 && memcmp(der, ED25519_PKCS8_PREFIX, 16) == 0);
    if (ok) memcpy(seed, der + 16, 32);
    mbedtls_pem_free(&ctx);
    return ok ? 0 : -1;
}

static int parse_ed25519_pub_pem(const uint8_t *pem, size_t pem_len, uint8_t pk[32]) {
    unsigned char *nul_buf = (unsigned char *)malloc(pem_len + 1);
    if (!nul_buf) return -1;
    memcpy(nul_buf, pem, pem_len);
    nul_buf[pem_len] = '\0';
    mbedtls_pem_context ctx;
    mbedtls_pem_init(&ctx);
    size_t use_len = 0;
    int rc = mbedtls_pem_read_buffer(&ctx,
        "-----BEGIN PUBLIC KEY-----", "-----END PUBLIC KEY-----",
        nul_buf, NULL, 0, &use_len);
    free(nul_buf);
    if (rc != 0) {
        mbedtls_pem_free(&ctx);
        return -1;
    }
    size_t dlen = 0;
    const unsigned char *der = mbedtls_pem_get_buffer(&ctx, &dlen);
    int ok = (dlen == 44 && memcmp(der, ED25519_SPKI_PREFIX, 12) == 0);
    if (ok) memcpy(pk, der + 12, 32);
    mbedtls_pem_free(&ctx);
    return ok ? 0 : -1;
}

static int write_ed25519_priv_pem(const uint8_t seed[32], uint8_t *out, size_t cap, size_t *olen) {
    uint8_t der[48];
    memcpy(der, ED25519_PKCS8_PREFIX, 16);
    memcpy(der + 16, seed, 32);
    int rc = mbedtls_pem_write_buffer(
        "-----BEGIN PRIVATE KEY-----\n", "-----END PRIVATE KEY-----\n",
        der, sizeof(der), out, cap, olen);
    mbedtls_platform_zeroize(der, sizeof(der));
    if (rc == 0 && *olen > 0 && out[*olen - 1] == '\0') (*olen)--;
    return rc;
}

static int write_ed25519_pub_pem(const uint8_t pk[32], uint8_t *out, size_t cap, size_t *olen) {
    uint8_t der[44];
    memcpy(der, ED25519_SPKI_PREFIX, 12);
    memcpy(der + 12, pk, 32);
    int rc = mbedtls_pem_write_buffer(
        "-----BEGIN PUBLIC KEY-----\n", "-----END PUBLIC KEY-----\n",
        der, sizeof(der), out, cap, olen);
    if (rc == 0 && *olen > 0 && out[*olen - 1] == '\0') (*olen)--;
    return rc;
}

/* ---- Exported C primitives ---- */

NplVal npl_crypto_available(NplVal unused) { (void)unused;
    return npl_fixnum(1);
}

NplVal npl_crypto_argon2id_available(NplVal unused) { (void)unused;
    return npl_fixnum(1);
}

NplVal npl_crypto_random_bytes(NplVal out_val) {
    if (!is_bv(out_val)) return npl_fixnum(-1);
    NplBytevector *out = as_bv(out_val);
    if (out->length == 0) return npl_fixnum(0);
    ThreadRng *rng = get_thread_rng();
    if (!rng) return npl_fixnum(-2);
    size_t done = 0;
    while (done < out->length) {
        size_t n = out->length - done;
        if (n > MBEDTLS_CTR_DRBG_MAX_REQUEST) n = MBEDTLS_CTR_DRBG_MAX_REQUEST;
        if (mbedtls_ctr_drbg_random(&rng->drbg, out->data + done, n) != 0)
            return npl_fixnum(-3);
        done += n;
    }
    return npl_fixnum(0);
}

NplVal npl_crypto_digest(NplVal alg_val, NplVal in_val, NplVal out_val) {
    if (!npl_is_fixnum(alg_val) || !is_bv(in_val) || !is_bv(out_val))
        return npl_fixnum(-1);
    mbedtls_md_type_t md_type = alg_to_md(npl_fixnum_value(alg_val));
    const mbedtls_md_info_t *info = mbedtls_md_info_from_type(md_type);
    if (!info) return npl_fixnum(-2);
    size_t dlen = mbedtls_md_get_size(info);
    NplBytevector *in = as_bv(in_val);
    NplBytevector *out = as_bv(out_val);
    if (out->length < dlen) return npl_fixnum(-3);
    int rc = mbedtls_md(info, in->data, in->length, out->data);
    return npl_fixnum(rc == 0 ? (int64_t)dlen : -4);
}

NplVal npl_crypto_hmac(NplVal alg_val, NplVal key_val, NplVal data_val, NplVal out_val) {
    if (!npl_is_fixnum(alg_val) || !is_bv(key_val) || !is_bv(data_val) || !is_bv(out_val))
        return npl_fixnum(-1);
    mbedtls_md_type_t md_type = alg_to_md(npl_fixnum_value(alg_val));
    const mbedtls_md_info_t *info = mbedtls_md_info_from_type(md_type);
    if (!info) return npl_fixnum(-2);
    size_t dlen = mbedtls_md_get_size(info);
    NplBytevector *key = as_bv(key_val);
    NplBytevector *data = as_bv(data_val);
    NplBytevector *out = as_bv(out_val);
    if (out->length < dlen) return npl_fixnum(-3);
    int rc = mbedtls_md_hmac(info, key->data, key->length,
                             data->data, data->length, out->data);
    return npl_fixnum(rc == 0 ? (int64_t)dlen : -4);
}

NplVal npl_crypto_hkdf(NplVal alg_val, NplVal salt_val, NplVal ikm_val,
                       NplVal info_val, NplVal out_val) {
    if (!npl_is_fixnum(alg_val) || !is_bv(ikm_val) || !is_bv(out_val))
        return npl_fixnum(-1);
    mbedtls_md_type_t md_type = alg_to_md(npl_fixnum_value(alg_val));
    const mbedtls_md_info_t *md_info = mbedtls_md_info_from_type(md_type);
    if (!md_info) return npl_fixnum(-2);
    const unsigned char *salt = NULL; size_t salt_len = 0;
    if (is_bv(salt_val)) {
        salt = as_bv(salt_val)->data;
        salt_len = as_bv(salt_val)->length;
    }
    const unsigned char *info = NULL; size_t info_len = 0;
    if (is_bv(info_val)) {
        info = as_bv(info_val)->data;
        info_len = as_bv(info_val)->length;
    }
    NplBytevector *ikm = as_bv(ikm_val);
    NplBytevector *out = as_bv(out_val);
    int rc = mbedtls_hkdf(md_info, salt, salt_len,
                          ikm->data, ikm->length,
                          info, info_len,
                          out->data, out->length);
    return npl_fixnum(rc == 0 ? (int64_t)out->length : -4);
}

NplVal npl_crypto_pbkdf2_hmac(NplVal alg_val, NplVal pwd_val, NplVal salt_val,
                              NplVal iter_val, NplVal out_val) {
    if (!npl_is_fixnum(alg_val) || !is_bv(pwd_val) || !is_bv(salt_val) ||
        !npl_is_fixnum(iter_val) || !is_bv(out_val))
        return npl_fixnum(-1);
    mbedtls_md_type_t md_type = alg_to_md(npl_fixnum_value(alg_val));
    if (md_type == MBEDTLS_MD_NONE) return npl_fixnum(-2);
    int64_t iters = npl_fixnum_value(iter_val);
    if (iters <= 0 || iters > 0x7fffffff) return npl_fixnum(-3);

    size_t pwd_len = as_bv(pwd_val)->length;
    size_t salt_len = as_bv(salt_val)->length;
    size_t out_len = as_bv(out_val)->length;
    if (out_len == 0) return npl_fixnum(-3);

    uint8_t *pwd_c = (uint8_t *)malloc(pwd_len > 0 ? pwd_len : 1);
    uint8_t *salt_c = (uint8_t *)malloc(salt_len > 0 ? salt_len : 1);
    uint8_t *out_c = (uint8_t *)malloc(out_len);
    if (!pwd_c || !salt_c || !out_c) {
        free(pwd_c); free(salt_c); free(out_c);
        return npl_fixnum(-4);
    }
    if (pwd_len > 0) memcpy(pwd_c, as_bv(pwd_val)->data, pwd_len);
    if (salt_len > 0) memcpy(salt_c, as_bv(salt_val)->data, salt_len);

    npl_gc_block_begin();
    int rc = mbedtls_pkcs5_pbkdf2_hmac_ext(md_type, pwd_c, pwd_len,
                                           salt_c, salt_len,
                                           (unsigned int)iters,
                                           (uint32_t)out_len, out_c);
    npl_gc_block_end();

    if (rc == 0) memcpy(as_bv(out_val)->data, out_c, out_len);
    mbedtls_platform_zeroize(pwd_c, pwd_len);
    mbedtls_platform_zeroize(out_c, out_len);
    free(pwd_c); free(salt_c); free(out_c);
    return npl_fixnum(rc == 0 ? (int64_t)out_len : -5);
}

NplVal npl_crypto_argon2id(NplVal pwd_val, NplVal salt_val,
                           NplVal m_val, NplVal t_val, NplVal p_val,
                           NplVal out_val) {
    if (!is_bv(pwd_val) || !is_bv(salt_val) || !npl_is_fixnum(m_val) ||
        !npl_is_fixnum(t_val) || !npl_is_fixnum(p_val) || !is_bv(out_val))
        return npl_fixnum(-1);
    int64_t m_cost = npl_fixnum_value(m_val);
    int64_t t_cost = npl_fixnum_value(t_val);
    int64_t para   = npl_fixnum_value(p_val);
    size_t pwd_len = as_bv(pwd_val)->length;
    size_t salt_len = as_bv(salt_val)->length;
    size_t out_len = as_bv(out_val)->length;
    if (m_cost < 8 || m_cost > (int64_t)UINT32_MAX ||
        t_cost < 1 || t_cost > (int64_t)UINT32_MAX ||
        para < 1 || para > 16777215 ||
        m_cost < 8 * para ||
        out_len < 4 || salt_len < 8)
        return npl_fixnum(-2);

    uint8_t *pwd_c = (uint8_t *)malloc(pwd_len > 0 ? pwd_len : 1);
    uint8_t *salt_c = (uint8_t *)malloc(salt_len);
    uint8_t *out_c = (uint8_t *)malloc(out_len);
    if (!pwd_c || !salt_c || !out_c) {
        free(pwd_c); free(salt_c); free(out_c);
        return npl_fixnum(-3);
    }
    if (pwd_len > 0) memcpy(pwd_c, as_bv(pwd_val)->data, pwd_len);
    memcpy(salt_c, as_bv(salt_val)->data, salt_len);

    npl_gc_block_begin();
    int rc = npl_argon2id_hash(pwd_c, pwd_len, salt_c, salt_len,
                               (uint32_t)m_cost, (uint32_t)t_cost,
                               (uint32_t)para, out_c, out_len);
    npl_gc_block_end();

    if (rc == 0) memcpy(as_bv(out_val)->data, out_c, out_len);
    mbedtls_platform_zeroize(pwd_c, pwd_len);
    mbedtls_platform_zeroize(out_c, out_len);
    free(pwd_c); free(salt_c); free(out_c);
    return npl_fixnum(rc == 0 ? (int64_t)out_len : -4);
}

/* AEAD: alg 1 = aes-256-gcm, alg 2 = chacha20-poly1305.
 * Output layout: ciphertext || 16-byte tag. */
NplVal npl_crypto_aead_encrypt(NplVal alg_val, NplVal key_val, NplVal nonce_val,
                               NplVal pt_val, NplVal aad_val, NplVal out_val) {
    if (!npl_is_fixnum(alg_val) || !is_bv(key_val) || !is_bv(nonce_val) ||
        !is_bv(pt_val) || !is_bv(out_val))
        return npl_fixnum(-1);
    int64_t alg = npl_fixnum_value(alg_val);
    NplBytevector *key = as_bv(key_val);
    NplBytevector *nonce = as_bv(nonce_val);
    NplBytevector *pt = as_bv(pt_val);
    NplBytevector *out = as_bv(out_val);
    const uint8_t *aad = is_bv(aad_val) ? as_bv(aad_val)->data : NULL;
    size_t aad_len = is_bv(aad_val) ? as_bv(aad_val)->length : 0;

    if (key->length != 32 || nonce->length != 12) return npl_fixnum(-2);
    if (out->length < pt->length + 16) return npl_fixnum(-3);

    int rc = -1;
    if (alg == 1) {
        mbedtls_gcm_context gcm;
        mbedtls_gcm_init(&gcm);
        rc = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, key->data, 256);
        if (rc == 0) {
            rc = mbedtls_gcm_crypt_and_tag(&gcm, MBEDTLS_GCM_ENCRYPT,
                pt->length, nonce->data, nonce->length,
                aad, aad_len, pt->data, out->data,
                16, out->data + pt->length);
        }
        mbedtls_gcm_free(&gcm);
    } else if (alg == 2) {
        mbedtls_chachapoly_context cc;
        mbedtls_chachapoly_init(&cc);
        rc = mbedtls_chachapoly_setkey(&cc, key->data);
        if (rc == 0) {
            rc = mbedtls_chachapoly_encrypt_and_tag(&cc,
                pt->length, nonce->data, aad, aad_len,
                pt->data, out->data, out->data + pt->length);
        }
        mbedtls_chachapoly_free(&cc);
    } else {
        return npl_fixnum(-4);
    }
    return npl_fixnum(rc == 0 ? (int64_t)(pt->length + 16) : -5);
}

NplVal npl_crypto_aead_decrypt(NplVal alg_val, NplVal key_val, NplVal nonce_val,
                               NplVal ct_val, NplVal aad_val, NplVal out_val) {
    if (!npl_is_fixnum(alg_val) || !is_bv(key_val) || !is_bv(nonce_val) ||
        !is_bv(ct_val) || !is_bv(out_val))
        return npl_fixnum(-1);
    int64_t alg = npl_fixnum_value(alg_val);
    NplBytevector *key = as_bv(key_val);
    NplBytevector *nonce = as_bv(nonce_val);
    NplBytevector *ct = as_bv(ct_val);
    NplBytevector *out = as_bv(out_val);
    const uint8_t *aad = is_bv(aad_val) ? as_bv(aad_val)->data : NULL;
    size_t aad_len = is_bv(aad_val) ? as_bv(aad_val)->length : 0;

    if (key->length != 32 || nonce->length != 12) return npl_fixnum(-2);
    if (ct->length < 16) return npl_fixnum(-10);
    size_t pt_len = ct->length - 16;
    if (out->length < pt_len) return npl_fixnum(-3);

    int rc = -1;
    if (alg == 1) {
        mbedtls_gcm_context gcm;
        mbedtls_gcm_init(&gcm);
        rc = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, key->data, 256);
        if (rc == 0) {
            rc = mbedtls_gcm_auth_decrypt(&gcm, pt_len,
                nonce->data, nonce->length, aad, aad_len,
                ct->data + pt_len, 16, ct->data, out->data);
        }
        mbedtls_gcm_free(&gcm);
    } else if (alg == 2) {
        mbedtls_chachapoly_context cc;
        mbedtls_chachapoly_init(&cc);
        rc = mbedtls_chachapoly_setkey(&cc, key->data);
        if (rc == 0) {
            rc = mbedtls_chachapoly_auth_decrypt(&cc, pt_len,
                nonce->data, aad, aad_len,
                ct->data + pt_len, ct->data, out->data);
        }
        mbedtls_chachapoly_free(&cc);
    } else {
        return npl_fixnum(-4);
    }
    if (rc != 0) {
        if (pt_len > 0) mbedtls_platform_zeroize(out->data, pt_len);
        return npl_fixnum(-10); /* auth failure */
    }
    return npl_fixnum((int64_t)pt_len);
}

/* Asymmetric key generation: kind 1 = rsa, 2 = ecdsa-p256, 3 = ed25519.
 * Returns (priv_len << 20) | pub_len, or < 0 on error. */
NplVal npl_crypto_key_generate(NplVal kind_val, NplVal bits_val,
                               NplVal priv_out_val, NplVal pub_out_val) {
    if (!npl_is_fixnum(kind_val) || !npl_is_fixnum(bits_val) ||
        !is_bv(priv_out_val) || !is_bv(pub_out_val))
        return npl_fixnum(-1);
    int64_t kind = npl_fixnum_value(kind_val);
    int64_t bits = npl_fixnum_value(bits_val);
    ThreadRng *rng = get_thread_rng();
    if (!rng) return npl_fixnum(-2);

    size_t priv_cap = as_bv(priv_out_val)->length;
    size_t pub_cap  = as_bv(pub_out_val)->length;
    uint8_t *priv_buf = (uint8_t *)calloc(1, priv_cap);
    uint8_t *pub_buf  = (uint8_t *)calloc(1, pub_cap);
    if (!priv_buf || !pub_buf) {
        free(priv_buf); free(pub_buf);
        return npl_fixnum(-3);
    }

    int rc = -1;
    size_t priv_len = 0, pub_len = 0;

    if (kind == 3) {
        /* Ed25519 */
        uint8_t seed[32], pk[32];
        rc = mbedtls_ctr_drbg_random(&rng->drbg, seed, 32);
        if (rc == 0) {
            npl_ed25519_publickey(seed, pk);
            rc = write_ed25519_priv_pem(seed, priv_buf, priv_cap, &priv_len);
            if (rc == 0) rc = write_ed25519_pub_pem(pk, pub_buf, pub_cap, &pub_len);
        }
        mbedtls_platform_zeroize(seed, sizeof(seed));
    } else if (kind == 1 || kind == 2) {
        if (kind == 1 && bits != 2048 && bits != 3072 && bits != 4096) {
            free(priv_buf); free(pub_buf);
            return npl_fixnum(-4);
        }
        npl_gc_block_begin();
        mbedtls_pk_context pk;
        mbedtls_pk_init(&pk);
        if (kind == 1) {
            rc = mbedtls_pk_setup(&pk, mbedtls_pk_info_from_type(MBEDTLS_PK_RSA));
            if (rc == 0) {
                rc = mbedtls_rsa_gen_key(mbedtls_pk_rsa(pk),
                    mbedtls_ctr_drbg_random, &rng->drbg, (unsigned int)bits, 65537);
            }
        } else {
            rc = mbedtls_pk_setup(&pk, mbedtls_pk_info_from_type(MBEDTLS_PK_ECKEY));
            if (rc == 0) {
                rc = mbedtls_ecp_gen_key(MBEDTLS_ECP_DP_SECP256R1,
                    mbedtls_pk_ec(pk), mbedtls_ctr_drbg_random, &rng->drbg);
            }
        }
        if (rc == 0) {
            rc = mbedtls_pk_write_key_pem(&pk, priv_buf, priv_cap);
            if (rc == 0) priv_len = strlen((char *)priv_buf);
        }
        if (rc == 0) {
            rc = mbedtls_pk_write_pubkey_pem(&pk, pub_buf, pub_cap);
            if (rc == 0) pub_len = strlen((char *)pub_buf);
        }
        mbedtls_pk_free(&pk);
        npl_gc_block_end();
    } else {
        free(priv_buf); free(pub_buf);
        return npl_fixnum(-4);
    }

    if (rc == 0) {
        memcpy(as_bv(priv_out_val)->data, priv_buf, priv_len);
        memcpy(as_bv(pub_out_val)->data, pub_buf, pub_len);
    }
    mbedtls_platform_zeroize(priv_buf, priv_cap);
    free(priv_buf);
    free(pub_buf);
    if (rc != 0) return npl_fixnum(-5);
    return npl_fixnum(((int64_t)priv_len << 20) | (int64_t)pub_len);
}

NplVal npl_crypto_public_key_from_private(NplVal priv_val, NplVal pub_out_val) {
    if (!is_bv(priv_val) || !is_bv(pub_out_val)) return npl_fixnum(-1);
    NplBytevector *priv = as_bv(priv_val);
    NplBytevector *pub_out = as_bv(pub_out_val);

    /* Try Ed25519 PKCS#8 first */
    uint8_t seed[32];
    if (parse_ed25519_priv_pem(priv->data, priv->length, seed) == 0) {
        uint8_t pk[32];
        npl_ed25519_publickey(seed, pk);
        mbedtls_platform_zeroize(seed, sizeof(seed));
        size_t olen = 0;
        int rc = write_ed25519_pub_pem(pk, pub_out->data, pub_out->length, &olen);
        return npl_fixnum(rc == 0 ? (int64_t)olen : -3);
    }

    ThreadRng *rng = get_thread_rng();
    if (!rng) return npl_fixnum(-2);
    unsigned char *nul = (unsigned char *)malloc(priv->length + 1);
    if (!nul) return npl_fixnum(-2);
    memcpy(nul, priv->data, priv->length);
    nul[priv->length] = '\0';

    mbedtls_pk_context pk;
    mbedtls_pk_init(&pk);
    int rc = mbedtls_pk_parse_key(&pk, nul, priv->length + 1, NULL, 0,
                                  mbedtls_ctr_drbg_random, &rng->drbg);
    mbedtls_platform_zeroize(nul, priv->length + 1);
    free(nul);
    if (rc != 0) {
        mbedtls_pk_free(&pk);
        return npl_fixnum(-4);
    }
    rc = mbedtls_pk_write_pubkey_pem(&pk, pub_out->data, pub_out->length);
    mbedtls_pk_free(&pk);
    if (rc != 0) return npl_fixnum(-5);
    return npl_fixnum((int64_t)strlen((char *)pub_out->data));
}

/* Sign: alg 1 = rsa-pkcs1-sha256, 2 = rsa-pss-sha256, 3 = ecdsa-p256-sha256, 4 = ed25519 */
NplVal npl_crypto_sign(NplVal alg_val, NplVal priv_val, NplVal data_val, NplVal sig_out_val) {
    if (!npl_is_fixnum(alg_val) || !is_bv(priv_val) || !is_bv(data_val) || !is_bv(sig_out_val))
        return npl_fixnum(-1);
    int64_t alg = npl_fixnum_value(alg_val);
    NplBytevector *priv = as_bv(priv_val);
    NplBytevector *data = as_bv(data_val);
    NplBytevector *sig_out = as_bv(sig_out_val);

    if (alg == 4) {
        if (sig_out->length < 64) return npl_fixnum(-3);
        uint8_t seed[32], pk[32];
        if (parse_ed25519_priv_pem(priv->data, priv->length, seed) != 0)
            return npl_fixnum(-4);
        npl_ed25519_publickey(seed, pk);
        npl_ed25519_sign(data->data, data->length, seed, pk, sig_out->data);
        mbedtls_platform_zeroize(seed, sizeof(seed));
        return npl_fixnum(64);
    }

    ThreadRng *rng = get_thread_rng();
    if (!rng) return npl_fixnum(-2);
    unsigned char *nul = (unsigned char *)malloc(priv->length + 1);
    if (!nul) return npl_fixnum(-2);
    memcpy(nul, priv->data, priv->length);
    nul[priv->length] = '\0';

    mbedtls_pk_context pk;
    mbedtls_pk_init(&pk);
    int rc = mbedtls_pk_parse_key(&pk, nul, priv->length + 1, NULL, 0,
                                  mbedtls_ctr_drbg_random, &rng->drbg);
    mbedtls_platform_zeroize(nul, priv->length + 1);
    free(nul);
    if (rc != 0) {
        mbedtls_pk_free(&pk);
        return npl_fixnum(-4);
    }

    uint8_t hash[32];
    mbedtls_sha256(data->data, data->length, hash, 0);
    size_t sig_len = 0;

    if (alg == 1) {
        if (mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) { rc = -1; }
        else {
            mbedtls_rsa_set_padding(mbedtls_pk_rsa(pk), MBEDTLS_RSA_PKCS_V15, MBEDTLS_MD_SHA256);
            rc = mbedtls_pk_sign(&pk, MBEDTLS_MD_SHA256, hash, 32,
                                 sig_out->data, sig_out->length, &sig_len,
                                 mbedtls_ctr_drbg_random, &rng->drbg);
        }
    } else if (alg == 2) {
        if (mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) { rc = -1; }
        else {
            mbedtls_pk_rsassa_pss_options opts = { MBEDTLS_MD_SHA256, MBEDTLS_RSA_SALT_LEN_ANY };
            rc = mbedtls_pk_sign_ext(MBEDTLS_PK_RSASSA_PSS, &pk, MBEDTLS_MD_SHA256,
                                     hash, 32, sig_out->data, sig_out->length, &sig_len,
                                     mbedtls_ctr_drbg_random, &rng->drbg);
            (void)opts;
        }
    } else if (alg == 3) {
        if (mbedtls_pk_get_type(&pk) != MBEDTLS_PK_ECKEY) { rc = -1; }
        else {
            rc = mbedtls_pk_sign(&pk, MBEDTLS_MD_SHA256, hash, 32,
                                 sig_out->data, sig_out->length, &sig_len,
                                 mbedtls_ctr_drbg_random, &rng->drbg);
        }
    } else {
        rc = -1;
    }

    mbedtls_pk_free(&pk);
    return npl_fixnum(rc == 0 ? (int64_t)sig_len : -5);
}

/* Verify: returns 1 valid, 0 invalid signature, < 0 malformed key/algorithm. */
NplVal npl_crypto_verify(NplVal alg_val, NplVal pub_val, NplVal data_val, NplVal sig_val) {
    if (!npl_is_fixnum(alg_val) || !is_bv(pub_val) || !is_bv(data_val) || !is_bv(sig_val))
        return npl_fixnum(-1);
    int64_t alg = npl_fixnum_value(alg_val);
    NplBytevector *pub = as_bv(pub_val);
    NplBytevector *data = as_bv(data_val);
    NplBytevector *sig = as_bv(sig_val);

    if (alg == 4) {
        uint8_t pk[32];
        if (parse_ed25519_pub_pem(pub->data, pub->length, pk) != 0)
            return npl_fixnum(-4);
        if (sig->length != 64) return npl_fixnum(0);
        return npl_fixnum(npl_ed25519_verify(data->data, data->length, pk, sig->data));
    }

    unsigned char *nul = (unsigned char *)malloc(pub->length + 1);
    if (!nul) return npl_fixnum(-2);
    memcpy(nul, pub->data, pub->length);
    nul[pub->length] = '\0';

    mbedtls_pk_context pk;
    mbedtls_pk_init(&pk);
    int rc = mbedtls_pk_parse_public_key(&pk, nul, pub->length + 1);
    free(nul);
    if (rc != 0) {
        mbedtls_pk_free(&pk);
        return npl_fixnum(-4);
    }

    uint8_t hash[32];
    mbedtls_sha256(data->data, data->length, hash, 0);

    if (alg == 1) {
        if (mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) {
            mbedtls_pk_free(&pk);
            return npl_fixnum(-4);
        }
        mbedtls_rsa_set_padding(mbedtls_pk_rsa(pk), MBEDTLS_RSA_PKCS_V15, MBEDTLS_MD_SHA256);
        rc = mbedtls_pk_verify(&pk, MBEDTLS_MD_SHA256, hash, 32, sig->data, sig->length);
    } else if (alg == 2) {
        if (mbedtls_pk_get_type(&pk) != MBEDTLS_PK_RSA) {
            mbedtls_pk_free(&pk);
            return npl_fixnum(-4);
        }
        mbedtls_pk_rsassa_pss_options opts = { MBEDTLS_MD_SHA256, MBEDTLS_RSA_SALT_LEN_ANY };
        rc = mbedtls_pk_verify_ext(MBEDTLS_PK_RSASSA_PSS, &opts, &pk,
                                   MBEDTLS_MD_SHA256, hash, 32, sig->data, sig->length);
    } else if (alg == 3) {
        if (mbedtls_pk_get_type(&pk) != MBEDTLS_PK_ECKEY) {
            mbedtls_pk_free(&pk);
            return npl_fixnum(-4);
        }
        rc = mbedtls_pk_verify(&pk, MBEDTLS_MD_SHA256, hash, 32, sig->data, sig->length);
    } else {
        mbedtls_pk_free(&pk);
        return npl_fixnum(-4);
    }

    mbedtls_pk_free(&pk);
    return npl_fixnum(rc == 0 ? 1 : 0);
}

/* Certificate info: packs 7 NUL-terminated fields into out_bv:
 * subject, issuer, not-before, not-after, san (newline-sep), key-type, public-key-pem */
static int append_field(uint8_t *buf, size_t cap, size_t *pos, const char *s) {
    size_t len = strlen(s);
    if (*pos + len + 1 > cap) return -1;
    memcpy(buf + *pos, s, len);
    *pos += len;
    buf[(*pos)++] = '\0';
    return 0;
}

NplVal npl_crypto_cert_info(NplVal pem_val, NplVal out_val) {
    if (!is_bv(pem_val) || !is_bv(out_val)) return npl_fixnum(-1);
    NplBytevector *pem = as_bv(pem_val);
    NplBytevector *out = as_bv(out_val);

    unsigned char *nul = (unsigned char *)malloc(pem->length + 1);
    if (!nul) return npl_fixnum(-2);
    memcpy(nul, pem->data, pem->length);
    nul[pem->length] = '\0';

    mbedtls_x509_crt crt;
    mbedtls_x509_crt_init(&crt);
    int rc = mbedtls_x509_crt_parse(&crt, nul, pem->length + 1);
    free(nul);
    if (rc != 0) {
        mbedtls_x509_crt_free(&crt);
        return npl_fixnum(-3);
    }

    char subj[512] = {0}, iss[512] = {0}, nb[32] = {0}, na[32] = {0};
    char sans[1024] = {0};
    unsigned char pub_pem[4096] = {0};

    mbedtls_x509_dn_gets(subj, sizeof(subj), &crt.subject);
    mbedtls_x509_dn_gets(iss, sizeof(iss), &crt.issuer);
    snprintf(nb, sizeof(nb), "%04d-%02d-%02dT%02d:%02d:%02dZ",
             crt.valid_from.year, crt.valid_from.mon, crt.valid_from.day,
             crt.valid_from.hour, crt.valid_from.min, crt.valid_from.sec);
    snprintf(na, sizeof(na), "%04d-%02d-%02dT%02d:%02d:%02dZ",
             crt.valid_to.year, crt.valid_to.mon, crt.valid_to.day,
             crt.valid_to.hour, crt.valid_to.min, crt.valid_to.sec);

    /* Extract SAN DNS names */
    size_t san_pos = 0;
    const mbedtls_x509_sequence *cur = &crt.subject_alt_names;
    while (cur != NULL && cur->buf.len > 0) {
        mbedtls_x509_subject_alternative_name san;
        if (mbedtls_x509_parse_subject_alt_name(&cur->buf, &san) == 0) {
            if (san.type == MBEDTLS_X509_SAN_DNS_NAME) {
                size_t n = san.san.unstructured_name.len;
                if (san_pos + n + 2 < sizeof(sans)) {
                    if (san_pos > 0) sans[san_pos++] = '\n';
                    memcpy(sans + san_pos, san.san.unstructured_name.p, n);
                    san_pos += n;
                    sans[san_pos] = '\0';
                }
            }
            mbedtls_x509_free_subject_alt_name(&san);
        }
        cur = cur->next;
    }

    const char *kt = "unknown";
    mbedtls_pk_type_t pt = mbedtls_pk_get_type(&crt.pk);
    if (pt == MBEDTLS_PK_RSA || pt == MBEDTLS_PK_RSASSA_PSS) kt = "rsa";
    else if (pt == MBEDTLS_PK_ECKEY || pt == MBEDTLS_PK_ECDSA) kt = "ecdsa";

    (void)mbedtls_pk_write_pubkey_pem(&crt.pk, pub_pem, sizeof(pub_pem));
    mbedtls_x509_crt_free(&crt);

    size_t pos = 0;
    if (append_field(out->data, out->length, &pos, subj) != 0 ||
        append_field(out->data, out->length, &pos, iss) != 0 ||
        append_field(out->data, out->length, &pos, nb) != 0 ||
        append_field(out->data, out->length, &pos, na) != 0 ||
        append_field(out->data, out->length, &pos, sans) != 0 ||
        append_field(out->data, out->length, &pos, kt) != 0 ||
        append_field(out->data, out->length, &pos, (char *)pub_pem) != 0) {
        return npl_fixnum(-4);
    }
    return npl_fixnum((int64_t)pos);
}
