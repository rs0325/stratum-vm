/*
 * Copyright (c) 1997, 2024, Oracle and/or its affiliates. All rights reserved.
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
 *  1. Lazy zlib-ng initialization: defers inflateInit2() (~40 KB allocation)
 *     until the zlib-ng fallback path is actually entered.
 *  2. Avoids G1 GCLocker pinning for heap byte[] <= 128 KB via stack (<= 8 KB)
 *     or per-Inflater reusable C scratch buffers + GetByteArrayRegion /
 *     SetByteArrayRegion.
 *  3. One-shot whole-buffer fast path using pooled libdeflate decompressors
 *     (runtime SIMD) for fresh/reset streams, transparently falling back to
 *     zlib-ng for streaming, preset dictionaries (Z_NEED_DICT), and exact
 *     DataFormatException reporting.
 *  4. Stateless lock-free pooled one-shot raw DEFLATE helper (inflateRawOneShot0)
 *     for ZipFile/JAR entry extraction (<= 256 KB), bypassing Inflater/Cleaner
 *     allocation and GCLocker pinning entirely.
 *  5. Interrupt-safe lock-free positional read helper (preadUpTo0): POSIX
 *     pread64 on Unix and ReOpenFile/CreateFileW + FILE_FLAG_OVERLAPPED ReadFile
 *     with FLS-cached thread-local events on Windows, eliminating seek()
 *     serialization and GCLocker pinning on both platforms.
 */

#if !defined(_WIN32) && !defined(__APPLE__) && !defined(_GNU_SOURCE) && \
    !defined(_POSIX_C_SOURCE) && !defined(_XOPEN_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif

#include <limits.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <errno.h>
#include <string.h>
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#else
#include <sys/types.h>
#include <unistd.h>
#if defined(__linux__) && (defined(_LARGEFILE64_SOURCE) || (defined(_GNU_SOURCE) && defined(__GLIBC__)))
#define STRATUM_PREAD pread64
#define STRATUM_OFF_T off64_t
#else
#define STRATUM_PREAD pread
#define STRATUM_OFF_T off_t
#endif
#endif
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
    int nowrap;
    int strm_initialized;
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

#ifdef _WIN32
static INIT_ONCE g_win_fls_once = INIT_ONCE_STATIC_INIT;
static DWORD g_win_event_fls = FLS_OUT_OF_INDEXES;

static VOID WINAPI win_fls_close_event(PVOID lpFlsData)
{
    if (lpFlsData != NULL) {
        CloseHandle((HANDLE)lpFlsData);
    }
}

static BOOL WINAPI win_init_fls_once(PINIT_ONCE initOnce, PVOID param, PVOID *context)
{
    (void)initOnce;
    (void)param;
    (void)context;
    g_win_event_fls = FlsAlloc(win_fls_close_event);
    return TRUE;
}

static HANDLE win_get_thread_event(int *is_temporary)
{
    *is_temporary = 0;
    InitOnceExecuteOnce(&g_win_fls_once, win_init_fls_once, NULL, NULL);
    if (g_win_event_fls != FLS_OUT_OF_INDEXES) {
        HANDLE ev = (HANDLE)FlsGetValue(g_win_event_fls);
        if (ev == NULL) {
            ev = CreateEventW(NULL, TRUE, FALSE, NULL);
            if (ev != NULL) {
                if (!FlsSetValue(g_win_event_fls, (PVOID)ev)) {
                    *is_temporary = 1;
                }
            }
        }
        return ev;
    }
    *is_temporary = 1;
    return CreateEventW(NULL, TRUE, FALSE, NULL);
}
#endif

static int ensure_inflate_strm(InflateContext *ctx)
{
    if (ctx->strm_initialized) {
        return Z_OK;
    }
    memset(&ctx->strm, 0, sizeof(ctx->strm));
    int ret = inflateInit2(&ctx->strm, ctx->nowrap ? -MAX_WBITS : MAX_WBITS);
    if (ret == Z_OK) {
        ctx->strm_initialized = 1;
    }
    return ret;
}

#ifdef STRATUM_USE_LIBDEFLATE

#define STRATUM_ONESHOT_MAX_SIZE  (256 * 1024)
#define STRATUM_PREAD_SCRATCH_MAX (STRATUM_ONESHOT_MAX_SIZE + 4096)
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

    return (OneShotSlot *)calloc(1, sizeof(OneShotSlot));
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

static unsigned char *ensure_oneshot_scratch(unsigned char **buf, size_t *cap,
                                             size_t needed, size_t max_cap)
{
    if (needed > max_cap) {
        return NULL;
    }
    if (*cap >= needed) {
        return *buf;
    }
    size_t new_cap = (*cap == 0) ? 16384 : *cap;
    while (new_cap < needed) {
        if (new_cap >= max_cap) {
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
        if (!(*env)->ExceptionCheck(env)) {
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
        if (!(*env)->ExceptionCheck(env)) {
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
    CHECK_NULL(inputConsumedID);
    outputConsumedID = (*env)->GetFieldID(env, cls, "outputConsumed", "I");
    CHECK_NULL(outputConsumedID);
}

JNIEXPORT jlong JNICALL
Java_java_util_zip_Inflater_init(JNIEnv *env, jclass cls, jboolean nowrap)
{
    (void)cls;
    InflateContext *ctx = (InflateContext *)calloc(1, sizeof(InflateContext));

    if (ctx == NULL) {
        JNU_ThrowOutOfMemoryError(env, 0);
        return jlong_zero;
    }

    ctx->nowrap = nowrap ? 1 : 0;
    ctx->strm_initialized = 0;
    ctx->strm.adler = nowrap ? 0L : 1L;
    return ptr_to_jlong(ctx);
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

static int prepareInflateSetDictionary(JNIEnv *env, InflateContext *ctx)
{
    if (ctx->ld_finished) {
        JNU_ThrowIllegalArgumentException(env, "invalid dictionary state");
        return 0;
    }
    int init_res = ensure_inflate_strm(ctx);
    if (init_res == Z_MEM_ERROR) {
        JNU_ThrowOutOfMemoryError(env, 0);
        return 0;
    }
    if (init_res != Z_OK) {
        JNU_ThrowInternalError(env, ctx->strm.msg != NULL ? ctx->strm.msg : "inflateInit2 failed");
        return 0;
    }
    return 1;
}

JNIEXPORT void JNICALL
Java_java_util_zip_Inflater_setDictionary(JNIEnv *env, jclass cls, jlong addr,
                                          jbyteArray b, jint off, jint len)
{
    (void)cls;
    InflateContext *ctx = (InflateContext *)jlong_to_ptr(addr);
    jint res;
    if (!prepareInflateSetDictionary(env, ctx)) {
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
        res = inflateSetDictionary(&ctx->strm, (Bytef *)stack_dict, (uInt)len);
        checkSetDictionaryResult(env, ctx, res);
        return;
    }
    Bytef *buf = (*env)->GetPrimitiveArrayCritical(env, b, 0);
    if (buf == NULL) /* out of memory */
        return;
    res = inflateSetDictionary(&ctx->strm, buf + off, (uInt)len);
    (*env)->ReleasePrimitiveArrayCritical(env, b, buf, 0);
    checkSetDictionaryResult(env, ctx, res);
}

JNIEXPORT void JNICALL
Java_java_util_zip_Inflater_setDictionaryBuffer(JNIEnv *env, jclass cls, jlong addr,
                                                jlong bufferAddr, jint len)
{
    (void)cls;
    InflateContext *ctx = (InflateContext *)jlong_to_ptr(addr);
    if (!prepareInflateSetDictionary(env, ctx)) {
        return;
    }
    Bytef *buf = (Bytef *)jlong_to_ptr(bufferAddr);
    jint res = inflateSetDictionary(&ctx->strm, buf, (uInt)len);
    checkSetDictionaryResult(env, ctx, res);
}

static jint doInflateCore(JNIEnv *env,
                          InflateContext *ctx,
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
        uint32_t pref_idx = oneshot_pool_index(env);
        OneShotSlot *slot = acquire_oneshot_slot(pref_idx);
        if (slot != NULL) {
            if (slot->decomp == NULL) {
                slot->decomp = libdeflate_alloc_decompressor();
            }
            if (slot->decomp != NULL) {
                size_t actual_in = 0;
                size_t actual_out = 0;
                enum libdeflate_result ld_res;
                if (ctx->nowrap) {
                    ld_res = libdeflate_deflate_decompress_ex(
                        slot->decomp, input, (size_t)inputLen,
                        output, (size_t)outputLen, &actual_in, &actual_out);
                } else {
                    ld_res = libdeflate_zlib_decompress_ex(
                        slot->decomp, input, (size_t)inputLen,
                        output, (size_t)outputLen, &actual_in, &actual_out);
                }
                release_oneshot_slot(pref_idx, slot);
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
                        strm->adler = ctx->nowrap ? 0L : 1L;
                    }
                    ctx->ld_finished = 1;
                    *used_libdeflate = 1;
                    *ld_input_used = (jint)actual_in;
                    *ld_output_used = (jint)actual_out;
                    return Z_STREAM_END;
                }
            } else {
                release_oneshot_slot(pref_idx, slot);
            }
            /* Streaming partial, FDICT, insufficient output, or corrupt data:
             * fall back cleanly to zlib-ng inflate() for full spec semantics. */
        }
    }
#else
    (void)env;
#endif

    /* Uninitialized stream with 0 input bytes makes zero progress; avoid
     * allocating zlib-ng inflate state until actual input arrives. */
    if (!ctx->strm_initialized && inputLen == 0) {
        return Z_BUF_ERROR;
    }

    if (!ctx->strm_initialized) {
        int init_ret = ensure_inflate_strm(ctx);
        if (init_ret != Z_OK) {
            return init_ret;
        }
    }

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
        inputUsed = inputLen - (jint)strm->avail_in;
        outputUsed = outputLen - (jint)strm->avail_out;
        if (copyOutputBack && outputUsed > 0) {
            (*env)->SetByteArrayRegion(env, outputArray, outputOff, outputUsed, outputBuf);
        }
        break;
    case Z_NEED_DICT:
        needDict = 1;
        inputUsed = inputLen - (jint)strm->avail_in;
        outputUsed = outputLen - (jint)strm->avail_out;
        if (copyOutputBack && outputUsed > 0) {
            (*env)->SetByteArrayRegion(env, outputArray, outputOff, outputUsed, outputBuf);
        }
        break;
    case Z_BUF_ERROR:
        break;
    case Z_DATA_ERROR:
        inputUsed = inputLen - (jint)strm->avail_in;
        outputUsed = outputLen - (jint)strm->avail_out;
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

    ret = doInflateCore(env, ctx, input, inputLen, output, outputLen,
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

    ret = doInflateCore(env, ctx, input, inputLen, output, outputLen,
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

    ret = doInflateCore(env, ctx, input, inputLen, output, outputLen,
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

    ret = doInflateCore(env, ctx, input, inputLen, output, outputLen,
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

    if (slot->decomp == NULL) {
        slot->decomp = libdeflate_alloc_decompressor();
        if (slot->decomp == NULL) {
            release_oneshot_slot(pref_idx, slot);
            return -1;
        }
    }

    if (srcLen <= STRATUM_STACK_BUF_SIZE) {
        in_buf = in_stack;
    } else {
        in_buf = ensure_oneshot_scratch(&slot->scratch_in, &slot->scratch_in_cap,
                                        (size_t)srcLen, STRATUM_PREAD_SCRATCH_MAX);
        if (in_buf == NULL) {
            release_oneshot_slot(pref_idx, slot);
            return -1;
        }
    }

    if (dstLen <= STRATUM_STACK_BUF_SIZE) {
        out_buf = out_stack;
    } else {
        out_buf = ensure_oneshot_scratch(&slot->scratch_out, &slot->scratch_out_cap,
                                         (size_t)dstLen, STRATUM_ONESHOT_MAX_SIZE);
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

JNIEXPORT jlong JNICALL
Java_java_util_zip_Inflater_openReadHandle0(JNIEnv *env, jclass cls,
                                            jlong origHandle, jstring path)
{
    (void)cls;
#ifdef _WIN32
    HANDLE h = INVALID_HANDLE_VALUE;
    if (origHandle != -1 && origHandle != 0) {
        HANDLE orig = (HANDLE)(intptr_t)origHandle;
        if (orig != INVALID_HANDLE_VALUE && orig != NULL) {
            h = ReOpenFile(orig,
                           GENERIC_READ,
                           FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OVERLAPPED);
        }
    }
    if (h == INVALID_HANDLE_VALUE && path != NULL) {
        jsize len = (*env)->GetStringLength(env, path);
        if (len > 0 && len <= 32767) {
            const jchar *chars = (*env)->GetStringChars(env, path, NULL);
            if (chars != NULL) {
                WCHAR *wpath = (WCHAR *)malloc(((size_t)len + 1) * sizeof(WCHAR));
                if (wpath != NULL) {
                    memcpy(wpath, chars, (size_t)len * sizeof(WCHAR));
                    wpath[len] = L'\0';
                    h = CreateFileW(wpath,
                                    GENERIC_READ,
                                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                    NULL,
                                    OPEN_EXISTING,
                                    FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OVERLAPPED,
                                    NULL);
                    free(wpath);
                }
                (*env)->ReleaseStringChars(env, path, chars);
            }
        }
    }
    if (h == INVALID_HANDLE_VALUE || h == NULL) {
        return (jlong)-1;
    }
    if (GetFileType(h) != FILE_TYPE_DISK) {
        CloseHandle(h);
        return (jlong)-1;
    }
    return (jlong)(intptr_t)h;
#else
    (void)env;
    (void)origHandle;
    (void)path;
    return (jlong)-1;
#endif
}

JNIEXPORT void JNICALL
Java_java_util_zip_Inflater_closeReadHandle0(JNIEnv *env, jclass cls, jlong handle)
{
    (void)env;
    (void)cls;
#ifdef _WIN32
    if (handle != -1 && handle != 0) {
        HANDLE h = (HANDLE)(intptr_t)handle;
        if (h != INVALID_HANDLE_VALUE && h != NULL) {
            CloseHandle(h);
        }
    }
#else
    (void)handle;
#endif
}

JNIEXPORT jint JNICALL
Java_java_util_zip_Inflater_preadUpTo0(JNIEnv *env, jclass cls,
                                       jlong handle, jbyteArray dstArray,
                                       jint dstOff, jint dstLen, jlong pos)
{
    (void)cls;
    unsigned char stack_buf[STRATUM_STACK_BUF_SIZE];
    unsigned char *buf = NULL;
    unsigned char *heap_buf = NULL;
#ifdef STRATUM_USE_LIBDEFLATE
    OneShotSlot *slot = NULL;
    uint32_t pref_idx = 0;
#endif
    jint total = 0;

    if (dstArray == NULL || dstOff < 0 || dstLen < 0 || pos < 0) {
        return -1;
    }
    if (dstLen == 0) {
        return 0;
    }
    if (pos > INT64_MAX - (jlong)dstLen) {
        return -1;
    }

#ifdef _WIN32
    if (handle == -1 || handle == 0) {
        return -1;
    }
    HANDLE h = (HANDLE)(intptr_t)handle;
    if (h == INVALID_HANDLE_VALUE || h == NULL) {
        return -1;
    }
    int is_temp_ev = 0;
    HANDLE ev = win_get_thread_event(&is_temp_ev);
    if (ev == NULL) {
        return -1;
    }
#else
    if (handle < 0 || handle > (jlong)INT_MAX) {
        return -1;
    }
    {
        jlong end_pos = pos + (jlong)dstLen;
        if ((jlong)(STRATUM_OFF_T)pos != pos ||
            (jlong)(STRATUM_OFF_T)end_pos != end_pos) {
            return -1;
        }
    }
#endif

    if (dstLen <= STRATUM_STACK_BUF_SIZE) {
        buf = stack_buf;
    } else {
#ifdef STRATUM_USE_LIBDEFLATE
        if (dstLen <= STRATUM_PREAD_SCRATCH_MAX) {
            pref_idx = oneshot_pool_index(env);
            slot = acquire_oneshot_slot(pref_idx);
            if (slot != NULL) {
                buf = ensure_oneshot_scratch(&slot->scratch_in,
                                             &slot->scratch_in_cap,
                                             (size_t)dstLen,
                                             STRATUM_PREAD_SCRATCH_MAX);
                if (buf == NULL) {
                    release_oneshot_slot(pref_idx, slot);
                    slot = NULL;
                }
            }
        }
#endif
        if (buf == NULL) {
            heap_buf = (unsigned char *)malloc((size_t)dstLen);
            if (heap_buf == NULL) {
#ifdef _WIN32
                if (is_temp_ev) {
                    CloseHandle(ev);
                }
#endif
                return -1;
            }
            buf = heap_buf;
        }
    }

#ifdef _WIN32
    while (total < dstLen) {
        OVERLAPPED ov;
        DWORD bytesRead = 0;
        uint64_t off = (uint64_t)pos + (uint64_t)total;
        DWORD toRead = (DWORD)(dstLen - total);

        memset(&ov, 0, sizeof(ov));
        ov.Offset = (DWORD)(off & 0xFFFFFFFFULL);
        ov.OffsetHigh = (DWORD)(off >> 32);
        ov.hEvent = ev;

        if (!ReadFile(h, buf + (size_t)total, toRead, &bytesRead, &ov)) {
            DWORD err = GetLastError();
            if (err == ERROR_IO_PENDING) {
                if (!GetOverlappedResult(h, &ov, &bytesRead, TRUE)) {
                    DWORD ovErr = GetLastError();
                    if (ovErr == ERROR_HANDLE_EOF) {
                        break;
                    }
                    total = -1;
                    break;
                }
            } else if (err == ERROR_HANDLE_EOF) {
                break;
            } else {
                total = -1;
                break;
            }
        }
        if (bytesRead == 0) {
            break;
        }
        total += (jint)bytesRead;
    }
    if (is_temp_ev) {
        CloseHandle(ev);
    }
#else
    while (total < dstLen) {
        ssize_t n;
        do {
            n = STRATUM_PREAD((int)handle,
                              buf + (size_t)total,
                              (size_t)(dstLen - total),
                              (STRATUM_OFF_T)(pos + (jlong)total));
        } while (n < 0 && errno == EINTR);

        if (n < 0) {
            total = -1;
            break;
        }
        if (n == 0) {
            break;
        }
        total += (jint)n;
    }
#endif

    if (total > 0) {
        (*env)->SetByteArrayRegion(env, dstArray, (jsize)dstOff, (jsize)total,
                                   (const jbyte *)buf);
        if ((*env)->ExceptionCheck(env)) {
            total = -1;
        }
    }

#ifdef STRATUM_USE_LIBDEFLATE
    if (slot != NULL) {
        release_oneshot_slot(pref_idx, slot);
    }
#endif
    if (heap_buf != NULL) {
        free(heap_buf);
    }
    return total;
}

JNIEXPORT jint JNICALL
Java_java_util_zip_Inflater_getAdler(JNIEnv *env, jclass cls, jlong addr)
{
    (void)env;
    (void)cls;
    return (jint)((InflateContext *)jlong_to_ptr(addr))->strm.adler;
}

JNIEXPORT void JNICALL
Java_java_util_zip_Inflater_reset(JNIEnv *env, jclass cls, jlong addr)
{
    (void)cls;
    InflateContext *ctx = (InflateContext *)jlong_to_ptr(addr);
    if (ctx->strm_initialized) {
        if (inflateReset(&ctx->strm) != Z_OK) {
            JNU_ThrowInternalError(env, 0);
            return;
        }
    }
    ctx->zlib_active = 0;
    ctx->ld_finished = 0;
    ctx->has_dict = 0;
    ctx->strm.adler = ctx->nowrap ? 0L : 1L;
    ctx->strm.total_in = 0;
    ctx->strm.total_out = 0;
    ctx->strm.avail_in = 0;
    ctx->strm.avail_out = 0;
}

JNIEXPORT void JNICALL
Java_java_util_zip_Inflater_end(JNIEnv *env, jclass cls, jlong addr)
{
    (void)cls;
    InflateContext *ctx = (InflateContext *)jlong_to_ptr(addr);
    int res = Z_OK;
    if (ctx->strm_initialized) {
        res = inflateEnd(&ctx->strm);
    }
    free(ctx->scratch_in);
    free(ctx->scratch_out);
    free(ctx);
    if (res == Z_STREAM_ERROR) {
        JNU_ThrowInternalError(env, 0);
    }
}
