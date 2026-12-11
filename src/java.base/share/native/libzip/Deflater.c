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
 *  1. Avoids G1 GCLocker pinning for heap byte[] <= 128 KB via stack (<= 8 KB)
 *     or per-Deflater reusable C scratch buffers + GetByteArrayRegion /
 *     SetByteArrayRegion.
 *  2. One-shot whole-buffer fast path using libdeflate (runtime SIMD) when
 *     compressing a fresh/reset stream with Z_FINISH & Z_DEFAULT_STRATEGY,
 *     with transparent fallback to zlib-ng for streaming or tight output buffers.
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
#endif

#include "java_util_zip_Deflater.h"

#define DEF_MEM_LEVEL 8
#define STRATUM_STACK_BUF_SIZE   8192
#define STRATUM_SCRATCH_MAX_SIZE (128 * 1024)
#define STRATUM_DICT_STACK_SIZE  32768

typedef struct {
    z_stream strm;
#ifdef STRATUM_USE_LIBDEFLATE
    struct libdeflate_compressor *ld_comp;
    int ld_level;
#endif
    int level;
    int strategy;
    int nowrap;
    int has_dict;
    int zlib_active;
    int ld_finished;
    unsigned char *scratch_in;
    size_t scratch_in_cap;
    unsigned char *scratch_out;
    size_t scratch_out_cap;
} DeflateContext;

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
    DeflateContext *ctx = (DeflateContext *)calloc(1, sizeof(DeflateContext));

    if (ctx == NULL) {
        JNU_ThrowOutOfMemoryError(env, 0);
        return jlong_zero;
    } else {
        const char *msg;
        int ret = deflateInit2(&ctx->strm, level, Z_DEFLATED,
                               nowrap ? -MAX_WBITS : MAX_WBITS,
                               DEF_MEM_LEVEL, strategy);
        switch (ret) {
          case Z_OK:
            ctx->level = level;
            ctx->strategy = strategy;
            ctx->nowrap = nowrap ? 1 : 0;
#ifdef STRATUM_USE_LIBDEFLATE
            ctx->ld_level = -999;
#endif
            return ptr_to_jlong(ctx);
          case Z_MEM_ERROR:
            free(ctx);
            JNU_ThrowOutOfMemoryError(env, 0);
            return jlong_zero;
          case Z_STREAM_ERROR:
            free(ctx);
            JNU_ThrowIllegalArgumentException(env, 0);
            return jlong_zero;
          default:
            msg = ((ctx->strm.msg != NULL) ? ctx->strm.msg :
                   (ret == Z_VERSION_ERROR) ?
                   "zlib returned Z_VERSION_ERROR: "
                   "compile time and runtime zlib implementations differ" :
                   "unknown error initializing zlib library");
            free(ctx);
            JNU_ThrowInternalError(env, msg);
            return jlong_zero;
        }
    }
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

JNIEXPORT void JNICALL
Java_java_util_zip_Deflater_setDictionary(JNIEnv *env, jclass cls, jlong addr,
                                          jbyteArray b, jint off, jint len)
{
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    int res;
    if (len >= 0 && len <= STRATUM_DICT_STACK_SIZE) {
        unsigned char stack_dict[STRATUM_DICT_STACK_SIZE];
        if (len > 0) {
            (*env)->GetByteArrayRegion(env, b, off, len, (jbyte *)stack_dict);
        }
        res = deflateSetDictionary(&ctx->strm, (Bytef *)stack_dict, len);
        checkSetDictionaryResult(env, ctx, res);
        return;
    }
    Bytef *buf = (*env)->GetPrimitiveArrayCritical(env, b, 0);
    if (buf == NULL) /* out of memory */
        return;
    res = deflateSetDictionary(&ctx->strm, buf + off, len);
    (*env)->ReleasePrimitiveArrayCritical(env, b, buf, 0);
    checkSetDictionaryResult(env, ctx, res);
}

JNIEXPORT void JNICALL
Java_java_util_zip_Deflater_setDictionaryBuffer(JNIEnv *env, jclass cls, jlong addr,
                                                jlong bufferAddr, jint len)
{
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    Bytef *buf = (Bytef *)jlong_to_ptr(bufferAddr);
    int res = deflateSetDictionary(&ctx->strm, buf, len);
    checkSetDictionaryResult(env, ctx, res);
}

static jint doDeflateCore(DeflateContext *ctx,
                          jbyte *input, jint inputLen,
                          jbyte *output, jint outputLen,
                          jint flush, jint params,
                          int *used_libdeflate,
                          jint *ld_input_used,
                          jint *ld_output_used)
{
    z_stream *strm = &ctx->strm;
    int setParams = params & 1;
    *used_libdeflate = 0;
    *ld_input_used = 0;
    *ld_output_used = 0;

    if (ctx->ld_finished && !setParams) {
        *used_libdeflate = 1;
        return Z_STREAM_END;
    }

    if (setParams) {
        int strategy = (params >> 1) & 3;
        int level = params >> 3;
        strm->next_in   = (Bytef *)input;
        strm->next_out  = (Bytef *)output;
        strm->avail_in  = (uInt)inputLen;
        strm->avail_out = (uInt)outputLen;
        int res = deflateParams(strm, level, strategy);
        if (res == Z_OK) {
            ctx->level = level;
            ctx->strategy = strategy;
        }
        if (strm->total_in > 0 || strm->total_out > 0) {
            ctx->zlib_active = 1;
        }
        return res;
    }

#ifdef STRATUM_USE_LIBDEFLATE
    if (!ctx->zlib_active && !ctx->has_dict &&
        flush == Z_FINISH &&
        ctx->strategy == Z_DEFAULT_STRATEGY &&
        inputLen >= 0 && outputLen > 0) {
        int mapped_level = (ctx->level == Z_DEFAULT_COMPRESSION) ? 6 : ctx->level;
        if (mapped_level >= 0 && mapped_level <= 9) {
            if (ctx->ld_comp == NULL || ctx->ld_level != mapped_level) {
                if (ctx->ld_comp != NULL) {
                    libdeflate_free_compressor(ctx->ld_comp);
                }
                ctx->ld_comp = libdeflate_alloc_compressor(mapped_level);
                ctx->ld_level = (ctx->ld_comp != NULL) ? mapped_level : -999;
            }
            if (ctx->ld_comp != NULL) {
                size_t written;
                if (ctx->nowrap) {
                    written = libdeflate_deflate_compress(
                        ctx->ld_comp, input, (size_t)inputLen, output, (size_t)outputLen);
                } else {
                    written = libdeflate_zlib_compress(
                        ctx->ld_comp, input, (size_t)inputLen, output, (size_t)outputLen);
                }
                if (written > 0 && written <= (size_t)outputLen) {
                    strm->total_in  = (uLong)inputLen;
                    strm->total_out = (uLong)written;
                    strm->avail_in  = 0;
                    strm->avail_out = (uInt)(outputLen - (jint)written);
                    if (!ctx->nowrap && written >= 6) {
                        const unsigned char *p = (const unsigned char *)output + written - 4;
                        strm->adler = ((uLong)p[0] << 24) | ((uLong)p[1] << 16)
                                    | ((uLong)p[2] << 8)  | (uLong)p[3];
                    } else {
                        strm->adler = 1L;
                    }
                    ctx->ld_finished = 1;
                    *used_libdeflate = 1;
                    *ld_input_used = inputLen;
                    *ld_output_used = (jint)written;
                    return Z_STREAM_END;
                }
                /* Output buffer too small for one-shot: fall back to zlib-ng streaming */
            }
        }
    }
#endif

    strm->next_in   = (Bytef *)input;
    strm->next_out  = (Bytef *)output;
    strm->avail_in  = (uInt)inputLen;
    strm->avail_out = (uInt)outputLen;
    ctx->zlib_active = 1;
    return deflate(strm, flush);
}

static jlong checkDeflateStatus(JNIEnv *env, DeflateContext *ctx,
                                jint inputLen, jint outputLen,
                                jint params, int res,
                                int used_libdeflate,
                                jint ld_input_used, jint ld_output_used,
                                jint *outWritten)
{
    z_stream *strm = &ctx->strm;
    jint inputUsed = 0, outputUsed = 0;
    int finished = 0;
    int setParams = params & 1;

    if (used_libdeflate) {
        *outWritten = ld_output_used;
        return pack_deflate_result(ld_input_used, ld_output_used, 1, 0);
    }

    if (setParams) {
        switch (res) {
        case Z_OK:
            setParams = 0;
            /* fall through */
        case Z_BUF_ERROR:
            inputUsed = inputLen - strm->avail_in;
            outputUsed = outputLen - strm->avail_out;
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
            inputUsed = inputLen - strm->avail_in;
            outputUsed = outputLen - strm->avail_out;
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
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    unsigned char in_stack[STRATUM_STACK_BUF_SIZE];
    unsigned char out_stack[STRATUM_STACK_BUF_SIZE];
    int in_crit = 0, out_crit = 0;
    jbyte *in_base = NULL, *out_base = NULL;
    jbyte *input, *output;
    int used_ld = 0;
    jint ld_in = 0, ld_out = 0, written = 0;
    jint res;
    jlong retVal;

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

    res = doDeflateCore(ctx, input, inputLen, output, outputLen,
                        flush, params, &used_ld, &ld_in, &ld_out);

    if (out_crit) {
        (*env)->ReleasePrimitiveArrayCritical(env, outputArray, out_base, 0);
    }
    if (in_crit) {
        (*env)->ReleasePrimitiveArrayCritical(env, inputArray, in_base, JNI_ABORT);
    }

    retVal = checkDeflateStatus(env, ctx, inputLen, outputLen, params, res,
                                used_ld, ld_in, ld_out, &written);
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
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    unsigned char in_stack[STRATUM_STACK_BUF_SIZE];
    int in_crit = 0;
    jbyte *in_base = NULL;
    jbyte *input, *output;
    int used_ld = 0;
    jint ld_in = 0, ld_out = 0, written = 0;
    jint res;

    input = acquire_input_bytes(env, ctx, inputArray, inputOff, inputLen,
                                in_stack, &in_crit, &in_base);
    if (input == NULL) {
        return 0L;
    }
    output = (jbyte *)jlong_to_ptr(outputBuffer);

    res = doDeflateCore(ctx, input, inputLen, output, outputLen,
                        flush, params, &used_ld, &ld_in, &ld_out);

    if (in_crit) {
        (*env)->ReleasePrimitiveArrayCritical(env, inputArray, in_base, JNI_ABORT);
    }

    return checkDeflateStatus(env, ctx, inputLen, outputLen, params, res,
                              used_ld, ld_in, ld_out, &written);
}

JNIEXPORT jlong JNICALL
Java_java_util_zip_Deflater_deflateBufferBytes(JNIEnv *env, jobject this, jlong addr,
                                               jlong inputBuffer, jint inputLen,
                                               jbyteArray outputArray, jint outputOff, jint outputLen,
                                               jint flush, jint params)
{
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    unsigned char out_stack[STRATUM_STACK_BUF_SIZE];
    int out_crit = 0;
    jbyte *out_base = NULL;
    jbyte *input = (jbyte *)jlong_to_ptr(inputBuffer);
    jbyte *output;
    int used_ld = 0;
    jint ld_in = 0, ld_out = 0, written = 0;
    jint res;
    jlong retVal;

    output = acquire_output_bytes(env, ctx, outputArray, outputOff, outputLen,
                                  out_stack, &out_crit, &out_base);
    if (output == NULL) {
        return 0L;
    }

    res = doDeflateCore(ctx, input, inputLen, output, outputLen,
                        flush, params, &used_ld, &ld_in, &ld_out);

    if (out_crit) {
        (*env)->ReleasePrimitiveArrayCritical(env, outputArray, out_base, 0);
    }

    retVal = checkDeflateStatus(env, ctx, inputLen, outputLen, params, res,
                                used_ld, ld_in, ld_out, &written);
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
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    jbyte *input = (jbyte *)jlong_to_ptr(inputBuffer);
    jbyte *output = (jbyte *)jlong_to_ptr(outputBuffer);
    int used_ld = 0;
    jint ld_in = 0, ld_out = 0, written = 0;
    jint res;

    res = doDeflateCore(ctx, input, inputLen, output, outputLen,
                        flush, params, &used_ld, &ld_in, &ld_out);
    return checkDeflateStatus(env, ctx, inputLen, outputLen, params, res,
                              used_ld, ld_in, ld_out, &written);
}

JNIEXPORT jint JNICALL
Java_java_util_zip_Deflater_getAdler(JNIEnv *env, jclass cls, jlong addr)
{
    return (jint)((DeflateContext *)jlong_to_ptr(addr))->strm.adler;
}

JNIEXPORT void JNICALL
Java_java_util_zip_Deflater_reset(JNIEnv *env, jclass cls, jlong addr)
{
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    if (ctx->zlib_active || ctx->has_dict) {
        if (deflateReset(&ctx->strm) != Z_OK) {
            JNU_ThrowInternalError(env, "deflateReset failed");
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
Java_java_util_zip_Deflater_end(JNIEnv *env, jclass cls, jlong addr)
{
    DeflateContext *ctx = (DeflateContext *)jlong_to_ptr(addr);
    int res = deflateEnd(&ctx->strm);
#ifdef STRATUM_USE_LIBDEFLATE
    if (ctx->ld_comp != NULL) {
        libdeflate_free_compressor(ctx->ld_comp);
    }
#endif
    free(ctx->scratch_in);
    free(ctx->scratch_out);
    free(ctx);
    if (res == Z_STREAM_ERROR) {
        JNU_ThrowInternalError(env, "deflateEnd failed");
    }
}
