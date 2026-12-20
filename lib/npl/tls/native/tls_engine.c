/*
 * tls_engine.c — Server-mode TLS configuration and async memory-BIO TLS
 * session engine for (npl tls) over Mbed TLS 3.6.
 *
 * Zero blocking syscalls, zero internal threads, zero global locks held across
 * crypto operations. Private key material is zeroized on free/reload.
 */
#define _POSIX_C_SOURCE 200809L

#include "npl.h"

#define MBEDTLS_ALLOW_PRIVATE_ACCESS
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/entropy.h>
#include <mbedtls/error.h>
#include <mbedtls/hkdf.h>
#include <mbedtls/md.h>
#include <mbedtls/pem.h>
#include <mbedtls/pk.h>
#include <mbedtls/platform_util.h>
#include <mbedtls/ssl.h>
#include <mbedtls/x509_crt.h>
#include <psa/crypto.h>

#include <ctype.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* Return codes shared with lib/npl/tls.sld */
#define NPL_TLS_WANT_READ   (-1)
#define NPL_TLS_WANT_WRITE  (-2)
#define NPL_TLS_BAD_ARG     (-3)
#define NPL_TLS_OOM         (-4)
#define NPL_TLS_BUSY        (-5)
#define NPL_TLS_EOF         (-6)

/* Default output buffer high-water mark (128 KiB) for tls-session-write! */
#define TLS_OUT_BUF_LIMIT   (128 * 1024)

#define ENG_IDX(h)          ((int)((uint64_t)(h) & 0xFFFFFu))
#define ENG_GEN(h)          ((uint64_t)(h) >> 20)
#define ENG_HANDLE(g, i)    ((int64_t)(((g) << 20) | ((uint64_t)(i) & 0xFFFFFu)))

/* Helper provided by tls.c to copy CA chain & verify flag from client config */
extern int npl_tls_client_config_copy_ca(int64_t cfg_handle,
                                         mbedtls_x509_crt *dst_ca,
                                         int *verify_out);

/* ---- Memory BIO Queue ---- */

typedef struct {
    unsigned char *data;
    size_t head;
    size_t tail;
    size_t cap;
} EngBioQueue;

static void ebq_init(EngBioQueue *q) { memset(q, 0, sizeof(*q)); }

static void ebq_free(EngBioQueue *q)
{
    if (q->data) {
        mbedtls_platform_zeroize(q->data, q->cap);
        free(q->data);
    }
    memset(q, 0, sizeof(*q));
}

static size_t ebq_len(const EngBioQueue *q) { return q->tail - q->head; }

static int ebq_push(EngBioQueue *q, const unsigned char *src, size_t len)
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
            size_t ncap = q->cap ? q->cap : 4096;
            while (ncap < need) ncap = (ncap > SIZE_MAX / 2) ? need : ncap * 2;
            unsigned char *grown = (unsigned char *)realloc(q->data, ncap);
            if (!grown) return -1;
            q->data = grown;
            q->cap = ncap;
        }
    }
    memcpy(q->data + q->tail, src, len);
    q->tail += len;
    return 0;
}

static size_t ebq_pop(EngBioQueue *q, unsigned char *dst, size_t max_len)
{
    size_t avail = q->tail - q->head;
    size_t take = avail < max_len ? avail : max_len;
    if (take > 0) {
        memcpy(dst, q->data + q->head, take);
        q->head += take;
        if (q->head == q->tail) { q->head = 0; q->tail = 0; }
    }
    return take;
}

/* ---- PEM helper (null-terminated copy, zeroized after use) ---- */

static inline int npl_is_bytevector(uint64_t v) {
    return npl_is_ptr(v) && npl_header(v)->tag == BOX_BYTEVECTOR;
}
static inline NplBytevector *npl_as_bytevector(uint64_t v) {
    return (NplBytevector *)npl_header(v);
}

static unsigned char *bv_to_pem_buf(NplVal bv_val, size_t *out_len)
{
    if (!npl_is_bytevector(bv_val)) return NULL;
    NplBytevector *bv = npl_as_bytevector(bv_val);
    size_t len = bv->length;
    if (len == 0) return NULL;
    unsigned char *buf = (unsigned char *)malloc(len + 1);
    if (!buf) return NULL;
    memcpy(buf, bv->data, len);
    buf[len] = '\0';
    *out_len = len + 1;
    return buf;
}

/* ---- Immutable Server Config Snapshot (refcounted for atomic reload) ---- */

typedef struct {
    char *hostname;
    mbedtls_x509_crt cert;
    mbedtls_pk_context key;
} SniEntry;

typedef struct {
    volatile int refcount;
    uint64_t staging_gen;
    mbedtls_x509_crt cert;
    mbedtls_pk_context key;
    mbedtls_x509_crt ca_chain;
    int has_ca;
    int verify_client; /* 0=none, 1=optional, 2=required */
    int min_version;   /* 2=tls1.2, 3=tls1.3 */
    SniEntry *sni;
    int sni_len;
    int sni_cap;
    char **alpn_list;  /* NULL-terminated array of C strings */
    int alpn_len;
} ServerSnapshot;

typedef struct {
    uint64_t gen;
    pthread_mutex_t lock;
    ServerSnapshot *snap;
} NplTlsServerConfig;

static void snapshot_free(ServerSnapshot *snap)
{
    if (!snap) return;
    mbedtls_x509_crt_free(&snap->cert);
    mbedtls_pk_free(&snap->key);
    mbedtls_x509_crt_free(&snap->ca_chain);
    for (int i = 0; i < snap->sni_len; i++) {
        free(snap->sni[i].hostname);
        mbedtls_x509_crt_free(&snap->sni[i].cert);
        mbedtls_pk_free(&snap->sni[i].key);
    }
    free(snap->sni);
    if (snap->alpn_list) {
        for (int i = 0; i < snap->alpn_len; i++) free(snap->alpn_list[i]);
        free(snap->alpn_list);
    }
    free(snap);
}

static ServerSnapshot *snapshot_retain(ServerSnapshot *snap)
{
    if (snap) __atomic_add_fetch(&snap->refcount, 1, __ATOMIC_RELAXED);
    return snap;
}

static void snapshot_release(ServerSnapshot *snap)
{
    if (snap && __atomic_sub_fetch(&snap->refcount, 1, __ATOMIC_ACQ_REL) == 0)
        snapshot_free(snap);
}

static ServerSnapshot *snapshot_new(void)
{
    ServerSnapshot *s = (ServerSnapshot *)calloc(1, sizeof(ServerSnapshot));
    if (!s) return NULL;
    s->refcount = 1;
    mbedtls_x509_crt_init(&s->cert);
    mbedtls_pk_init(&s->key);
    mbedtls_x509_crt_init(&s->ca_chain);
    s->verify_client = 0;
    s->min_version = 2; /* TLS 1.2 default */
    return s;
}

/* ---- Global Handle Tables ---- */

static pthread_once_t g_eng_psa_once = PTHREAD_ONCE_INIT;
static void eng_init_psa(void) { (void)psa_crypto_init(); }

static pthread_mutex_t g_eng_lock = PTHREAD_MUTEX_INITIALIZER;
static NplTlsServerConfig **g_srv_configs = NULL;
static int g_srv_configs_cap = 0;
static uint64_t g_eng_next_gen = 1;

typedef enum {
    SESS_HANDSHAKE = 0,
    SESS_OPEN = 1,
    SESS_CLOSING = 2,
    SESS_CLOSED = 3
} SessionState;

typedef struct {
    uint64_t gen;
    int is_server;
    int state;
    int peer_closed_cleanly;
    ServerSnapshot *srv_snap; /* retained snapshot for server sessions */
    mbedtls_ssl_context ssl;
    mbedtls_ssl_config conf;
    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context ctr_drbg;
    mbedtls_x509_crt client_ca;
    int has_client_ca;
    mbedtls_x509_crt client_cert;
    mbedtls_pk_context client_key;
    int has_client_cert;
    char **client_alpn;
    int client_alpn_len;
    const mbedtls_x509_crt *selected_server_cert;
    char *sni_name;
    EngBioQueue in_q;
    EngBioQueue out_q;
    /* Key export material for RFC 9266 tls-exporter */
    int has_exporter_keys;
    int is_tls13_keys;
    mbedtls_tls_prf_types prf_type;
    unsigned char master_secret[64];
    size_t master_secret_len;
    unsigned char tls13_client_secret[64];
    size_t tls13_client_len;
    unsigned char tls13_server_secret[64];
    size_t tls13_server_len;
    unsigned char client_random[32];
    unsigned char server_random[32];
} AsyncTlsSession;

static AsyncTlsSession **g_async_sessions = NULL;
static int g_async_sessions_cap = 0;

static NplTlsServerConfig *srv_cfg_lookup_locked(int64_t h)
{
    int idx = ENG_IDX(h);
    uint64_t gen = ENG_GEN(h);
    if (h <= 0 || idx <= 0 || idx >= g_srv_configs_cap ||
        !g_srv_configs[idx] || g_srv_configs[idx]->gen != gen)
        return NULL;
    return g_srv_configs[idx];
}

static AsyncTlsSession *async_lookup_locked(int64_t h)
{
    int idx = ENG_IDX(h);
    uint64_t gen = ENG_GEN(h);
    if (h <= 0 || idx <= 0 || idx >= g_async_sessions_cap ||
        !g_async_sessions[idx] || g_async_sessions[idx]->gen != gen)
        return NULL;
    return g_async_sessions[idx];
}

/* ---- Callbacks for Mbed TLS ---- */

static int eng_bio_send(void *ctx, const unsigned char *buf, size_t len)
{
    AsyncTlsSession *s = (AsyncTlsSession *)ctx;
    if (ebq_push(&s->out_q, buf, len) != 0)
        return MBEDTLS_ERR_SSL_ALLOC_FAILED;
    return (int)len;
}

static int eng_bio_recv(void *ctx, unsigned char *buf, size_t len)
{
    AsyncTlsSession *s = (AsyncTlsSession *)ctx;
    size_t n = ebq_pop(&s->in_q, buf, len);
    if (n == 0) return MBEDTLS_ERR_SSL_WANT_READ;
    return (int)n;
}

static int ascii_strcasecmp(const char *a, const char *b)
{
    while (*a && *b) {
        int ca = tolower((unsigned char)*a++);
        int cb = tolower((unsigned char)*b++);
        if (ca != cb) return ca - cb;
    }
    return tolower((unsigned char)*a) - tolower((unsigned char)*b);
}

static int eng_sni_cb(void *p_info, mbedtls_ssl_context *ssl,
                      const unsigned char *name, size_t name_len)
{
    AsyncTlsSession *s = (AsyncTlsSession *)p_info;
    if (!s || !s->srv_snap || !name || name_len == 0) return 0;

    free(s->sni_name);
    s->sni_name = (char *)malloc(name_len + 1);
    if (s->sni_name) {
        memcpy(s->sni_name, name, name_len);
        s->sni_name[name_len] = '\0';
    }

    ServerSnapshot *snap = s->srv_snap;
    for (int i = 0; i < snap->sni_len; i++) {
        if (strlen(snap->sni[i].hostname) == name_len &&
            ascii_strcasecmp(snap->sni[i].hostname, s->sni_name ? s->sni_name : "") == 0) {
            int rc = mbedtls_ssl_set_hs_own_cert(ssl, &snap->sni[i].cert, &snap->sni[i].key);
            if (rc == 0) s->selected_server_cert = &snap->sni[i].cert;
            return rc;
        }
    }
    /* No SNI match: fall back to default certificate. */
    return 0;
}

static void eng_export_keys_cb(void *p_expkey,
                               mbedtls_ssl_key_export_type type,
                               const unsigned char *secret,
                               size_t secret_len,
                               const unsigned char client_random[32],
                               const unsigned char server_random[32],
                               mbedtls_tls_prf_types tls_prf_type)
{
    AsyncTlsSession *s = (AsyncTlsSession *)p_expkey;
    if (!s || !secret || secret_len > 64) return;
    memcpy(s->client_random, client_random, 32);
    memcpy(s->server_random, server_random, 32);
    s->prf_type = tls_prf_type;
    if (type == MBEDTLS_SSL_KEY_EXPORT_TLS12_MASTER_SECRET) {
        memcpy(s->master_secret, secret, secret_len);
        s->master_secret_len = secret_len;
        s->is_tls13_keys = 0;
        s->has_exporter_keys = 1;
    }
#if defined(MBEDTLS_SSL_PROTO_TLS1_3)
    else if (type == MBEDTLS_SSL_KEY_EXPORT_TLS1_3_CLIENT_APPLICATION_TRAFFIC_SECRET) {
        memcpy(s->tls13_client_secret, secret, secret_len);
        s->tls13_client_len = secret_len;
        s->is_tls13_keys = 1;
        if (s->tls13_server_len > 0) s->has_exporter_keys = 1;
    } else if (type == MBEDTLS_SSL_KEY_EXPORT_TLS1_3_SERVER_APPLICATION_TRAFFIC_SECRET) {
        memcpy(s->tls13_server_secret, secret, secret_len);
        s->tls13_server_len = secret_len;
        s->is_tls13_keys = 1;
        if (s->tls13_client_len > 0) s->has_exporter_keys = 1;
    }
#endif
}

/* ---- Snapshot builder API (called from Scheme to construct or reload) ---- */

static int parse_snapshot_cert_key(ServerSnapshot *snap,
                                   NplVal cert_bv, NplVal key_bv, NplVal pwd_bv)
{
    size_t cert_len = 0, key_len = 0, pwd_len = 0;
    unsigned char *cert_buf = bv_to_pem_buf(cert_bv, &cert_len);
    if (!cert_buf) return NPL_TLS_BAD_ARG;
    int rc = mbedtls_x509_crt_parse(&snap->cert, cert_buf, cert_len);
    free(cert_buf);
    if (rc != 0) return rc;

    unsigned char *key_buf = bv_to_pem_buf(key_bv, &key_len);
    if (!key_buf) return NPL_TLS_BAD_ARG;
    unsigned char *pwd_buf = NULL;
    if (npl_is_bytevector(pwd_bv) && npl_as_bytevector(pwd_bv)->length > 0)
        pwd_buf = bv_to_pem_buf(pwd_bv, &pwd_len);

    mbedtls_entropy_context ent;
    mbedtls_ctr_drbg_context drbg;
    mbedtls_entropy_init(&ent);
    mbedtls_ctr_drbg_init(&drbg);
    const char *pers = "npl_tls_pk";
    (void)mbedtls_ctr_drbg_seed(&drbg, mbedtls_entropy_func, &ent,
                                (const unsigned char *)pers, strlen(pers));
    rc = mbedtls_pk_parse_key(&snap->key, key_buf, key_len,
                              pwd_buf, pwd_buf ? pwd_len - 1 : 0,
                              mbedtls_ctr_drbg_random, &drbg);
    if (rc == 0) {
        rc = mbedtls_pk_check_pair(&snap->cert.pk, &snap->key,
                                   mbedtls_ctr_drbg_random, &drbg);
    }
    mbedtls_ctr_drbg_free(&drbg);
    mbedtls_entropy_free(&ent);
    mbedtls_platform_zeroize(key_buf, key_len);
    free(key_buf);
    if (pwd_buf) {
        mbedtls_platform_zeroize(pwd_buf, pwd_len);
        free(pwd_buf);
    }
    return rc;
}

/* Staging snapshot table for atomic build & reload */
static ServerSnapshot **g_staging = NULL;
static int g_staging_cap = 0;

NplVal npl_tls_snap_new(NplVal cert_bv, NplVal key_bv, NplVal pwd_bv)
{
    pthread_once(&g_eng_psa_once, eng_init_psa);
    ServerSnapshot *snap = snapshot_new();
    if (!snap) return npl_fixnum(NPL_TLS_OOM);
    int rc = parse_snapshot_cert_key(snap, cert_bv, key_bv, pwd_bv);
    if (rc != 0) {
        snapshot_release(snap);
        return npl_fixnum(rc);
    }
    pthread_mutex_lock(&g_eng_lock);
    int idx = -1;
    for (int i = 1; i < g_staging_cap; i++) {
        if (!g_staging[i]) { idx = i; break; }
    }
    if (idx < 0) {
        int old_cap = g_staging_cap;
        int ncap = old_cap ? old_cap * 2 : 16;
        ServerSnapshot **grown = (ServerSnapshot **)calloc((size_t)ncap, sizeof(ServerSnapshot *));
        if (!grown) {
            pthread_mutex_unlock(&g_eng_lock);
            snapshot_release(snap);
            return npl_fixnum(NPL_TLS_OOM);
        }
        if (g_staging) {
            memcpy(grown, g_staging, (size_t)old_cap * sizeof(ServerSnapshot *));
            free(g_staging);
        }
        g_staging = grown;
        g_staging_cap = ncap;
        idx = old_cap > 0 ? old_cap : 1;
    }
    uint64_t gen = g_eng_next_gen++;
    snap->staging_gen = gen;
    g_staging[idx] = snap;
    pthread_mutex_unlock(&g_eng_lock);
    return npl_fixnum(ENG_HANDLE(gen, idx));
}

static ServerSnapshot *staging_lookup_locked(int64_t h)
{
    int idx = ENG_IDX(h);
    if (idx <= 0 || idx >= g_staging_cap) return NULL;
    ServerSnapshot *s = g_staging[idx];
    if (!s || s->staging_gen != ENG_GEN(h)) return NULL;
    return s;
}

static ServerSnapshot *staging_get(NplVal h_val)
{
    if (!npl_is_fixnum(h_val)) return NULL;
    int64_t h = npl_fixnum_value(h_val);
    pthread_mutex_lock(&g_eng_lock);
    ServerSnapshot *s = staging_lookup_locked(h);
    pthread_mutex_unlock(&g_eng_lock);
    return s;
}

NplVal npl_tls_snap_abort(NplVal h_val)
{
    if (!npl_is_fixnum(h_val)) return npl_fixnum(0);
    int64_t h = npl_fixnum_value(h_val);
    pthread_mutex_lock(&g_eng_lock);
    ServerSnapshot *s = staging_lookup_locked(h);
    if (s) g_staging[ENG_IDX(h)] = NULL;
    pthread_mutex_unlock(&g_eng_lock);
    if (s) snapshot_release(s);
    return npl_fixnum(0);
}

NplVal npl_tls_snap_add_sni(NplVal h_val, NplVal host_bv, NplVal cert_bv, NplVal key_bv)
{
    ServerSnapshot *snap = staging_get(h_val);
    if (!snap || !npl_is_bytevector(host_bv)) return npl_fixnum(NPL_TLS_BAD_ARG);
    NplBytevector *hbv = npl_as_bytevector(host_bv);
    size_t clen = 0, klen = 0;
    unsigned char *cbuf = bv_to_pem_buf(cert_bv, &clen);
    unsigned char *kbuf = bv_to_pem_buf(key_bv, &klen);
    if (!cbuf || !kbuf) {
        free(cbuf);
        if (kbuf) { mbedtls_platform_zeroize(kbuf, klen); free(kbuf); }
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    if (snap->sni_len == snap->sni_cap) {
        int ncap = snap->sni_cap ? snap->sni_cap * 2 : 4;
        SniEntry *grown = (SniEntry *)realloc(snap->sni, (size_t)ncap * sizeof(SniEntry));
        if (!grown) {
            free(cbuf); mbedtls_platform_zeroize(kbuf, klen); free(kbuf);
            return npl_fixnum(NPL_TLS_OOM);
        }
        snap->sni = grown;
        snap->sni_cap = ncap;
    }
    SniEntry *e = &snap->sni[snap->sni_len];
    memset(e, 0, sizeof(*e));
    mbedtls_x509_crt_init(&e->cert);
    mbedtls_pk_init(&e->key);
    int rc = mbedtls_x509_crt_parse(&e->cert, cbuf, clen);
    free(cbuf);
    if (rc == 0) {
        mbedtls_entropy_context ent;
        mbedtls_ctr_drbg_context drbg;
        mbedtls_entropy_init(&ent);
        mbedtls_ctr_drbg_init(&drbg);
        const char *pers = "npl_tls_sni";
        (void)mbedtls_ctr_drbg_seed(&drbg, mbedtls_entropy_func, &ent,
                                    (const unsigned char *)pers, strlen(pers));
        rc = mbedtls_pk_parse_key(&e->key, kbuf, klen, NULL, 0,
                                  mbedtls_ctr_drbg_random, &drbg);
        if (rc == 0) {
            rc = mbedtls_pk_check_pair(&e->cert.pk, &e->key,
                                       mbedtls_ctr_drbg_random, &drbg);
        }
        mbedtls_ctr_drbg_free(&drbg);
        mbedtls_entropy_free(&ent);
    }
    mbedtls_platform_zeroize(kbuf, klen);
    free(kbuf);
    if (rc != 0) {
        mbedtls_x509_crt_free(&e->cert);
        mbedtls_pk_free(&e->key);
        return npl_fixnum(rc);
    }
    e->hostname = (char *)malloc(hbv->length + 1);
    if (!e->hostname) {
        mbedtls_x509_crt_free(&e->cert);
        mbedtls_pk_free(&e->key);
        return npl_fixnum(NPL_TLS_OOM);
    }
    memcpy(e->hostname, hbv->data, hbv->length);
    e->hostname[hbv->length] = '\0';
    snap->sni_len++;
    return npl_fixnum(0);
}

NplVal npl_tls_snap_add_ca(NplVal h_val, NplVal pem_bv)
{
    ServerSnapshot *snap = staging_get(h_val);
    if (!snap) return npl_fixnum(NPL_TLS_BAD_ARG);
    size_t len = 0;
    unsigned char *buf = bv_to_pem_buf(pem_bv, &len);
    if (!buf) return npl_fixnum(NPL_TLS_BAD_ARG);
    int rc = mbedtls_x509_crt_parse(&snap->ca_chain, buf, len);
    free(buf);
    if (rc < 0) return npl_fixnum(rc);
    snap->has_ca = 1;
    return npl_fixnum(0);
}

NplVal npl_tls_snap_set_opts(NplVal h_val, NplVal verify_val, NplVal min_ver_val)
{
    ServerSnapshot *snap = staging_get(h_val);
    if (!snap || !npl_is_fixnum(verify_val) || !npl_is_fixnum(min_ver_val))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    snap->verify_client = (int)npl_fixnum_value(verify_val);
    snap->min_version = (int)npl_fixnum_value(min_ver_val);
    return npl_fixnum(0);
}

NplVal npl_tls_snap_add_alpn(NplVal h_val, NplVal proto_bv)
{
    ServerSnapshot *snap = staging_get(h_val);
    if (!snap || !npl_is_bytevector(proto_bv)) return npl_fixnum(NPL_TLS_BAD_ARG);
    NplBytevector *bv = npl_as_bytevector(proto_bv);
    char **grown = (char **)realloc(snap->alpn_list, (size_t)(snap->alpn_len + 2) * sizeof(char *));
    if (!grown) return npl_fixnum(NPL_TLS_OOM);
    char *s = (char *)malloc(bv->length + 1);
    if (!s) { snap->alpn_list = grown; return npl_fixnum(NPL_TLS_OOM); }
    memcpy(s, bv->data, bv->length);
    s[bv->length] = '\0';
    grown[snap->alpn_len] = s;
    grown[snap->alpn_len + 1] = NULL;
    snap->alpn_list = grown;
    snap->alpn_len++;
    return npl_fixnum(0);
}

/* Commit staged snapshot into a new NplTlsServerConfig */
NplVal npl_tls_srv_config_commit(NplVal snap_h_val)
{
    if (!npl_is_fixnum(snap_h_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    int64_t sh = npl_fixnum_value(snap_h_val);
    pthread_mutex_lock(&g_eng_lock);
    ServerSnapshot *snap = staging_lookup_locked(sh);
    if (!snap) {
        pthread_mutex_unlock(&g_eng_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }

    NplTlsServerConfig *cfg = (NplTlsServerConfig *)calloc(1, sizeof(NplTlsServerConfig));
    if (!cfg) {
        pthread_mutex_unlock(&g_eng_lock);
        return npl_fixnum(NPL_TLS_OOM);
    }
    int idx = -1;
    for (int i = 1; i < g_srv_configs_cap; i++) {
        if (!g_srv_configs[i]) { idx = i; break; }
    }
    if (idx < 0) {
        int old_cap = g_srv_configs_cap;
        int ncap = old_cap ? old_cap * 2 : 16;
        NplTlsServerConfig **grown = (NplTlsServerConfig **)calloc((size_t)ncap, sizeof(NplTlsServerConfig *));
        if (!grown) {
            pthread_mutex_unlock(&g_eng_lock);
            free(cfg);
            return npl_fixnum(NPL_TLS_OOM);
        }
        if (g_srv_configs) {
            memcpy(grown, g_srv_configs, (size_t)old_cap * sizeof(NplTlsServerConfig *));
            free(g_srv_configs);
        }
        g_srv_configs = grown;
        g_srv_configs_cap = ncap;
        idx = old_cap > 0 ? old_cap : 1;
    }
    g_staging[ENG_IDX(sh)] = NULL;
    pthread_mutex_init(&cfg->lock, NULL);
    cfg->snap = snap;
    uint64_t gen = g_eng_next_gen++;
    cfg->gen = gen;
    g_srv_configs[idx] = cfg;
    pthread_mutex_unlock(&g_eng_lock);
    return npl_fixnum(ENG_HANDLE(gen, idx));
}

/* Atomically swap staged snapshot into existing NplTlsServerConfig */
NplVal npl_tls_srv_config_swap(NplVal cfg_h_val, NplVal snap_h_val)
{
    if (!npl_is_fixnum(cfg_h_val) || !npl_is_fixnum(snap_h_val))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    int64_t cfg_h = npl_fixnum_value(cfg_h_val);
    int64_t sh = npl_fixnum_value(snap_h_val);
    pthread_mutex_lock(&g_eng_lock);
    NplTlsServerConfig *cfg = srv_cfg_lookup_locked(cfg_h);
    ServerSnapshot *snap = staging_lookup_locked(sh);
    if (!cfg || !snap) {
        pthread_mutex_unlock(&g_eng_lock);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    g_staging[ENG_IDX(sh)] = NULL;
    pthread_mutex_lock(&cfg->lock);
    ServerSnapshot *old_snap = cfg->snap;
    cfg->snap = snap;
    pthread_mutex_unlock(&cfg->lock);
    pthread_mutex_unlock(&g_eng_lock);
    snapshot_release(old_snap);
    return npl_fixnum(0);
}

NplVal npl_tls_srv_config_free(NplVal cfg_h_val)
{
    if (!npl_is_fixnum(cfg_h_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    int64_t h = npl_fixnum_value(cfg_h_val);
    pthread_mutex_lock(&g_eng_lock);
    NplTlsServerConfig *cfg = srv_cfg_lookup_locked(h);
    if (cfg) g_srv_configs[ENG_IDX(h)] = NULL;
    pthread_mutex_unlock(&g_eng_lock);
    if (!cfg) return npl_fixnum(0);
    pthread_mutex_lock(&cfg->lock);
    ServerSnapshot *snap = cfg->snap;
    cfg->snap = NULL;
    pthread_mutex_unlock(&cfg->lock);
    pthread_mutex_destroy(&cfg->lock);
    snapshot_release(snap);
    free(cfg);
    return npl_fixnum(0);
}

/* ---- Async Session Lifecycle ---- */

static void async_session_destroy(AsyncTlsSession *s)
{
    if (!s) return;
    mbedtls_ssl_free(&s->ssl);
    mbedtls_ssl_config_free(&s->conf);
    mbedtls_ctr_drbg_free(&s->ctr_drbg);
    mbedtls_entropy_free(&s->entropy);
    mbedtls_x509_crt_free(&s->client_ca);
    mbedtls_x509_crt_free(&s->client_cert);
    mbedtls_pk_free(&s->client_key);
    if (s->client_alpn) {
        for (int i = 0; i < s->client_alpn_len; i++) free(s->client_alpn[i]);
        free(s->client_alpn);
    }
    free(s->sni_name);
    ebq_free(&s->in_q);
    ebq_free(&s->out_q);
    mbedtls_platform_zeroize(s->master_secret, sizeof(s->master_secret));
    mbedtls_platform_zeroize(s->tls13_client_secret, sizeof(s->tls13_client_secret));
    mbedtls_platform_zeroize(s->tls13_server_secret, sizeof(s->tls13_server_secret));
    snapshot_release(s->srv_snap);
    free(s);
}

static int64_t async_session_register(AsyncTlsSession *s)
{
    pthread_mutex_lock(&g_eng_lock);
    uint64_t gen = g_eng_next_gen++;
    s->gen = gen;
    int idx = -1;
    for (int i = 1; i < g_async_sessions_cap; i++) {
        if (!g_async_sessions[i]) { idx = i; break; }
    }
    if (idx < 0) {
        int old_cap = g_async_sessions_cap;
        int ncap = old_cap ? old_cap * 2 : 32;
        AsyncTlsSession **grown = (AsyncTlsSession **)calloc((size_t)ncap, sizeof(AsyncTlsSession *));
        if (!grown) {
            pthread_mutex_unlock(&g_eng_lock);
            return 0;
        }
        if (g_async_sessions) {
            memcpy(grown, g_async_sessions, (size_t)old_cap * sizeof(AsyncTlsSession *));
            free(g_async_sessions);
        }
        g_async_sessions = grown;
        g_async_sessions_cap = ncap;
        idx = old_cap > 0 ? old_cap : 1;
    }
    g_async_sessions[idx] = s;
    pthread_mutex_unlock(&g_eng_lock);
    return ENG_HANDLE(gen, idx);
}

NplVal npl_tls_async_new_server(NplVal srv_cfg_val)
{
    pthread_once(&g_eng_psa_once, eng_init_psa);
    if (!npl_is_fixnum(srv_cfg_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    int64_t cfg_h = npl_fixnum_value(srv_cfg_val);

    pthread_mutex_lock(&g_eng_lock);
    NplTlsServerConfig *cfg = srv_cfg_lookup_locked(cfg_h);
    ServerSnapshot *snap = NULL;
    if (cfg) {
        pthread_mutex_lock(&cfg->lock);
        snap = snapshot_retain(cfg->snap);
        pthread_mutex_unlock(&cfg->lock);
    }
    pthread_mutex_unlock(&g_eng_lock);
    if (!snap) return npl_fixnum(NPL_TLS_BAD_ARG);

    AsyncTlsSession *s = (AsyncTlsSession *)calloc(1, sizeof(AsyncTlsSession));
    if (!s) { snapshot_release(snap); return npl_fixnum(NPL_TLS_OOM); }
    s->is_server = 1;
    s->state = SESS_HANDSHAKE;
    s->srv_snap = snap;
    s->selected_server_cert = &snap->cert;
    mbedtls_ssl_init(&s->ssl);
    mbedtls_ssl_config_init(&s->conf);
    mbedtls_entropy_init(&s->entropy);
    mbedtls_ctr_drbg_init(&s->ctr_drbg);
    mbedtls_x509_crt_init(&s->client_ca);
    mbedtls_x509_crt_init(&s->client_cert);
    mbedtls_pk_init(&s->client_key);
    ebq_init(&s->in_q);
    ebq_init(&s->out_q);

    const char *pers = "npl_tls_srv";
    int rc = mbedtls_ctr_drbg_seed(&s->ctr_drbg, mbedtls_entropy_func, &s->entropy,
                                   (const unsigned char *)pers, strlen(pers));
    if (rc != 0) { async_session_destroy(s); return npl_fixnum(rc); }

    rc = mbedtls_ssl_config_defaults(&s->conf, MBEDTLS_SSL_IS_SERVER,
                                     MBEDTLS_SSL_TRANSPORT_STREAM,
                                     MBEDTLS_SSL_PRESET_DEFAULT);
    if (rc != 0) { async_session_destroy(s); return npl_fixnum(rc); }

    mbedtls_ssl_conf_rng(&s->conf, mbedtls_ctr_drbg_random, &s->ctr_drbg);
    mbedtls_ssl_conf_min_tls_version(&s->conf,
        snap->min_version >= 3 ? MBEDTLS_SSL_VERSION_TLS1_3 : MBEDTLS_SSL_VERSION_TLS1_2);

    if (snap->verify_client == 2)
        mbedtls_ssl_conf_authmode(&s->conf, MBEDTLS_SSL_VERIFY_REQUIRED);
    else if (snap->verify_client == 1)
        mbedtls_ssl_conf_authmode(&s->conf, MBEDTLS_SSL_VERIFY_OPTIONAL);
    else
        mbedtls_ssl_conf_authmode(&s->conf, MBEDTLS_SSL_VERIFY_NONE);

    if (snap->has_ca) mbedtls_ssl_conf_ca_chain(&s->conf, &snap->ca_chain, NULL);

    rc = mbedtls_ssl_conf_own_cert(&s->conf, &snap->cert, &snap->key);
    if (rc != 0) { async_session_destroy(s); return npl_fixnum(rc); }

    mbedtls_ssl_conf_sni(&s->conf, eng_sni_cb, s);
    if (snap->alpn_list && snap->alpn_len > 0) {
        rc = mbedtls_ssl_conf_alpn_protocols(&s->conf, (const char **)snap->alpn_list);
        if (rc != 0) { async_session_destroy(s); return npl_fixnum(rc); }
    }

    rc = mbedtls_ssl_setup(&s->ssl, &s->conf);
    if (rc != 0) { async_session_destroy(s); return npl_fixnum(rc); }

    mbedtls_ssl_set_bio(&s->ssl, s, eng_bio_send, eng_bio_recv, NULL);
    mbedtls_ssl_set_export_keys_cb(&s->ssl, eng_export_keys_cb, s);

    int64_t handle = async_session_register(s);
    if (handle <= 0) { async_session_destroy(s); return npl_fixnum(NPL_TLS_OOM); }
    return npl_fixnum(handle);
}

NplVal npl_tls_async_new_client(NplVal cli_cfg_val, NplVal host_bv,
                                NplVal min_ver_val, NplVal alpn_bv_list_or_false,
                                NplVal cert_bv, NplVal key_bv)
{
    pthread_once(&g_eng_psa_once, eng_init_psa);
    if (!npl_is_fixnum(cli_cfg_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    int64_t cfg_h = npl_fixnum_value(cli_cfg_val);
    int min_ver = npl_is_fixnum(min_ver_val) ? (int)npl_fixnum_value(min_ver_val) : 2;

    AsyncTlsSession *s = (AsyncTlsSession *)calloc(1, sizeof(AsyncTlsSession));
    if (!s) return npl_fixnum(NPL_TLS_OOM);
    s->is_server = 0;
    s->state = SESS_HANDSHAKE;
    mbedtls_ssl_init(&s->ssl);
    mbedtls_ssl_config_init(&s->conf);
    mbedtls_entropy_init(&s->entropy);
    mbedtls_ctr_drbg_init(&s->ctr_drbg);
    mbedtls_x509_crt_init(&s->client_ca);
    mbedtls_x509_crt_init(&s->client_cert);
    mbedtls_pk_init(&s->client_key);
    ebq_init(&s->in_q);
    ebq_init(&s->out_q);

    int verify = 1;
    int has_ca = npl_tls_client_config_copy_ca(cfg_h, &s->client_ca, &verify);
    if (has_ca < 0) { async_session_destroy(s); return npl_fixnum(NPL_TLS_BAD_ARG); }
    if (verify && (!npl_is_bytevector(host_bv) || npl_as_bytevector(host_bv)->length == 0)) {
        async_session_destroy(s);
        return npl_fixnum(NPL_TLS_BAD_ARG);
    }
    s->has_client_ca = has_ca;

    const char *pers = "npl_tls_cli";
    int rc = mbedtls_ctr_drbg_seed(&s->ctr_drbg, mbedtls_entropy_func, &s->entropy,
                                   (const unsigned char *)pers, strlen(pers));
    if (rc != 0) { async_session_destroy(s); return npl_fixnum(rc); }

    rc = mbedtls_ssl_config_defaults(&s->conf, MBEDTLS_SSL_IS_CLIENT,
                                     MBEDTLS_SSL_TRANSPORT_STREAM,
                                     MBEDTLS_SSL_PRESET_DEFAULT);
    if (rc != 0) { async_session_destroy(s); return npl_fixnum(rc); }

    mbedtls_ssl_conf_rng(&s->conf, mbedtls_ctr_drbg_random, &s->ctr_drbg);
    mbedtls_ssl_conf_min_tls_version(&s->conf,
        min_ver >= 3 ? MBEDTLS_SSL_VERSION_TLS1_3 : MBEDTLS_SSL_VERSION_TLS1_2);
    mbedtls_ssl_conf_authmode(&s->conf,
        verify ? MBEDTLS_SSL_VERIFY_REQUIRED : MBEDTLS_SSL_VERIFY_NONE);
    if (s->has_client_ca) mbedtls_ssl_conf_ca_chain(&s->conf, &s->client_ca, NULL);

    /* Optional client certificate (for mTLS) */
    if (npl_is_bytevector(cert_bv) && npl_is_bytevector(key_bv)) {
        size_t clen = 0, klen = 0;
        unsigned char *cbuf = bv_to_pem_buf(cert_bv, &clen);
        unsigned char *kbuf = bv_to_pem_buf(key_bv, &klen);
        if (cbuf && kbuf) {
            rc = mbedtls_x509_crt_parse(&s->client_cert, cbuf, clen);
            if (rc == 0)
                rc = mbedtls_pk_parse_key(&s->client_key, kbuf, klen, NULL, 0,
                                          mbedtls_ctr_drbg_random, &s->ctr_drbg);
            if (rc == 0)
                rc = mbedtls_pk_check_pair(&s->client_cert.pk, &s->client_key,
                                           mbedtls_ctr_drbg_random, &s->ctr_drbg);
            if (rc == 0) {
                s->has_client_cert = 1;
                rc = mbedtls_ssl_conf_own_cert(&s->conf, &s->client_cert, &s->client_key);
            }
        }
        free(cbuf);
        if (kbuf) { mbedtls_platform_zeroize(kbuf, klen); free(kbuf); }
        if (rc != 0) { async_session_destroy(s); return npl_fixnum(rc); }
    }

    /* Optional ALPN (NUL-separated bytevector of protocol names) */
    if (npl_is_bytevector(alpn_bv_list_or_false)) {
        NplBytevector *abv = npl_as_bytevector(alpn_bv_list_or_false);
        size_t pos = 0;
        while (pos < abv->length) {
            size_t end = pos;
            while (end < abv->length && abv->data[end] != 0) end++;
            if (end > pos) {
                char **grown = (char **)realloc(s->client_alpn,
                    (size_t)(s->client_alpn_len + 2) * sizeof(char *));
                if (!grown) { async_session_destroy(s); return npl_fixnum(NPL_TLS_OOM); }
                char *p = (char *)malloc(end - pos + 1);
                if (!p) { s->client_alpn = grown; async_session_destroy(s); return npl_fixnum(NPL_TLS_OOM); }
                memcpy(p, abv->data + pos, end - pos);
                p[end - pos] = '\0';
                grown[s->client_alpn_len] = p;
                grown[s->client_alpn_len + 1] = NULL;
                s->client_alpn = grown;
                s->client_alpn_len++;
            }
            pos = end + 1;
        }
        if (s->client_alpn_len > 0) {
            rc = mbedtls_ssl_conf_alpn_protocols(&s->conf, (const char **)s->client_alpn);
            if (rc != 0) { async_session_destroy(s); return npl_fixnum(rc); }
        }
    }

    rc = mbedtls_ssl_setup(&s->ssl, &s->conf);
    if (rc != 0) { async_session_destroy(s); return npl_fixnum(rc); }

    if (npl_is_bytevector(host_bv) && npl_as_bytevector(host_bv)->length > 0) {
        NplBytevector *hbv = npl_as_bytevector(host_bv);
        s->sni_name = (char *)malloc(hbv->length + 1);
        if (!s->sni_name) { async_session_destroy(s); return npl_fixnum(NPL_TLS_OOM); }
        memcpy(s->sni_name, hbv->data, hbv->length);
        s->sni_name[hbv->length] = '\0';
        rc = mbedtls_ssl_set_hostname(&s->ssl, s->sni_name);
        if (rc != 0) { async_session_destroy(s); return npl_fixnum(rc); }
    }

    mbedtls_ssl_set_bio(&s->ssl, s, eng_bio_send, eng_bio_recv, NULL);
    mbedtls_ssl_set_export_keys_cb(&s->ssl, eng_export_keys_cb, s);

    int64_t handle = async_session_register(s);
    if (handle <= 0) { async_session_destroy(s); return npl_fixnum(NPL_TLS_OOM); }
    return npl_fixnum(handle);
}

static AsyncTlsSession *async_get(NplVal h_val)
{
    if (!npl_is_fixnum(h_val)) return NULL;
    int64_t h = npl_fixnum_value(h_val);
    pthread_mutex_lock(&g_eng_lock);
    AsyncTlsSession *s = async_lookup_locked(h);
    pthread_mutex_unlock(&g_eng_lock);
    return s;
}

NplVal npl_tls_async_feed(NplVal h_val, NplVal bv_val, NplVal start_val, NplVal len_val)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s || !npl_is_bytevector(bv_val) || !npl_is_fixnum(start_val) || !npl_is_fixnum(len_val))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    NplBytevector *bv = npl_as_bytevector(bv_val);
    int64_t start = npl_fixnum_value(start_val);
    int64_t len = npl_fixnum_value(len_val);
    if (start < 0 || len < 0 || (uint64_t)start > bv->length || (uint64_t)len > bv->length - (uint64_t)start)
        return npl_fixnum(NPL_TLS_BAD_ARG);
    if (ebq_push(&s->in_q, bv->data + start, (size_t)len) != 0)
        return npl_fixnum(NPL_TLS_OOM);
    return npl_fixnum(len);
}

NplVal npl_tls_async_out_pending(NplVal h_val)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s) return npl_fixnum(0);
    return npl_fixnum((int64_t)ebq_len(&s->out_q));
}

NplVal npl_tls_async_drain(NplVal h_val, NplVal bv_val, NplVal start_val, NplVal len_val)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s || !npl_is_bytevector(bv_val) || !npl_is_fixnum(start_val) || !npl_is_fixnum(len_val))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    NplBytevector *bv = npl_as_bytevector(bv_val);
    int64_t start = npl_fixnum_value(start_val);
    int64_t len = npl_fixnum_value(len_val);
    if (start < 0 || len < 0 || (uint64_t)start > bv->length || (uint64_t)len > bv->length - (uint64_t)start)
        return npl_fixnum(NPL_TLS_BAD_ARG);
    size_t n = ebq_pop(&s->out_q, bv->data + start, (size_t)len);
    return npl_fixnum((int64_t)n);
}

NplVal npl_tls_async_handshake(NplVal h_val)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s) return npl_fixnum(NPL_TLS_BAD_ARG);
    if (s->state == SESS_CLOSED) return npl_fixnum(NPL_TLS_BAD_ARG);
    int rc = mbedtls_ssl_handshake(&s->ssl);
    if (rc == 0) {
        s->state = SESS_OPEN;
        return npl_fixnum(0);
    }
    if (rc == MBEDTLS_ERR_SSL_WANT_READ) return npl_fixnum(NPL_TLS_WANT_READ);
    if (rc == MBEDTLS_ERR_SSL_WANT_WRITE) return npl_fixnum(NPL_TLS_WANT_WRITE);
    return npl_fixnum(rc);
}

NplVal npl_tls_async_read(NplVal h_val, NplVal bv_val, NplVal start_val, NplVal len_val)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s || !npl_is_bytevector(bv_val) || !npl_is_fixnum(start_val) || !npl_is_fixnum(len_val))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    NplBytevector *bv = npl_as_bytevector(bv_val);
    int64_t start = npl_fixnum_value(start_val);
    int64_t len = npl_fixnum_value(len_val);
    if (start < 0 || len < 0 || (uint64_t)start > bv->length || (uint64_t)len > bv->length - (uint64_t)start)
        return npl_fixnum(NPL_TLS_BAD_ARG);
    if (len == 0) return npl_fixnum(0);
    int rc = mbedtls_ssl_read(&s->ssl, bv->data + start, (size_t)len);
    if (rc > 0) return npl_fixnum(rc);
    if (rc == 0 || rc == MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY) {
        s->peer_closed_cleanly = 1;
        s->state = SESS_CLOSED;
        return npl_fixnum(NPL_TLS_EOF);
    }
    if (rc == MBEDTLS_ERR_SSL_WANT_READ) return npl_fixnum(NPL_TLS_WANT_READ);
    if (rc == MBEDTLS_ERR_SSL_WANT_WRITE) return npl_fixnum(NPL_TLS_WANT_WRITE);
    if (rc == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET)
        return npl_fixnum(NPL_TLS_WANT_READ);
    return npl_fixnum(rc);
}

NplVal npl_tls_async_write(NplVal h_val, NplVal bv_val, NplVal start_val, NplVal len_val)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s || !npl_is_bytevector(bv_val) || !npl_is_fixnum(start_val) || !npl_is_fixnum(len_val))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    NplBytevector *bv = npl_as_bytevector(bv_val);
    int64_t start = npl_fixnum_value(start_val);
    int64_t len = npl_fixnum_value(len_val);
    if (start < 0 || len < 0 || (uint64_t)start > bv->length || (uint64_t)len > bv->length - (uint64_t)start)
        return npl_fixnum(NPL_TLS_BAD_ARG);
    if (len == 0) return npl_fixnum(0);
    if (ebq_len(&s->out_q) >= TLS_OUT_BUF_LIMIT)
        return npl_fixnum(NPL_TLS_BUSY);
    size_t chunk = (size_t)len;
    if (chunk > 16384) chunk = 16384;
    int rc = mbedtls_ssl_write(&s->ssl, bv->data + start, chunk);
    if (rc >= 0) return npl_fixnum(rc);
    if (rc == MBEDTLS_ERR_SSL_WANT_WRITE) return npl_fixnum(NPL_TLS_BUSY);
    if (rc == MBEDTLS_ERR_SSL_WANT_READ) return npl_fixnum(NPL_TLS_WANT_READ);
    return npl_fixnum(rc);
}

NplVal npl_tls_async_close(NplVal h_val)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s) return npl_fixnum(0);
    if (s->state == SESS_OPEN || s->state == SESS_HANDSHAKE) {
        (void)mbedtls_ssl_close_notify(&s->ssl);
        s->state = SESS_CLOSING;
    }
    return npl_fixnum(0);
}

NplVal npl_tls_async_free(NplVal h_val)
{
    if (!npl_is_fixnum(h_val)) return npl_fixnum(0);
    int64_t h = npl_fixnum_value(h_val);
    pthread_mutex_lock(&g_eng_lock);
    AsyncTlsSession *s = async_lookup_locked(h);
    if (s) g_async_sessions[ENG_IDX(h)] = NULL;
    pthread_mutex_unlock(&g_eng_lock);
    if (s) async_session_destroy(s);
    return npl_fixnum(0);
}

NplVal npl_tls_async_state(NplVal h_val)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s) return npl_fixnum(SESS_CLOSED);
    return npl_fixnum(s->state);
}

NplVal npl_tls_async_peer_verified(NplVal h_val)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s) return npl_fixnum(0);
    const mbedtls_x509_crt *peer = mbedtls_ssl_get_peer_cert(&s->ssl);
    if (!peer) return npl_fixnum(0);
    uint32_t res = mbedtls_ssl_get_verify_result(&s->ssl);
    return npl_fixnum(res == 0 ? 1 : 0);
}

/* kind: 0=version, 1=cipher-suite, 2=sni, 3=alpn */
NplVal npl_tls_async_info(NplVal h_val, NplVal kind_val, NplVal buf_val)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s || !npl_is_fixnum(kind_val) || !npl_is_bytevector(buf_val))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    int kind = (int)npl_fixnum_value(kind_val);
    const char *str = NULL;
    if (kind == 0) str = mbedtls_ssl_get_version(&s->ssl);
    else if (kind == 1) str = mbedtls_ssl_get_ciphersuite(&s->ssl);
    else if (kind == 2) str = s->sni_name;
    else if (kind == 3) str = mbedtls_ssl_get_alpn_protocol(&s->ssl);
    if (!str) return npl_fixnum(-1);
    size_t slen = strlen(str);
    NplBytevector *bv = npl_as_bytevector(buf_val);
    size_t copy = slen < bv->length ? slen : bv->length;
    memcpy(bv->data, str, copy);
    return npl_fixnum((int64_t)copy);
}

NplVal npl_tls_async_peer_cert_pem(NplVal h_val, NplVal buf_val)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s || !npl_is_bytevector(buf_val)) return npl_fixnum(NPL_TLS_BAD_ARG);
    const mbedtls_x509_crt *peer = mbedtls_ssl_get_peer_cert(&s->ssl);
    if (!peer || !peer->raw.p || peer->raw.len == 0) return npl_fixnum(-1);
    NplBytevector *bv = npl_as_bytevector(buf_val);
    size_t olen = 0;
    int rc = mbedtls_pem_write_buffer("-----BEGIN CERTIFICATE-----\n",
                                      "-----END CERTIFICATE-----\n",
                                      peer->raw.p, peer->raw.len,
                                      bv->data, bv->length, &olen);
    if (rc != 0) return npl_fixnum(rc);
    /* mbedtls_pem_write_buffer includes trailing NUL in olen */
    if (olen > 0 && bv->data[olen - 1] == '\0') olen--;
    return npl_fixnum((int64_t)olen);
}

/* RFC 5929 tls-server-end-point */
NplVal npl_tls_async_cb_server_ep(NplVal h_val, NplVal out_bv)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s || !npl_is_bytevector(out_bv)) return npl_fixnum(NPL_TLS_BAD_ARG);
    const mbedtls_x509_crt *cert = s->is_server
        ? s->selected_server_cert
        : mbedtls_ssl_get_peer_cert(&s->ssl);
    if (!cert || !cert->raw.p || cert->raw.len == 0) return npl_fixnum(-1);

    mbedtls_md_type_t md_type = cert->MBEDTLS_PRIVATE(sig_md);
    if (md_type == MBEDTLS_MD_NONE || md_type == MBEDTLS_MD_MD5 ||
        md_type == MBEDTLS_MD_SHA1) {
        md_type = MBEDTLS_MD_SHA256;
    }
    const mbedtls_md_info_t *info = mbedtls_md_info_from_type(md_type);
    if (!info) info = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    unsigned char dlen = mbedtls_md_get_size(info);
    NplBytevector *bv = npl_as_bytevector(out_bv);
    if (bv->length < dlen) return npl_fixnum(NPL_TLS_BAD_ARG);
    int rc = mbedtls_md(info, cert->raw.p, cert->raw.len, bv->data);
    if (rc != 0) return npl_fixnum(rc);
    return npl_fixnum(dlen);
}

/* RFC 9266 tls-exporter */
NplVal npl_tls_async_cb_exporter(NplVal h_val, NplVal label_bv,
                                 NplVal ctx_bv, NplVal out_bv)
{
    AsyncTlsSession *s = async_get(h_val);
    if (!s || !npl_is_bytevector(label_bv) || !npl_is_bytevector(out_bv))
        return npl_fixnum(NPL_TLS_BAD_ARG);
    if (!s->has_exporter_keys) return npl_fixnum(-1);

    NplBytevector *lbv = npl_as_bytevector(label_bv);
    NplBytevector *obv = npl_as_bytevector(out_bv);
    int has_ctx = npl_is_bytevector(ctx_bv);
    NplBytevector *cbv = has_ctx ? npl_as_bytevector(ctx_bv) : NULL;

    if (!s->is_tls13_keys) {
        /* TLS 1.2 RFC 5705 exporter using mbedtls_ssl_tls_prf */
        size_t seed_len = 64 + (has_ctx ? (2 + cbv->length) : 0);
        unsigned char *seed = (unsigned char *)malloc(seed_len);
        char *label = (char *)malloc(lbv->length + 1);
        if (!seed || !label) { free(seed); free(label); return npl_fixnum(NPL_TLS_OOM); }
        memcpy(seed, s->client_random, 32);
        memcpy(seed + 32, s->server_random, 32);
        if (has_ctx) {
            seed[64] = (unsigned char)((cbv->length >> 8) & 0xFF);
            seed[65] = (unsigned char)(cbv->length & 0xFF);
            if (cbv->length > 0) memcpy(seed + 66, cbv->data, cbv->length);
        }
        memcpy(label, lbv->data, lbv->length);
        label[lbv->length] = '\0';
        int rc = mbedtls_ssl_tls_prf(s->prf_type,
                                     s->master_secret, s->master_secret_len,
                                     label, seed, seed_len,
                                     obv->data, obv->length);
        free(seed);
        free(label);
        if (rc != 0) return npl_fixnum(rc);
        return npl_fixnum((int64_t)obv->length);
    }

#if defined(MBEDTLS_SSL_PROTO_TLS1_3)
    /* TLS 1.3 RFC 8446 §7.5 / RFC 9266:
     *   TLS-Exporter(label, context_value, key_length) =
     *     HKDF-Expand-Label(Derive-Secret(exporter_master_secret, label, ""),
     *                       "exporter", Hash(context_value), key_length)
     */
    if (!s->ssl.session) return npl_fixnum(-1);
    if (lbv->length > 249 || obv->length > 65535) return npl_fixnum(NPL_TLS_BAD_ARG);

    /* Mbed TLS 3.6 passes MBEDTLS_SSL_TLS_PRF_NONE to the TLS 1.3 key-export
     * callback; derive the digest from the negotiated cipher suite instead. */
    const mbedtls_ssl_ciphersuite_t *cs =
        mbedtls_ssl_ciphersuite_from_id(s->ssl.session->ciphersuite);
    if (!cs) return npl_fixnum(-1);
    mbedtls_md_type_t md_type = (mbedtls_md_type_t)cs->mac;
    if (md_type != MBEDTLS_MD_SHA256 && md_type != MBEDTLS_MD_SHA384) {
        if (s->tls13_client_len == 48) md_type = MBEDTLS_MD_SHA384;
        else if (s->tls13_client_len == 32) md_type = MBEDTLS_MD_SHA256;
        else return npl_fixnum(-1);
    }
    const mbedtls_md_info_t *md_info = mbedtls_md_info_from_type(md_type);
    if (!md_info) return npl_fixnum(-1);
    size_t hash_len = mbedtls_md_get_size(md_info);
    if (hash_len == 0 || hash_len > MBEDTLS_TLS1_3_MD_MAX_SIZE ||
        (s->tls13_client_len > 0 && s->tls13_client_len != hash_len) ||
        obv->length > 255 * hash_len)
        return npl_fixnum(NPL_TLS_BAD_ARG);

    unsigned char empty_hash[MBEDTLS_TLS1_3_MD_MAX_SIZE];
    unsigned char ctx_hash[MBEDTLS_TLS1_3_MD_MAX_SIZE];
    unsigned char derived[MBEDTLS_TLS1_3_MD_MAX_SIZE];
    int rc = mbedtls_md(md_info, (const unsigned char *)"", 0, empty_hash);
    if (rc != 0) return npl_fixnum(rc);

    if (has_ctx && cbv->length > 0) {
        rc = mbedtls_md(md_info, cbv->data, cbv->length, ctx_hash);
        if (rc != 0) return npl_fixnum(rc);
    } else {
        memcpy(ctx_hash, empty_hash, hash_len);
    }

    /* Step 1: derived = HKDF-Expand-Label(exporter_master_secret, label, Hash(""), hash_len) */
    unsigned char hkdf_label[2 + 1 + 6 + 249 + 1 + MBEDTLS_TLS1_3_MD_MAX_SIZE];
    size_t pos = 0;
    hkdf_label[pos++] = (unsigned char)((hash_len >> 8) & 0xFF);
    hkdf_label[pos++] = (unsigned char)(hash_len & 0xFF);
    hkdf_label[pos++] = (unsigned char)(6 + lbv->length);
    memcpy(hkdf_label + pos, "tls13 ", 6);
    pos += 6;
    if (lbv->length > 0) {
        memcpy(hkdf_label + pos, lbv->data, lbv->length);
        pos += lbv->length;
    }
    hkdf_label[pos++] = (unsigned char)hash_len;
    memcpy(hkdf_label + pos, empty_hash, hash_len);
    pos += hash_len;

    const unsigned char *ems = s->ssl.session->app_secrets.exporter_master_secret;
    rc = mbedtls_hkdf_expand(md_info, ems, hash_len, hkdf_label, pos, derived, hash_len);
    if (rc != 0) {
        mbedtls_platform_zeroize(derived, sizeof(derived));
        return npl_fixnum(rc);
    }

    /* Step 2: out = HKDF-Expand-Label(derived, "exporter", Hash(context_value), key_length) */
    static const unsigned char exp_lbl[] = "tls13 exporter";
    pos = 0;
    hkdf_label[pos++] = (unsigned char)((obv->length >> 8) & 0xFF);
    hkdf_label[pos++] = (unsigned char)(obv->length & 0xFF);
    hkdf_label[pos++] = 14; /* strlen("tls13 exporter") */
    memcpy(hkdf_label + pos, exp_lbl, 14);
    pos += 14;
    hkdf_label[pos++] = (unsigned char)hash_len;
    memcpy(hkdf_label + pos, ctx_hash, hash_len);
    pos += hash_len;

    rc = mbedtls_hkdf_expand(md_info, derived, hash_len, hkdf_label, pos,
                             obv->data, obv->length);
    mbedtls_platform_zeroize(derived, sizeof(derived));
    if (rc != 0) return npl_fixnum(rc);
    return npl_fixnum((int64_t)obv->length);
#else
    return npl_fixnum(-7);
#endif
}
