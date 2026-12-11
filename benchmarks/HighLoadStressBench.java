import javax.crypto.Cipher;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.lang.management.GarbageCollectorMXBean;
import java.lang.management.ManagementFactory;
import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.List;
import java.util.Random;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;
import java.util.concurrent.locks.LockSupport;
import java.util.zip.CRC32;
import java.util.zip.Deflater;
import java.util.zip.Inflater;

/**
 * High-Load Multi-Threaded Minecraft Workload Stress & Benchmark Suite for Stratum VM.
 *
 * Saturates all CPU cores with realistic Minecraft client/server hot paths:
 *   1. 16-thread Anvil 32KB chunk Deflate + Inflate + CRC32 verification
 *   2. 16-thread Netty AES/CFB8/NoPadding 4KB encrypt + decrypt verification
 *   3. 16-thread NBT DataOutputStream.writeUTF / DataInputStream.readUTF churn
 *   4. 16-thread Tick Simulation: 4-way polymorphic BlockState + BlockPos/Vec3 Phi merges
 *      (ReduceAllocationMerges) + Math.atan2 look-at + AVX2 variable-shift bit unpack
 *      (measures throughput, allocated bytes/op via ThreadMXBean, and GC pause impact)
 *   5. 16-thread Contended Recursive Locking (depth=8) + locked System.identityHashCode
 *   6. 16-thread DirectByteBuffer off-heap churn (4KB / 256KB / 4MB)
 *   7. Under-Load Timer Jitter (50ms 20TPS, 6.94ms 144Hz, 4.16ms 240Hz while CPU workers saturate cores)
 */
public final class HighLoadStressBench {

    private static volatile long blackholeLong;
    private static volatile double blackholeDouble;

    public static void main(String[] args) throws Exception {
        int threads = Runtime.getRuntime().availableProcessors();
        for (String a : args) {
            if (a.startsWith("--threads=")) {
                threads = Integer.parseInt(a.substring("--threads=".length()));
            }
        }
        System.out.println("==========================================================================");
        System.out.printf("Stratum VM High-Load Multi-Threaded Stress Benchmark (%d threads)%n", threads);
        System.out.printf("Java: %s (%s) | VM: %s %s%n",
                System.getProperty("java.version"),
                System.getProperty("java.vendor"),
                System.getProperty("java.vm.name"),
                System.getProperty("java.vm.version"));
        System.out.printf("OS: %s %s (%s) | CPUs: %d | MaxHeap: %d MB%n",
                System.getProperty("os.name"),
                System.getProperty("os.version"),
                System.getProperty("os.arch"),
                Runtime.getRuntime().availableProcessors(),
                Runtime.getRuntime().maxMemory() / (1024 * 1024));
        System.out.println("==========================================================================");

        benchConcurrentChunkCompression(threads);
        benchConcurrentAesCfb8(threads);
        benchConcurrentNbtUtf(threads);
        benchConcurrentTickSimulation(threads);
        benchConcurrentRecursiveLockHash(threads);
        benchConcurrentDirectByteBuffer(threads);
        benchTimerJitterUnderCpuLoad(threads);

        System.out.println("==========================================================================");
        System.out.println("ALL HIGH-LOAD STRESS BENCHMARKS PASSED (integrity verified).");
    }

    // =========================================================================
    // 1. Concurrent 32KB Anvil Chunk Compression (Deflate + Inflate + CRC32)
    // =========================================================================
    private static void benchConcurrentChunkCompression(int threads) throws Exception {
        final int chunkSize = 32 * 1024;
        final int warmupIters = 80;
        final int measureIters = 600;
        final byte[] template = buildSyntheticChunk(chunkSize);
        final long expectedCrc = crc32(template);

        long[] gcBefore = snapshotGc();
        long t0 = runParallel(threads, tid -> {
            byte[] src = template.clone();
            byte[] comp = new byte[chunkSize + 1024];
            byte[] out = new byte[chunkSize];
            Deflater def = new Deflater(Deflater.DEFAULT_COMPRESSION);
            Inflater inf = new Inflater();
            long acc = 0;
            try {
                for (int i = 0; i < warmupIters; i++) {
                    def.reset();
                    def.setInput(src);
                    def.finish();
                    int cLen = def.deflate(comp);
                    inf.reset();
                    inf.setInput(comp, 0, cLen);
                    int uLen = inf.inflate(out);
                    if (uLen != chunkSize) throw new AssertionError("Warmup inflate mismatch");
                }
            } finally {
                def.end();
                inf.end();
            }
            return acc;
        }, tid -> {
            byte[] src = template.clone();
            byte[] comp = new byte[chunkSize + 1024];
            byte[] out = new byte[chunkSize];
            Deflater def = new Deflater(Deflater.DEFAULT_COMPRESSION);
            Inflater inf = new Inflater();
            long acc = 0;
            try {
                for (int i = 0; i < measureIters; i++) {
                    def.reset();
                    def.setInput(src);
                    def.finish();
                    int cLen = def.deflate(comp);
                    if (!def.finished()) throw new AssertionError("Deflate not finished");
                    inf.reset();
                    inf.setInput(comp, 0, cLen);
                    int uLen = inf.inflate(out);
                    if (uLen != chunkSize) throw new AssertionError("Inflate size mismatch: " + uLen);
                    if ((i & 63) == 0 && crc32(out) != expectedCrc) {
                        throw new AssertionError("CRC32 mismatch on chunk round-trip!");
                    }
                    acc += cLen + out[i & (chunkSize - 1)];
                }
            } finally {
                def.end();
                inf.end();
            }
            return acc;
        });
        long[] gcAfter = snapshotGc();
        double sec = t0 / 1e9;
        double totalMB = (double) threads * measureIters * chunkSize / (1024.0 * 1024.0);
        System.out.printf("[1] %2dT Anvil Chunk 32KB RoundTrip | %8.1f MB/s agg | %6.1f ms | GCs: %d (%d ms)%n",
                threads, totalMB / sec, t0 / 1e6, gcAfter[0] - gcBefore[0], gcAfter[1] - gcBefore[1]);
    }

    // =========================================================================
    // 2. Concurrent Netty AES/CFB8/NoPadding 4KB Tunnel
    // =========================================================================
    private static void benchConcurrentAesCfb8(int threads) throws Exception {
        final int pktSize = 4096;
        final int warmupIters = 1500;
        final int measureIters = 1500;
        final byte[] keyBytes = new byte[16];
        final byte[] ivBytes = new byte[16];
        new Random(42L).nextBytes(keyBytes);
        new Random(99L).nextBytes(ivBytes);
        final byte[] plainTemplate = new byte[pktSize];
        new Random(123L).nextBytes(plainTemplate);

        long tEnc = runParallel(threads, tid -> {
            Cipher enc = Cipher.getInstance("AES/CFB8/NoPadding");
            enc.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(keyBytes, "AES"), new IvParameterSpec(ivBytes));
            byte[] in = plainTemplate.clone();
            byte[] out = new byte[pktSize];
            for (int i = 0; i < warmupIters; i++) enc.update(in, 0, pktSize, out, 0);
            return out[0];
        }, tid -> {
            Cipher enc = Cipher.getInstance("AES/CFB8/NoPadding");
            enc.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(keyBytes, "AES"), new IvParameterSpec(ivBytes));
            byte[] in = plainTemplate.clone();
            byte[] out = new byte[pktSize];
            long acc = 0;
            for (int i = 0; i < measureIters; i++) {
                enc.update(in, 0, pktSize, out, 0);
                acc += out[i & 4095];
            }
            return acc;
        });

        // Precompute ciphertext for decrypt benchmark & verify exact match
        Cipher refEnc = Cipher.getInstance("AES/CFB8/NoPadding");
        refEnc.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(keyBytes, "AES"), new IvParameterSpec(ivBytes));
        final byte[] cipherBlock = refEnc.update(plainTemplate);

        final int decMeasureIters = 8000;
        long tDec = runParallel(threads, tid -> {
            Cipher dec = Cipher.getInstance("AES/CFB8/NoPadding");
            dec.init(Cipher.DECRYPT_MODE, new SecretKeySpec(keyBytes, "AES"), new IvParameterSpec(ivBytes));
            byte[] out = new byte[pktSize];
            for (int i = 0; i < warmupIters; i++) dec.update(cipherBlock, 0, pktSize, out, 0);
            // Fresh verify on first block
            dec.init(Cipher.DECRYPT_MODE, new SecretKeySpec(keyBytes, "AES"), new IvParameterSpec(ivBytes));
            dec.update(cipherBlock, 0, pktSize, out, 0);
            if (!Arrays.equals(out, plainTemplate)) throw new AssertionError("AES/CFB8 decrypt mismatch!");
            return out[0];
        }, tid -> {
            Cipher dec = Cipher.getInstance("AES/CFB8/NoPadding");
            dec.init(Cipher.DECRYPT_MODE, new SecretKeySpec(keyBytes, "AES"), new IvParameterSpec(ivBytes));
            byte[] out = new byte[pktSize];
            long acc = 0;
            for (int i = 0; i < decMeasureIters; i++) {
                dec.update(cipherBlock, 0, pktSize, out, 0);
                acc += out[i & 4095];
            }
            return acc;
        });

        double encMBs = ((double) threads * measureIters * pktSize / (1024.0 * 1024.0)) / (tEnc / 1e9);
        double decMBs = ((double) threads * decMeasureIters * pktSize / (1024.0 * 1024.0)) / (tDec / 1e9);
        System.out.printf("[2] %2dT Netty AES/CFB8 4KB         | Enc: %7.1f MB/s | Dec: %8.1f MB/s agg%n",
                threads, encMBs, decMBs);
    }

    // =========================================================================
    // 3. Concurrent NBT DataOutputStream.writeUTF / DataInputStream.readUTF
    // =========================================================================
    private static void benchConcurrentNbtUtf(int threads) throws Exception {
        final String[] nbtStrings = {
                "minecraft:stone", "minecraft:deepslate", "minecraft:air", "minecraft:water",
                "minecraft:oak_planks", "minecraft:chest", "minecraft:redstone_wire",
                "BlockEntities", "Palette", "Properties", "facing", "waterlogged",
                "Level", "Sections", "Biomes", "Heightmaps", "MOTION_BLOCKING",
                "{\"text\":\"\u00a7aWelcome to Stratum VM!\",\"bold\":true,\"extra\":[{\"text\":\" TPS=20.0\"}]}"
        };
        final int warmupRounds = 4000;
        final int measureRounds = 40000;

        long tNs = runParallel(threads, tid -> {
            ByteArrayOutputStream baos = new ByteArrayOutputStream(1024);
            long acc = 0;
            for (int r = 0; r < warmupRounds; r++) {
                baos.reset();
                DataOutputStream dos = new DataOutputStream(baos);
                for (String s : nbtStrings) dos.writeUTF(s);
                DataInputStream dis = new DataInputStream(new ByteArrayInputStream(baos.toByteArray()));
                for (String s : nbtStrings) {
                    String got = dis.readUTF();
                    if (r == 0 && !got.equals(s)) throw new AssertionError("NBT UTF mismatch: " + got);
                    acc += got.length();
                }
            }
            return acc;
        }, tid -> {
            ByteArrayOutputStream baos = new ByteArrayOutputStream(1024);
            long acc = 0;
            for (int r = 0; r < measureRounds; r++) {
                baos.reset();
                DataOutputStream dos = new DataOutputStream(baos);
                for (String s : nbtStrings) dos.writeUTF(s);
                DataInputStream dis = new DataInputStream(new ByteArrayInputStream(baos.toByteArray()));
                for (String s : nbtStrings) {
                    acc += dis.readUTF().length();
                }
            }
            return acc;
        });

        double totalOps = (double) threads * measureRounds * nbtStrings.length;
        System.out.printf("[3] %2dT NBT writeUTF+readUTF       | %8.2f M pairs/s agg | %6.1f ms%n",
                threads, (totalOps / 1e6) / (tNs / 1e9), tNs / 1e6);
    }

    // =========================================================================
    // 4. Concurrent Tick Simulation: 4-Way Poly + BlockPos/Vec3 RAM + atan2 + AVX2 VarShift
    // =========================================================================
    interface SimBlock {
        int tickCost(int x, int y, int z);
    }
    static final class AirBlock implements SimBlock {
        public int tickCost(int x, int y, int z) { return (x ^ y ^ z) & 1; }
    }
    static final class StoneBlock implements SimBlock {
        public int tickCost(int x, int y, int z) { return ((x + y) ^ z) & 3; }
    }
    static final class WaterBlock implements SimBlock {
        public int tickCost(int x, int y, int z) { return ((x * 3 + y) ^ (z * 5)) & 7; }
    }
    static final class RedstoneBlock implements SimBlock {
        public int tickCost(int x, int y, int z) { return ((x + y * 7 + z * 13) & 15); }
    }
    static final class BlockPos {
        final int x, y, z;
        BlockPos(int x, int y, int z) { this.x = x; this.y = y; this.z = z; }
    }
    static final class Vec3 {
        final double x, y, z;
        Vec3(double x, double y, double z) { this.x = x; this.y = y; this.z = z; }
    }

    private static long tickStep(SimBlock[] palette, int[] idxArr, int[] shifts, long[] packed, int n, int seed) {
        long acc = 0;
        double angAcc = 0.0;
        int rng = seed;
        for (int i = 0; i < n; i++) {
            rng ^= rng << 13;
            rng ^= rng >>> 17;
            rng ^= rng << 5;
            // Phi-merged BlockPos & Vec3 (scalar-replaced by ReduceAllocationMerges!)
            BlockPos p = ((rng & 1) == 0)
                    ? new BlockPos(i, rng & 63, (i * 3) & 255)
                    : new BlockPos(i + 1, (rng >>> 2) & 63, (i * 5) & 255);
            Vec3 v = ((rng & 2) == 0)
                    ? new Vec3(p.x + 0.5, p.y + 0.25, p.z - 0.5)
                    : new Vec3(p.x - 0.5, p.y + 0.75, p.z + 0.5);
            // 4-way polymorphic dispatch (inlined by TypeProfileWidth=4)
            SimBlock b = palette[idxArr[i & 1023]];
            int cost = b.tickCost(p.x, p.y, p.z);
            // Variable-shift bit-storage unpack + Math.atan2 look-at
            int unpacked = (int) ((packed[i & 1023] >>> shifts[i & 1023]) & 0x1FFL);
            if ((i & 7) == 0) {
                angAcc += Math.atan2(v.z - 64.0, v.x - 128.0);
            }
            acc += cost + unpacked + (long) v.y;
        }
        blackholeDouble = angAcc;
        return acc;
    }

    private static void benchConcurrentTickSimulation(int threads) throws Exception {
        final SimBlock[] palette = { new AirBlock(), new StoneBlock(), new WaterBlock(), new RedstoneBlock() };
        final int[] idxArr = new int[1024];
        final int[] shifts = new int[1024];
        final long[] packed = new long[1024];
        Random r = new Random(777L);
        for (int i = 0; i < 1024; i++) {
            int p = r.nextInt(100);
            idxArr[i] = p < 45 ? 0 : (p < 75 ? 1 : (p < 90 ? 2 : 3));
            shifts[i] = (i * 9) & 55;
            packed[i] = r.nextLong();
        }
        final int stepN = 4096;
        final int warmupSteps = 400;
        final int measureSteps = 4000;

        final com.sun.management.ThreadMXBean tmxb =
                (com.sun.management.ThreadMXBean) ManagementFactory.getThreadMXBean();
        final AtomicLong totalAllocBytes = new AtomicLong();

        long[] gcBefore = snapshotGc();
        long tNs = runParallel(threads, tid -> {
            long acc = 0;
            for (int s = 0; s < warmupSteps; s++) {
                acc += tickStep(palette, idxArr, shifts, packed, stepN, tid * 10007 + s + 1);
            }
            return acc;
        }, tid -> {
            long a0 = tmxb.getCurrentThreadAllocatedBytes();
            long acc = 0;
            for (int s = 0; s < measureSteps; s++) {
                acc += tickStep(palette, idxArr, shifts, packed, stepN, tid * 10007 + s + 1);
            }
            long a1 = tmxb.getCurrentThreadAllocatedBytes();
            totalAllocBytes.addAndGet(Math.max(0L, a1 - a0));
            return acc;
        });
        long[] gcAfter = snapshotGc();

        double totalOps = (double) threads * measureSteps * stepN;
        double mops = (totalOps / 1e6) / (tNs / 1e9);
        double bytesPerOp = totalAllocBytes.get() / totalOps;
        System.out.printf("[4] %2dT MC Tick Sim (Poly+RAM+atan2)| %8.2f Mops/s agg | %5.2f B/op | GCs: %d (%d ms)%n",
                threads, mops, bytesPerOp, gcAfter[0] - gcBefore[0], gcAfter[1] - gcBefore[1]);
    }

    // =========================================================================
    // 5. Concurrent Recursive Locking (depth=8) + Locked identityHashCode
    // =========================================================================
    private static int recLockHash(Object lock, int depth) {
        synchronized (lock) {
            if (depth <= 1) {
                return System.identityHashCode(lock);
            }
            return recLockHash(lock, depth - 1) ^ depth;
        }
    }

    private static void benchConcurrentRecursiveLockHash(int threads) throws Exception {
        final int warmupIters = 200_000;
        final int measureIters = 1_500_000;
        // 1 lock per 2 threads -> real contention + recursion + identityHashCode!
        final Object[] locks = new Object[Math.max(1, threads / 2)];
        for (int i = 0; i < locks.length; i++) locks[i] = new Object();

        long tNs = runParallel(threads, tid -> {
            Object lk = locks[tid % locks.length];
            long acc = 0;
            for (int i = 0; i < warmupIters; i++) acc += recLockHash(lk, 8);
            return acc;
        }, tid -> {
            Object lk = locks[tid % locks.length];
            long acc = 0;
            for (int i = 0; i < measureIters; i++) acc += recLockHash(lk, 8);
            return acc;
        });

        double totalOps = (double) threads * measureIters;
        System.out.printf("[5] %2dT RecursiveLock(d=8)+idHash  | %8.2f Mops/s agg | %6.1f ms%n",
                threads, (totalOps / 1e6) / (tNs / 1e9), tNs / 1e6);
    }

    // =========================================================================
    // 6. Concurrent DirectByteBuffer Churn (4KB Netty + 256KB Chunk + 4MB Region)
    // =========================================================================
    private static void benchConcurrentDirectByteBuffer(int threads) throws Exception {
        final int warmupIters = 300;
        final int measureIters = 3000;

        long[] gcBefore = snapshotGc();
        long tNs = runParallel(threads, tid -> {
            long acc = 0;
            for (int i = 0; i < warmupIters; i++) {
                int sz = ((i & 31) == 0) ? 262_144 : 4096;
                ByteBuffer bb = ByteBuffer.allocateDirect(sz);
                acc += bb.getLong(0) + bb.getLong(sz - 8);
            }
            return acc;
        }, tid -> {
            long acc = 0;
            for (int i = 0; i < measureIters; i++) {
                int sz = ((i & 63) == 0) ? (2 * 1024 * 1024) : (((i & 15) == 0) ? 262_144 : 4096);
                ByteBuffer bb = ByteBuffer.allocateDirect(sz);
                // Verify zero-initialized boundary bytes (lazy calloc contract)
                long h = bb.getLong(0);
                long t = bb.getLong(sz - 8);
                if ((h | t) != 0L) throw new AssertionError("DirectByteBuffer non-zero!");
                bb.putLong(0, i);
                acc += bb.getLong(0);
            }
            return acc;
        });
        long[] gcAfter = snapshotGc();

        double totalAllocs = (double) threads * measureIters;
        System.out.printf("[6] %2dT DirectByteBuffer Churn     | %8.1f K allocs/s | %6.1f ms | GCs: %d (%d ms)%n",
                threads, (totalAllocs / 1e3) / (tNs / 1e9), tNs / 1e6, gcAfter[0] - gcBefore[0], gcAfter[1] - gcBefore[1]);
    }

    // =========================================================================
    // 7. Timer / Pacing Jitter Under Heavy Background CPU Load
    // =========================================================================
    private static void benchTimerJitterUnderCpuLoad(int threads) throws Exception {
        int loadThreads = Math.max(2, threads - 2);
        AtomicBoolean stopLoad = new AtomicBoolean(false);
        Thread[] burners = new Thread[loadThreads];
        for (int i = 0; i < loadThreads; i++) {
            final int id = i;
            burners[i] = new Thread(() -> {
                long x = 123456789L + id;
                while (!stopLoad.get()) {
                    x ^= x << 13;
                    x ^= x >>> 7;
                    x ^= x << 17;
                }
                blackholeLong ^= x;
            }, "CpuLoadBurner-" + i);
            burners[i].setDaemon(true);
            burners[i].start();
        }
        try {
            measureSleepUnderLoad("Thread.sleep(50)  [20TPS]", 50, 25);
            measureParkUnderLoad("parkNanos(6.94ms) [144Hz]", 6_944_444L, 60);
            measureParkUnderLoad("parkNanos(4.16ms) [240Hz]", 4_166_667L, 80);
        } finally {
            stopLoad.set(true);
            for (Thread b : burners) b.join(2000);
        }
    }

    private static void measureSleepUnderLoad(String label, long ms, int samples) throws Exception {
        for (int i = 0; i < 3; i++) Thread.sleep(ms);
        double[] errs = new double[samples];
        for (int i = 0; i < samples; i++) {
            long t0 = System.nanoTime();
            Thread.sleep(ms);
            errs[i] = (System.nanoTime() - t0) / 1e6 - ms;
        }
        Arrays.sort(errs);
        double avg = Arrays.stream(errs).average().orElse(0.0);
        System.out.printf("[7] %-26s     | avg: %+5.2f ms | p95: %+5.2f ms | max: %+5.2f ms (under CPU load)%n",
                label, avg, errs[(int) (samples * 0.95)], errs[samples - 1]);
    }

    private static void measureParkUnderLoad(String label, long ns, int samples) {
        for (int i = 0; i < 5; i++) LockSupport.parkNanos(ns);
        double targetMs = ns / 1e6;
        double[] errs = new double[samples];
        for (int i = 0; i < samples; i++) {
            long t0 = System.nanoTime();
            LockSupport.parkNanos(ns);
            errs[i] = (System.nanoTime() - t0) / 1e6 - targetMs;
        }
        Arrays.sort(errs);
        double avg = Arrays.stream(errs).average().orElse(0.0);
        System.out.printf("[7] %-26s     | avg: %+5.2f ms | p95: %+5.2f ms | max: %+5.2f ms (under CPU load)%n",
                label, avg, errs[(int) (samples * 0.95)], errs[samples - 1]);
    }

    // =========================================================================
    // Helpers
    // =========================================================================
    @FunctionalInterface
    interface WorkerFn {
        long run(int tid) throws Exception;
    }

    private static long runParallel(int threads, WorkerFn warmup, WorkerFn measure) throws Exception {
        CyclicBarrier barrier = new CyclicBarrier(threads + 1);
        CountDownLatch done = new CountDownLatch(threads);
        AtomicReference<Throwable> err = new AtomicReference<>();
        AtomicLong bh = new AtomicLong();

        for (int t = 0; t < threads; t++) {
            final int tid = t;
            new Thread(() -> {
                try {
                    bh.addAndGet(warmup.run(tid));
                    barrier.await();
                    long r = measure.run(tid);
                    bh.addAndGet(r);
                } catch (Throwable ex) {
                    err.compareAndSet(null, ex);
                    try { barrier.await(); } catch (Exception ignored) {}
                } finally {
                    done.countDown();
                }
            }, "BenchWorker-" + t).start();
        }
        barrier.await();
        long t0 = System.nanoTime();
        done.await();
        long elapsed = System.nanoTime() - t0;
        blackholeLong ^= bh.get();
        if (err.get() != null) {
            throw new AssertionError("Benchmark worker failed", err.get());
        }
        return elapsed;
    }

    private static byte[] buildSyntheticChunk(int size) {
        byte[] data = new byte[size];
        Random rng = new Random(0x57A700L);
        for (int i = 0; i < size; i++) {
            int r = rng.nextInt(100);
            if (r < 45) data[i] = 0;                  // air
            else if (r < 75) data[i] = 1;             // stone
            else if (r < 88) data[i] = 2;             // deepslate
            else data[i] = (byte) rng.nextInt(64);    // mixed block palette / NBT
        }
        return data;
    }

    private static long crc32(byte[] data) {
        CRC32 c = new CRC32();
        c.update(data);
        return c.getValue();
    }

    private static long[] snapshotGc() {
        long count = 0, timeMs = 0;
        List<GarbageCollectorMXBean> beans = ManagementFactory.getGarbageCollectorMXBeans();
        for (GarbageCollectorMXBean b : beans) {
            long c = b.getCollectionCount();
            long t = b.getCollectionTime();
            if (c > 0) count += c;
            if (t > 0) timeMs += t;
        }
        return new long[]{count, timeMs};
    }
}
