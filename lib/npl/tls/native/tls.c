/*
 * tls.c — Memory-BIO TLS 1.2/1.3 client engine for (npl tls) over Mbed TLS 3.6.
 *
 * Pure crypto/state-machine boundary: no socket syscalls, no blocking I/O,
 * and no dependency on libnpl_net or the NPL runtime allocator. The Scheme
 * wrapper in lib/npl/tls.sld drives all network I/O over (npl net)'s
 * nonblocking <tcp-socket> (parking virtual threads on io-poller and honoring
 * socket-timeout) and pumps ciphertext through npl_tls_feed / npl_tls_drain.
 */
#define _POSIX_C_SOURCE 200809L

#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0602
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <wincrypt.h>
#endif

#include "npl.h"

#include <mbedtls/ctr_drbg.h>
#include <mbedtls/entropy.h>
#include <mbedtls/error.h>
#include <mbedtls/ssl.h>
#include <mbedtls/version.h>
#include <mbedtls/x509_crt.h>
#include <psa/crypto.h>

#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* Return code conventions shared with lib/npl/tls.sld:
 *   >= 0  : success / byte count
 *   -1    : WANT_READ  (caller must read ciphertext from peer and feed)
 *   -2    : WANT_WRITE (caller must drain outgoing ciphertext to peer)
 *   -3    : invalid argument / stale handle
 *   -4    : out of memory
 *   <= -100 : Mbed TLS error code (mbedtls_rc - 1000, or raw negative <= -0x1000)
 */
#define NPL_TLS_WANT_READ   (-1)
#define NPL_TLS_WANT_WRITE  (-2)
#define NPL_TLS_BAD_ARG     (-3)
#define NPL_TLS_OOM         (-4)
#define NPL_TLS_UNSUPPORTED (-99)

#define TLS_HANDLE_IDX(h)      ((int)((h) & 0xFFFFF))
#define TLS_HANDLE_GEN(h)      ((uint64_t)(h) >> 20)
#define TLS_MAKE_HANDLE(g, i)  ((int64_t)(((g) << 20) | (uint64_t)(i)))

/* ---- Dynamic byte queue for memory BIO ---- */

typedef struct {
    unsigned char *data;
    size_t head;
    size_t tail;
    size_t cap;
} BioQueue;

static void bio_queue_init(BioQueue *q)
{
    q->data = NULL;
    q->head = 0;
    q->tail = 0;
    q->cap = 0;
}

static void bio_queue_free(BioQueue *q)
{
    free(q->data);
    q->data = NULL;
    q->head = 0;
    q->tail = 0;
    q->cap = 0;
}

static size_t bio_queue_len(const BioQueue *q)
{
    return q->tail - q->head;
}

static int bio_queue_push(BioQueue *q, const unsigned char *src, size_t len)
{
    if (len == 0) return 0;
    size_t used = q->tail - q->head;
    if (len > SIZE_MAX - used) return -1;
    if (q->cap - q->tail < len) {
        if (q->head > 0) {
            if (used > 0) memmove(q->data, q->data + q->head, used);
            q->head = 0;
            q->tail = used;
        }
        if (q->cap - q->tail < len) {
            size_t need = used + len;
            size_t new_cap = q->cap ? q->cap : 4096;
            while (new_cap < need) {
                if (new_cap > SIZE_MAX / 2) {
                    new_cap = need;
                    break;
                }
                new_cap *= 2;
            }
            unsigned char *grown = (unsigned char *)realloc(q->data, new_cap);
            if (!grown) return -1;
            q->data = grown;
            q->cap = new_cap;
        }
    }
    memcpy(q->data + q->tail, src, len);
    q->tail += len;
    return 0;
}

static size_t bio_queue_pop(BioQueue *q, unsigned char *dst, size_t max_len)
{
    size_t avail = q->tail - q->head;
    size_t take = avail < max_len ? avail : max_len;
    if (take > 0) {
        memcpy(dst, q->data + q->head, take);
        q->head += take;
        if (q->head == q->tail) {
            q->head = 0;
            q->tail = 0;
        }
    }
    return take;
}

/* ---- Handle tables ---- */

typedef struct {
    uint64_t gen;
    mbedtls_x509_crt ca_chain;
    int verify;
    int ca_count;
} NplTlsConfig;

typedef struct {
    uint64_t gen;
    mbedtls_ssl_context ssl;
    mbedtls_ssl_config conf;
    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context ctr_drbg;
    mbedtls_x509_crt ca_copy;
    int has_ca;
    int verify;
    BioQueue in_q;
    BioQueue out_q;
} NplTlsSession;

static pthread_once_t g_psa_once = PTHREAD_ONCE_INIT;
static int g_psa_ok = 0;

static void init_psa_once(void)
{
    if (psa_crypto_init() == PSA_SUCCESS) g_psa_ok = 1;
}

static pthread_mutex_t g_tls_lock = PTHREAD_MUTEX_INITIALIZER;
static NplTlsConfig **g_configs = NULL;
static int g_configs_cap = 0;
static NplTlsSession **g_sessions = NULL;
static int g_sessions_cap = 0;
static uint64_t g_next_gen = 1;

static int64_t config_alloc_locked(NplTlsConfig *cfg)
{
    uint64_t gen = g_next_gen++;
    cfg->gen = gen;
    for (int i = 1; i < g_configs_cap; i++) {
        if (!g_configs[i]) {
            g_configs[i] = cfg;
            return TLS_MAKE_HANDLE(gen, i);
        }
    }
    int old_cap = g_configs_cap;
    int new_cap = old_cap == 0 ? 16 : old_cap * 2;
    NplTlsConfig **grown =
        (NplTlsConfig **)calloc((size_t)new_cap, sizeof(NplTlsConfig *));
    if (!grown) return 0;
    if (g_configs) {
        memcpy(grown, g_configs, (size_t)old_cap * sizeof(NplTlsConfig *));
        free(g_configs);
    }
    g_configs = grown;
    g_configs_cap = new_cap;
    int idx = old_cap > 0 ? old_cap : 1;
    g_configs[idx] = cfg;
    return TLS_MAKE_HANDLE(gen, idx);
}

static NplTlsConfig *config_lookup_locked(int64_t handle)
{
    if (handle <= 0) return NULL;
    int idx = TLS_HANDLE_IDX(handle);
    uint64_t gen = TLS_HANDLE_GEN(handle);
    if (idx <= 0 || idx >= g_configs_cap || !g_configs[idx] ||
        g_configs[idx]->gen != gen)
        return NULL;
    return g_configs[idx];
}

static int64_t session_alloc_locked(NplTlsSession *s)
{
    uint64_t gen = g_next_gen++;
    s->gen = gen;
    for (int i = 1; i < g_sessions_cap; i++) {
        if (!g_sessions[i]) {
            g_sessions[i] = s;
            return TLS_MAKE_HANDLE(gen, i);
        }
    }
    int old_cap = g_sessions_cap;
    int new_cap = old_cap == 0 ? 32 : old_cap * 2;
    NplTlsSession **grown =
        (NplTlsSession **)calloc((size_t)new_cap, sizeof(NplTlsSession *));
    if (!grown) return 0;
    if (g_sessions) {
        memcpy(grown, g_sessions, (size_t)old_cap * sizeof(NplTlsSession *));
        free(g_sessions);
    }
    g_sessions = grown;
    g_sessions_cap = new_cap;
    int idx = old_cap > 0 ? old_cap : 1;
    g_sessions[idx] = s;
    return TLS_MAKE_HANDLE(gen, idx);
}

static NplTlsSession *session_lookup_locked(int64_t handle)
{
    if (handle <= 0) return NULL;
    int idx = TLS_HANDLE_IDX(handle);
    uint64_t gen = TLS_HANDLE_GEN(handle);
    if (idx <= 0 || idx >= g_sessions_cap || !g_sessions[idx] ||
        g_sessions[idx]->gen != gen)
        return NULL;
    return g_sessions[idx];
}

static void session_destroy(NplTlsSession *s)
{
    if (!s) return;
    mbedtls_ssl_free(&s->ssl);
    mbedtls_ssl_config_free(&s->conf);
    mbedtls_ctr_drbg_free(&s->ctr_drbg);
    mbedtls_entropy_free(&s->entropy);
    mbedtls_x509_crt_free(&s->ca_copy);
    bio_queue_free(&s->in_q);
    bio_queue_free(&s->out_q);
    free(s);
}

/* ---- Value helpers ---- */

static const NplBytevector *bv_const(NplVal v)
{
    if (!npl_is_ptr(v) || npl_header(v)->tag != BOX_BYTEVECTOR) return NULL;
    return (const NplBytevector *)npl_header(v);
}

static NplBytevector *bv_mut(NplVal v)
{
    if (!npl_is_ptr(v) || npl_header(v)->tag != BOX_BYTEVECTOR ||
        (npl_header(v)->flags & NPL_FLAG_LITERAL))
        return NULL;
    return (NplBytevector *)npl_header(v);
}

static int translate_mbedtls_rc(int rc)
{
    if (rc == MBEDTLS_ERR_SSL_WANT_READ) return NPL_TLS_WANT_READ;
    if (rc == MBEDTLS_ERR_SSL_WANT_WRITE) return NPL_TLS_WANT_WRITE;
    return rc;
}

/* ---- Memory BIO callbacks ---- */

static int bio_send_cb(void *ctx, const unsigned char *buf, size_t len)
{
    NplTlsSession *s = (NplTlsSession *)ctx;
    if (bio_queue_push(&s->out_q, buf, len) != 0)
        return MBEDTLS_ERR_SSL_ALLOC_FAILED;
    return (int)len;
}

static int bio_recv_cb(void *ctx, unsigned char *buf, size_t len)
{
    NplTlsSession *s = (NplTlsSession *)ctx;
    size_t got = bio_queue_pop(&s->in_q, buf, len);
    if (got == 0) return MBEDTLS_ERR_SSL_WANT_READ;
    return (int)got;
}

/* ---- Exported primitives ---- */

NplVal npl_tls_available(NplVal ignored)
{
    (void)ignored;
    return npl_true();
}

NplVal npl_tls_version(NplVal buf_val)
{
    NplBytevector *bv = bv_mut(buf_val);
    if (!bv) return npl_fixnum(NPL_TLS_BAD_ARG);
    char ver[32];
    mbedtls_version_get_string(ver);
    size_t len = strlen(ver);
    if (bv->length < len) return npl_fixnum(NPL_TLS_BAD_ARG);
    memcpy(bv->data, ver, len);
    return npl_fixnum((int64_t)len);
}

NplVal npl_tls_config_new(NplVal ignored)
{
    (void)ignored;
    pthread_once(&g_psa_once, init_psa_once);
    if (!g_psa_ok) return npl_fixnum(NPL_TLS_OOM);
    NplTlsConfig *cfg = (NplTlsConfig *)calloc(1, sizeof(NplTlsConfig));
    if (!cfg) return npl_fixnum(NPL_TLS_OOM);
    mbedtls_x509_crt_init(&cfg->ca_chain);
    cfg->verify = 1;
    cfg->ca_count = 0;

    pthread_mutex_lock(&g_tls_lock);
    int64_t handle = config_alloc_locked(cfg);
    pthread_mutex_unlock(&g_tls_lock);
    if (handle == 0) {
        mbedtls_x509_crt_free(&cfg->ca_chain);
        free(cfg);
        return npl_fixnum(NPL_TLS_OOM);
    }
    return npl_fixnum(handle);
}

NplVal npl_tls_config_free(NplVal cfg_val)
{
    if (!npl_is_fixnum(cfg_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    int64_t handle = npl_fixnum_value(cfg_val);
    NplTlsConfig *cfg = NULL;
    pthread_mutex_lock(&g_tls_lock);
    cfg = config_lookup_locked(handle);
    if (cfg) g_configs[TLS_HANDLE_IDX(handle)] = NULL;
    pthread_mutex_unlock(&g_tls_lock);
    if (!cfg) return npl_fixnum(NPL_TLS_BAD_ARG);
    mbedtls_x509_crt_free(&cfg->ca_chain);
    free(cfg);
    return npl_fixnum(0);
}

NplVal npl_tls_config_set_verify(NplVal cfg_val, NplVal verify_val)
{
    if (!npl_is_fixnum(cfg_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    int verify = npl_is_false(verify_val) ? 0 : 1;
    pthread_mutex_lock(&g_tls_lock);
    NplTlsConfig *cfg = config_lookup_locked(npl_fixnum_value(cfg_val));
    if (!cfg) {
        pthread_mutex_unlock(&g_tls_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    cfg->verify = verify;
    pthread_mutex_unlock(&g_tls_lock);
    return npl_fixnum(0);
}

NplVal npl_tls_config_add_ca_pem(NplVal cfg_val, NplVal pem_val)
{
    if (!npl_is_fixnum(cfg_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    const NplBytevector *bv = bv_const(pem_val);
    if (!bv || bv->length == 0) return npl_fixnum(NPL_TLS_BAD_ARG);

    /* mbedtls_x509_crt_parse requires a trailing NUL byte for PEM input. */
    unsigned char *copy = (unsigned char *)malloc(bv->length + 1);
    if (!copy) return npl_fixnum(NPL_TLS_OOM);
    memcpy(copy, bv->data, bv->length);
    copy[bv->length] = '\0';

    pthread_mutex_lock(&g_tls_lock);
    NplTlsConfig *cfg = config_lookup_locked(npl_fixnum_value(cfg_val));
    if (!cfg) {
        pthread_mutex_unlock(&g_tls_lock);
        free(copy);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    int rc = mbedtls_x509_crt_parse(&cfg->ca_chain, copy, bv->length + 1);
    if (rc >= 0) cfg->ca_count++;
    pthread_mutex_unlock(&g_tls_lock);
    free(copy);
    if (rc < 0) return npl_fixnum(rc);
    return npl_fixnum(0);
}

#ifndef _WIN32
static int load_posix_system_ca_locked(NplTlsConfig *cfg)
{
    int loaded = 0;
    const char *env_file = getenv("SSL_CERT_FILE");
    if (env_file && *env_file) {
        if (mbedtls_x509_crt_parse_file(&cfg->ca_chain, env_file) >= 0) {
            cfg->ca_count++;
            loaded = 1;
        }
    }
    const char *env_dir = getenv("SSL_CERT_DIR");
    if (env_dir && *env_dir) {
        if (mbedtls_x509_crt_parse_path(&cfg->ca_chain, env_dir) >= 0) {
            cfg->ca_count++;
            loaded = 1;
        }
    }
    if (loaded) return 0;

    static const char *const ca_files[] = {
        "/etc/ssl/certs/ca-certificates.crt", /* Debian / Ubuntu / Gentoo */
        "/etc/pki/tls/certs/ca-bundle.crt",   /* Fedora / RHEL / CentOS */
        "/etc/ssl/ca-bundle.pem",             /* OpenSUSE */
        "/etc/ssl/cert.pem",                  /* macOS / Alpine / FreeBSD */
        NULL
    };
    for (int i = 0; ca_files[i]; i++) {
        if (mbedtls_x509_crt_parse_file(&cfg->ca_chain, ca_files[i]) >= 0) {
            cfg->ca_count++;
            return 0;
        }
    }
    if (mbedtls_x509_crt_parse_path(&cfg->ca_chain, "/etc/ssl/certs") >= 0) {
        cfg->ca_count++;
        return 0;
    }
    return MBEDTLS_ERR_X509_FILE_IO_ERROR;
}
#else
static int load_win32_system_ca_locked(NplTlsConfig *cfg)
{
    HCERTSTORE store = CertOpenSystemStoreW(0, L"ROOT");
    if (!store) return MBEDTLS_ERR_X509_FILE_IO_ERROR;
    int added = 0;
    PCCERT_CONTEXT cert = NULL;
    while ((cert = CertEnumCertificatesInStore(store, cert)) != NULL) {
        if (cert->dwCertEncodingType & X509_ASN_ENCODING) {
            if (mbedtls_x509_crt_parse_der(&cfg->ca_chain,
                                           cert->pbCertEncoded,
                                           cert->cbCertEncoded) == 0)
                added++;
        }
    }
    CertCloseStore(store, 0);
    if (added > 0) {
        cfg->ca_count += added;
        return 0;
    }
    return MBEDTLS_ERR_X509_FILE_IO_ERROR;
}
#endif

NplVal npl_tls_config_load_system_ca(NplVal cfg_val)
{
    if (!npl_is_fixnum(cfg_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    pthread_mutex_lock(&g_tls_lock);
    NplTlsConfig *cfg = config_lookup_locked(npl_fixnum_value(cfg_val));
    if (!cfg) {
        pthread_mutex_unlock(&g_tls_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
#ifdef _WIN32
    int rc = load_win32_system_ca_locked(cfg);
#else
    int rc = load_posix_system_ca_locked(cfg);
#endif
    pthread_mutex_unlock(&g_tls_lock);
    return npl_fixnum(rc);
}

/* Clone the parsed DER certificates from a config's chain into the session so
 * sessions remain self-contained even if the config is freed or mutated. */
static int clone_ca_chain(mbedtls_x509_crt *dst, const mbedtls_x509_crt *src)
{
    const mbedtls_x509_crt *cur = src;
    while (cur && cur->raw.p && cur->raw.len > 0) {
        int rc = mbedtls_x509_crt_parse_der(dst, cur->raw.p, cur->raw.len);
        if (rc != 0) return rc;
        cur = cur->next;
    }
    return 0;
}

NplVal npl_tls_session_new(NplVal cfg_val, NplVal host_val)
{
    if (!npl_is_fixnum(cfg_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    const NplBytevector *host_bv = bv_const(host_val);
    if (!host_bv || host_bv->length == 0) return npl_fixnum(NPL_TLS_BAD_ARG);

    pthread_once(&g_psa_once, init_psa_once);
    if (!g_psa_ok) return npl_fixnum(NPL_TLS_OOM);

    char *host = (char *)malloc(host_bv->length + 1);
    if (!host) return npl_fixnum(NPL_TLS_OOM);
    memcpy(host, host_bv->data, host_bv->length);
    host[host_bv->length] = '\0';

    NplTlsSession *s = (NplTlsSession *)calloc(1, sizeof(NplTlsSession));
    if (!s) {
        free(host);
        return npl_fixnum(NPL_TLS_OOM);
    }
    mbedtls_ssl_init(&s->ssl);
    mbedtls_ssl_config_init(&s->conf);
    mbedtls_ctr_drbg_init(&s->ctr_drbg);
    mbedtls_entropy_init(&s->entropy);
    mbedtls_x509_crt_init(&s->ca_copy);
    bio_queue_init(&s->in_q);
    bio_queue_init(&s->out_q);

    int verify = 1;
    int rc = 0;

    pthread_mutex_lock(&g_tls_lock);
    NplTlsConfig *cfg = config_lookup_locked(npl_fixnum_value(cfg_val));
    if (!cfg) {
        pthread_mutex_unlock(&g_tls_lock);
        free(host);
        session_destroy(s);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    verify = cfg->verify;
    s->verify = verify;
    if (cfg->ca_count > 0) {
        rc = clone_ca_chain(&s->ca_copy, &cfg->ca_chain);
        if (rc == 0) s->has_ca = 1;
    }
    pthread_mutex_unlock(&g_tls_lock);

    if (rc != 0) {
        free(host);
        session_destroy(s);
        return npl_fixnum(rc);
    }

    static const unsigned char pers[] = "npl_tls_client";
    rc = mbedtls_ctr_drbg_seed(&s->ctr_drbg, mbedtls_entropy_func,
                               &s->entropy, pers, sizeof(pers) - 1);
    if (rc != 0) goto fail;

    rc = mbedtls_ssl_config_defaults(&s->conf,
                                     MBEDTLS_SSL_IS_CLIENT,
                                     MBEDTLS_SSL_TRANSPORT_STREAM,
                                     MBEDTLS_SSL_PRESET_DEFAULT);
    if (rc != 0) goto fail;

    mbedtls_ssl_conf_min_tls_version(&s->conf, MBEDTLS_SSL_VERSION_TLS1_2);
    mbedtls_ssl_conf_rng(&s->conf, mbedtls_ctr_drbg_random, &s->ctr_drbg);
    mbedtls_ssl_conf_authmode(&s->conf,
                              verify ? MBEDTLS_SSL_VERIFY_REQUIRED
                                     : MBEDTLS_SSL_VERIFY_NONE);
    if (s->has_ca) mbedtls_ssl_conf_ca_chain(&s->conf, &s->ca_copy, NULL);

    rc = mbedtls_ssl_setup(&s->ssl, &s->conf);
    if (rc != 0) goto fail;

    rc = mbedtls_ssl_set_hostname(&s->ssl, host);
    if (rc != 0) goto fail;

    mbedtls_ssl_set_bio(&s->ssl, s, bio_send_cb, bio_recv_cb, NULL);
    free(host);

    pthread_mutex_lock(&g_tls_lock);
    int64_t handle = session_alloc_locked(s);
    pthread_mutex_unlock(&g_tls_lock);
    if (handle == 0) {
        session_destroy(s);
        return npl_fixnum(NPL_TLS_OOM);
    }
    return npl_fixnum(handle);

fail:
    free(host);
    session_destroy(s);
    return npl_fixnum(rc);
}

static int session_free_by_handle(int64_t handle)
{
    NplTlsSession *s = NULL;
    pthread_mutex_lock(&g_tls_lock);
    s = session_lookup_locked(handle);
    if (s) g_sessions[TLS_HANDLE_IDX(handle)] = NULL;
    pthread_mutex_unlock(&g_tls_lock);
    if (!s) return 0;
    session_destroy(s);
    return 1;
}

static void tls_session_cleanup(void *arg)
{
    (void)session_free_by_handle((int64_t)(intptr_t)arg);
}

NplVal npl_tls_session_free(NplVal sess_val)
{
    if (!npl_is_fixnum(sess_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    if (!session_free_by_handle(npl_fixnum_value(sess_val)))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    return npl_fixnum(0);
}

NplVal npl_tls_session_guard_push(NplVal sess_val)
{
    if (!npl_is_fixnum(sess_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    int64_t handle = npl_fixnum_value(sess_val);
    if (handle <= 0) return npl_fixnum(NPL_TLS_BAD_ARG);
    npl_cleanup_push(tls_session_cleanup, (void *)(intptr_t)handle);
    return npl_fixnum(0);
}

NplVal npl_tls_session_guard_pop(NplVal ignored)
{
    (void)ignored;
    npl_cleanup_pop();
    return npl_fixnum(0);
}

NplVal npl_tls_feed(NplVal sess_val, NplVal bv_val, NplVal start_val,
                    NplVal len_val)
{
    if (!npl_is_fixnum(sess_val) || !npl_is_fixnum(start_val) ||
        !npl_is_fixnum(len_val))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    const NplBytevector *bv = bv_const(bv_val);
    if (!bv) return npl_fixnum(NPL_TLS_BAD_ARG);
    int64_t start = npl_fixnum_value(start_val);
    int64_t len = npl_fixnum_value(len_val);
    if (start < 0 || len < 0 || start > (int64_t)bv->length ||
        len > (int64_t)bv->length - start)
        return npl_fixnum(NPL_TLS_BAD_ARG);

    pthread_mutex_lock(&g_tls_lock);
    NplTlsSession *s = session_lookup_locked(npl_fixnum_value(sess_val));
    if (!s) {
        pthread_mutex_unlock(&g_tls_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    int rc = bio_queue_push(&s->in_q, bv->data + (size_t)start, (size_t)len);
    pthread_mutex_unlock(&g_tls_lock);
    return npl_fixnum(rc == 0 ? len : NPL_TLS_OOM);
}

NplVal npl_tls_out_pending(NplVal sess_val)
{
    if (!npl_is_fixnum(sess_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    pthread_mutex_lock(&g_tls_lock);
    NplTlsSession *s = session_lookup_locked(npl_fixnum_value(sess_val));
    if (!s) {
        pthread_mutex_unlock(&g_tls_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    size_t pending = bio_queue_len(&s->out_q);
    pthread_mutex_unlock(&g_tls_lock);
    return npl_fixnum((int64_t)pending);
}

NplVal npl_tls_drain(NplVal sess_val, NplVal bv_val, NplVal max_val)
{
    if (!npl_is_fixnum(sess_val) || !npl_is_fixnum(max_val))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    NplBytevector *bv = bv_mut(bv_val);
    if (!bv) return npl_fixnum(NPL_TLS_BAD_ARG);
    int64_t max_len = npl_fixnum_value(max_val);
    if (max_len < 0 || max_len > (int64_t)bv->length)
        return npl_fixnum(NPL_TLS_BAD_ARG);

    pthread_mutex_lock(&g_tls_lock);
    NplTlsSession *s = session_lookup_locked(npl_fixnum_value(sess_val));
    if (!s) {
        pthread_mutex_unlock(&g_tls_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    size_t got = bio_queue_pop(&s->out_q, bv->data, (size_t)max_len);
    pthread_mutex_unlock(&g_tls_lock);
    return npl_fixnum((int64_t)got);
}

NplVal npl_tls_handshake(NplVal sess_val)
{
    if (!npl_is_fixnum(sess_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    pthread_mutex_lock(&g_tls_lock);
    NplTlsSession *s = session_lookup_locked(npl_fixnum_value(sess_val));
    if (!s) {
        pthread_mutex_unlock(&g_tls_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    int rc = mbedtls_ssl_handshake(&s->ssl);
    pthread_mutex_unlock(&g_tls_lock);
    return npl_fixnum(translate_mbedtls_rc(rc));
}

NplVal npl_tls_read(NplVal sess_val, NplVal bv_val, NplVal start_val,
                    NplVal len_val)
{
    if (!npl_is_fixnum(sess_val) || !npl_is_fixnum(start_val) ||
        !npl_is_fixnum(len_val))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    NplBytevector *bv = bv_mut(bv_val);
    if (!bv) return npl_fixnum(NPL_TLS_BAD_ARG);
    int64_t start = npl_fixnum_value(start_val);
    int64_t len = npl_fixnum_value(len_val);
    if (start < 0 || len < 0 || start > (int64_t)bv->length ||
        len > (int64_t)bv->length - start)
        return npl_fixnum(NPL_TLS_BAD_ARG);
    if (len == 0) return npl_fixnum(0);

    pthread_mutex_lock(&g_tls_lock);
    NplTlsSession *s = session_lookup_locked(npl_fixnum_value(sess_val));
    if (!s) {
        pthread_mutex_unlock(&g_tls_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    int rc = mbedtls_ssl_read(&s->ssl, bv->data + (size_t)start, (size_t)len);
    pthread_mutex_unlock(&g_tls_lock);
    if (rc == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY) return npl_fixnum(0);
    return npl_fixnum(translate_mbedtls_rc(rc));
}

NplVal npl_tls_write(NplVal sess_val, NplVal bv_val, NplVal start_val,
                     NplVal len_val)
{
    if (!npl_is_fixnum(sess_val) || !npl_is_fixnum(start_val) ||
        !npl_is_fixnum(len_val))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    const NplBytevector *bv = bv_const(bv_val);
    if (!bv) return npl_fixnum(NPL_TLS_BAD_ARG);
    int64_t start = npl_fixnum_value(start_val);
    int64_t len = npl_fixnum_value(len_val);
    if (start < 0 || len < 0 || start > (int64_t)bv->length ||
        len > (int64_t)bv->length - start)
        return npl_fixnum(NPL_TLS_BAD_ARG);
    if (len == 0) return npl_fixnum(0);

    pthread_mutex_lock(&g_tls_lock);
    NplTlsSession *s = session_lookup_locked(npl_fixnum_value(sess_val));
    if (!s) {
        pthread_mutex_unlock(&g_tls_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    int rc = mbedtls_ssl_write(&s->ssl, bv->data + (size_t)start, (size_t)len);
    pthread_mutex_unlock(&g_tls_lock);
    return npl_fixnum(translate_mbedtls_rc(rc));
}

NplVal npl_tls_close_notify(NplVal sess_val)
{
    if (!npl_is_fixnum(sess_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    pthread_mutex_lock(&g_tls_lock);
    NplTlsSession *s = session_lookup_locked(npl_fixnum_value(sess_val));
    if (!s) {
        pthread_mutex_unlock(&g_tls_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    int rc = mbedtls_ssl_close_notify(&s->ssl);
    pthread_mutex_unlock(&g_tls_lock);
    return npl_fixnum(translate_mbedtls_rc(rc));
}

NplVal npl_tls_peer_verified(NplVal sess_val)
{
    if (!npl_is_fixnum(sess_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    pthread_mutex_lock(&g_tls_lock);
    NplTlsSession *s = session_lookup_locked(npl_fixnum_value(sess_val));
    if (!s) {
        pthread_mutex_unlock(&g_tls_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    int verified = (s->verify && mbedtls_ssl_get_verify_result(&s->ssl) == 0) ? 1 : 0;
    pthread_mutex_unlock(&g_tls_lock);
    return npl_fixnum(verified);
}

NplVal npl_tls_info(NplVal sess_val, NplVal kind_val, NplVal buf_val)
{
    if (!npl_is_fixnum(sess_val) || !npl_is_fixnum(kind_val))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    NplBytevector *bv = bv_mut(buf_val);
    if (!bv) return npl_fixnum(NPL_TLS_BAD_ARG);
    int64_t kind = npl_fixnum_value(kind_val);

    pthread_mutex_lock(&g_tls_lock);
    NplTlsSession *s = session_lookup_locked(npl_fixnum_value(sess_val));
    if (!s) {
        pthread_mutex_unlock(&g_tls_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    const char *text = (kind == 0) ? mbedtls_ssl_get_version(&s->ssl)
                                   : mbedtls_ssl_get_ciphersuite(&s->ssl);
    size_t len = text ? strlen(text) : 0;
    if (len > bv->length) len = bv->length;
    if (len > 0) memcpy(bv->data, text, len);
    pthread_mutex_unlock(&g_tls_lock);
    return npl_fixnum((int64_t)len);
}

NplVal npl_tls_error_string(NplVal code_val, NplVal buf_val)
{
    if (!npl_is_fixnum(code_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    NplBytevector *bv = bv_mut(buf_val);
    if (!bv || bv->length == 0) return npl_fixnum(NPL_TLS_BAD_ARG);
    int code = (int)npl_fixnum_value(code_val);
    char msg[256];
    mbedtls_strerror(code, msg, sizeof(msg));
    size_t len = strlen(msg);
    if (len > bv->length) len = bv->length;
    memcpy(bv->data, msg, len);
    return npl_fixnum((int64_t)len);
}

NplVal npl_tls_open_count(NplVal ignored)
{
    (void)ignored;
    size_t count = 0;
    pthread_mutex_lock(&g_tls_lock);
    for (int i = 1; i < g_sessions_cap; i++)
        if (g_sessions[i]) count++;
    pthread_mutex_unlock(&g_tls_lock);
    return npl_fixnum((int64_t)count);
}

/* Internal helper for tls_engine.c to clone CA chain & verify mode from a client config. */
int npl_tls_client_config_copy_ca(int64_t cfg_handle, mbedtls_x509_crt *dst_ca, int *verify_out)
{
    pthread_mutex_lock(&g_tls_lock);
    NplTlsConfig *cfg = config_lookup_locked(cfg_handle);
    if (!cfg) {
        pthread_mutex_unlock(&g_tls_lock);
        return -1;
    }
    *verify_out = cfg->verify;
    int has_ca = 0;
    if (cfg->ca_count > 0) {
        for (const mbedtls_x509_crt *c = &cfg->ca_chain; c != NULL && c->raw.p != NULL; c = c->next) {
            if (mbedtls_x509_crt_parse_der(dst_ca, c->raw.p, c->raw.len) == 0)
                has_ca = 1;
        }
    }
    pthread_mutex_unlock(&g_tls_lock);
    return has_ca;
}
