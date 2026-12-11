/*
 * Copyright (c) 1997, 2019, Oracle and/or its affiliates. All rights reserved.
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
 * Native method support for java.util.zip.Inflater
 *
 * Stratum VM optimizations:
 *  1. Avoids G1 GCLocker pinning for heap byte[] <= 128 KB via stack (<= 8 KB)
 *     or per-Inflater reusable C scratch buffers + GetByteArrayRegion /
 *     SetByteArrayRegion.
 *  2. One-shot whole-buffer fast path using libdeflate (runtime SIMD) for
 *     fresh/reset streams, transparently falling back to zlib-ng for streaming,
 *     preset dictionaries (Z_NEED_DICT), and exact DataFormatException reporting.
 *  3. Stateless lock-free pooled one-shot raw DEFLATE helper (inflateRawOneShot0)
 *     for ZipFile/JAR entry extraction (<= 256 KB), bypassing Inflater/Cleaner
 *     allocation and GCLocker pinning entirely.
 */

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <errno.h>
#include <string.h>
#include "jlong.h"
#include "jni.h"
#include "jvm.h"
#include "jni_util.h"
#include <zlib.h>
#ifdef STRATUM_USE_LIBDEFLATE
#include "libdeflate.h"
#ifdef _MSC_VER
#include <intrin.h>
#endif
#endif
#include "java_util_zip_Inflater.h"

#define ThrowDataFormatException(env, msg) \
        JNU_ThrowByName(env, "java/util/zip/DataFormatException", msg)

#define STRATUM_STACK_BUF_SIZE   8192
#define STRATUM_SCRATCH_MAX_SIZE (128 * 1024)
#define STRATUM_DICT_STACK_SIZE  32768

typedef struct {
    z_stream strm;
#ifdef STRATUM_USE_LIBDEFLATE
    struct libdeflate_decompressor *ld_decomp;
#endif
    int nowrap;
    int has_dict;
    int zlib_active;
    int ld_finished;
    unsigned char *scratch_in;
    size_t scratch_in_cap;
    unsigned char *scratch_out;
    size_t scratch_out_cap;
} InflateContext;

static jfieldID inputConsumedID;
static jfieldID outputConsumedID;

#ifdef STRATUM_USE_LIBDEFLATE

#define STRATUM_ONESHOT_MAX_SIZE  (256 * 1024)
#define STRATUM_ONESHOT_POOL_SIZE 32

typedef struct {
    struct libdeflate_decompressor *decomp;
    unsigned char *scratch_in;
    size_t scratch_in_cap;
    unsigned char *scratch_out;
    size_t scratch_out_cap;
} OneShotSlot;

typedef union {
    void * volatile slot;
    unsigned char pad[64];
} OneShotPoolEntry;

static OneShotPoolEntry g_oneshot_pool[STRATUM_ONESHOT_POOL_SIZE];

static uint32_t oneshot_pool_index(JNIEnv *env)
{
    uint32_t h = (uint32_t)((uintptr_t)env >> 6);
    h *= 2654435761u;
    return (h >> 27) & (STRATUM_ONESHOT_POOL_SIZE - 1);
}

static OneShotSlot *oneshot_pool_try_take(uint32_t idx)
{
#if defined(_MSC_VER)
    if (g_oneshot_pool[idx].slot == NULL) {
        return NULL;
    }
#if defined(_WIN64)
    return (OneShotSlot *)_InterlockedExchangePointer(&g_oneshot_pool[idx].slot, NULL);
#else
    return (OneShotSlot *)(uintptr_t)_InterlockedExchange(
        (long volatile *)&g_oneshot_pool[idx].slot, 0L);
#endif
#elif defined(__GNUC__) || defined(__clang__)
    if (__atomic_load_n(&g_oneshot_pool[idx].slot, __ATOMIC_RELAXED) == NULL) {
        return NULL;
    }
    return (OneShotSlot *)__atomic_exchange_n(&g_oneshot_pool[idx].slot, (void *)NULL, __ATOMIC_ACQ_REL);
#else
    (void)idx;
    return NULL;
#endif
}

static int oneshot_pool_try_put(uint32_t idx, OneShotSlot *slot)
{
#if defined(_MSC_VER)
    if (g_oneshot_pool[idx].slot != NULL) {
        return 0;
    }
#if defined(_WIN64)
    return _InterlockedCompareExchangePointer(&g_oneshot_pool[idx].slot, (void *)slot, NULL) == NULL;
#else
    return _InterlockedCompareExchange(
        (long volatile *)&g_oneshot_pool[idx].slot, (long)(uintptr_t)slot, 0L) == 0L;
#endif
#elif defined(__GNUC__) || defined(__clang__)
    void *expected = NULL;
    if (__atomic_load_n(&g_oneshot_pool[idx].slot, __ATOMIC_RELAXED) != NULL) {
        return 0;
    }
    return __atomic_compare_exchange_n(
        &g_oneshot_pool[idx].slot, &expected, (void *)slot,
        0, __ATOMIC_RELEASE, __ATOMIC_RELAXED) ? 1 : 0;
#else
    (void)idx;
    (void)slot;
    return 0;
#endif
}

static void free_oneshot_slot(OneShotSlot *slot)
{
    if (slot != NULL) {
        if (slot->decomp != NULL) {
            libdeflate_free_decompressor(slot->decomp);
        }
        free(slot->scratch_in);
        free(slot->scratch_out);
        free(slot);
    }
}

static OneShotSlot *acquire_oneshot_slot(uint32_t pref_idx)
{
    uint32_t i;
    for (i = 0; i < STRATUM_ONESHOT_POOL_SIZE; i++) {
        uint32_t idx = (pref_idx + i) & (STRATUM_ONESHOT_POOL_SIZE - 1);
        OneShotSlot *slot = oneshot_pool_try_take(idx);
        if (slot != NULL) {
            return slot;
        }
    }

    OneShotSlot *slot = (OneShotSlot *)calloc(1, sizeof(OneShotSlot));
    if (slot == NULL) {
        return NULL;
    }
    slot->decomp = libdeflate_alloc_decompressor();
    if (slot->decomp == NULL) {
        free(slot);
        return NULL;
    }
    return slot;
}

static void release_oneshot_slot(uint32_t pref_idx, OneShotSlot *slot)
{
    uint32_t i;
    for (i = 0; i < STRATUM_ONESHOT_POOL_SIZE; i++) {
        uint32_t idx = (pref_idx + i) & (STRATUM_ONESHOT_POOL_SIZE - 1);
        if (oneshot_pool_try_put(idx, slot)) {
            return;
        }
    }
    free_oneshot_slot(slot);
}

static unsigned char *ensure_oneshot_scratch(unsigned char **buf, size_t *cap, size_t needed)
{
    if (*cap >= needed) {
        return *buf;
    }
    size_t new_cap = (*cap == 0) ? 16384 : *cap;
    while (new_cap < needed) {
        new_cap <<= 1;
    }
    if (new_cap > STRATUM_ONESHOT_MAX_SIZE) {
        new_cap = STRATUM_ONESHOT_MAX_SIZE;
    }
    unsigned char *p = (unsigned char *)realloc(*buf, new_cap);
    if (p != NULL) {
        *buf = p;
        *cap = new_cap;
    }
    return p;
}

#endif /* STRATUM_USE_LIBDEFLATE */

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

static jbyte *acquire_input_bytes(JNIEnv *env, InflateContext *ctx,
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

static jbyte *acquire_output_bytes(JNIEnv *env, InflateContext *ctx,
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

static jlong pack_inflate_result(jint inputUsed, jint outputUsed, int finished, int needDict)
{
    return (jlong)((uint64_t)(uint32_t)inputUsed
         | ((uint64_t)(uint32_t)outputUsed << 31)
         | ((uint64_t)(finished ? 1 : 0) << 62)
         | ((uint64_t)(needDict ? 1 : 0) << 63));
}

JNIEXPORT void JNICALL
Java_java_util_zip_Inflater_initIDs(JNIEnv *env, jclass cls)
{
    inputConsumedID = (*env)->GetFieldID(env, cls, "inputConsumed", "I");
    outputConsumedID = (*env)->GetFieldID(env, cls, "outputConsumed", "I");
    CHECK_NULL(inputConsumedID);
    CHECK_NULL(outputConsumedID);
}

JNIEXPORT jlong JNICALL
Java_java_util_zip_Inflater_init(JNIEnv *env, jclass cls, jboolean nowrap)
{
    InflateContext *ctx = (InflateContext *)calloc(1, sizeof(InflateContext));

    if (ctx == NULL) {
        JNU_ThrowOutOfMemoryError(env, 0);
        return jlong_zero;
    } else {
        const char *msg;
        int ret = inflateInit2(&ctx->strm, nowrap ? -MAX_WBITS : MAX_WBITS);
        switch (ret) {
          case Z_OK:
            ctx->nowrap = nowrap ? 1 : 0;
            return ptr_to_jlong(ctx);
          case Z_MEM_ERROR:
            free(ctx);
            JNU_ThrowOutOfMemoryError(env, 0);
            return jlong_zero;
          default:
            msg = ((ctx->strm.msg != NULL) ? ctx->strm.msg :
                   (ret == Z_VERSION_ERROR) ?
                   "zlib returned Z_VERSION_ERROR: "
                   "compile time and runtime zlib implementations differ" :
                   (ret == Z_STREAM_ERROR) ?
                   "inflateInit2 returned Z_STREAM_ERROR" :
                   "unknown error initializing zlib library");
            free(ctx);
            JNU_ThrowInternalError(env, msg);
            return jlong_zero;
        }
    }
}

static void checkSetDictionaryResult(JNIEnv *env, InflateContext *ctx, int res)
{
    switch (res) {
    case Z_OK:
        ctx->has_dict = 1;
        ctx->zlib_active = 1;
        break;
    case Z_STREAM_ERROR:
    case Z_DATA_ERROR:
        JNU_ThrowIllegalArgumentException(env, ctx->strm.msg);
        break;
    default:
        JNU_ThrowInternalError(env, ctx->strm.msg);
        break;
    }
}

JNIEXPORT void JNICALL
Java_java_util_zip_Inflater_setDictionary(JNIEnv *env, jclass cls, jlong addr,
                                          jbyteArray b, jint off, jint len)
{
    InflateContext *ctx = (InflateContext *)jlong_to_ptr(addr);
    jint res;
    if (len >= 0 && len <= STRATUM_DICT_STACK_SIZE) {
        unsigned char stack_dict[STRATUM_DICT_STACK_SIZE];
        if (len > 0) {
            (*env)->GetByteArrayRegion(env, b, off, len, (jbyte *)stack_dict);
        }
        res = inflateSetDictionary(&ctx->strm, (Bytef *)stack_dict, len);
        checkSetDictionaryResult(env, ctx, res);
        return;
    }
    Bytef *buf = (*env)->GetPrimitiveArrayCritical(env, b, 0);
    if (buf == NULL) /* out of memory */
        return;
    res = inflateSetDictionary(&ctx->strm, buf + off, len);
    (*env)->ReleasePrimitiveArrayCritical(env, b, buf, 0);
    checkSetDictionaryResult(env, ctx, res);
}

JNIEXPORT void JNICALL
Java_java_util_zip_Inflater_setDictionaryBuffer(JNIEnv *env, jclass cls, jlong addr,
                                                jlong bufferAddr, jint len)
{
    InflateContext *ctx = (InflateContext *)jlong_to_ptr(addr);
    Bytef *buf = (Bytef *)jlong_to_ptr(bufferAddr);
    jint res = inflateSetDictionary(&ctx->strm, buf, len);
    checkSetDictionaryResult(env, ctx, res);
}

static jint doInflateCore(InflateContext *ctx,
                          jbyte *input, jint inputLen,
                          jbyte *output, jint outputLen,
                          int *used_libdeflate,
                          jint *ld_input_used,
                          jint *ld_output_used)
{
    z_stream *strm = &ctx->strm;
    *used_libdeflate = 0;
    *ld_input_used = 0;
    *ld_output_used = 0;

    if (ctx->ld_finished) {
        *used_libdeflate = 1;
        return Z_STREAM_END;
    }

#ifdef STRATUM_USE_LIBDEFLATE
    if (!ctx->zlib_active && !ctx->has_dict && inputLen > 0 && outputLen > 0) {
        if (ctx->ld_decomp == NULL) {
            ctx->ld_decomp = libdeflate_alloc_decompressor();
        }
        if (ctx->ld_decomp != NULL) {
            size_t actual_in = 0;
            size_t actual_out = 0;
            enum libdeflate_result ld_res;
            if (ctx->nowrap) {
                ld_res = libdeflate_deflate_decompress_ex(
                    ctx->ld_decomp, input, (size_t)inputLen,
                    output, (size_t)outputLen, &actual_in, &actual_out);
            } else {
                ld_res = libdeflate_zlib_decompress_ex(
                    ctx->ld_decomp, input, (size_t)inputLen,
                    output, (size_t)outputLen, &actual_in, &actual_out);
            }
            if (ld_res == LIBDEFLATE_SUCCESS) {
                strm->total_in  = (uLong)actual_in;
                strm->total_out = (uLong)actual_out;
                strm->avail_in  = (uInt)(inputLen - (jint)actual_in);
                strm->avail_out = (uInt)(outputLen - (jint)actual_out);
                if (!ctx->nowrap && actual_in >= 6) {
                    const unsigned char *p = (const unsigned char *)input + actual_in - 4;
                    strm->adler = ((uLong)p[0] << 24) | ((uLong)p[1] << 16)
                                | ((uLong)p[2] << 8)  | (uLong)p[3];
                } else {
                    strm->adler = 1L;
                }
                ctx->ld_finished = 1;
                *used_libdeflate = 1;
                *ld_input_used = (jint)actual_in;
                *ld_output_used = (jint)actual_out;
                return Z_STREAM_END;
            }
            /* Streaming partial, FDICT, insufficient output, or corrupt data:
             * fall back cleanly to zlib-ng inflate() for full spec semantics. */
        }
    }
#endif

    strm->next_in   = (Bytef *)input;
    strm->next_out  = (Bytef *)output;
    strm->avail_in  = (uInt)inputLen;
    strm->avail_out = (uInt)outputLen;

    jint ret = inflate(strm, Z_PARTIAL_FLUSH);
    if (ret != Z_BUF_ERROR || strm->total_in > 0 || strm->total_out > 0) {
        ctx->zlib_active = 1;
    }
    return ret;
}

static jlong checkInflateStatus(JNIEnv *env, jobject this, InflateContext *ctx,
                                jint inputLen, jint outputLen, jint ret,
                                int used_libdeflate,
                                jint ld_input_used, jint ld_output_used,
                                jbyteArray outputArray, jint outputOff,
                                jbyte *outputBuf, int copyOutputBack)
{
    z_stream *strm = &ctx->strm;
    jint inputUsed = 0, outputUsed = 0;
    int finished = 0;
    int needDict = 0;

    if (used_libdeflate) {
        if (copyOutputBack && ld_output_used > 0) {
            (*env)->SetByteArrayRegion(env, outputArray, outputOff, ld_output_used, outputBuf);
        }
        return pack_inflate_result(ld_input_used, ld_output_used, 1, 0);
    }

    switch (ret) {
    case Z_STREAM_END:
        finished = 1;
        /* fall through */
    case Z_OK:
        inputUsed = inputLen - strm->avail_in;
        outputUsed = outputLen - strm->avail_out;
        if (copyOutputBack && outputUsed > 0) {
            (*env)->SetByteArrayRegion(env, outputArray, outputOff, outputUsed, outputBuf);
        }
        break;
    case Z_NEED_DICT:
        needDict = 1;
        inputUsed = inputLen - strm->avail_in;
        outputUsed = outputLen - strm->avail_out;
        if (copyOutputBack && outputUsed > 0) {
            (*env)->SetByteArrayRegion(env, outputArray, outputOff, outputUsed, outputBuf);
        }
        break;
    case Z_BUF_ERROR:
        break;
    case Z_DATA_ERROR:
        inputUsed = inputLen - strm->avail_in;
        outputUsed = outputLen - strm->avail_out;
        if (copyOutputBack && outputUsed > 0) {
            (*env)->SetByteArrayRegion(env, outputArray, outputOff, outputUsed, outputBuf);
        }
        (*env)->SetIntField(env, this, inputConsumedID, inputUsed);
        (*env)->SetIntField(env, this, outputConsumedID, outputUsed);
        ThrowDataFormatException(env, strm->msg);
        break;
    case Z_MEM_ERROR:
        JNU_ThrowOutOfMemoryError(env, 0);
        break;
    default:
        JNU_ThrowInternalError(env, strm->msg);
        break;
    }
    return pack_inflate_result(inputUsed, outputUsed, finished, needDict);
}

JNIEXPORT jlong JNICALL
Java_java_util_zip_Inflater_inflateBytesBytes(JNIEnv *env, jobject this, jlong addr,
                                              jbyteArray inputArray, jint inputOff, jint inputLen,
                                              jbyteArray outputArray, jint outputOff, jint outputLen)
{
    InflateContext *ctx = (InflateContext *)jlong_to_ptr(addr);
    unsigned char in_stack[STRATUM_STACK_BUF_SIZE];
    unsigned char out_stack[STRATUM_STACK_BUF_SIZE];
    int in_crit = 0, out_crit = 0;
    jbyte *in_base = NULL, *out_base = NULL;
    jbyte *input, *output;
    int used_ld = 0;
    jint ld_in = 0, ld_out = 0;
    jint ret;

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

    ret = doInflateCore(ctx, input, inputLen, output, outputLen,
                        &used_ld, &ld_in, &ld_out);

    if (out_crit) {
        (*env)->ReleasePrimitiveArrayCritical(env, outputArray, out_base, 0);
    }
    if (in_crit) {
        (*env)->ReleasePrimitiveArrayCritical(env, inputArray, in_base, JNI_ABORT);
    }

    return checkInflateStatus(env, this, ctx, inputLen, outputLen, ret,
                              used_ld, ld_in, ld_out,
                              outputArray, outputOff, output, !out_crit);
}

JNIEXPORT jlong JNICALL
Java_java_util_zip_Inflater_inflateBytesBuffer(JNIEnv *env, jobject this, jlong addr,
                                               jbyteArray inputArray, jint inputOff, jint inputLen,
                                               jlong outputBuffer, jint outputLen)
{
    InflateContext *ctx = (InflateContext *)jlong_to_ptr(addr);
    unsigned char in_stack[STRATUM_STACK_BUF_SIZE];
    int in_crit = 0;
    jbyte *in_base = NULL;
    jbyte *input, *output;
    int used_ld = 0;
    jint ld_in = 0, ld_out = 0;
    jint ret;

    input = acquire_input_bytes(env, ctx, inputArray, inputOff, inputLen,
                                in_stack, &in_crit, &in_base);
    if (input == NULL) {
        return 0L;
    }
    output = (jbyte *)jlong_to_ptr(outputBuffer);

    ret = doInflateCore(ctx, input, inputLen, output, outputLen,
                        &used_ld, &ld_in, &ld_out);

    if (in_crit) {
        (*env)->ReleasePrimitiveArrayCritical(env, inputArray, in_base, JNI_ABORT);
    }

    return checkInflateStatus(env, this, ctx, inputLen, outputLen, ret,
                              used_ld, ld_in, ld_out,
                              NULL, 0, NULL, 0);
}

JNIEXPORT jlong JNICALL
Java_java_util_zip_Inflater_inflateBufferBytes(JNIEnv *env, jobject this, jlong addr,
                                               jlong inputBuffer, jint inputLen,
                                               jbyteArray outputArray, jint outputOff, jint outputLen)
{
    InflateContext *ctx = (InflateContext *)jlong_to_ptr(addr);
    unsigned char out_stack[STRATUM_STACK_BUF_SIZE];
    int out_crit = 0;
    jbyte *out_base = NULL;
    jbyte *input = (jbyte *)jlong_to_ptr(inputBuffer);
    jbyte *output;
    int used_ld = 0;
    jint ld_in = 0, ld_out = 0;
    jint ret;

    output = acquire_output_bytes(env, ctx, outputArray, outputOff, outputLen,
                                  out_stack, &out_crit, &out_base);
    if (output == NULL) {
        return 0L;
    }

    ret = doInflateCore(ctx, input, inputLen, output, outputLen,
                        &used_ld, &ld_in, &ld_out);

    if (out_crit) {
        (*env)->ReleasePrimitiveArrayCritical(env, outputArray, out_base, 0);
    }

    return checkInflateStatus(env, this, ctx, inputLen, outputLen, ret,
                              used_ld, ld_in, ld_out,
                              outputArray, outputOff, output, !out_crit);
}

JNIEXPORT jlong JNICALL
Java_java_util_zip_Inflater_inflateBufferBuffer(JNIEnv *env, jobject this, jlong addr,
                                                jlong inputBuffer, jint inputLen,
                                                jlong outputBuffer, jint outputLen)
{
    InflateContext *ctx = (InflateContext *)jlong_to_ptr(addr);
    jbyte *input = (jbyte *)jlong_to_ptr(inputBuffer);
    jbyte *output = (jbyte *)jlong_to_ptr(outputBuffer);
    int used_ld = 0;
    jint ld_in = 0, ld_out = 0;
    jint ret;

    ret = doInflateCore(ctx, input, inputLen, output, outputLen,
                        &used_ld, &ld_in, &ld_out);
    return checkInflateStatus(env, this, ctx, inputLen, outputLen, ret,
                              used_ld, ld_in, ld_out,
                              NULL, 0, NULL, 0);
}

JNIEXPORT jint JNICALL
Java_java_util_zip_Inflater_inflateRawOneShot0(JNIEnv *env, jclass cls,
                                               jbyteArray srcArray, jint srcOff, jint srcLen,
                                               jbyteArray dstArray, jint dstOff, jint dstLen)
{
    (void)cls;
#ifdef STRATUM_USE_LIBDEFLATE
    unsigned char in_stack[STRATUM_STACK_BUF_SIZE];
    unsigned char out_stack[STRATUM_STACK_BUF_SIZE];
    unsigned char *in_buf;
    unsigned char *out_buf;
    OneShotSlot *slot;
    uint32_t pref_idx;
    size_t actual_out = 0;
    enum libdeflate_result ld_res;

    if (srcArray == NULL || dstArray == NULL ||
        srcOff < 0 || dstOff < 0 ||
        srcLen <= 0 || dstLen <= 0 ||
        srcLen > STRATUM_ONESHOT_MAX_SIZE ||
        dstLen > STRATUM_ONESHOT_MAX_SIZE) {
        return -1;
    }

    pref_idx = oneshot_pool_index(env);
    slot = acquire_oneshot_slot(pref_idx);
    if (slot == NULL) {
        return -1;
    }

    if (srcLen <= STRATUM_STACK_BUF_SIZE) {
        in_buf = in_stack;
    } else {
        in_buf = ensure_oneshot_scratch(&slot->scratch_in, &slot->scratch_in_cap, (size_t)srcLen);
        if (in_buf == NULL) {
            release_oneshot_slot(pref_idx, slot);
            return -1;
        }
    }

    if (dstLen <= STRATUM_STACK_BUF_SIZE) {
        out_buf = out_stack;
    } else {
        out_buf = ensure_oneshot_scratch(&slot->scratch_out, &slot->scratch_out_cap, (size_t)dstLen);
        if (out_buf == NULL) {
            release_oneshot_slot(pref_idx, slot);
            return -1;
        }
    }

    (*env)->GetByteArrayRegion(env, srcArray, (jsize)srcOff, (jsize)srcLen, (jbyte *)in_buf);
    if ((*env)->ExceptionCheck(env)) {
        release_oneshot_slot(pref_idx, slot);
        return -1;
    }

    ld_res = libdeflate_deflate_decompress(
        slot->decomp, in_buf, (size_t)srcLen,
        out_buf, (size_t)dstLen, &actual_out);

    if (ld_res == LIBDEFLATE_SUCCESS && actual_out <= (size_t)dstLen) {
        if (actual_out > 0) {
            (*env)->SetByteArrayRegion(env, dstArray, (jsize)dstOff, (jsize)actual_out, (const jbyte *)out_buf);
            if ((*env)->ExceptionCheck(env)) {
                release_oneshot_slot(pref_idx, slot);
                return -1;
            }
        }
        release_oneshot_slot(pref_idx, slot);
        return (jint)actual_out;
    }

    release_oneshot_slot(pref_idx, slot);
    return -1;
#else
    (void)env;
    (void)srcArray;
    (void)srcOff;
    (void)srcLen;
    (void)dstArray;
    (void)dstOff;
    (void)dstLen;
    return -1;
#endif
}

JNIEXPORT jint JNICALL
Java_java_util_zip_Inflater_getAdler(JNIEnv *env, jclass cls, jlong addr)
{
    return (jint)((InflateContext *)jlong_to_ptr(addr))->strm.adler;
}

JNIEXPORT void JNICALL
Java_java_util_zip_Inflater_reset(JNIEnv *env, jclass cls, jlong addr)
{
    InflateContext *ctx = (InflateContext *)jlong_to_ptr(addr);
    if (ctx->zlib_active || ctx->has_dict) {
        if (inflateReset(&ctx->strm) != Z_OK) {
            JNU_ThrowInternalError(env, 0);
            return;
        }
    }
    ctx->zlib_active = 0;
    ctx->ld_finished = 0;
    ctx->has_dict = 0;
    ctx->strm.adler = 1L;
    ctx->strm.total_in = 0;
    ctx->strm.total_out = 0;
    ctx->strm.avail_in = 0;
    ctx->strm.avail_out = 0;
}

JNIEXPORT void JNICALL
Java_java_util_zip_Inflater_end(JNIEnv *env, jclass cls, jlong addr)
{
    InflateContext *ctx = (InflateContext *)jlong_to_ptr(addr);
    int res = inflateEnd(&ctx->strm);
#ifdef STRATUM_USE_LIBDEFLATE
    if (ctx->ld_decomp != NULL) {
        libdeflate_free_decompressor(ctx->ld_decomp);
    }
#endif
    free(ctx->scratch_in);
    free(ctx->scratch_out);
    free(ctx);
    if (res == Z_STREAM_ERROR) {
        JNU_ThrowInternalError(env, 0);
    }
}
