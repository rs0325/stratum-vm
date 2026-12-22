import javax.crypto.Cipher;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.lang.management.GarbageCollectorMXBean;
import java.lang.management.ManagementFactory;
import java.util.Arrays;
import java.util.Random;
import java.util.concurrent.locks.LockSupport;
import java.util.zip.Deflater;
import java.util.zip.Inflater;

public class StratumBench {
    static volatile long sink;

    public static void main(String[] args) throws Exception {
        System.out.println("=== Stratum VM Microbenchmark ===");
        System.out.printf("Java: %s (%s) | VM: %s %s%n",
                System.getProperty("java.version"),
                System.getProperty("java.vendor"),
                System.getProperty("java.vm.name"),
                System.getProperty("java.vm.version"));
        System.out.printf("OS: %s %s | CPUs: %d | MaxHeap: %d MB%n%n",
                System.getProperty("os.name"),
                System.getProperty("os.arch"),
                Runtime.getRuntime().availableProcessors(),
                Runtime.getRuntime().maxMemory() / (1024 * 1024));

        benchSleepPrecision("Thread.sleep(50) [MC 20TPS Tick]", 50, 20);
        benchSleepPrecision("Thread.sleep(10) [mod 10 bug]", 10, 40);
        benchSleepPrecision("Thread.sleep(5)  [non-mod 10]", 5, 40);
        benchParkNanosPrecision("LockSupport.parkNanos(5ms)", 5_000_000L, 40);
        benchNanoTime();
        benchJniTransition();
        benchZlib();
        benchAesCfb8();
        benchNbtUtf();
        benchMcAllocChurn();
    }

    static void benchSleepPrecision(String label, long targetMs, int iters) throws InterruptedException {
        // Warmup
        for (int i = 0; i < 3; i++) Thread.sleep(targetMs);
        double[] overshoots = new double[iters];
        for (int i = 0; i < iters; i++) {
            long t0 = System.nanoTime();
            Thread.sleep(targetMs);
            long dt = System.nanoTime() - t0;
            overshoots[i] = (dt / 1_000_000.0) - targetMs;
        }
        Arrays.sort(overshoots);
        double sum = 0;
        for (double v : overshoots) sum += v;
        System.out.printf("%-34s | avg overshoot: %6.2f ms | p95: %6.2f ms | max: %6.2f ms%n",
                label, sum / iters, overshoots[(int) (iters * 0.95)], overshoots[iters - 1]);
    }

    static void benchParkNanosPrecision(String label, long targetNs, int iters) {
        for (int i = 0; i < 3; i++) LockSupport.parkNanos(targetNs);
        double[] overshoots = new double[iters];
        double targetMs = targetNs / 1_000_000.0;
        for (int i = 0; i < iters; i++) {
            long t0 = System.nanoTime();
            LockSupport.parkNanos(targetNs);
            long dt = System.nanoTime() - t0;
            overshoots[i] = (dt / 1_000_000.0) - targetMs;
        }
        Arrays.sort(overshoots);
        double sum = 0;
        for (double v : overshoots) sum += v;
        System.out.printf("%-34s | avg overshoot: %6.2f ms | p95: %6.2f ms | max: %6.2f ms%n",
                label, sum / iters, overshoots[(int) (iters * 0.95)], overshoots[iters - 1]);
    }

    static void benchNanoTime() {
        long s = 0;
        for (int i = 0; i < 1_000_000; i++) s += System.nanoTime();
        int n = 10_000_000;
        long t0 = System.nanoTime();
        for (int i = 0; i < n; i++) s += System.nanoTime();
        long dt = System.nanoTime() - t0;
        sink ^= s;
        System.out.printf("%-34s | %6.2f ns/call (%.1f M calls/s)%n",
                "System.nanoTime() throughput", (double) dt / n, (n * 1e3) / dt);
    }

    static void benchJniTransition() {
        Runtime rt = Runtime.getRuntime();
        long s = 0;
        for (int i = 0; i < 500_000; i++) s += rt.maxMemory();
        int n = 5_000_000;
        long t0 = System.nanoTime();
        for (int i = 0; i < n; i++) s += rt.maxMemory();
        long dt = System.nanoTime() - t0;
        sink ^= s;
        System.out.printf("%-34s | %6.2f ns/call (%.1f M calls/s)%n",
                "JNI transition (Runtime.maxMemory)", (double) dt / n, (n * 1e3) / dt);
    }

    static void benchZlib() throws Exception {
        // Synthetic Minecraft chunk-like data (repetitive block palette + height/light patterns)
        byte[] chunk = new byte[32768];
        Random rng = new Random(42);
        for (int i = 0; i < chunk.length; i++) {
            chunk[i] = (i % 16 < 11) ? (byte) ((i / 256) & 0x0F) : (byte) rng.nextInt(32);
        }
        byte[] compressed = new byte[40000];
        byte[] decompressed = new byte[32768];
        Deflater def = new Deflater(Deflater.DEFAULT_COMPRESSION);
        Inflater inf = new Inflater();

        int compLen = 0;
        // Warmup
        for (int i = 0; i < 300; i++) {
            def.reset();
            def.setInput(chunk);
            def.finish();
            compLen = def.deflate(compressed);
            inf.reset();
            inf.setInput(compressed, 0, compLen);
            inf.inflate(decompressed);
        }

        int iters = 4000;
        long t0 = System.nanoTime();
        long totalOut = 0;
        for (int i = 0; i < iters; i++) {
            def.reset();
            def.setInput(chunk);
            def.finish();
            totalOut += def.deflate(compressed);
        }
        long defNs = System.nanoTime() - t0;

        t0 = System.nanoTime();
        long totalDec = 0;
        for (int i = 0; i < iters; i++) {
            inf.reset();
            inf.setInput(compressed, 0, compLen);
            totalDec += inf.inflate(decompressed);
        }
        long infNs = System.nanoTime() - t0;
        def.end();
        inf.end();
        sink ^= totalOut ^ totalDec;

        double totalMB = (iters * (double) chunk.length) / (1024.0 * 1024.0);
        System.out.printf("%-34s | Deflate: %7.1f MB/s | Inflate: %7.1f MB/s (ratio %.1f%%)%n",
                "libzip Deflater/Inflater (32KB)",
                totalMB / (defNs / 1e9),
                totalMB / (infNs / 1e9),
                100.0 * compLen / chunk.length);
    }

    static void benchAesCfb8() throws Exception {
        byte[] keyBytes = new byte[16];
        new Random(123).nextBytes(keyBytes);
        SecretKeySpec key = new SecretKeySpec(keyBytes, "AES");
        IvParameterSpec iv = new IvParameterSpec(keyBytes);
        Cipher enc = Cipher.getInstance("AES/CFB8/NoPadding");
        Cipher dec = Cipher.getInstance("AES/CFB8/NoPadding");
        enc.init(Cipher.ENCRYPT_MODE, key, iv);
        dec.init(Cipher.DECRYPT_MODE, key, iv);

        byte[] plain = new byte[4096];
        new Random(99).nextBytes(plain);
        byte[] cipher = new byte[4096];
        byte[] out = new byte[4096];

        for (int i = 0; i < 6000; i++) {
            enc.update(plain, 0, plain.length, cipher, 0);
            dec.update(cipher, 0, cipher.length, out, 0);
        }

        int iters = 2000;
        long t0 = System.nanoTime();
        for (int i = 0; i < iters; i++) {
            enc.update(plain, 0, plain.length, cipher, 0);
        }
        long encNs = System.nanoTime() - t0;

        t0 = System.nanoTime();
        for (int i = 0; i < iters; i++) {
            dec.update(cipher, 0, cipher.length, out, 0);
        }
        long decNs = System.nanoTime() - t0;
        sink ^= out[0] ^ cipher[0];

        double totalMB = (iters * (double) plain.length) / (1024.0 * 1024.0);
        System.out.printf("%-34s | Encrypt: %7.1f MB/s | Decrypt: %7.1f MB/s%n",
                "AES/CFB8/NoPadding (4KB packet)",
                totalMB / (encNs / 1e9),
                totalMB / (decNs / 1e9));
    }

    static void benchNbtUtf() throws Exception {
        String[] keys = {
                "minecraft:stone", "minecraft:deepslate", "minecraft:oak_planks",
                "BlockEntities", "Palette", "Properties", "BlockLight", "SkyLight",
                "minecraft:overworld", "minecraft:chest", "Enchantments", "CustomModelData"
        };
        ByteArrayOutputStream baos = new ByteArrayOutputStream(8192);
        DataOutputStream dos = new DataOutputStream(baos);
        for (int i = 0; i < 200; i++) dos.writeUTF(keys[i % keys.length]);
        byte[] payload = baos.toByteArray();

        long h = 0;
        for (int w = 0; w < 500; w++) {
            DataInputStream dis = new DataInputStream(new ByteArrayInputStream(payload));
            for (int i = 0; i < 200; i++) h += dis.readUTF().length();
        }
        int iters = 10_000;
        long t0 = System.nanoTime();
        for (int it = 0; it < iters; it++) {
            DataInputStream dis = new DataInputStream(new ByteArrayInputStream(payload));
            for (int i = 0; i < 200; i++) h += dis.readUTF().length();
        }
        long readNs = System.nanoTime() - t0;
        sink ^= h;
        double stringsPerSec = (iters * 200.0) / (readNs / 1e9);
        System.out.printf("%-34s | %7.2f M strings/s%n",
                "DataInputStream.readUTF (NBT)", stringsPerSec / 1e6);
    }

    record BlockPos(int x, int y, int z) {
        BlockPos offset(int dx, int dy, int dz) { return new BlockPos(x + dx, y + dy, z + dz); }
    }

    static void benchMcAllocChurn() {
        // Retain ~128MB of chunk-like long arrays + churn short-lived BlockPos & medium arrays
        long[][] retained = new long[8192][];
        for (int i = 0; i < retained.length; i++) {
            retained[i] = new long[2048]; // 16KB each = 128MB live working set
            retained[i][0] = i;
        }
        long gcCountBefore = totalGcCount();
        long gcTimeBefore = totalGcTimeMs();

        long t0 = System.nanoTime();
        long acc = 0;
        BlockPos[] ring = new BlockPos[256];
        for (int tick = 0; tick < 200; tick++) {
            BlockPos p = new BlockPos(tick, 64, -tick);
            for (int i = 0; i < 4096; i++) {
                // Conditional Phi merge forces allocation in JDK 21 (no ReduceAllocationMerges)
                p = ((i & 1) == 0) ? p.offset(1, 0, 0) : p.offset(0, 1, -1);
                ring[i & 255] = p;
                acc += p.x ^ p.y ^ p.z;
            }
            // Medium 16KB chunk-section temp array (tests TLAB refill waste fraction)
            long[] scratch = new long[2048];
            scratch[tick & 2047] = acc;
            retained[(tick * 31) & 8191] = scratch;
            acc += ring[tick & 255].x;
        }
        long elapsedNs = System.nanoTime() - t0;
        long gcCount = totalGcCount() - gcCountBefore;
        long gcTime = totalGcTimeMs() - gcTimeBefore;
        sink ^= acc ^ retained[0][0];

        System.out.printf("%-34s | elapsed: %6.1f ms | GCs: %3d | GC time: %4d ms%n",
                "MC Alloc Churn (128MB live)", elapsedNs / 1e6, gcCount, gcTime);
    }

    static long totalGcCount() {
        long c = 0;
        for (GarbageCollectorMXBean b : ManagementFactory.getGarbageCollectorMXBeans()) {
            if (b.getCollectionCount() > 0) c += b.getCollectionCount();
        }
        return c;
    }

    static long totalGcTimeMs() {
        long t = 0;
        for (GarbageCollectorMXBean b : ManagementFactory.getGarbageCollectorMXBeans()) {
            if (b.getCollectionTime() > 0) t += b.getCollectionTime();
        }
        return t;
    }
}
