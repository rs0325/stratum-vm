/*
 * Copyright (c) 1997, 2020, Oracle and/or its affiliates. All rights reserved.
 * Copyright (c) 2026, Stratum VM Contributors. All rights reserved.
 * DO NOT ALTER OR REMOVE COPYRIGHT NOTICES OR THIS FILE HEADER.
 *
 * This code is free software; you can redistribute it and/or modify it
 * under the terms of the GNU General Public License version 2 only, as
 * published by the Free Software Foundation.  Oracle designates this
 * particular file as subject to the "Classpath" exception as provided
 * by Oracle in the LICENSE file that accompanied this code.
 *
 * This code is distributed in the hope that it will be useful, but WITHOUT
 * ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
 * FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License
 * version 2 for more details (a copy is included in the LICENSE file that
 * accompanied this code).
 *
 * You should have received a copy of the GNU General Public License version
 * 2 along with this work; if not, write to the Free Software Foundation,
 * Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301 USA.
 *
 * Please contact Oracle, 500 Oracle Parkway, Redwood Shores, CA 94065 USA
 * or visit www.oracle.com if you need additional information or have any
 * questions.
 */

/*
 * Native method support for java.util.zip.Deflater
 *
 * Stratum VM optimizations:
 *  1. Lazy zlib-ng initialization: validates level/strategy eagerly in init()
 *     but defers deflateInit2() (~262 KB allocation) until the zlib-ng fallback
 *     path is actually entered.
 *  2. Lock-free per-level libdeflate compressor pool eliminating per-stream
 *     libdeflate_alloc_compressor/free overhead on DeflaterOutputStream,
 *     GZIPOutputStream, and ZipOutputStream.
 *  3. Staged libdeflate streaming compression (up to 256 KB): stages Z_NO_FLUSH
 *     input (direct GetByteArrayRegion into stage_in with zero GCLocker pinning)
 *     and compresses in one shot on Z_FINISH via libdeflate (draining via
 *     stage_out if caller's output buffer is smaller than compressed output),
 *     with transparent fallback to zlib-ng on >256 KB, SYNC_FLUSH/FULL_FLUSH,
 *     mid-stream setParams, or preset dictionaries.
 *  4. Avoids G1 GCLocker pinning for heap byte[] <= 128 KB via stack (<= 8 KB)
 *     or per-Deflater reusable C scratch buffers + GetByteArrayRegion /
 *     SetByteArrayRegion.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "jlong.h"
#include "jni.h"
#include "jni_util.h"
#include <zlib.h>
#ifdef STRATUM_USE_LIBDEFLATE
#include "libdeflate.h"
#ifdef _MSC_VER
#include <intrin.h>
#endif
#endif

#include "java_util_zip_Deflater.h"

#define DEF_MEM_LEVEL 8
#define STRATUM_STACK_BUF_SIZE   8192
#define STRATUM_SCRATCH_MAX_SIZE (128 * 1024)
#define STRATUM_DICT_STACK_SIZE  32768
#ifdef STRATUM_USE_LIBDEFLATE
#define STRATUM_STAGE_MAX_IN     (256 * 1024)
#define STRATUM_STAGE_MAX_OUT    (STRATUM_STAGE_MAX_IN + 4096)
#define STRATUM_COMP_POOL_LEVELS 10
#define STRATUM_COMP_POOL_SLOTS  16
#endif

typedef struct {
    z_stream strm;
    int level;
    int strategy;
    int nowrap;
    int strm_initialized;
    int has_dict;
    int zlib_active;
    int ld_finished;
#ifdef STRATUM_USE_LIBDEFLATE
    unsigned char *stage_in;
    size_t stage_in_cap;
    size_t stage_in_len;
    size_t stage_in_pos;
    unsigned char *stage_out;
    size_t stage_out_cap;
    size_t stage_out_len;
    size_t stage_out_pos;
    int stage_out_active;
    int zlib_hdr_emitted;
#endif
    unsigned char *scratch_in;
    size_t scratch_in_cap;
    unsigned char *scratch_out;
    size_t scratch_out_cap;
} DeflateContext;

#ifdef STRATUM_USE_LIBDEFLATE

typedef struct {
    struct libdeflate_compressor *comp;
    unsigned char *out_buf;
    size_t out_buf_cap;
} CompPoolSlot;

typedef union {
    void * volatile slot;
    unsigned char pad[64];
} CompPoolEntry;

static CompPoolEntry g_comp_pool[STRATUM_COMP_POOL_LEVELS][STRATUM_COMP_POOL_SLOTS];

static uint32_t comp_pool_index(JNIEnv *env)
{
    uint32_t h = (uint32_t)((uintptr_t)env >> 6);
    h *= 2654435761u;
    return (h >> 28) & (STRATUM_COMP_POOL_SLOTS - 1);
}

static CompPoolSlot *comp_pool_try_take(int level, uint32_t idx)
{
#if defined(_MSC_VER)
    if (g_comp_pool[level][idx].slot == NULL) {
        return NULL;
    }
#if defined(_WIN64)
    return (CompPoolSlot *)_InterlockedExchangePointer(&g_comp_pool[level][idx].slot, NULL);
#else
    return (CompPoolSlot *)(uintptr_t)_InterlockedExchange(
        (long volatile *)&g_comp_pool[level][idx].slot, 0L);
#endif
#elif defined(__GNUC__) || defined(__clang__)
    if (__atomic_load_n(&g_comp_pool[level][idx].slot, __ATOMIC_RELAXED) == NULL) {
        return NULL;
    }
    return (CompPoolSlot *)__atomic_exchange_n(
        &g_comp_pool[level][idx].slot, (void *)NULL, __ATOMIC_ACQ_REL);
#else
    (void)level;
    (void)idx;
    return NULL;
#endif
}

static int comp_pool_try_put(int level, uint32_t idx, CompPoolSlot *slot)
{
#if defined(_MSC_VER)
    if (g_comp_pool[level][idx].slot != NULL) {
        return 0;
    }
#if defined(_WIN64)
    return _InterlockedCompareExchangePointer(
        &g_comp_pool[level][idx].slot, (void *)slot, NULL) == NULL;
#else
    return _InterlockedCompareExchange(
        (long volatile *)&g_comp_pool[level][idx].slot, (long)(uintptr_t)slot, 0L) == 0L;
#endif
#elif defined(__GNUC__) || defined(__clang__)
    void *expected = NULL;
    if (__atomic_load_n(&g_comp_pool[level][idx].slot, __ATOMIC_RELAXED) != NULL) {
        return 0;
    }
    return __atomic_compare_exchange_n(
        &g_comp_pool[level][idx].slot, &expected, (void *)slot,
        0, __ATOMIC_RELEASE, __ATOMIC_RELAXED) ? 1 : 0;
#else
    (void)level;
    (void)idx;
    (void)slot;
    return 0;
#endif
}

static void free_comp_slot(CompPoolSlot *slot)
{
    if (slot != NULL) {
        if (slot->comp != NULL) {
            libdeflate_free_compressor(slot->comp);
        }
        free(slot->out_buf);
        free(slot);
    }
}

static CompPoolSlot *acquire_comp_slot(int level, uint32_t pref_idx)
{
    uint32_t i;
    CompPoolSlot *slot;

    if (level < 0 || level >= STRATUM_COMP_POOL_LEVELS) {
        return NULL;
    }
    for (i = 0; i < STRATUM_COMP_POOL_SLOTS; i++) {
        uint32_t idx = (pref_idx + i) & (STRATUM_COMP_POOL_SLOTS - 1);
        slot = comp_pool_try_take(level, idx);
        if (slot != NULL) {
            return slot;
        }
    }

    slot = (CompPoolSlot *)calloc(1, sizeof(CompPoolSlot));
    if (slot == NULL) {
        return NULL;
    }
    slot->comp = libdeflate_alloc_compressor(level);
    if (slot->comp == NULL) {
        free(slot);
        return NULL;
    }
    return slot;
}

static void release_comp_slot(int level, uint32_t pref_idx, CompPoolSlot *slot)
{
    uint32_t i;
    if (slot == NULL) {
        return;
    }
    if (level >= 0 && level < STRATUM_COMP_POOL_LEVELS) {
        for (i = 0; i < STRATUM_COMP_POOL_SLOTS; i++) {
            uint32_t idx = (pref_idx + i) & (STRATUM_COMP_POOL_SLOTS - 1);
            if (comp_pool_try_put(level, idx, slot)) {
                return;
            }
        }
    }
    free_comp_slot(slot);
}

static unsigned char *ensure_stage_buf(unsigned char **buf, size_t *cap,
                                       size_t needed, size_t max_cap)
{
    if (needed == 0 || needed > max_cap) {
        return NULL;
    }
    if (*cap >= needed) {
        return *buf;
    }
    size_t new_cap = (*cap == 0) ? 4096 : *cap;
    while (new_cap < needed) {
        if (new_cap >= max_cap / 2) {
            new_cap = max_cap;
            break;
        }
        new_cap <<= 1;
    }
    if (new_cap > max_cap) {
        new_cap = max_cap;
    }
    unsigned char *p = (unsigned char *)realloc(*buf, new_cap);
    if (p != NULL) {
        *buf = p;
        *cap = new_cap;
    }
    return p;
}

static int can_use_libdeflate(const DeflateContext *ctx)
{
    int mapped_level = (ctx->level == Z_DEFAULT_COMPRESSION) ? 6 : ctx->level;
    return !ctx->zlib_active &&
           !ctx->has_dict &&
           ctx->strategy == Z_DEFAULT_STRATEGY &&
           mapped_level >= 0 && mapped_level <= 9;
}

static void write_zlib_header(unsigned char dst[2], int mapped_level)
{
    unsigned int header = (Z_DEFLATED + ((MAX_WBITS - 8) << 4)) << 8;
    unsigned int level_flags;
    if (mapped_level < 2) {
        level_flags = 0;
    } else if (mapped_level < 6) {
        level_flags = 1;
    } else if (mapped_level == 6) {
        level_flags = 2;
    } else {
        level_flags = 3;
    }
    header |= (level_flags << 6);
    header += 31 - (header % 31);
    dst[0] = (unsigned char)(header >> 8);
    dst[1] = (unsigned char)(header & 0xff);
}

#endif /* STRATUM_USE_LIBDEFLATE */

static int ensure_deflate_strm(DeflateContext *ctx)
{
    if (ctx->strm_initialized) {
        return Z_OK;
    }
    memset(&ctx->strm, 0, sizeof(ctx->strm));
    int ret = deflateInit2(&ctx->strm, ctx->level, Z_DEFLATED,
                           ctx->nowrap ? -MAX_WBITS : MAX_WBITS,
                           DEF_MEM_LEVEL, ctx->strategy);
    if (ret == Z_OK) {
        ctx->strm_initialized = 1;
    }
    return ret;
}

static unsigned char *ensure_scratch(unsigned char **buf, size_t *cap, size_t needed)
{
    if (*cap >= needed) {
        return *buf;
    }
    size_t new_cap = *cap == 0 ? 16384 : *cap;
    while (new_cap < needed) {
        new_cap <<= 1;
    }
    if (new_cap > STRATUM_SCRATCH_MAX_SIZE) {
        new_cap = STRATUM_SCRATCH_MAX_SIZE;
    }
    unsigned char *p = (unsigned char *)realloc(*buf, new_cap);
    if (p != NULL) {
        *buf = p;
        *cap = new_cap;
    }
    return p;
}

static jbyte *acquire_input_bytes(JNIEnv *env, DeflateContext *ctx,
                                  jbyteArray arr, jint off, jint len,
                                  unsigned char *stack_buf,
                                  int *used_critical, jbyte **critical_base)
{
    *used_critical = 0;
    *critical_base = NULL;
    if (len <= 0) {
        return (jbyte *)stack_buf;
    }
    if (len <= STRATUM_STACK_BUF_SIZE) {
        (*env)->GetByteArrayRegion(env, arr, off, len, (jbyte *)stack_buf);
        return (jbyte *)stack_buf;
    }
    if (len <= STRATUM_SCRATCH_MAX_SIZE) {
        unsigned char *scratch = ensure_scratch(&ctx->scratch_in, &ctx->scratch_in_cap, (size_t)len);
        if (scratch != NULL) {
            (*env)->GetByteArrayRegion(env, arr, off, len, (jbyte *)scratch);
            return (jbyte *)scratch;
        }
    }
    jbyte *raw = (*env)->GetPrimitiveArrayCritical(env, arr, 0);
    if (raw == NULL) {
        if ((*env)->ExceptionOccurred(env) == NULL) {
            JNU_ThrowOutOfMemoryError(env, 0);
        }
        return NULL;
    }
    *used_critical = 1;
    *critical_base = raw;
    return raw + off;
}

static jbyte *acquire_output_bytes(JNIEnv *env, DeflateContext *ctx,
                                   jbyteArray arr, jint off, jint len,
                                   unsigned char *stack_buf,
                                   int *used_critical, jbyte **critical_base)
{
    *used_critical = 0;
    *critical_base = NULL;
    if (len <= 0) {
        return (jbyte *)stack_buf;
    }
    if (len <= STRATUM_STACK_BUF_SIZE) {
        return (jbyte *)stack_buf;
    }
    if (len <= STRATUM_SCRATCH_MAX_SIZE) {
        unsigned char *scratch = ensure_scratch(&ctx->scratch_out, &ctx->scratch_out_cap, (size_t)len);
        if (scratch != NULL) {
            return (jbyte *)scratch;
        }
    }
    jbyte *raw = (*env)->GetPrimitiveArrayCritical(env, arr, 0);
    if (raw == NULL) {
        if ((*env)->ExceptionOccurred(env) == NULL) {
            JNU_ThrowOutOfMemoryError(env, 0);
        }
        return NULL;
    }
    *used_critical = 1;
    *critical_base = raw;
    return raw + off;
}

static jlong pack_deflate_result(jint inputUsed, jint outputUsed, int finished, int setParams)
{
    return (jlong)((uint64_t)(uint32_t)inputUsed
         | ((uint64_t)(uint32_t)outputUsed << 31)
         | ((uint64_t)(finished ? 1 : 0) << 62)
         | ((uint64_t)(setParams ? 1 : 0) << 63));
}

JNIEXPORT jlong JNICALL
Java_java_util_zip_Deflater_init(JNIEnv *env, jclass cls, jint level,
                                 jint strategy, jboolean nowrap)
{
    (void)cls;
    if (((level < 0 || level > 9) && level != Z_DEFAULT_COMPRESSION) ||
        strategy < 0 || strategy > Z_FIXED) {
        JNU_ThrowIllegalArgumentException(env, 0);
        return jlong_zero;
    }

    DeflateContext *ctx = (DeflateContext *)calloc(1, sizeof(DeflateContext));
    if (ctx == NULL) {
        JNU_ThrowOutOfMemoryError(env, 0);
        return jlong_zero;
    }

    ctx->level = level;
    ctx->strategy = strategy;
    ctx->nowrap = nowrap ? 1 : 0;
    ctx->strm_initialized = 0;
    ctx->strm.adler = 1L;
    return ptr_to_jlong(ctx);
}

static void throwInternalErrorHelper(JNIEnv *env, z_stream *strm, const char *fixmsg) {
    const char *msg = (strm->msg != NULL) ? strm->msg : fixmsg;
    JNU_ThrowInternalError(env, msg);
}

static void checkSetDictionaryResult(JNIEnv *env, DeflateContext *ctx, jint res)
{
    switch (res) {
    case Z_OK:
        ctx->has_dict = 1;
        ctx->zlib_active = 1;
        break;
    case Z_STREAM_ERROR:
        JNU_ThrowIllegalArgumentException(env, 0);
        break;
    default:
        throwInternalErrorHelper(env, &ctx->strm, "unknown error in checkSetDictionaryResult");
        break;
    }
}

static int prepareDeflateSetDictionary(JNIEnv *env, DeflateContext *ctx)
{
    if (ctx->ld_finished
#ifdef STRATUM_USE_LIBDEFLATE
        || ctx->stage_out_active || ctx->stage_in_len > 0 || ctx->zlib_hdr_emitted
#endif
    ) {
        checkSetDictionaryResult(env, ctx, Z_STREAM_ERROR);
        return 0;
    }
    int init_res = ensure_deflate_strm(ctx);
    if (init_res == Z_MEM_ERROR) {
        JNU_ThrowOutOfMemoryError(env, 0);
        return 0;
    }
    if (init_res != Z_OK) {
        throwInternalErrorHelper(env, &ctx->strm, "deflateInit2 failed in setDictionary");
        return 0;
    }
    return 1;
}

JNIEXPORT void JNICALL
Java_java_util_zip_Deflater_setDictionary(JNIEnv *env, jclass cls, jlong addr,
                                          jbyteArray b, jint off, jint len)
{
    (void)cls;
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    int res;
    if (!prepareDeflateSetDictionary(env, ctx)) {
        return;
    }
    if (len >= 0 && len <= STRATUM_DICT_STACK_SIZE) {
        unsigned char stack_dict[STRATUM_DICT_STACK_SIZE];
        if (len > 0) {
            (*env)->GetByteArrayRegion(env, b, off, len, (jbyte *)stack_dict);
            if ((*env)->ExceptionCheck(env)) {
                return;
            }
        }
        res = deflateSetDictionary(&ctx->strm, (Bytef *)stack_dict, (uInt)len);
        checkSetDictionaryResult(env, ctx, res);
        return;
    }
    Bytef *buf = (*env)->GetPrimitiveArrayCritical(env, b, 0);
    if (buf == NULL) /* out of memory */
        return;
    res = deflateSetDictionary(&ctx->strm, buf + off, (uInt)len);
    (*env)->ReleasePrimitiveArrayCritical(env, b, buf, 0);
    checkSetDictionaryResult(env, ctx, res);
}

JNIEXPORT void JNICALL
Java_java_util_zip_Deflater_setDictionaryBuffer(JNIEnv *env, jclass cls, jlong addr,
                                                jlong bufferAddr, jint len)
{
    (void)cls;
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    if (!prepareDeflateSetDictionary(env, ctx)) {
        return;
    }
    Bytef *buf = (Bytef *)jlong_to_ptr(bufferAddr);
    int res = deflateSetDictionary(&ctx->strm, buf, (uInt)len);
    checkSetDictionaryResult(env, ctx, res);
}

static jint doDeflateCore(JNIEnv *env,
                          DeflateContext *ctx,
                          jbyte *input, jint inputLen,
                          jbyte *output, jint outputLen,
                          jint flush, jint params,
                          int *used_custom,
                          jint *custom_input_used,
                          jint *custom_output_used,
                          int *custom_finished,
                          int *custom_set_params)
{
    z_stream *strm = &ctx->strm;
    int setParams = params & 1;
    *used_custom = 0;
    *custom_input_used = 0;
    *custom_output_used = 0;
    *custom_finished = 0;
    *custom_set_params = setParams;

    /* 1. Stream already finished on libdeflate path */
    if (ctx->ld_finished) {
        if (setParams) {
            int strategy = (params >> 1) & 3;
            int level = params >> 3;
            if (((level >= 0 && level <= 9) || level == Z_DEFAULT_COMPRESSION) &&
                strategy >= 0 && strategy <= Z_FIXED) {
                ctx->level = level;
                ctx->strategy = strategy;
                if (ctx->strm_initialized) {
                    deflateParams(strm, level, strategy);
                }
            }
        }
        *used_custom = 1;
        *custom_input_used = 0;
        *custom_output_used = 0;
        *custom_finished = 1;
        *custom_set_params = 0;
        return Z_STREAM_END;
    }

#ifdef STRATUM_USE_LIBDEFLATE
    /* 2. Draining buffered libdeflate output on Z_FINISH */
    if (ctx->stage_out_active) {
        if (setParams) {
            int strategy = (params >> 1) & 3;
            int level = params >> 3;
            if (((level >= 0 && level <= 9) || level == Z_DEFAULT_COMPRESSION) &&
                strategy >= 0 && strategy <= Z_FIXED) {
                ctx->level = level;
                ctx->strategy = strategy;
                if (ctx->strm_initialized) {
                    deflateParams(strm, level, strategy);
                }
            }
        }
        size_t rem = ctx->stage_out_len - ctx->stage_out_pos;
        size_t to_copy = 0;
        if (outputLen > 0) {
            to_copy = ((size_t)outputLen < rem) ? (size_t)outputLen : rem;
        }
        if (to_copy > 0) {
            memcpy(output, ctx->stage_out + ctx->stage_out_pos, to_copy);
            ctx->stage_out_pos += to_copy;
            strm->total_out += (uLong)to_copy;
        }
        *used_custom = 1;
        *custom_input_used = 0;
        *custom_output_used = (jint)to_copy;
        *custom_set_params = 0;
        if (ctx->stage_out_pos >= ctx->stage_out_len) {
            ctx->stage_out_active = 0;
            ctx->stage_out_len = 0;
            ctx->stage_out_pos = 0;
            ctx->ld_finished = 1;
            *custom_finished = 1;
            return Z_STREAM_END;
        }
        *custom_finished = 0;
        return (to_copy > 0) ? Z_OK : Z_BUF_ERROR;
    }
#endif

    /* 3. Fresh-state setParams (before any input has been compressed/staged):
     *    updates level/strategy lazily without initializing zlib-ng. */
    if (setParams && !ctx->zlib_active
#ifdef STRATUM_USE_LIBDEFLATE
        && ctx->stage_in_len == 0 && !ctx->zlib_hdr_emitted
#endif
    ) {
        int strategy = (params >> 1) & 3;
        int level = params >> 3;
        if (((level < 0 || level > 9) && level != Z_DEFAULT_COMPRESSION) ||
            strategy < 0 || strategy > Z_FIXED) {
            return Z_STREAM_ERROR;
        }
        if (ctx->strm_initialized) {
            int pres = deflateParams(strm, level, strategy);
            if (pres != Z_OK) {
                return pres;
            }
        }
        ctx->level = level;
        ctx->strategy = strategy;
        *used_custom = 1;
        *custom_input_used = 0;
        *custom_output_used = 0;
        *custom_finished = 0;
        *custom_set_params = 0;
        return Z_OK;
    }

#ifdef STRATUM_USE_LIBDEFLATE
    /* 4. Staged Z_NO_FLUSH accumulation up to 256 KB */
    if (!setParams && can_use_libdeflate(ctx) && flush == Z_NO_FLUSH) {
        if (outputLen <= 0 || inputLen <= 0) {
            *used_custom = 1;
            *custom_input_used = 0;
            *custom_output_used = 0;
            *custom_finished = 0;
            *custom_set_params = 0;
            return Z_BUF_ERROR;
        }
        if ((ctx->nowrap || ctx->zlib_hdr_emitted || outputLen >= 2) &&
            (size_t)inputLen <= STRATUM_STAGE_MAX_IN - ctx->stage_in_len) {
            unsigned char *dst = ensure_stage_buf(&ctx->stage_in, &ctx->stage_in_cap,
                                                  ctx->stage_in_len + (size_t)inputLen,
                                                  STRATUM_STAGE_MAX_IN);
            if (dst != NULL) {
                jint out_written = 0;
                memcpy(dst + ctx->stage_in_len, input, (size_t)inputLen);
                ctx->stage_in_len += (size_t)inputLen;
                strm->total_in += (uLong)inputLen;
                if (!ctx->nowrap && !ctx->zlib_hdr_emitted) {
                    int mapped_level = (ctx->level == Z_DEFAULT_COMPRESSION) ? 6 : ctx->level;
                    write_zlib_header((unsigned char *)output, mapped_level);
                    ctx->zlib_hdr_emitted = 1;
                    strm->total_out += 2;
                    out_written = 2;
                }
                *used_custom = 1;
                *custom_input_used = inputLen;
                *custom_output_used = out_written;
                *custom_finished = 0;
                *custom_set_params = 0;
                return Z_OK;
            }
        }
    }

    /* 5. Z_FINISH one-shot / staged libdeflate compression */
    if (!setParams && can_use_libdeflate(ctx) && flush == Z_FINISH && inputLen >= 0) {
        if (outputLen <= 0) {
            *used_custom = 1;
            *custom_input_used = 0;
            *custom_output_used = 0;
            *custom_finished = 0;
            *custom_set_params = 0;
            return Z_BUF_ERROR;
        }
        int mapped_level = (ctx->level == Z_DEFAULT_COMPRESSION) ? 6 : ctx->level;
        size_t prev_stage_len = ctx->stage_in_len;
        int can_compress = 0;
        int allow_stage_out = 0;
        const unsigned char *all_in = (const unsigned char *)"";
        size_t all_in_len = 0;

        if (prev_stage_len == 0) {
            all_in = (inputLen > 0) ? (const unsigned char *)input : (const unsigned char *)"";
            all_in_len = (size_t)inputLen;
            can_compress = 1;
            allow_stage_out = (all_in_len <= STRATUM_STAGE_MAX_IN);
        } else if ((size_t)inputLen <= STRATUM_STAGE_MAX_IN - prev_stage_len) {
            if (inputLen > 0) {
                unsigned char *dst = ensure_stage_buf(&ctx->stage_in, &ctx->stage_in_cap,
                                                      prev_stage_len + (size_t)inputLen,
                                                      STRATUM_STAGE_MAX_IN);
                if (dst != NULL) {
                    memcpy(dst + prev_stage_len, input, (size_t)inputLen);
                    all_in = dst;
                    all_in_len = prev_stage_len + (size_t)inputLen;
                    can_compress = 1;
                    allow_stage_out = 1;
                }
            } else {
                all_in = ctx->stage_in;
                all_in_len = prev_stage_len;
                can_compress = 1;
                allow_stage_out = 1;
            }
        }

        if (can_compress) {
            uint32_t pref_idx = comp_pool_index(env);
            CompPoolSlot *slot = acquire_comp_slot(mapped_level, pref_idx);
            if (slot != NULL) {
                size_t bound;
                if (ctx->nowrap) {
                    bound = libdeflate_deflate_compress_bound(slot->comp, all_in_len);
                } else if (ctx->zlib_hdr_emitted) {
                    bound = libdeflate_deflate_compress_bound(slot->comp, all_in_len) + 4;
                } else {
                    bound = libdeflate_zlib_compress_bound(slot->comp, all_in_len);
                }

                if ((size_t)outputLen >= bound || !allow_stage_out) {
                    size_t written = 0;
                    uint32_t final_adler = 1u;
                    if (ctx->nowrap) {
                        written = libdeflate_deflate_compress(
                            slot->comp, all_in, all_in_len, output, (size_t)outputLen);
                    } else if (ctx->zlib_hdr_emitted) {
                        if (outputLen >= 4) {
                            size_t dsz = libdeflate_deflate_compress(
                                slot->comp, all_in, all_in_len, output, (size_t)outputLen - 4);
                            if (dsz > 0) {
                                unsigned char *p = (unsigned char *)output + dsz;
                                final_adler = libdeflate_adler32(1u, all_in, all_in_len);
                                p[0] = (unsigned char)(final_adler >> 24);
                                p[1] = (unsigned char)(final_adler >> 16);
                                p[2] = (unsigned char)(final_adler >> 8);
                                p[3] = (unsigned char)(final_adler);
                                written = dsz + 4;
                            }
                        }
                    } else {
                        written = libdeflate_zlib_compress(
                            slot->comp, all_in, all_in_len, output, (size_t)outputLen);
                        if (written >= 6) {
                            const unsigned char *p = (const unsigned char *)output + written - 4;
                            final_adler = ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16)
                                        | ((uint32_t)p[2] << 8)  | (uint32_t)p[3];
                        }
                    }
                    release_comp_slot(mapped_level, pref_idx, slot);
                    if (written > 0 && written <= (size_t)outputLen) {
                        strm->total_in += (uLong)inputLen;
                        strm->total_out += (uLong)written;
                        strm->avail_in = 0;
                        strm->avail_out = (uInt)(outputLen - (jint)written);
                        strm->adler = (uLong)final_adler;
                        ctx->stage_in_len = 0;
                        ctx->stage_in_pos = 0;
                        ctx->zlib_hdr_emitted = 0;
                        ctx->ld_finished = 1;
                        *used_custom = 1;
                        *custom_input_used = inputLen;
                        *custom_output_used = (jint)written;
                        *custom_finished = 1;
                        *custom_set_params = 0;
                        return Z_STREAM_END;
                    }
                } else {
                    unsigned char *tmp_out = ensure_stage_buf(
                        &slot->out_buf, &slot->out_buf_cap, bound, STRATUM_STAGE_MAX_OUT);
                    if (tmp_out != NULL) {
                        size_t written = 0;
                        uint32_t final_adler = 1u;
                        if (ctx->nowrap) {
                            written = libdeflate_deflate_compress(
                                slot->comp, all_in, all_in_len, tmp_out, bound);
                        } else if (ctx->zlib_hdr_emitted) {
                            size_t dsz = libdeflate_deflate_compress(
                                slot->comp, all_in, all_in_len, tmp_out, bound - 4);
                            if (dsz > 0) {
                                unsigned char *p = tmp_out + dsz;
                                final_adler = libdeflate_adler32(1u, all_in, all_in_len);
                                p[0] = (unsigned char)(final_adler >> 24);
                                p[1] = (unsigned char)(final_adler >> 16);
                                p[2] = (unsigned char)(final_adler >> 8);
                                p[3] = (unsigned char)(final_adler);
                                written = dsz + 4;
                            }
                        } else {
                            written = libdeflate_zlib_compress(
                                slot->comp, all_in, all_in_len, tmp_out, bound);
                            if (written >= 6) {
                                const unsigned char *p = tmp_out + written - 4;
                                final_adler = ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16)
                                            | ((uint32_t)p[2] << 8)  | (uint32_t)p[3];
                            }
                        }

                        if (written > 0 && written <= (size_t)outputLen) {
                            memcpy(output, tmp_out, written);
                            release_comp_slot(mapped_level, pref_idx, slot);
                            strm->total_in += (uLong)inputLen;
                            strm->total_out += (uLong)written;
                            strm->avail_in = 0;
                            strm->avail_out = (uInt)(outputLen - (jint)written);
                            strm->adler = (uLong)final_adler;
                            ctx->stage_in_len = 0;
                            ctx->stage_in_pos = 0;
                            ctx->zlib_hdr_emitted = 0;
                            ctx->ld_finished = 1;
                            *used_custom = 1;
                            *custom_input_used = inputLen;
                            *custom_output_used = (jint)written;
                            *custom_finished = 1;
                            *custom_set_params = 0;
                            return Z_STREAM_END;
                        } else if (written > (size_t)outputLen) {
                            size_t rem = written - (size_t)outputLen;
                            unsigned char *so = ensure_stage_buf(
                                &ctx->stage_out, &ctx->stage_out_cap, rem, STRATUM_STAGE_MAX_OUT);
                            if (so != NULL) {
                                memcpy(output, tmp_out, (size_t)outputLen);
                                memcpy(so, tmp_out + outputLen, rem);
                                release_comp_slot(mapped_level, pref_idx, slot);
                                ctx->stage_out_len = rem;
                                ctx->stage_out_pos = 0;
                                ctx->stage_out_active = 1;
                                ctx->stage_in_len = 0;
                                ctx->stage_in_pos = 0;
                                ctx->zlib_hdr_emitted = 0;
                                strm->total_in += (uLong)inputLen;
                                strm->total_out += (uLong)outputLen;
                                strm->avail_in = 0;
                                strm->avail_out = 0;
                                strm->adler = (uLong)final_adler;
                                *used_custom = 1;
                                *custom_input_used = inputLen;
                                *custom_output_used = outputLen;
                                *custom_finished = 0;
                                *custom_set_params = 0;
                                return Z_OK;
                            }
                        }
                    }
                    release_comp_slot(mapped_level, pref_idx, slot);
                }
            }
        }
    }
#else
    (void)env;
#endif

    /* 6. Transparent zlib-ng fallback (lazy init + drain any staged input) */
    if (!ctx->strm_initialized) {
        int init_res = ensure_deflate_strm(ctx);
        if (init_res != Z_OK) {
            return init_res;
        }
    }
    ctx->zlib_active = 1;

#ifdef STRATUM_USE_LIBDEFLATE
    if (ctx->zlib_hdr_emitted) {
        unsigned char hdr_discard[2];
        strm->next_in   = (Bytef *)hdr_discard;
        strm->avail_in  = 0;
        strm->next_out  = (Bytef *)hdr_discard;
        strm->avail_out = 2;
        int hdr_res = deflate(strm, Z_NO_FLUSH);
        if (hdr_res != Z_OK && hdr_res != Z_BUF_ERROR) {
            return hdr_res;
        }
        ctx->zlib_hdr_emitted = 0;
    }
#endif

    strm->next_out  = (Bytef *)output;
    strm->avail_out = (uInt)outputLen;

#ifdef STRATUM_USE_LIBDEFLATE
    if (ctx->stage_in_pos < ctx->stage_in_len) {
        size_t stage_rem = ctx->stage_in_len - ctx->stage_in_pos;
        strm->next_in  = (Bytef *)(ctx->stage_in + ctx->stage_in_pos);
        strm->avail_in = (uInt)stage_rem;

        int stage_res = deflate(strm, Z_NO_FLUSH);
        if (stage_res != Z_OK && stage_res != Z_BUF_ERROR) {
            return stage_res;
        }
        ctx->stage_in_pos += stage_rem - (size_t)strm->avail_in;

        if (ctx->stage_in_pos < ctx->stage_in_len) {
            *used_custom = 1;
            *custom_input_used = 0;
            *custom_output_used = outputLen - (jint)strm->avail_out;
            *custom_finished = 0;
            *custom_set_params = setParams;
            return stage_res;
        }
        ctx->stage_in_len = 0;
        ctx->stage_in_pos = 0;

        if (strm->avail_out == 0) {
            *used_custom = 1;
            *custom_input_used = 0;
            *custom_output_used = outputLen;
            *custom_finished = 0;
            *custom_set_params = setParams;
            return Z_OK;
        }
    }
#endif

    if (setParams) {
        int strategy = (params >> 1) & 3;
        int level = params >> 3;
        strm->next_in  = (Bytef *)input;
        strm->avail_in = (uInt)inputLen;
        int res = deflateParams(strm, level, strategy);
        if (res == Z_OK) {
            ctx->level = level;
            ctx->strategy = strategy;
        }
        return res;
    }

    strm->next_in  = (Bytef *)input;
    strm->avail_in = (uInt)inputLen;
    return deflate(strm, flush);
}

static jlong checkDeflateStatus(JNIEnv *env, DeflateContext *ctx,
                                jint inputLen, jint outputLen,
                                jint params, int res,
                                int used_custom,
                                jint custom_input_used, jint custom_output_used,
                                int custom_finished, int custom_set_params,
                                jint *outWritten)
{
    z_stream *strm = &ctx->strm;
    jint inputUsed = 0, outputUsed = 0;
    int finished = 0;
    int setParams = params & 1;

    if (used_custom) {
        *outWritten = custom_output_used;
        return pack_deflate_result(custom_input_used, custom_output_used,
                                   custom_finished, custom_set_params);
    }

    if (res == Z_MEM_ERROR) {
        *outWritten = 0;
        JNU_ThrowOutOfMemoryError(env, 0);
        return 0;
    }

    if (setParams) {
        switch (res) {
        case Z_OK:
            setParams = 0;
            /* fall through */
        case Z_BUF_ERROR:
            inputUsed = inputLen - (jint)strm->avail_in;
            outputUsed = outputLen - (jint)strm->avail_out;
            break;
        default:
            *outWritten = 0;
            throwInternalErrorHelper(env, strm, "unknown error in checkDeflateStatus, setParams case");
            return 0;
        }
    } else {
        switch (res) {
        case Z_STREAM_END:
            finished = 1;
            /* fall through */
        case Z_OK:
        case Z_BUF_ERROR:
            inputUsed = inputLen - (jint)strm->avail_in;
            outputUsed = outputLen - (jint)strm->avail_out;
            break;
        default:
            *outWritten = 0;
            throwInternalErrorHelper(env, strm, "unknown error in checkDeflateStatus");
            return 0;
        }
    }
    *outWritten = outputUsed;
    return pack_deflate_result(inputUsed, outputUsed, finished, setParams);
}

JNIEXPORT jlong JNICALL
Java_java_util_zip_Deflater_deflateBytesBytes(JNIEnv *env, jobject this, jlong addr,
                                              jbyteArray inputArray, jint inputOff, jint inputLen,
                                              jbyteArray outputArray, jint outputOff, jint outputLen,
                                              jint flush, jint params)
{
    (void)this;
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    unsigned char in_stack[STRATUM_STACK_BUF_SIZE];
    unsigned char out_stack[STRATUM_STACK_BUF_SIZE];
    int in_crit = 0, out_crit = 0;
    jbyte *in_base = NULL, *out_base = NULL;
    jbyte *input, *output;
    int used_custom = 0, custom_fin = 0, custom_sp = 0;
    jint custom_in = 0, custom_out = 0, written = 0;
    jint res;
    jlong retVal;

#ifdef STRATUM_USE_LIBDEFLATE
    /* Fast path 1: direct zero-extra-copy staging into stage_in (no GCLocker pinning) */
    if (flush == Z_NO_FLUSH && !(params & 1) &&
        !ctx->ld_finished && !ctx->stage_out_active &&
        can_use_libdeflate(ctx) &&
        inputLen > 0 && outputLen > 0 &&
        (ctx->nowrap || ctx->zlib_hdr_emitted || outputLen >= 2) &&
        (size_t)inputLen <= STRATUM_STAGE_MAX_IN - ctx->stage_in_len) {
        unsigned char *dst = ensure_stage_buf(&ctx->stage_in, &ctx->stage_in_cap,
                                              ctx->stage_in_len + (size_t)inputLen,
                                              STRATUM_STAGE_MAX_IN);
        if (dst != NULL) {
            jint out_written = 0;
            (*env)->GetByteArrayRegion(env, inputArray, (jsize)inputOff, (jsize)inputLen,
                                       (jbyte *)(dst + ctx->stage_in_len));
            if ((*env)->ExceptionCheck(env)) {
                return 0L;
            }
            ctx->stage_in_len += (size_t)inputLen;
            ctx->strm.total_in += (uLong)inputLen;
            if (!ctx->nowrap && !ctx->zlib_hdr_emitted) {
                unsigned char hdr[2];
                int mapped_level = (ctx->level == Z_DEFAULT_COMPRESSION) ? 6 : ctx->level;
                write_zlib_header(hdr, mapped_level);
                (*env)->SetByteArrayRegion(env, outputArray, (jsize)outputOff, 2, (const jbyte *)hdr);
                if ((*env)->ExceptionCheck(env)) {
                    return 0L;
                }
                ctx->zlib_hdr_emitted = 1;
                ctx->strm.total_out += 2;
                out_written = 2;
            }
            return pack_deflate_result(inputLen, out_written, 0, 0);
        }
    }

    /* Fast path 2: direct zero-extra-copy drain from stage_out into outputArray */
    if (ctx->stage_out_active && !(params & 1)) {
        size_t rem = ctx->stage_out_len - ctx->stage_out_pos;
        size_t to_copy = 0;
        int fin = 0;
        if (outputLen > 0) {
            to_copy = ((size_t)outputLen < rem) ? (size_t)outputLen : rem;
        }
        if (to_copy > 0) {
            (*env)->SetByteArrayRegion(env, outputArray, (jsize)outputOff, (jsize)to_copy,
                                       (const jbyte *)(ctx->stage_out + ctx->stage_out_pos));
            if ((*env)->ExceptionCheck(env)) {
                return 0L;
            }
            ctx->stage_out_pos += to_copy;
            ctx->strm.total_out += (uLong)to_copy;
        }
        if (ctx->stage_out_pos >= ctx->stage_out_len) {
            ctx->stage_out_active = 0;
            ctx->stage_out_len = 0;
            ctx->stage_out_pos = 0;
            ctx->ld_finished = 1;
            fin = 1;
        }
        return pack_deflate_result(0, (jint)to_copy, fin, 0);
    }
#endif

    input = acquire_input_bytes(env, ctx, inputArray, inputOff, inputLen,
                                in_stack, &in_crit, &in_base);
    if (input == NULL) {
        return 0L;
    }
    output = acquire_output_bytes(env, ctx, outputArray, outputOff, outputLen,
                                  out_stack, &out_crit, &out_base);
    if (output == NULL) {
        if (in_crit) {
            (*env)->ReleasePrimitiveArrayCritical(env, inputArray, in_base, JNI_ABORT);
        }
        return 0L;
    }

    res = doDeflateCore(env, ctx, input, inputLen, output, outputLen,
                        flush, params, &used_custom, &custom_in, &custom_out,
                        &custom_fin, &custom_sp);

    if (out_crit) {
        (*env)->ReleasePrimitiveArrayCritical(env, outputArray, out_base, 0);
    }
    if (in_crit) {
        (*env)->ReleasePrimitiveArrayCritical(env, inputArray, in_base, JNI_ABORT);
    }

    retVal = checkDeflateStatus(env, ctx, inputLen, outputLen, params, res,
                                used_custom, custom_in, custom_out,
                                custom_fin, custom_sp, &written);
    if (!out_crit && written > 0) {
        (*env)->SetByteArrayRegion(env, outputArray, outputOff, written, output);
    }
    return retVal;
}

JNIEXPORT jlong JNICALL
Java_java_util_zip_Deflater_deflateBytesBuffer(JNIEnv *env, jobject this, jlong addr,
                                               jbyteArray inputArray, jint inputOff, jint inputLen,
                                               jlong outputBuffer, jint outputLen,
                                               jint flush, jint params)
{
    (void)this;
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    unsigned char in_stack[STRATUM_STACK_BUF_SIZE];
    int in_crit = 0;
    jbyte *in_base = NULL;
    jbyte *input, *output;
    int used_custom = 0, custom_fin = 0, custom_sp = 0;
    jint custom_in = 0, custom_out = 0, written = 0;
    jint res;

    input = acquire_input_bytes(env, ctx, inputArray, inputOff, inputLen,
                                in_stack, &in_crit, &in_base);
    if (input == NULL) {
        return 0L;
    }
    output = (jbyte *)jlong_to_ptr(outputBuffer);

    res = doDeflateCore(env, ctx, input, inputLen, output, outputLen,
                        flush, params, &used_custom, &custom_in, &custom_out,
                        &custom_fin, &custom_sp);

    if (in_crit) {
        (*env)->ReleasePrimitiveArrayCritical(env, inputArray, in_base, JNI_ABORT);
    }

    return checkDeflateStatus(env, ctx, inputLen, outputLen, params, res,
                              used_custom, custom_in, custom_out,
                              custom_fin, custom_sp, &written);
}

JNIEXPORT jlong JNICALL
Java_java_util_zip_Deflater_deflateBufferBytes(JNIEnv *env, jobject this, jlong addr,
                                               jlong inputBuffer, jint inputLen,
                                               jbyteArray outputArray, jint outputOff, jint outputLen,
                                               jint flush, jint params)
{
    (void)this;
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    unsigned char out_stack[STRATUM_STACK_BUF_SIZE];
    int out_crit = 0;
    jbyte *out_base = NULL;
    jbyte *input = (jbyte *)jlong_to_ptr(inputBuffer);
    jbyte *output;
    int used_custom = 0, custom_fin = 0, custom_sp = 0;
    jint custom_in = 0, custom_out = 0, written = 0;
    jint res;
    jlong retVal;

    output = acquire_output_bytes(env, ctx, outputArray, outputOff, outputLen,
                                  out_stack, &out_crit, &out_base);
    if (output == NULL) {
        return 0L;
    }

    res = doDeflateCore(env, ctx, input, inputLen, output, outputLen,
                        flush, params, &used_custom, &custom_in, &custom_out,
                        &custom_fin, &custom_sp);

    if (out_crit) {
        (*env)->ReleasePrimitiveArrayCritical(env, outputArray, out_base, 0);
    }

    retVal = checkDeflateStatus(env, ctx, inputLen, outputLen, params, res,
                                used_custom, custom_in, custom_out,
                                custom_fin, custom_sp, &written);
    if (!out_crit && written > 0) {
        (*env)->SetByteArrayRegion(env, outputArray, outputOff, written, output);
    }
    return retVal;
}

JNIEXPORT jlong JNICALL
Java_java_util_zip_Deflater_deflateBufferBuffer(JNIEnv *env, jobject this, jlong addr,
                                                jlong inputBuffer, jint inputLen,
                                                jlong outputBuffer, jint outputLen,
                                                jint flush, jint params)
{
    (void)this;
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    jbyte *input = (jbyte *)jlong_to_ptr(inputBuffer);
    jbyte *output = (jbyte *)jlong_to_ptr(outputBuffer);
    int used_custom = 0, custom_fin = 0, custom_sp = 0;
    jint custom_in = 0, custom_out = 0, written = 0;
    jint res;

    res = doDeflateCore(env, ctx, input, inputLen, output, outputLen,
                        flush, params, &used_custom, &custom_in, &custom_out,
                        &custom_fin, &custom_sp);
    return checkDeflateStatus(env, ctx, inputLen, outputLen, params, res,
                              used_custom, custom_in, custom_out,
                              custom_fin, custom_sp, &written);
}

JNIEXPORT jint JNICALL
Java_java_util_zip_Deflater_getAdler(JNIEnv *env, jclass cls, jlong addr)
{
    (void)env;
    (void)cls;
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
#ifdef STRATUM_USE_LIBDEFLATE
    if (!ctx->nowrap && ctx->stage_in_pos < ctx->stage_in_len) {
        uint32_t base = ctx->zlib_active ? (uint32_t)ctx->strm.adler : 1u;
        return (jint)libdeflate_adler32(
            base,
            ctx->stage_in + ctx->stage_in_pos,
            ctx->stage_in_len - ctx->stage_in_pos);
    }
#endif
    return (jint)ctx->strm.adler;
}

JNIEXPORT void JNICALL
Java_java_util_zip_Deflater_reset(JNIEnv *env, jclass cls, jlong addr)
{
    (void)cls;
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    if (ctx->strm_initialized && (ctx->zlib_active || ctx->has_dict)) {
        if (deflateReset(&ctx->strm) != Z_OK) {
            JNU_ThrowInternalError(env, "deflateReset failed");
            return;
        }
    }
    ctx->zlib_active = 0;
    ctx->ld_finished = 0;
    ctx->has_dict = 0;
#ifdef STRATUM_USE_LIBDEFLATE
    ctx->stage_in_len = 0;
    ctx->stage_in_pos = 0;
    ctx->stage_out_len = 0;
    ctx->stage_out_pos = 0;
    ctx->stage_out_active = 0;
    ctx->zlib_hdr_emitted = 0;
#endif
    ctx->strm.adler = 1L;
    ctx->strm.total_in = 0;
    ctx->strm.total_out = 0;
    ctx->strm.avail_in = 0;
    ctx->strm.avail_out = 0;
}

JNIEXPORT void JNICALL
Java_java_util_zip_Deflater_end(JNIEnv *env, jclass cls, jlong addr)
{
    (void)cls;
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    int res = Z_OK;
    if (ctx->strm_initialized) {
        res = deflateEnd(&ctx->strm);
    }
#ifdef STRATUM_USE_LIBDEFLATE
    free(ctx->stage_in);
    free(ctx->stage_out);
#endif
    free(ctx->scratch_in);
    free(ctx->scratch_out);
    free(ctx);
    if (res == Z_STREAM_ERROR) {
        JNU_ThrowInternalError(env, "deflateEnd failed");
    }
}
