/* Zero-dependency stub for (npl crypto) when NPL_ENABLE_TLS=OFF. */
#include "npl.h"

NplVal npl_crypto_available(NplVal unused) { (void)unused; return npl_fixnum(0); }
NplVal npl_crypto_argon2id_available(NplVal unused) { (void)unused; return npl_fixnum(0); }
NplVal npl_crypto_random_bytes(NplVal a) { (void)a; return npl_fixnum(-1); }
NplVal npl_crypto_digest(NplVal a, NplVal b, NplVal c) { (void)a;(void)b;(void)c; return npl_fixnum(-1); }
NplVal npl_crypto_hmac(NplVal a, NplVal b, NplVal c, NplVal d) { (void)a;(void)b;(void)c;(void)d; return npl_fixnum(-1); }
NplVal npl_crypto_hkdf(NplVal a, NplVal b, NplVal c, NplVal d, NplVal e) { (void)a;(void)b;(void)c;(void)d;(void)e; return npl_fixnum(-1); }
NplVal npl_crypto_pbkdf2_hmac(NplVal a, NplVal b, NplVal c, NplVal d, NplVal e) { (void)a;(void)b;(void)c;(void)d;(void)e; return npl_fixnum(-1); }
NplVal npl_crypto_argon2id(NplVal a, NplVal b, NplVal c, NplVal d, NplVal e, NplVal f) { (void)a;(void)b;(void)c;(void)d;(void)e;(void)f; return npl_fixnum(-1); }
NplVal npl_crypto_aead_encrypt(NplVal a, NplVal b, NplVal c, NplVal d, NplVal e, NplVal f) { (void)a;(void)b;(void)c;(void)d;(void)e;(void)f; return npl_fixnum(-1); }
NplVal npl_crypto_aead_decrypt(NplVal a, NplVal b, NplVal c, NplVal d, NplVal e, NplVal f) { (void)a;(void)b;(void)c;(void)d;(void)e;(void)f; return npl_fixnum(-1); }
NplVal npl_crypto_key_generate(NplVal a, NplVal b, NplVal c, NplVal d) { (void)a;(void)b;(void)c;(void)d; return npl_fixnum(-1); }
NplVal npl_crypto_public_key_from_private(NplVal a, NplVal b) { (void)a;(void)b; return npl_fixnum(-1); }
NplVal npl_crypto_sign(NplVal a, NplVal b, NplVal c, NplVal d) { (void)a;(void)b;(void)c;(void)d; return npl_fixnum(-1); }
NplVal npl_crypto_verify(NplVal a, NplVal b, NplVal c, NplVal d) { (void)a;(void)b;(void)c;(void)d; return npl_fixnum(-1); }
NplVal npl_crypto_cert_info(NplVal a, NplVal b) { (void)a;(void)b; return npl_fixnum(-1); }
