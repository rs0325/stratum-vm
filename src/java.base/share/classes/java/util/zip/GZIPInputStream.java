/*
 * Copyright (c) 1996, 2026, Oracle and/or its affiliates. All rights reserved.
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

package java.util.zip;

import java.io.SequenceInputStream;
import java.io.ByteArrayInputStream;
import java.io.FilterInputStream;
import java.io.InputStream;
import java.io.IOException;
import java.io.EOFException;
import java.util.Objects;

/**
 * This class implements a stream filter for reading compressed data in
 * the GZIP file format.
 *
 * @see         InflaterInputStream
 * @author      David Connelly
 * @since 1.1
 *
 */
public class GZIPInputStream extends InflaterInputStream {
    /**
     * CRC-32 for uncompressed data.
     */
    protected CRC32 crc = new CRC32();

    /**
     * Indicates end of input stream.
     */
    protected boolean eos;

    private boolean closed = false;

    /**
     * Check to make sure that this stream has not been closed
     */
    private void ensureOpen() throws IOException {
        if (closed) {
            throw new IOException("Stream closed");
        }
    }

    /**
     * Creates a new input stream with the specified buffer size.
     * @param in the input stream
     * @param size the input buffer size
     *
     * @throws    ZipException if a GZIP format error has occurred or the
     *                         compression method used is unsupported
     * @throws    NullPointerException if {@code in} is null
     * @throws    IOException if an I/O error has occurred
     * @throws    IllegalArgumentException if {@code size <= 0}
     */
    public GZIPInputStream(InputStream in, int size) throws IOException {
        super(in, createInflater(in, size), size);
        usesDefaultInflater = true;
        try {
            // we don't expect the stream to be at EOF
            // and if it is, then we want readHeader to
            // raise an exception, so we pass "true" for
            // the "failOnEOF" param.
            readHeader(in, true);
        } catch (IOException ioe) {
            this.inf.end();
            throw ioe;
        }
    }

    /*
     * Creates and returns an Inflater only if the input stream is not null and the
     * buffer size is > 0.
     * If the input stream is null, then this method throws a
     * NullPointerException. If the size is <= 0, then this method throws
     * an IllegalArgumentException
     */
    private static Inflater createInflater(InputStream in, int size) {
        Objects.requireNonNull(in);
        if (size <= 0) {
            throw new IllegalArgumentException("buffer size <= 0");
        }
        return new Inflater(true);
    }

    /**
     * Creates a new input stream with a default buffer size.
     * @param in the input stream
     *
     * @throws    ZipException if a GZIP format error has occurred or the
     *                         compression method used is unsupported
     * @throws    NullPointerException if {@code in} is null
     * @throws    IOException if an I/O error has occurred
     */
    public GZIPInputStream(InputStream in) throws IOException {
        this(in, DEFAULT_BUF_SIZE);
    }

    /**
     * Reads uncompressed data into an array of bytes, returning the number of inflated
     * bytes. If {@code len} is not zero, the method will block until some input can be
     * decompressed; otherwise, no bytes are read and {@code 0} is returned.
     * <p>
     * If this method returns a nonzero integer <i>n</i> then {@code buf[off]}
     * through {@code buf[off+}<i>n</i>{@code -1]} contain the uncompressed
     * data.  The content of elements {@code buf[off+}<i>n</i>{@code ]} through
     * {@code buf[off+}<i>len</i>{@code -1]} is undefined, contrary to the
     * specification of the {@link java.io.InputStream InputStream} superclass,
     * so an implementation is free to modify these elements during the inflate
     * operation. If this method returns {@code -1} or throws an exception then
     * the content of {@code buf[off]} through {@code buf[off+}<i>len</i>{@code
     * -1]} is undefined.
     *
     * @param buf the buffer into which the data is read
     * @param off the start offset in the destination array {@code buf}
     * @param len the maximum number of bytes read
     * @return  the actual number of bytes inflated, or -1 if the end of the
     *          compressed input stream is reached
     *
     * @throws     NullPointerException If {@code buf} is {@code null}.
     * @throws     IndexOutOfBoundsException If {@code off} is negative,
     * {@code len} is negative, or {@code len} is greater than
     * {@code buf.length - off}
     * @throws    ZipException if the compressed input data is corrupt.
     * @throws    IOException if an I/O error has occurred.
     *
     */
    public int read(byte[] buf, int off, int len) throws IOException {
        ensureOpen();
        if (eos) {
            return -1;
        }
        int n = super.read(buf, off, len);
        if (n == -1) {
            if (readTrailer())
                eos = true;
            else
                return this.read(buf, off, len);
        } else {
            crc.update(buf, off, n);
        }
        return n;
    }

    /**
     * Closes this input stream and releases any system resources associated
     * with the stream.
     * @throws    IOException if an I/O error has occurred
     */
    public void close() throws IOException {
        if (!closed) {
            super.close();
            eos = true;
            closed = true;
        }
    }

    /**
     * GZIP header magic number.
     */
    public static final int GZIP_MAGIC = 0x8b1f;

    /*
     * File header flags.
     */
    private static final int FTEXT      = 1;    // Extra text
    private static final int FHCRC      = 2;    // Header CRC
    private static final int FEXTRA     = 4;    // Extra field
    private static final int FNAME      = 8;    // File name
    private static final int FCOMMENT   = 16;   // File comment

    /*
     * Reads GZIP member header and returns the total byte number
     * of this member header.
     * If failOnEOF is false and if the given InputStream has already
     * reached EOF when this method was invoked, then this method returns
     * -1 (indicating that there's no GZIP member header).
     * In all other cases of malformed header or EOF being detected
     * when reading the header, this method will throw an IOException.
     */
    private int readHeader(InputStream this_in, boolean failOnEOF) throws IOException {
        crc.reset();
        byte[] hdr = tmpbuf;
        int total = 0;
        if (this_in.getClass().getModule() != GZIPInputStream.class.getModule()) {
            // Preserve out-of-range read() validation for custom InputStream subclasses.
            if (!failOnEOF) {
                int b = this_in.read();
                if (b == -1) { // EOF
                    crc.reset();
                    return -1; // represents no header bytes available
                }
                checkUnexpectedByte(b);
                hdr[0] = (byte) b;
            } else {
                hdr[0] = (byte) readUByte(this_in);
            }
            total = 1;
        }
        while (total < 10) {
            int r = this_in.read(hdr, total, 10 - total);
            if (r == -1) {
                if (total == 0 && !failOnEOF) {
                    crc.reset();
                    return -1; // represents no header bytes available
                }
                break;
            }
            total += r;
            // Check header magic as soon as 2 bytes are available
            if (total >= 2 && (((hdr[0] & 0xff) | ((hdr[1] & 0xff) << 8)) != GZIP_MAGIC)) {
                throw new ZipException("Not in GZIP format");
            }
            // Check compression method as soon as 3 bytes are available
            if (total >= 3 && (hdr[2] & 0xff) != Deflater.DEFLATED) {
                throw new ZipException("Unsupported compression method");
            }
        }
        if (total < 10) {
            throw new EOFException();
        }
        // Read flags
        int flg = hdr[3] & 0xff;
        boolean checkCrc = (flg & FHCRC) == FHCRC;
        if (checkCrc) {
            crc.update(hdr, 0, 10);
        }
        int n = 10;
        // Skip optional extra field
        if ((flg & FEXTRA) == FEXTRA) {
            readFully(this_in, hdr, 0, 2);
            if (checkCrc) {
                crc.update(hdr, 0, 2);
            }
            int m = (hdr[0] & 0xff) | ((hdr[1] & 0xff) << 8);
            skipBytes(this_in, m, checkCrc);
            n += m + 2;
        }
        // Skip optional file name
        if ((flg & FNAME) == FNAME) {
            n += skipZeroTerminated(this_in, checkCrc);
        }
        // Skip optional file comment
        if ((flg & FCOMMENT) == FCOMMENT) {
            n += skipZeroTerminated(this_in, checkCrc);
        }
        // Check optional header CRC
        if (checkCrc) {
            int v = (int)crc.getValue() & 0xffff;
            readFully(this_in, hdr, 0, 2);
            int crc16 = (hdr[0] & 0xff) | ((hdr[1] & 0xff) << 8);
            if (crc16 != v) {
                throw new ZipException("Corrupt GZIP header");
            }
            n += 2;
        }
        crc.reset();
        return n;
    }

    /*
     * Reads GZIP member trailer and returns true if the eos
     * reached, false if there are more (concatenated gzip
     * data set)
     */
    private boolean readTrailer() throws IOException {
        InputStream in = this.in;
        int n = inf.getRemaining();
        if (n >= 8) {
            int off = len - n;
            if (getUInt32(buf, off) != crc.getValue() ||
                // rfc1952; ISIZE is the input size modulo 2^32
                getUInt32(buf, off + 4) != (inf.getBytesWritten() & 0xffffffffL)) {
                throw new ZipException("Corrupt GZIP trailer");
            }
            if (n > 8) {
                in = new SequenceInputStream(
                            new ByteArrayInputStream(buf, off + 8, n - 8),
                            new FilterInputStream(in) {
                                public void close() throws IOException {}
                            });
            }
        } else {
            byte[] tr = tmpbuf;
            if (n > 0) {
                System.arraycopy(buf, len - n, tr, 0, n);
            }
            if (n >= 4 && getUInt32(tr, 0) != crc.getValue()) {
                throw new ZipException("Corrupt GZIP trailer");
            }
            int total = n;
            while (total < 8) {
                int r = in.read(tr, total, 8 - total);
                if (r == -1) {
                    break;
                }
                total += r;
                if (total >= 4 && getUInt32(tr, 0) != crc.getValue()) {
                    throw new ZipException("Corrupt GZIP trailer");
                }
            }
            if (total < 8) {
                throw new EOFException();
            }
            // rfc1952; ISIZE is the input size modulo 2^32
            if (getUInt32(tr, 0) != crc.getValue() ||
                getUInt32(tr, 4) != (inf.getBytesWritten() & 0xffffffffL)) {
                throw new ZipException("Corrupt GZIP trailer");
            }
        }

        // try concatenated case
        int m = 8;                  // this.trailer
        try {
            int numNextHeaderBytes = readHeader(in, false); // next.header (if available)
            if (numNextHeaderBytes == -1) {
                return true; // end of stream reached
            }
            m += numNextHeaderBytes;
        } catch (IOException ze) {
            return true;  // ignore any malformed, do nothing
        }
        inf.reset();
        if (n > m)
            inf.setInput(buf, len - n + m, n - m);
        return false;
    }

    /*
     * Reads unsigned 32-bit integer in Intel byte order from a byte array.
     */
    private static long getUInt32(byte[] b, int off) {
        return (b[off] & 0xffL)
             | ((b[off + 1] & 0xffL) << 8)
             | ((b[off + 2] & 0xffL) << 16)
             | ((b[off + 3] & 0xffL) << 24);
    }

    /*
     * Reads exact number of bytes into b[off..off+len-1], blocking until all bytes are read.
     */
    private static void readFully(InputStream in, byte[] b, int off, int len) throws IOException {
        while (len > 0) {
            int r = in.read(b, off, len);
            if (r == -1) {
                throw new EOFException();
            }
            off += r;
            len -= r;
        }
    }

    /*
     * Reads unsigned byte.
     */
    private int readUByte(InputStream in) throws IOException {
        int b = in.read();
        if (b == -1) {
            throw new EOFException();
        }
        checkUnexpectedByte(b);
        return b;
    }

    private void checkUnexpectedByte(final int b) throws IOException {
        if (b < -1 || b > 255) {
            // report the InputStream type which returned this unexpected byte
            throw new IOException(this.in.getClass().getName()
                    + ".read() returned value out of range -1..255: " + b);
        }
    }

    private byte[] tmpbuf = new byte[128];

    /*
     * Skips a NUL-terminated header field without over-reading past the terminator.
     */
    private int skipZeroTerminated(InputStream in, boolean updateCrc) throws IOException {
        int count = 0;
        if (!updateCrc) {
            int b;
            do {
                b = readUByte(in);
                count++;
            } while (b != 0);
            return count;
        }
        int pos = 0;
        int b;
        do {
            b = readUByte(in);
            tmpbuf[pos++] = (byte) b;
            if (pos == tmpbuf.length) {
                crc.update(tmpbuf, 0, pos);
                pos = 0;
            }
            count++;
        } while (b != 0);
        if (pos > 0) {
            crc.update(tmpbuf, 0, pos);
        }
        return count;
    }

    /*
     * Skips bytes of input data blocking until all bytes are skipped.
     * Does not assume that the input stream is capable of seeking.
     */
    private void skipBytes(InputStream in, int n, boolean updateCrc) throws IOException {
        while (n > 0) {
            int len = in.read(tmpbuf, 0, n < tmpbuf.length ? n : tmpbuf.length);
            if (len == -1) {
                throw new EOFException();
            }
            if (updateCrc) {
                crc.update(tmpbuf, 0, len);
            }
            n -= len;
        }
    }
}
