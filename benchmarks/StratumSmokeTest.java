import javax.crypto.Cipher;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.foreign.Arena;
import java.lang.foreign.MemorySegment;
import java.nio.ByteBuffer;
import java.nio.CharBuffer;
import java.nio.charset.CharsetDecoder;
import java.nio.charset.CharsetEncoder;
import java.nio.charset.CoderResult;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.Random;
import java.util.concurrent.Callable;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.locks.LockSupport;
import java.util.zip.CRC32;
import java.util.zip.CRC32C;
import java.util.zip.Deflater;
import java.util.zip.GZIPInputStream;
import java.util.zip.GZIPOutputStream;
import java.util.zip.Inflater;
import java.util.zip.ZipEntry;
import java.util.zip.ZipException;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

/**
 * Stratum VM 25 フルスモークテスト（外部依存 0・単一ファイル）。
 *
 * CI 上で Wave 1〜3（#34〜#41, #43）の全完成条件を高速かつ確実に検証する。
 *
 * モード:
 *   --mode=core       (既定) 全主要機能の正確性スモーク一括検証
 *   --mode=crc32      CRC32 / CRC32C 単独検証（-XX:UseAVX=2 等で実行）
 *   --mode=direct-oom DirectByteBuffer 到達不能解放検証（-XX:+DisableExplicitGC -XX:MaxDirectMemorySize=64M）
 *   --mode=aes-digest AES/CFB8 決定的ダイジェスト出力（-XX:-UseAESIntrinsics との比較用）
 *   --mode=g1-verify  G1 クロスリージョン参照ストア・Object[] arraycopy・GC 誘発検証
 *   --mode=aot        JEP 514/515 AOTCache 生成・ロード検証用ワークロード
 */
public final class StratumSmokeTest {

    private static volatile long blackhole;

    public static void main(String[] args) throws Exception {
        String mode = "core";
        for (String arg : args) {
            if (arg.startsWith("--mode=")) {
                mode = arg.substring("--mode=".length());
            } else {
                throw new IllegalArgumentException("Unknown argument: " + arg);
            }
        }

        switch (mode) {
            case "core" -> runCore();
            case "crc32" -> {
                verifyCrc32AndCrc32C();
                System.out.println("StratumSmokeTest[crc32]: PASS");
            }
            case "direct-oom" -> {
                verifyDirectByteBufferReclaim();
                System.out.println("StratumSmokeTest[direct-oom]: PASS");
            }
            case "aes-digest" -> {
                String digest = computeAndVerifyAesCfb8Digest();
                System.out.println("AES_CFB8_DIGEST=" + digest);
            }
            case "g1-verify" -> {
                verifyG1CrossRegionAndArraycopy();
                System.out.println("StratumSmokeTest[g1-verify]: PASS");
            }
            case "aot" -> {
                runAotWorkload();
                System.out.println("StratumSmokeTest[aot]: PASS");
            }
            default -> throw new IllegalArgumentException("Unknown mode: " + mode);
        }
    }

    private static void runCore() throws Exception {
        long t0 = System.nanoTime();
        verifyTimerAndSleep();
        verifyZipAndDeflate();
        verifySimdSortFillAndHash();
        verifyCrc32AndCrc32C();
        verifyDirectByteBufferZeroInit();
        verifyMathFunctions();
        verifyUtf8Codecs();
        verifyDataIoStreams();
        verifyC2Optimizations();
        computeAndVerifyAesCfb8Digest();
        double elapsedSec = (System.nanoTime() - t0) / 1e9;
        System.out.printf("StratumSmokeTest[core]: ALL CHECKS PASSED (%.2fs)%n", elapsedSec);
    }

    // =========================================================================
    // #34: Runtime / OS タイマー・park 安定動作
    // =========================================================================
    private static void verifyTimerAndSleep() throws InterruptedException {
        for (int i = 0; i < 4; i++) {
            long start = System.nanoTime();
            Thread.sleep(10);
            long elapsed = System.nanoTime() - start;
            if (elapsed < 0) {
                throw new AssertionError("Non-monotonic nanoTime across Thread.sleep(10)");
            }
        }
        for (int i = 0; i < 4; i++) {
            long start = System.nanoTime();
            LockSupport.parkNanos(5_000_000L);
            long elapsed = System.nanoTime() - start;
            if (elapsed < 0) {
                throw new AssertionError("Non-monotonic nanoTime across parkNanos(5ms)");
            }
        }
    }

    // =========================================================================
    // #35: libzip (zlib-ng + libdeflate) + Lock-Free ZipFile + 8KB Streams
    // =========================================================================
    private static void verifyZipAndDeflate() throws Exception {
        // 1. Inflater nowrap=true / nowrap=false getAdler() 互換
        try (Inflater rawInf = new Inflater(true); Inflater zlibInf = new Inflater(false)) {
            if (rawInf.getAdler() != 0) {
                throw new AssertionError("nowrap Inflater initial getAdler() expected 0, got " + rawInf.getAdler());
            }
            if (zlibInf.getAdler() != 1) {
                throw new AssertionError("zlib Inflater initial getAdler() expected 1, got " + zlibInf.getAdler());
            }
            rawInf.reset();
            zlibInf.reset();
            if (rawInf.getAdler() != 0) {
                throw new AssertionError("nowrap Inflater post-reset getAdler() expected 0, got " + rawInf.getAdler());
            }
            if (zlibInf.getAdler() != 1) {
                throw new AssertionError("zlib Inflater post-reset getAdler() expected 1, got " + zlibInf.getAdler());
            }
        }

        // 2. Deflater / Inflater 複数サイズ (0B, 17B, 4KB, 32KB, 300KB) × nowrap false/true ラウンドトリップ
        int[] sizes = {0, 17, 4096, 32768, 300 * 1024};
        Random rng = new Random(0x57A70035L);
        for (boolean nowrap : new boolean[]{false, true}) {
            try (Deflater def = new Deflater(Deflater.DEFAULT_COMPRESSION, nowrap);
                 Inflater inf = new Inflater(nowrap)) {
                for (int sz : sizes) {
                    byte[] src = new byte[sz];
                    for (int i = 0; i < sz; i++) {
                        src[i] = (i % 8 < 5) ? (byte) (i / 64) : (byte) rng.nextInt(256);
                    }
                    def.reset();
                    def.setInput(src);
                    def.finish();
                    ByteArrayOutputStream compOut = new ByteArrayOutputStream(Math.max(64, sz));
                    byte[] tmp = new byte[8192];
                    while (!def.finished()) {
                        int n = def.deflate(tmp);
                        if (n == 0 && def.needsInput()) {
                            throw new AssertionError("Deflater stalled at size=" + sz + ", nowrap=" + nowrap);
                        }
                        compOut.write(tmp, 0, n);
                    }
                    byte[] compressed = compOut.toByteArray();

                    inf.reset();
                    inf.setInput(compressed);
                    ByteArrayOutputStream decOut = new ByteArrayOutputStream(sz);
                    while (!inf.finished()) {
                        int n = inf.inflate(tmp);
                        if (n == 0) {
                            if (inf.needsInput() || inf.needsDictionary()) {
                                break;
                            }
                        } else {
                            decOut.write(tmp, 0, n);
                        }
                    }
                    byte[] decoded = decOut.toByteArray();
                    if (!Arrays.equals(src, decoded)) {
                        throw new AssertionError("Deflate/Inflate mismatch for size=" + sz + ", nowrap=" + nowrap);
                    }
                    if (nowrap && inf.getAdler() != 0) {
                        throw new AssertionError("nowrap Inflater post-inflate getAdler() expected 0, got " + inf.getAdler());
                    }
                }
            }
        }

        // 3. ZipFile: 一時 ZIP (STORED + DEFLATED + 128 エントリ) 16 スレッド並行読取 & 並行 close()
        Path tmpDir = Files.createTempDirectory("stratum-smoke-zip-");
        try {
            Path multiZip = tmpDir.resolve("multi.zip");
            int entryCount = 128;
            byte[][] payloads = new byte[entryCount][];
            try (ZipOutputStream zos = new ZipOutputStream(new BufferedOutputStream(Files.newOutputStream(multiZip)))) {
                for (int i = 0; i < entryCount; i++) {
                    byte[] data = new byte[128 + (i % 16) * 256];
                    rng.nextBytes(data);
                    payloads[i] = data;
                    ZipEntry ze = new ZipEntry(String.format("dir/entry-%03d.bin", i));
                    if ((i & 1) == 0) {
                        ze.setMethod(ZipEntry.STORED);
                        ze.setSize(data.length);
                        ze.setCompressedSize(data.length);
                        CRC32 c = new CRC32();
                        c.update(data);
                        ze.setCrc(c.getValue());
                    } else {
                        ze.setMethod(ZipEntry.DEFLATED);
                    }
                    zos.putNextEntry(ze);
                    zos.write(data);
                    zos.closeEntry();
                }
            }

            // 16 スレッド並行 getEntry / getInputStream 読取
            try (ZipFile zf = new ZipFile(multiZip.toFile())) {
                ExecutorService pool = Executors.newFixedThreadPool(16);
                try {
                    List<Future<?>> futures = new ArrayList<>();
                    for (int t = 0; t < 16; t++) {
                        final int tid = t;
                        futures.add(pool.submit((Callable<Void>) () -> {
                            for (int round = 0; round < 3; round++) {
                                for (int i = 0; i < entryCount; i++) {
                                    int idx = (i + tid * 7) % entryCount;
                                    ZipEntry e = zf.getEntry(String.format("dir/entry-%03d.bin", idx));
                                    if (e == null) {
                                        throw new AssertionError("Missing ZipEntry idx=" + idx);
                                    }
                                    try (InputStream is = zf.getInputStream(e)) {
                                        byte[] got = is.readAllBytes();
                                        if (!Arrays.equals(payloads[idx], got)) {
                                            throw new AssertionError("ZipFile concurrent content mismatch idx=" + idx);
                                        }
                                    }
                                }
                            }
                            return null;
                        }));
                    }
                    for (Future<?> f : futures) {
                        f.get();
                    }
                } finally {
                    pool.shutdownNow();
                }
            }

            // 並行 close() 例外安全性
            ZipFile raceZf = new ZipFile(multiZip.toFile());
            ExecutorService racePool = Executors.newFixedThreadPool(8);
            try {
                CountDownLatch startLatch = new CountDownLatch(1);
                List<Future<?>> futures = new ArrayList<>();
                for (int t = 0; t < 8; t++) {
                    final int tid = t;
                    futures.add(racePool.submit((Callable<Void>) () -> {
                        startLatch.await();
                        for (int i = 0; i < 64; i++) {
                            try {
                                ZipEntry e = raceZf.getEntry(String.format("dir/entry-%03d.bin", (tid + i) % entryCount));
                                if (e != null) {
                                    try (InputStream is = raceZf.getInputStream(e)) {
                                        byte[] buf = new byte[64];
                                        while (is.read(buf) > 0) {
                                            // drain
                                        }
                                    }
                                }
                            } catch (IllegalStateException | IOException expectedOnClose) {
                                break;
                            }
                        }
                        return null;
                    }));
                }
                startLatch.countDown();
                Thread.sleep(2);
                raceZf.close();
                for (Future<?> f : futures) {
                    f.get();
                }
            } finally {
                racePool.shutdownNow();
            }

            // 破損 ZIP に対する ZipException 検証
            Path corruptZip = tmpDir.resolve("corrupt.zip");
            byte[] validBytes = Files.readAllBytes(multiZip);
            Files.write(corruptZip, Arrays.copyOf(validBytes, Math.min(validBytes.length / 2, 128)));
            boolean threwZipEx = false;
            try (ZipFile zfCorrupt = new ZipFile(corruptZip.toFile())) {
                blackhole ^= zfCorrupt.size();
            } catch (ZipException expected) {
                threwZipEx = true;
            }
            if (!threwZipEx) {
                throw new AssertionError("Expected ZipException for truncated/corrupt ZIP");
            }

            // ZIP64 (66,000 エントリ > 65535) 読取検証
            Path zip64Path = tmpDir.resolve("zip64.zip");
            final int zip64Count = 66_000;
            byte[] tiny = new byte[]{0x53, 0x54, 0x32, 0x35}; // "ST25"
            CRC32 tinyCrc = new CRC32();
            tinyCrc.update(tiny);
            long tinyCrcVal = tinyCrc.getValue();
            try (ZipOutputStream zos = new ZipOutputStream(new BufferedOutputStream(Files.newOutputStream(zip64Path), 65536))) {
                for (int i = 0; i < zip64Count; i++) {
                    ZipEntry ze = new ZipEntry("e" + i);
                    ze.setMethod(ZipEntry.STORED);
                    ze.setSize(tiny.length);
                    ze.setCompressedSize(tiny.length);
                    ze.setCrc(tinyCrcVal);
                    zos.putNextEntry(ze);
                    zos.write(tiny);
                    zos.closeEntry();
                }
            }
            try (ZipFile zf64 = new ZipFile(zip64Path.toFile())) {
                if (zf64.size() != zip64Count) {
                    throw new AssertionError("ZIP64 entry count mismatch: expected " + zip64Count + ", got " + zf64.size());
                }
                for (int checkIdx : new int[]{0, 32768, 65535, zip64Count - 1}) {
                    ZipEntry ze = zf64.getEntry("e" + checkIdx);
                    if (ze == null) {
                        throw new AssertionError("ZIP64 missing entry e" + checkIdx);
                    }
                    try (InputStream is = zf64.getInputStream(ze)) {
                        if (!Arrays.equals(tiny, is.readAllBytes())) {
                            throw new AssertionError("ZIP64 payload mismatch at e" + checkIdx);
                        }
                    }
                }
            }

            // 連結 GZIP ストリーム (2 メンバー連結) 読取検証
            byte[] member1 = "Stratum-VM-25-GZIP-Member-One-Payload!".repeat(64).getBytes(StandardCharsets.UTF_8);
            byte[] member2 = "Stratum-VM-25-GZIP-Member-Two-Payload!".repeat(96).getBytes(StandardCharsets.UTF_8);
            ByteArrayOutputStream concatGzip = new ByteArrayOutputStream();
            try (GZIPOutputStream g1 = new GZIPOutputStream(concatGzip)) {
                g1.write(member1);
            }
            try (GZIPOutputStream g2 = new GZIPOutputStream(concatGzip)) {
                g2.write(member2);
            }
            byte[] expectedConcat = new byte[member1.length + member2.length];
            System.arraycopy(member1, 0, expectedConcat, 0, member1.length);
            System.arraycopy(member2, 0, expectedConcat, member1.length, member2.length);
            try (GZIPInputStream gis = new GZIPInputStream(new ByteArrayInputStream(concatGzip.toByteArray()))) {
                byte[] gotConcat = gis.readAllBytes();
                if (!Arrays.equals(expectedConcat, gotConcat)) {
                    throw new AssertionError("Concatenated GZIP stream mismatch: expected len=" + expectedConcat.length + ", got=" + gotConcat.length);
                }
            }
        } finally {
            try (var stream = Files.list(tmpDir)) {
                for (Path p : stream.toList()) {
                    Files.deleteIfExists(p);
                }
            }
            Files.deleteIfExists(tmpDir);
        }
    }

    // =========================================================================
    // #36: libsimdsort + Arrays.fill + Arrays.hashCode + CRC32/CRC32C
    // =========================================================================
    private static void verifySimdSortFillAndHash() {
        Random rng = new Random(0x57A70036L);

        // int[] / long[] sort & parallelSort
        int[] iArr = new int[16384];
        long iSum = 0;
        for (int i = 0; i < iArr.length; i++) {
            iArr[i] = rng.nextInt();
            iSum += iArr[i];
        }
        int[] iCopy = iArr.clone();
        Arrays.sort(iArr);
        Arrays.parallelSort(iCopy);
        if (!Arrays.equals(iArr, iCopy)) {
            throw new AssertionError("int[] sort vs parallelSort mismatch");
        }
        long iSumAfter = iArr[0];
        for (int i = 1; i < iArr.length; i++) {
            if (iArr[i - 1] > iArr[i]) throw new AssertionError("int[] sort order error");
            iSumAfter += iArr[i];
        }
        if (iSum != iSumAfter) throw new AssertionError("int[] sort checksum mismatch");

        long[] lArr = new long[16384];
        for (int i = 0; i < lArr.length; i++) lArr[i] = rng.nextLong();
        long[] lCopy = lArr.clone();
        Arrays.sort(lArr);
        Arrays.parallelSort(lCopy);
        if (!Arrays.equals(lArr, lCopy)) {
            throw new AssertionError("long[] sort vs parallelSort mismatch");
        }
        for (int i = 1; i < lArr.length; i++) {
            if (lArr[i - 1] > lArr[i]) throw new AssertionError("long[] sort order error");
        }

        // float[] / double[] with -0.0, +0.0, NaN, ±Infinity
        float[] fArr = new float[8192];
        int fNegZero = 0, fPosZero = 0, fNaN = 0;
        for (int i = 0; i < fArr.length; i++) {
            int r = i % 101;
            if (r == 0) { fArr[i] = -0.0f; fNegZero++; }
            else if (r == 1) { fArr[i] = +0.0f; fPosZero++; }
            else if (r == 2) { fArr[i] = Float.NaN; fNaN++; }
            else if (r == 3) { fArr[i] = Float.NEGATIVE_INFINITY; }
            else if (r == 4) { fArr[i] = Float.POSITIVE_INFINITY; }
            else { fArr[i] = (rng.nextFloat() - 0.5f) * 10000f; }
        }
        float[] fCopy = fArr.clone();
        Arrays.sort(fArr);
        Arrays.parallelSort(fCopy);
        verifyFloatSorted(fArr, fNegZero, fPosZero, fNaN, "Arrays.sort(float[])");
        verifyFloatSorted(fCopy, fNegZero, fPosZero, fNaN, "Arrays.parallelSort(float[])");

        double[] dArr = new double[8192];
        int dNegZero = 0, dPosZero = 0, dNaN = 0;
        for (int i = 0; i < dArr.length; i++) {
            int r = i % 101;
            if (r == 0) { dArr[i] = -0.0d; dNegZero++; }
            else if (r == 1) { dArr[i] = +0.0d; dPosZero++; }
            else if (r == 2) { dArr[i] = Double.NaN; dNaN++; }
            else if (r == 3) { dArr[i] = Double.NEGATIVE_INFINITY; }
            else if (r == 4) { dArr[i] = Double.POSITIVE_INFINITY; }
            else { dArr[i] = (rng.nextDouble() - 0.5d) * 10000d; }
        }
        double[] dCopy = dArr.clone();
        Arrays.sort(dArr);
        Arrays.parallelSort(dCopy);
        verifyDoubleSorted(dArr, dNegZero, dPosZero, dNaN, "Arrays.sort(double[])");
        verifyDoubleSorted(dCopy, dNegZero, dPosZero, dNaN, "Arrays.parallelSort(double[])");

        // Arrays.fill
        for (int len : new int[]{0, 1, 7, 15, 31, 64, 4097}) {
            byte[] ba = new byte[len];
            Arrays.fill(ba, (byte) 0x5A);
            for (byte v : ba) if (v != (byte) 0x5A) throw new AssertionError("Arrays.fill(byte[]) mismatch");

            short[] sa = new short[len];
            Arrays.fill(sa, (short) 0x1234);
            for (short v : sa) if (v != (short) 0x1234) throw new AssertionError("Arrays.fill(short[]) mismatch");

            int[] ia = new int[len];
            Arrays.fill(ia, 0xCAFEBABE);
            for (int v : ia) if (v != 0xCAFEBABE) throw new AssertionError("Arrays.fill(int[]) mismatch");

            long[] la = new long[len];
            Arrays.fill(la, 0x0123456789ABCDEFL);
            for (long v : la) if (v != 0x0123456789ABCDEFL) throw new AssertionError("Arrays.fill(long[]) mismatch");
        }

        // 8〜31 要素 Arrays.hashCode スカラー参照一致
        for (int len = 8; len <= 31; len++) {
            byte[] ba = new byte[len];
            char[] ca = new char[len];
            short[] sa = new short[len];
            int[] ia = new int[len];
            int expB = 1, expC = 1, expS = 1, expI = 1;
            for (int i = 0; i < len; i++) {
                ba[i] = (byte) (i * 17 - 40);
                ca[i] = (char) (0x20 + i * 37);
                sa[i] = (short) (i * 257 - 1000);
                ia[i] = i * 65537 - 123456;
                expB = 31 * expB + ba[i];
                expC = 31 * expC + ca[i];
                expS = 31 * expS + sa[i];
                expI = 31 * expI + ia[i];
            }
            if (Arrays.hashCode(ba) != expB) throw new AssertionError("Arrays.hashCode(byte[" + len + "]) mismatch");
            if (Arrays.hashCode(ca) != expC) throw new AssertionError("Arrays.hashCode(char[" + len + "]) mismatch");
            if (Arrays.hashCode(sa) != expS) throw new AssertionError("Arrays.hashCode(short[" + len + "]) mismatch");
            if (Arrays.hashCode(ia) != expI) throw new AssertionError("Arrays.hashCode(int[" + len + "]) mismatch");
        }
    }

    private static void verifyFloatSorted(float[] arr, int expNegZero, int expPosZero, int expNaN, String label) {
        int negZ = 0, posZ = 0, nans = 0;
        for (int i = 0; i < arr.length; i++) {
            if (i > 0 && Float.compare(arr[i - 1], arr[i]) > 0) {
                throw new AssertionError(label + " order violation at " + i + ": " + arr[i - 1] + " > " + arr[i]);
            }
            int bits = Float.floatToRawIntBits(arr[i]);
            if (bits == 0x80000000) negZ++;
            else if (bits == 0x00000000) posZ++;
            else if (Float.isNaN(arr[i])) nans++;
        }
        if (negZ != expNegZero || posZ != expPosZero || nans != expNaN) {
            throw new AssertionError(label + " special float count mismatch");
        }
    }

    private static void verifyDoubleSorted(double[] arr, int expNegZero, int expPosZero, int expNaN, String label) {
        int negZ = 0, posZ = 0, nans = 0;
        for (int i = 0; i < arr.length; i++) {
            if (i > 0 && Double.compare(arr[i - 1], arr[i]) > 0) {
                throw new AssertionError(label + " order violation at " + i + ": " + arr[i - 1] + " > " + arr[i]);
            }
            long bits = Double.doubleToRawLongBits(arr[i]);
            if (bits == 0x8000000000000000L) negZ++;
            else if (bits == 0x0000000000000000L) posZ++;
            else if (Double.isNaN(arr[i])) nans++;
        }
        if (negZ != expNegZero || posZ != expPosZero || nans != expNaN) {
            throw new AssertionError(label + " special double count mismatch");
        }
    }

    private static void verifyCrc32AndCrc32C() {
        // 既知ベクタ "123456789"
        byte[] checkVec = "123456789".getBytes(StandardCharsets.US_ASCII);
        CRC32 c32 = new CRC32();
        c32.update(checkVec);
        if (c32.getValue() != 0xCBF43926L) {
            throw new AssertionError("CRC32 standard vector mismatch: " + Long.toHexString(c32.getValue()));
        }
        CRC32C c32c = new CRC32C();
        c32c.update(checkVec);
        if (c32c.getValue() != 0xE3069283L) {
            throw new AssertionError("CRC32C standard vector mismatch: " + Long.toHexString(c32c.getValue()));
        }

        Random rng = new Random(0xC3C32L);
        int[] lengths = {0, 1, 7, 15, 16, 17, 31, 32, 63, 64, 127, 128, 255, 256, 513, 1024, 4096, 8192};
        for (int len : lengths) {
            byte[] buf = new byte[len + 13];
            rng.nextBytes(buf);
            int off = len > 0 ? 7 : 0;

            long ref32 = refCrc(buf, off, len, 0xEDB88320);
            long ref32c = refCrc(buf, off, len, 0x82F63B78);

            // C2 ウォームアップも含めて反復確認
            for (int iter = 0; iter < 300; iter++) {
                c32.reset();
                c32.update(buf, off, len);
                if (c32.getValue() != ref32) {
                    throw new AssertionError("CRC32 mismatch at len=" + len + " iter=" + iter);
                }
                c32c.reset();
                c32c.update(buf, off, len);
                if (c32c.getValue() != ref32c) {
                    throw new AssertionError("CRC32C mismatch at len=" + len + " iter=" + iter);
                }
            }
        }
    }

    private static long refCrc(byte[] data, int off, int len, int poly) {
        int crc = 0xFFFFFFFF;
        for (int i = 0; i < len; i++) {
            crc ^= (data[off + i] & 0xFF);
            for (int b = 0; b < 8; b++) {
                crc = ((crc & 1) != 0) ? ((crc >>> 1) ^ poly) : (crc >>> 1);
            }
        }
        return (~crc) & 0xFFFFFFFFL;
    }

    // =========================================================================
    // #37: DirectByteBuffer ゼロ初期化 & DisableExplicitGC 到達不能解放
    // =========================================================================
    private static void verifyDirectByteBufferZeroInit() {
        int size = 16 * 1024 * 1024;
        ByteBuffer bb = ByteBuffer.allocateDirect(size);
        for (int i = 0; i < size; i += 8) {
            if (bb.getLong(i) != 0L) {
                throw new AssertionError("DirectByteBuffer non-zero at offset " + i);
            }
        }
        bb.putLong(0, 0x57A70037L);
        blackhole ^= bb.getLong(0);
    }

    private static void verifyDirectByteBufferReclaim() {
        final int blockBytes = 4 * 1024 * 1024;
        long acc = 0;
        for (int i = 0; i < 32; i++) {
            ByteBuffer bb = ByteBuffer.allocateDirect(blockBytes);
            if (bb.getLong(0) != 0L || bb.getLong(blockBytes - 8) != 0L) {
                throw new AssertionError("DirectByteBuffer non-zero on reclaim iteration " + i);
            }
            bb.putLong(0, i);
            acc += bb.getLong(0);
        }
        blackhole ^= acc;
    }

    // =========================================================================
    // #38: Estrin Math (atan2/atan/asin/acos), UTF_8 SWAR, DataIO
    // =========================================================================
    private static void verifyMathFunctions() {
        // 境界値チェック (atan2)
        double[] specials = {Double.NaN, Double.NEGATIVE_INFINITY, -1.0, -0.0, +0.0, 1.0, Double.POSITIVE_INFINITY};
        for (double y : specials) {
            for (double x : specials) {
                double got = Math.atan2(y, x);
                double ref = StrictMath.atan2(y, x);
                assertUlpWithin("atan2(" + y + "," + x + ")", got, ref, 2);
            }
        }
        // atan2 広範囲グリッド + ULP <= 2
        double[] grid = {-100.0, -3.5, -1.0, -0.5, -0.1, -1e-6, 1e-6, 0.1, 0.5, 1.0, 3.5, 100.0};
        for (double y : grid) {
            for (double x : grid) {
                assertUlpWithin("atan2(" + y + "," + x + ")", Math.atan2(y, x), StrictMath.atan2(y, x), 2);
            }
        }

        // atan 境界値・単調性・ULP
        for (double x : new double[]{Double.NaN, Double.NEGATIVE_INFINITY, -1e8, -1.0, -0.0, +0.0, 1.0, 1e8, Double.POSITIVE_INFINITY}) {
            assertUlpWithin("atan(" + x + ")", Math.atan(x), StrictMath.atan(x), 1);
        }
        double prevAtan = Double.NEGATIVE_INFINITY;
        for (int i = -1000; i <= 1000; i++) {
            double x = i * 0.01;
            double v = Math.atan(x);
            assertUlpWithin("atan(" + x + ")", v, StrictMath.atan(x), 1);
            if (v < prevAtan) throw new AssertionError("Math.atan not monotonic at x=" + x);
            prevAtan = v;
        }

        // asin / acos 境界値・単調性・ULP
        for (double x : new double[]{Double.NaN, -1.5, -1.0, -0.5, -0.0, +0.0, 0.5, 1.0, 1.5}) {
            assertUlpWithin("asin(" + x + ")", Math.asin(x), StrictMath.asin(x), 1);
            assertUlpWithin("acos(" + x + ")", Math.acos(x), StrictMath.acos(x), 1);
        }
        double prevAsin = Double.NEGATIVE_INFINITY;
        double prevAcos = Double.POSITIVE_INFINITY;
        for (int i = -1000; i <= 1000; i++) {
            double x = i / 1000.0;
            double s = Math.asin(x);
            double c = Math.acos(x);
            assertUlpWithin("asin(" + x + ")", s, StrictMath.asin(x), 1);
            assertUlpWithin("acos(" + x + ")", c, StrictMath.acos(x), 1);
            if (s < prevAsin) throw new AssertionError("Math.asin not monotonic at x=" + x);
            if (c > prevAcos) throw new AssertionError("Math.acos not monotonic at x=" + x);
            prevAsin = s;
            prevAcos = c;
        }
    }

    private static void assertUlpWithin(String expr, double got, double ref, int maxUlps) {
        if (Double.isNaN(ref)) {
            if (!Double.isNaN(got)) throw new AssertionError(expr + ": expected NaN, got " + got);
            return;
        }
        if (Double.isInfinite(ref)) {
            if (got != ref) throw new AssertionError(expr + ": expected " + ref + ", got " + got);
            return;
        }
        if (ref == 0.0) {
            if (Double.doubleToRawLongBits(got) != Double.doubleToRawLongBits(ref)) {
                throw new AssertionError(expr + ": signed zero mismatch got=" + got + " ref=" + ref);
            }
            return;
        }
        double diff = Math.abs(got - ref);
        double tol = maxUlps * Math.ulp(ref);
        if (diff > tol) {
            throw new AssertionError(expr + ": diff=" + diff + " > " + maxUlps + "*ulp (" + tol + "), got=" + got + ", ref=" + ref);
        }
    }

    private static void verifyUtf8Codecs() {
        String[] samples = {
                "",
                "minecraft:overworld/chunk_section_0123456789_ABCDEFGHIJKLMNOPQRSTUVWXYZ",
                "ASCII prefix + 日本語マルチバイト + αβγ + \uD83D\uDE80\uD83C\uDFAE + tail",
                "a".repeat(257) + "é" + "b".repeat(129) + "漢" + "\uD83D\uDD25" + "c".repeat(65)
        };
        for (String sample : samples) {
            byte[] expectedBytes = sample.getBytes(StandardCharsets.UTF_8);

            // 1. Heap ByteBuffer
            verifyUtf8BufferRoundTrip(sample, expectedBytes, ByteBuffer.allocate(expectedBytes.length + 32), false);
            // 2. Direct ByteBuffer
            verifyUtf8BufferRoundTrip(sample, expectedBytes, ByteBuffer.allocateDirect(expectedBytes.length + 32), false);
            // 3. ReadOnly Direct ByteBuffer (decode)
            ByteBuffer roSrc = ByteBuffer.allocateDirect(expectedBytes.length + 16);
            roSrc.position(5);
            roSrc.put(expectedBytes);
            roSrc.flip().position(5);
            verifyUtf8DecodeOnly(sample, roSrc.asReadOnlyBuffer());
            // 4. FFM Arena.ofConfined().allocate(...)
            try (Arena arena = Arena.ofConfined()) {
                MemorySegment seg = arena.allocate(expectedBytes.length + 32);
                verifyUtf8BufferRoundTrip(sample, expectedBytes, seg.asByteBuffer(), true);
            }
        }
    }

    private static void verifyUtf8BufferRoundTrip(String sample, byte[] expectedBytes, ByteBuffer dst, boolean isFfm) {
        CharsetEncoder enc = StandardCharsets.UTF_8.newEncoder();
        dst.position(7); // 非ゼロ・非アラインオフセット
        CoderResult er = enc.encode(CharBuffer.wrap(sample), dst, true);
        if (!er.isUnderflow()) {
            throw new AssertionError("UTF-8 encode failed (ffm=" + isFfm + "): " + er);
        }
        er = enc.flush(dst);
        if (!er.isUnderflow()) {
            throw new AssertionError("UTF-8 encode flush failed (ffm=" + isFfm + "): " + er);
        }
        dst.flip().position(7);
        byte[] gotBytes = new byte[dst.remaining()];
        dst.slice().get(gotBytes);
        if (!Arrays.equals(expectedBytes, gotBytes)) {
            throw new AssertionError("UTF-8 encoded bytes mismatch (ffm=" + isFfm + ")");
        }
        verifyUtf8DecodeOnly(sample, dst);
    }

    private static void verifyUtf8DecodeOnly(String expected, ByteBuffer src) {
        CharsetDecoder dec = StandardCharsets.UTF_8.newDecoder();
        CharBuffer out = CharBuffer.allocate(expected.length() + 16);
        CoderResult dr = dec.decode(src, out, true);
        if (!dr.isUnderflow()) {
            throw new AssertionError("UTF-8 decode failed: " + dr);
        }
        dr = dec.flush(out);
        if (!dr.isUnderflow()) {
            throw new AssertionError("UTF-8 decode flush failed: " + dr);
        }
        out.flip();
        if (!expected.equals(out.toString())) {
            throw new AssertionError("UTF-8 decoded string mismatch");
        }
    }

    private static void verifyDataIoStreams() throws IOException {
        // ByteArray*Stream と Buffered*Stream 両方で全プリミティブ + writeBytes/writeChars + MUTF-8
        for (boolean buffered : new boolean[]{false, true}) {
            ByteArrayOutputStream baos = new ByteArrayOutputStream();
            OutputStream targetOut = buffered ? new BufferedOutputStream(baos, 64) : baos;
            try (DataOutputStream dos = new DataOutputStream(targetOut)) {
                dos.writeBoolean(true);
                dos.writeBoolean(false);
                dos.writeByte(-42);
                dos.writeShort(Short.MIN_VALUE + 7);
                dos.writeChar('\u3042');
                dos.writeInt(0x12345678);
                dos.writeLong(0x0102030405060708L);
                dos.writeFloat(-123.456f);
                dos.writeDouble(987654.3210123d);
                dos.writeBytes("StratumBytes");
                dos.writeChars("MC25");
                dos.writeUTF("");
                dos.writeUTF("minecraft:stone");
                dos.writeUTF("日本語\u0000サロゲート\uD83D\uDE80");
                dos.flush();
            }

            InputStream srcIn = buffered
                    ? new BufferedInputStream(new ByteArrayInputStream(baos.toByteArray()), 64)
                    : new ByteArrayInputStream(baos.toByteArray());
            try (DataInputStream dis = new DataInputStream(srcIn)) {
                if (!dis.readBoolean() || dis.readBoolean()) throw new AssertionError("boolean mismatch");
                if (dis.readByte() != -42) throw new AssertionError("byte mismatch");
                if (dis.readShort() != (short) (Short.MIN_VALUE + 7)) throw new AssertionError("short mismatch");
                if (dis.readChar() != '\u3042') throw new AssertionError("char mismatch");
                if (dis.readInt() != 0x12345678) throw new AssertionError("int mismatch");
                if (dis.readLong() != 0x0102030405060708L) throw new AssertionError("long mismatch");
                if (Float.compare(dis.readFloat(), -123.456f) != 0) throw new AssertionError("float mismatch");
                if (Double.compare(dis.readDouble(), 987654.3210123d) != 0) throw new AssertionError("double mismatch");
                byte[] bStr = new byte["StratumBytes".length()];
                dis.readFully(bStr);
                if (!"StratumBytes".equals(new String(bStr, StandardCharsets.ISO_8859_1))) {
                    throw new AssertionError("writeBytes mismatch");
                }
                char[] cStr = new char[4];
                for (int i = 0; i < 4; i++) cStr[i] = dis.readChar();
                if (!"MC25".equals(new String(cStr))) throw new AssertionError("writeChars mismatch");
                if (!"".equals(dis.readUTF())) throw new AssertionError("empty readUTF mismatch");
                if (!"minecraft:stone".equals(dis.readUTF())) throw new AssertionError("ASCII readUTF mismatch");
                if (!"日本語\u0000サロゲート\uD83D\uDE80".equals(dis.readUTF())) throw new AssertionError("MUTF-8 mismatch");
            }
        }

        // サブクラスオーバライド時の非バイパス検証
        AtomicInteger outWrites = new AtomicInteger();
        ByteArrayOutputStream subOut = new ByteArrayOutputStream() {
            @Override public synchronized void write(int b) { outWrites.incrementAndGet(); super.write(b); }
            @Override public synchronized void write(byte[] b, int off, int len) { outWrites.incrementAndGet(); super.write(b, off, len); }
        };
        try (DataOutputStream dos = new DataOutputStream(subOut)) {
            dos.writeInt(0x11223344);
            dos.writeLong(0x5566778899AABBCCL);
            dos.writeUTF("subclass");
        }
        if (outWrites.get() == 0) {
            throw new AssertionError("DataOutputStream bypassed ByteArrayOutputStream subclass!");
        }

        AtomicInteger inReads = new AtomicInteger();
        ByteArrayInputStream subIn = new ByteArrayInputStream(subOut.toByteArray()) {
            @Override public synchronized int read() { inReads.incrementAndGet(); return super.read(); }
            @Override public synchronized int read(byte[] b, int off, int len) { inReads.incrementAndGet(); return super.read(b, off, len); }
        };
        try (DataInputStream dis = new DataInputStream(subIn)) {
            if (dis.readInt() != 0x11223344) throw new AssertionError("subIn int mismatch");
            if (dis.readLong() != 0x5566778899AABBCCL) throw new AssertionError("subIn long mismatch");
            if (!"subclass".equals(dis.readUTF())) throw new AssertionError("subIn utf mismatch");
        }
        if (inReads.get() == 0) {
            throw new AssertionError("DataInputStream bypassed ByteArrayInputStream subclass!");
        }
    }

    // =========================================================================
    // #39 (C2 最適化) & #42 (アンロール後ループ一時オブジェクト正確性)
    // =========================================================================
    interface PolyNode { int eval(int x); }
    interface MarkerA {}
    interface MarkerB {}
    static final class Node1 implements PolyNode, MarkerA { public int eval(int x) { return x + 1; } }
    static final class Node2 implements PolyNode, MarkerA { public int eval(int x) { return x * 3; } }
    static final class Node3 implements PolyNode, MarkerB { public int eval(int x) { return x ^ 0x55; } }
    static final class Node4 implements PolyNode, MarkerA, MarkerB { public int eval(int x) { return (x << 1) - 7; } }
    static final class NonPoly implements MarkerB {}

    private static long polyDispatchLoop(PolyNode[] nodes) {
        long sum = 0;
        for (int i = 0; i < nodes.length; i++) {
            sum += nodes[i].eval(i);
        }
        return sum;
    }

    private static int polySubtypeLoop(Object[] objs) {
        int count = 0;
        for (Object o : objs) {
            if (o instanceof MarkerA) {
                MarkerA m = (MarkerA) o;
                count += (m instanceof MarkerB) ? 3 : 1;
            } else if (o instanceof MarkerB) {
                count += 2;
            }
        }
        return count;
    }

    private static void mergeStoresBeInt(byte[] dst, int[] src) {
        for (int i = 0; i < src.length; i++) {
            int v = src[i];
            int p = i << 2;
            dst[p]     = (byte) (v >>> 24);
            dst[p + 1] = (byte) (v >>> 16);
            dst[p + 2] = (byte) (v >>> 8);
            dst[p + 3] = (byte) v;
        }
    }

    private static void mergeStoresBeLong(byte[] dst, long[] src) {
        for (int i = 0; i < src.length; i++) {
            long v = src[i];
            int p = i << 3;
            dst[p]     = (byte) (v >>> 56);
            dst[p + 1] = (byte) (v >>> 48);
            dst[p + 2] = (byte) (v >>> 40);
            dst[p + 3] = (byte) (v >>> 32);
            dst[p + 4] = (byte) (v >>> 24);
            dst[p + 5] = (byte) (v >>> 16);
            dst[p + 6] = (byte) (v >>> 8);
            dst[p + 7] = (byte) v;
        }
    }

    private static void varShiftInts(int[] a, int[] s, int[] outL, int[] outR, int[] outU) {
        for (int i = 0; i < a.length; i++) {
            outL[i] = a[i] << s[i];
            outR[i] = a[i] >> s[i];
            outU[i] = a[i] >>> s[i];
        }
    }

    private static void varShiftLongs(long[] a, int[] s, long[] outL, long[] outR, long[] outU) {
        for (int i = 0; i < a.length; i++) {
            outL[i] = a[i] << s[i];
            outR[i] = a[i] >> s[i];
            outU[i] = a[i] >>> s[i];
        }
    }

    private record TempVec(int x, int y, int z) {}

    private static long unrolledTempObjectSum(int[] arr) {
        long sum = 0;
        for (int i = 0; i < arr.length; i++) {
            TempVec v = ((i & 1) == 0)
                    ? new TempVec(arr[i], i, arr[i] ^ i)
                    : new TempVec(arr[i] + 1, i - 1, arr[i] + i);
            sum += (long) v.x + v.y + v.z;
        }
        return sum;
    }

    private static void verifyC2Optimizations() {
        // 1. 4-way 多相仮想呼出し & 多相 instanceof/checkcast
        PolyNode[] nodes = new PolyNode[1024];
        Object[] objs = new Object[1024];
        PolyNode[] impls = {new Node1(), new Node2(), new Node3(), new Node4()};
        Object[] mix = {impls[0], impls[1], impls[2], impls[3], new NonPoly(), null, "str"};
        long expectedPoly = 0;
        int expectedSub = 0;
        for (int i = 0; i < 1024; i++) {
            PolyNode n = impls[i & 3];
            nodes[i] = n;
            expectedPoly += switch (i & 3) {
                case 0 -> i + 1;
                case 1 -> i * 3;
                case 2 -> i ^ 0x55;
                default -> (i << 1) - 7;
            };
            Object o = mix[i % mix.length];
            objs[i] = o;
            int idx = i % mix.length;
            if (idx == 0 || idx == 1) expectedSub += 1;
            else if (idx == 2 || idx == 4) expectedSub += 2;
            else if (idx == 3) expectedSub += 3;
        }
        for (int w = 0; w < 2000; w++) {
            if (polyDispatchLoop(nodes) != expectedPoly) {
                throw new AssertionError("4-way polymorphic dispatch mismatch at iter=" + w);
            }
            if (polySubtypeLoop(objs) != expectedSub) {
                throw new AssertionError("Polymorphic instanceof/checkcast mismatch at iter=" + w);
            }
        }

        // 2. Big-Endian MergeStores
        int[] srcI = new int[256];
        long[] srcL = new long[256];
        for (int i = 0; i < 256; i++) {
            srcI[i] = 0x10203040 + i * 0x01010101;
            srcL[i] = 0x0102030405060708L ^ ((long) i * 0x0102030405060708L);
        }
        byte[] dstI = new byte[srcI.length * 4];
        byte[] dstL = new byte[srcL.length * 8];
        for (int w = 0; w < 2000; w++) {
            mergeStoresBeInt(dstI, srcI);
            mergeStoresBeLong(dstL, srcL);
        }
        ByteBuffer bbI = ByteBuffer.wrap(dstI);
        for (int i = 0; i < srcI.length; i++) {
            if (bbI.getInt(i * 4) != srcI[i]) throw new AssertionError("BE int MergeStores mismatch at " + i);
        }
        ByteBuffer bbL = ByteBuffer.wrap(dstL);
        for (int i = 0; i < srcL.length; i++) {
            if (bbL.getLong(i * 8) != srcL[i]) throw new AssertionError("BE long MergeStores mismatch at " + i);
        }

        // 3. SuperWord 要素別可変シフト (JLS マスク境界値含む)
        int[] boundaryShifts = {0, 1, 31, 32, 33, 63, 64, -1};
        int n = 512;
        int[] iIn = new int[n];
        long[] lIn = new long[n];
        int[] sIn = new int[n];
        for (int i = 0; i < n; i++) {
            iIn[i] = ((i & 1) == 0) ? (0x80000001 + i * 131) : (-1 - i * 97);
            lIn[i] = ((i & 1) == 0) ? (0x8000000000000001L + i * 10007L) : (-1L - i * 997L);
            sIn[i] = boundaryShifts[i % boundaryShifts.length];
        }
        int[] iL = new int[n], iR = new int[n], iU = new int[n];
        long[] lL = new long[n], lR = new long[n], lU = new long[n];
        for (int w = 0; w < 2000; w++) {
            varShiftInts(iIn, sIn, iL, iR, iU);
            varShiftLongs(lIn, sIn, lL, lR, lU);
        }
        for (int i = 0; i < n; i++) {
            int sm32 = sIn[i] & 31;
            int sm64 = sIn[i] & 63;
            if (iL[i] != (iIn[i] << sm32) || iR[i] != (iIn[i] >> sm32) || iU[i] != (iIn[i] >>> sm32)) {
                throw new AssertionError("SuperWord int var-shift mismatch at i=" + i + ", shift=" + sIn[i]);
            }
            if (lL[i] != (lIn[i] << sm64) || lR[i] != (lIn[i] >> sm64) || lU[i] != (lIn[i] >>> sm64)) {
                throw new AssertionError("SuperWord long var-shift mismatch at i=" + i + ", shift=" + sIn[i]);
            }
        }

        // 4. アンロール後配列・一時オブジェクト正確性
        int[] uArr = new int[512];
        long expU = 0;
        for (int i = 0; i < uArr.length; i++) {
            uArr[i] = i * 17 - 100;
            expU += ((i & 1) == 0)
                    ? ((long) uArr[i] + i + (uArr[i] ^ i))
                    : ((long) (uArr[i] + 1) + (i - 1) + (uArr[i] + i));
        }
        for (int w = 0; w < 2000; w++) {
            if (unrolledTempObjectSum(uArr) != expU) {
                throw new AssertionError("Unrolled temp-object loop mismatch at iter=" + w);
            }
        }
    }

    // =========================================================================
    // #40: AES/CFB8 (AES-128/192/256 × 各種長 × 非ゼロオフセット・分割 update)
    // =========================================================================
    private static String computeAndVerifyAesCfb8Digest() throws Exception {
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        Random rng = new Random(0xAE5CFB8L);
        int[] keyBitsList = {128, 192, 256};
        int[] lengths = {0, 1, 15, 16, 17, 127, 128, 4096};

        // 事前に C2 ウォームアップして AES-NI 8-way intrinsic 経路を確実に踏む
        byte[] warmKey = new byte[16];
        byte[] warmIv = new byte[16];
        byte[] warmBuf = new byte[256];
        byte[] warmOut = new byte[256];
        rng.nextBytes(warmKey);
        rng.nextBytes(warmIv);
        rng.nextBytes(warmBuf);
        Cipher warmEnc = Cipher.getInstance("AES/CFB8/NoPadding");
        Cipher warmDec = Cipher.getInstance("AES/CFB8/NoPadding");
        warmEnc.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(warmKey, "AES"), new IvParameterSpec(warmIv));
        warmDec.init(Cipher.DECRYPT_MODE, new SecretKeySpec(warmKey, "AES"), new IvParameterSpec(warmIv));
        for (int w = 0; w < 1500; w++) {
            warmEnc.update(warmBuf, 0, warmBuf.length, warmOut, 0);
            warmDec.update(warmOut, 0, warmOut.length, warmBuf, 0);
        }

        for (int keyBits : keyBitsList) {
            byte[] keyBytes = new byte[keyBits / 8];
            byte[] ivBytes = new byte[16];
            rng.nextBytes(keyBytes);
            rng.nextBytes(ivBytes);
            SecretKeySpec key = new SecretKeySpec(keyBytes, "AES");
            IvParameterSpec iv = new IvParameterSpec(ivBytes);

            for (int len : lengths) {
                byte[] plain = new byte[len];
                rng.nextBytes(plain);

                // 非ゼロオフセット配列 (前後にガードバイト配置)
                int inOff = 5;
                int outOff = 7;
                byte[] paddedIn = new byte[len + inOff + 5];
                System.arraycopy(plain, 0, paddedIn, inOff, len);

                byte[] refCipher = referenceAesCfb8(keyBytes, ivBytes, plain, true);

                // 1. 単一 update() (非ゼロオフセット)
                Cipher enc = Cipher.getInstance("AES/CFB8/NoPadding");
                enc.init(Cipher.ENCRYPT_MODE, key, iv);
                byte[] paddedCipher = new byte[len + outOff + 5];
                int written = enc.update(paddedIn, inOff, len, paddedCipher, outOff);
                if (written != len) {
                    throw new AssertionError("AES/CFB8 encrypt len mismatch: " + written + " != " + len);
                }
                byte[] actualCipher = Arrays.copyOfRange(paddedCipher, outOff, outOff + len);
                if (!Arrays.equals(refCipher, actualCipher)) {
                    throw new AssertionError("AES-" + keyBits + "/CFB8 encrypt mismatch at len=" + len);
                }

                // 後続 32 バイトの IV 連鎖状態確認
                byte[] tailPlain = new byte[32];
                rng.nextBytes(tailPlain);
                byte[] encTail = enc.update(tailPlain);

                // 2. 分割 update() で復号し、平文と後続 IV 状態が完全一致することを確認
                Cipher dec = Cipher.getInstance("AES/CFB8/NoPadding");
                dec.init(Cipher.DECRYPT_MODE, key, iv);
                byte[] actualPlain = new byte[len];
                int pos = 0;
                int[] chunks = {1, 3, 15, 17, 64, 257};
                int ci = 0;
                while (pos < len) {
                    int step = Math.min(chunks[ci++ % chunks.length], len - pos);
                    int n = dec.update(paddedCipher, outOff + pos, step, actualPlain, pos);
                    if (n != step) {
                        throw new AssertionError("AES/CFB8 split decrypt len mismatch");
                    }
                    pos += step;
                }
                if (!Arrays.equals(plain, actualPlain)) {
                    throw new AssertionError("AES-" + keyBits + "/CFB8 split decrypt mismatch at len=" + len);
                }
                byte[] decTail = dec.update(encTail);
                if (!Arrays.equals(tailPlain, decTail)) {
                    throw new AssertionError("AES-" + keyBits + "/CFB8 IV state mismatch after len=" + len);
                }

                sha.update(actualCipher);
                sha.update(encTail);
                sha.update(actualPlain);
                sha.update(decTail);
            }
        }
        return HexFormat.of().formatHex(sha.digest());
    }

    private static byte[] referenceAesCfb8(byte[] keyBytes, byte[] ivBytes, byte[] input, boolean encrypt) throws Exception {
        Cipher ecb = Cipher.getInstance("AES/ECB/NoPadding");
        ecb.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(keyBytes, "AES"));
        byte[] shiftReg = ivBytes.clone();
        byte[] blockOut = new byte[16];
        byte[] out = new byte[input.length];
        for (int i = 0; i < input.length; i++) {
            ecb.update(shiftReg, 0, 16, blockOut, 0);
            byte inByte = input[i];
            byte outByte = (byte) (inByte ^ blockOut[0]);
            out[i] = outByte;
            System.arraycopy(shiftReg, 1, shiftReg, 0, 15);
            shiftReg[15] = encrypt ? outByte : inByte;
        }
        return out;
    }

    // =========================================================================
    // #41: JEP 522 G1 クロスリージョン参照ストア・Object[] arraycopy・GC 誘発
    // =========================================================================
    private static void verifyG1CrossRegionAndArraycopy() {
        // Old 世代へ昇格する配列群を用意し、Young オブジェクトを大量ストア + Object[] arraycopy
        Object[][] oldGrid = new Object[128][512];
        for (int i = 0; i < oldGrid.length; i++) {
            for (int j = 0; j < oldGrid[i].length; j++) {
                oldGrid[i][j] = "init-" + i + "-" + j;
            }
        }
        System.gc(); // Old へ昇格

        Object[] scratchSrc = new Object[512];
        for (int round = 0; round < 12; round++) {
            // Young 世代オブジェクトを Old 配列へクロスリージョン書込み
            for (int i = 0; i < oldGrid.length; i++) {
                Object[] row = oldGrid[i];
                for (int j = 0; j < row.length; j += 4) {
                    row[j] = Integer.valueOf(round * 1_000_000 + i * 512 + j);
                }
            }
            // Object[] System.arraycopy による一括参照コピー（G1 バリア経路）
            for (int j = 0; j < scratchSrc.length; j++) {
                scratchSrc[j] = new byte[64];
            }
            System.arraycopy(scratchSrc, 0, oldGrid[round % oldGrid.length], 0, scratchSrc.length);

            // 一時ごみ生成で Young GC を誘発
            long garbage = 0;
            for (int g = 0; g < 2000; g++) {
                byte[] tmp = new byte[4096];
                tmp[0] = (byte) g;
                garbage += tmp[0];
            }
            blackhole ^= garbage;
            if ((round & 3) == 3) {
                System.gc();
            }
        }

        if (oldGrid[0][0] == null || oldGrid[127][508] == null) {
            throw new AssertionError("G1 cross-region reference lost after GC");
        }
    }

    // =========================================================================
    // #43: JEP 514/515 AOTCache ラウンドトリップ用ワークロード
    // =========================================================================
    private static void runAotWorkload() {
        List<String> items = new ArrayList<>(256);
        for (int i = 0; i < 256; i++) {
            items.add("stratum-aot-entry-" + i + "-" + Math.atan2(i + 1.0, 256.0 - i));
        }
        items.sort(String::compareTo);
        CRC32 c = new CRC32();
        for (String s : items) {
            c.update(s.getBytes(StandardCharsets.UTF_8));
        }
        if (c.getValue() == 0L || items.size() != 256) {
            throw new AssertionError("AOT workload unexpected result");
        }
        blackhole ^= c.getValue();
    }
}
