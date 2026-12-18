/* Self-contained RFC 9106 Argon2id (version 0x13) + BLAKE2b reference implementation.
 * Zero external dependencies; memory is zeroized before free. */
#include "crypto_argon2id.h"
#include <stdlib.h>
#include <string.h>

/* ---- BLAKE2b (RFC 7693) ---- */
typedef struct {
    uint64_t h[8];
    uint64_t t[2];
    uint64_t f[2];
    uint8_t  buf[128];
    size_t   buflen;
    size_t   outlen;
} Blake2bCtx;

static const uint64_t B2B_IV[8] = {
    0x6a09e667f3bcc908ULL, 0xbb67ae8584caa73bULL,
    0x3c6ef372fe94f82bULL, 0xa54ff53a5f1d36f1ULL,
    0x510e527fade682d1ULL, 0x9b05688c2b3e6c1fULL,
    0x1f83d9abfb41bd6bULL, 0x5be0cd19137e2179ULL
};

static const uint8_t B2B_SIGMA[12][16] = {
    { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,12,13,14,15},
    {14,10, 4, 8, 9,15,13, 6, 1,12, 0, 2,11, 7, 5, 3},
    {11, 8,12, 0, 5, 2,15,13,10,14, 3, 6, 7, 1, 9, 4},
    { 7, 9, 3, 1,13,12,11,14, 2, 6, 5,10, 4, 0,15, 8},
    { 9, 0, 5, 7, 2, 4,10,15,14, 1,11,12, 6, 8, 3,13},
    { 2,12, 6,10, 0,11, 8, 3, 4,13, 7, 5,15,14, 1, 9},
    {12, 5, 1,15,14,13, 4,10, 0, 7, 6, 3, 9, 2, 8,11},
    {13,11, 7,14,12, 1, 3, 9, 5, 0,15, 4, 8, 6, 2,10},
    { 6,15,14, 9,11, 3, 0, 8,12, 2,13, 7, 1, 4,10, 5},
    {10, 2, 8, 4, 7, 6, 1, 5,15,11, 9,14, 3,12,13, 0},
    { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,12,13,14,15},
    {14,10, 4, 8, 9,15,13, 6, 1,12, 0, 2,11, 7, 5, 3}
};

static inline uint64_t rotr64(uint64_t x, unsigned n) {
    return (x >> n) | (x << (64 - n));
}

static inline uint64_t load64_le(const uint8_t *p) {
    return ((uint64_t)p[0])       | ((uint64_t)p[1] << 8)  |
           ((uint64_t)p[2] << 16) | ((uint64_t)p[3] << 24) |
           ((uint64_t)p[4] << 32) | ((uint64_t)p[5] << 40) |
           ((uint64_t)p[6] << 48) | ((uint64_t)p[7] << 56);
}

static inline void store64_le(uint8_t *p, uint64_t v) {
    for (int i = 0; i < 8; i++) p[i] = (uint8_t)(v >> (8 * i));
}

static inline void store32_le(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xff);
    p[1] = (uint8_t)((v >> 8) & 0xff);
    p[2] = (uint8_t)((v >> 16) & 0xff);
    p[3] = (uint8_t)((v >> 24) & 0xff);
}

static void b2b_compress(Blake2bCtx *ctx, const uint8_t block[128]) {
    uint64_t m[16], v[16];
    for (int i = 0; i < 16; i++) m[i] = load64_le(block + i * 8);
    for (int i = 0; i < 8; i++) {
        v[i] = ctx->h[i];
        v[i + 8] = B2B_IV[i];
    }
    v[12] ^= ctx->t[0];
    v[13] ^= ctx->t[1];
    v[14] ^= ctx->f[0];
    v[15] ^= ctx->f[1];

#define B2G(r, i, a, b, c, d) do { \
    a = a + b + m[B2B_SIGMA[r][2*i+0]]; d = rotr64(d ^ a, 32); \
    c = c + d;                          b = rotr64(b ^ c, 24); \
    a = a + b + m[B2B_SIGMA[r][2*i+1]]; d = rotr64(d ^ a, 16); \
    c = c + d;                          b = rotr64(b ^ c, 63); \
} while (0)

    for (int r = 0; r < 12; r++) {
        B2G(r, 0, v[0], v[4], v[ 8], v[12]);
        B2G(r, 1, v[1], v[5], v[ 9], v[13]);
        B2G(r, 2, v[2], v[6], v[10], v[14]);
        B2G(r, 3, v[3], v[7], v[11], v[15]);
        B2G(r, 4, v[0], v[5], v[10], v[15]);
        B2G(r, 5, v[1], v[6], v[11], v[12]);
        B2G(r, 6, v[2], v[7], v[ 8], v[13]);
        B2G(r, 7, v[3], v[4], v[ 9], v[14]);
    }
#undef B2G
    for (int i = 0; i < 8; i++) ctx->h[i] ^= v[i] ^ v[i + 8];
}

static void b2b_init(Blake2bCtx *ctx, size_t outlen) {
    memset(ctx, 0, sizeof(*ctx));
    for (int i = 0; i < 8; i++) ctx->h[i] = B2B_IV[i];
    ctx->h[0] ^= 0x01010000ULL ^ (uint64_t)outlen;
    ctx->outlen = outlen;
}

static void b2b_update(Blake2bCtx *ctx, const uint8_t *in, size_t inlen) {
    while (inlen > 0) {
        if (ctx->buflen == 128) {
            ctx->t[0] += 128;
            if (ctx->t[0] < 128) ctx->t[1]++;
            b2b_compress(ctx, ctx->buf);
            ctx->buflen = 0;
        }
        size_t take = 128 - ctx->buflen;
        if (take > inlen) take = inlen;
        memcpy(ctx->buf + ctx->buflen, in, take);
        ctx->buflen += take;
        in += take;
        inlen -= take;
    }
}

static void b2b_update_u32(Blake2bCtx *ctx, uint32_t v) {
    uint8_t b[4];
    store32_le(b, v);
    b2b_update(ctx, b, 4);
}

static void b2b_final(Blake2bCtx *ctx, uint8_t *out) {
    ctx->t[0] += ctx->buflen;
    if (ctx->t[0] < ctx->buflen) ctx->t[1]++;
    ctx->f[0] = ~0ULL;
    memset(ctx->buf + ctx->buflen, 0, 128 - ctx->buflen);
    b2b_compress(ctx, ctx->buf);
    uint8_t tmp[64];
    for (int i = 0; i < 8; i++) store64_le(tmp + i * 8, ctx->h[i]);
    memcpy(out, tmp, ctx->outlen);
}

/* Variable-length hash H' (RFC 9106 §3.3) */
static void blake2b_long(uint8_t *out, size_t outlen, const uint8_t *in, size_t inlen) {
    uint8_t len_le[4];
    store32_le(len_le, (uint32_t)outlen);
    Blake2bCtx ctx;
    if (outlen <= 64) {
        b2b_init(&ctx, outlen);
        b2b_update(&ctx, len_le, 4);
        b2b_update(&ctx, in, inlen);
        b2b_final(&ctx, out);
        return;
    }
    uint8_t v[64];
    b2b_init(&ctx, 64);
    b2b_update(&ctx, len_le, 4);
    b2b_update(&ctx, in, inlen);
    b2b_final(&ctx, v);
    memcpy(out, v, 32);
    out += 32;
    size_t rem = outlen - 32;
    while (rem > 64) {
        b2b_init(&ctx, 64);
        b2b_update(&ctx, v, 64);
        b2b_final(&ctx, v);
        memcpy(out, v, 32);
        out += 32;
        rem -= 32;
    }
    b2b_init(&ctx, rem);
    b2b_update(&ctx, v, 64);
    b2b_final(&ctx, out);
}

/* ---- Argon2id Core (RFC 9106) ---- */
typedef struct { uint64_t v[128]; } A2Block;

static inline uint64_t fBlaMka(uint64_t x, uint64_t y) {
    uint64_t xy = (uint64_t)(uint32_t)x * (uint64_t)(uint32_t)y;
    return x + y + 2ULL * xy;
}

#define A2G(a, b, c, d) do { \
    a = fBlaMka(a, b); d = rotr64(d ^ a, 32); \
    c = fBlaMka(c, d); b = rotr64(b ^ c, 24); \
    a = fBlaMka(a, b); d = rotr64(d ^ a, 16); \
    c = fBlaMka(c, d); b = rotr64(b ^ c, 63); \
} while (0)

#define A2P(v0,v1,v2,v3,v4,v5,v6,v7,v8,v9,v10,v11,v12,v13,v14,v15) do { \
    A2G(v0, v4,  v8, v12); A2G(v1, v5,  v9, v13); \
    A2G(v2, v6, v10, v14); A2G(v3, v7, v11, v15); \
    A2G(v0, v5, v10, v15); A2G(v1, v6, v11, v12); \
    A2G(v2, v7,  v8, v13); A2G(v3, v4,  v9, v14); \
} while (0)

static void fill_block(const A2Block *prev, const A2Block *ref, A2Block *next, int with_xor) {
    A2Block R, Z;
    for (int i = 0; i < 128; i++) R.v[i] = ref->v[i] ^ prev->v[i];
    Z = R;
    for (int i = 0; i < 8; i++) {
        int b = 16 * i;
        A2P(Z.v[b+0],  Z.v[b+1],  Z.v[b+2],  Z.v[b+3],
            Z.v[b+4],  Z.v[b+5],  Z.v[b+6],  Z.v[b+7],
            Z.v[b+8],  Z.v[b+9],  Z.v[b+10], Z.v[b+11],
            Z.v[b+12], Z.v[b+13], Z.v[b+14], Z.v[b+15]);
    }
    for (int i = 0; i < 8; i++) {
        int b = 2 * i;
        A2P(Z.v[b+0],   Z.v[b+1],   Z.v[b+16],  Z.v[b+17],
            Z.v[b+32],  Z.v[b+33],  Z.v[b+48],  Z.v[b+49],
            Z.v[b+64],  Z.v[b+65],  Z.v[b+80],  Z.v[b+81],
            Z.v[b+96],  Z.v[b+97],  Z.v[b+112], Z.v[b+113]);
    }
    if (with_xor) {
        for (int i = 0; i < 128; i++) next->v[i] ^= R.v[i] ^ Z.v[i];
    } else {
        for (int i = 0; i < 128; i++) next->v[i] = R.v[i] ^ Z.v[i];
    }
}

static void next_addresses(A2Block *addr, A2Block *input, const A2Block *zero) {
    input->v[6]++;
    fill_block(zero, input, addr, 0);
    fill_block(zero, addr, addr, 0);
}

static uint32_t index_alpha(uint32_t pass, uint32_t slice, uint32_t index,
                            uint32_t lane_len, uint32_t seg_len,
                            uint32_t pseudo_rand, int same_lane) {
    uint32_t ref_area_size;
    if (pass == 0) {
        if (slice == 0) {
            ref_area_size = index - 1;
        } else if (same_lane) {
            ref_area_size = slice * seg_len + index - 1;
        } else {
            ref_area_size = slice * seg_len + (index == 0 ? (uint32_t)-1 : 0);
        }
    } else {
        if (same_lane) {
            ref_area_size = lane_len - seg_len + index - 1;
        } else {
            ref_area_size = lane_len - seg_len + (index == 0 ? (uint32_t)-1 : 0);
        }
    }
    uint64_t rel = pseudo_rand;
    rel = (rel * rel) >> 32;
    rel = ref_area_size - 1 - ((ref_area_size * rel) >> 32);
    uint32_t start_pos = (pass != 0 && slice != 3) ? (slice + 1) * seg_len : 0;
    return (uint32_t)((start_pos + rel) % lane_len);
}

static void secure_zero(void *p, size_t n) {
    volatile uint8_t *vp = (volatile uint8_t *)p;
    while (n--) *vp++ = 0;
}

int npl_argon2id_hash(const uint8_t *pwd, size_t pwdlen,
                      const uint8_t *salt, size_t saltlen,
                      uint32_t m_cost_kib, uint32_t t_cost,
                      uint32_t parallelism,
                      uint8_t *out, size_t outlen) {
    if (!out || outlen < 4 || parallelism < 1 || parallelism > 16777215 ||
        t_cost < 1 || m_cost_kib < 8 * parallelism || saltlen < 8) {
        return -1;
    }

    uint32_t mem_blocks = m_cost_kib;
    if (mem_blocks < 8 * parallelism) mem_blocks = 8 * parallelism;
    uint32_t seg_len = mem_blocks / (parallelism * 4);
    uint32_t lane_len = seg_len * 4;
    mem_blocks = lane_len * parallelism;

    /* H_0 = BLAKE2b-512(p, T, m, t, v=0x13, y=2 (Argon2id), |P|, P, |S|, S, 0, 0) */
    uint8_t h0[72];
    Blake2bCtx ctx;
    b2b_init(&ctx, 64);
    b2b_update_u32(&ctx, parallelism);
    b2b_update_u32(&ctx, (uint32_t)outlen);
    b2b_update_u32(&ctx, m_cost_kib);
    b2b_update_u32(&ctx, t_cost);
    b2b_update_u32(&ctx, 0x13); /* version 1.3 */
    b2b_update_u32(&ctx, 2);    /* Argon2id */
    b2b_update_u32(&ctx, (uint32_t)pwdlen);
    if (pwdlen > 0) b2b_update(&ctx, pwd, pwdlen);
    b2b_update_u32(&ctx, (uint32_t)saltlen);
    if (saltlen > 0) b2b_update(&ctx, salt, saltlen);
    b2b_update_u32(&ctx, 0);    /* secret len */
    b2b_update_u32(&ctx, 0);    /* associated data len */
    b2b_final(&ctx, h0);

    A2Block *mem = (A2Block *)calloc(mem_blocks, sizeof(A2Block));
    if (!mem) {
        secure_zero(h0, sizeof(h0));
        return -2;
    }

    /* Initial blocks B[lane][0] and B[lane][1] */
    uint8_t block_bytes[1024];
    for (uint32_t l = 0; l < parallelism; l++) {
        store32_le(h0 + 68, l);
        for (uint32_t idx = 0; idx < 2; idx++) {
            store32_le(h0 + 64, idx);
            blake2b_long(block_bytes, 1024, h0, 72);
            A2Block *dst = &mem[l * lane_len + idx];
            for (int i = 0; i < 128; i++) dst->v[i] = load64_le(block_bytes + i * 8);
        }
    }
    secure_zero(block_bytes, sizeof(block_bytes));
    secure_zero(h0, sizeof(h0));

    A2Block zero_blk, addr_blk, input_blk;
    memset(&zero_blk, 0, sizeof(zero_blk));

    for (uint32_t pass = 0; pass < t_cost; pass++) {
        for (uint32_t slice = 0; slice < 4; slice++) {
            int data_indep = (pass == 0 && slice < 2);
            for (uint32_t lane = 0; lane < parallelism; lane++) {
                uint32_t start_idx = (pass == 0 && slice == 0) ? 2 : 0;
                if (data_indep) {
                    memset(&input_blk, 0, sizeof(input_blk));
                    input_blk.v[0] = pass;
                    input_blk.v[1] = lane;
                    input_blk.v[2] = slice;
                    input_blk.v[3] = mem_blocks;
                    input_blk.v[4] = t_cost;
                    input_blk.v[5] = 2; /* Argon2id */
                    if (pass == 0 && slice == 0) next_addresses(&addr_blk, &input_blk, &zero_blk);
                }
                uint32_t curr = lane * lane_len + slice * seg_len + start_idx;
                uint32_t prev = (slice * seg_len + start_idx == 0)
                                    ? (lane * lane_len + lane_len - 1)
                                    : (curr - 1);
                for (uint32_t i = start_idx; i < seg_len; i++, curr++, prev++) {
                    if (curr % lane_len == 1) prev = curr - 1;
                    uint64_t pseudo_rand;
                    if (data_indep) {
                        if (i % 128 == 0) next_addresses(&addr_blk, &input_blk, &zero_blk);
                        pseudo_rand = addr_blk.v[i % 128];
                    } else {
                        pseudo_rand = mem[prev].v[0];
                    }
                    uint32_t ref_lane = (uint32_t)((pseudo_rand >> 32) % parallelism);
                    if (pass == 0 && slice == 0) ref_lane = lane;
                    uint32_t ref_idx = index_alpha(pass, slice, i, lane_len, seg_len,
                                                   (uint32_t)pseudo_rand, ref_lane == lane);
                    fill_block(&mem[prev], &mem[ref_lane * lane_len + ref_idx],
                               &mem[curr], pass != 0);
                }
            }
        }
    }

    /* Final block C = XOR of last block of each lane */
    A2Block final_blk = mem[lane_len - 1];
    for (uint32_t l = 1; l < parallelism; l++) {
        const A2Block *last = &mem[l * lane_len + lane_len - 1];
        for (int i = 0; i < 128; i++) final_blk.v[i] ^= last->v[i];
    }
    uint8_t final_bytes[1024];
    for (int i = 0; i < 128; i++) store64_le(final_bytes + i * 8, final_blk.v[i]);
    blake2b_long(out, outlen, final_bytes, 1024);

    secure_zero(final_bytes, sizeof(final_bytes));
    secure_zero(&final_blk, sizeof(final_blk));
    secure_zero(mem, (size_t)mem_blocks * sizeof(A2Block));
    free(mem);
    return 0;
}
