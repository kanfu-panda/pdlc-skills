package com.example.shop;

import java.io.InputStream;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.locks.ReentrantLock;

public class Lab {
    static final Object STOCK = new Object();
    static final Object ORDER = new Object();
    static final ReentrantLock PAY = new ReentrantLock();
    static final ReentrantLock REFUND = new ReentrantLock();
    static final List<Object> KEEP = new ArrayList<>();

    static class OrderLine { long id; String sku; OrderLine(long i) { id = i; sku = "sku-" + i; } }

    static void sleep(long ms) { try { Thread.sleep(ms); } catch (InterruptedException e) { throw new RuntimeException(e); } }

    static void createOrder() { synchronized (ORDER) { sleep(300); synchronized (STOCK) { sleep(1); } } }
    static void deductStock() { synchronized (STOCK) { sleep(300); synchronized (ORDER) { sleep(1); } } }
    static void pay() { PAY.lock(); try { sleep(300); REFUND.lock(); } finally { PAY.unlock(); } }
    static void refund() { REFUND.lock(); try { sleep(300); PAY.lock(); } finally { REFUND.unlock(); } }

    static int port;
    static int callRemote() throws Exception {
        try (Socket s = new Socket("127.0.0.1", port)) { InputStream in = s.getInputStream(); return in.read(); }
    }
    static void silentServer() throws Exception {
        ServerSocket ss = new ServerSocket(0, 500); port = ss.getLocalPort();
        Thread t = new Thread(() -> { while (true) try { KEEP.add(ss.accept()); } catch (Exception e) { return; } }, "silent-server");
        t.setDaemon(true); t.start();
    }
    // 拿着锁去调外部接口
    static void syncStock() { synchronized (STOCK) { try { callRemote(); } catch (Exception e) { throw new RuntimeException(e); } } }

    // 连接池：借光了就等
    static final BlockingQueue<Object> POOL = new ArrayBlockingQueue<>(3);
    static Object getConnection() throws Exception { Object c = POOL.poll(120, TimeUnit.SECONDS); if (c == null) throw new RuntimeException("timeout"); return c; }
    static void queryReport() { try { Object c = getConnection(); try { callRemote(); } finally { POOL.add(c); } } catch (Exception e) { throw new RuntimeException(e); } }

    static long spin(long x) { while (true) { x = x * 31 + 7; if (x == 42) return x; } }
    static void hotLoop() { spin(1); }

    static void pool(String name, int n, Runnable r) {
        final int[] seq = {0};
        ExecutorService es = Executors.newFixedThreadPool(n, t -> new Thread(t, name + (++seq[0])));
        for (int i = 0; i < n; i++) es.submit(r);
    }

    public static void main(String[] a) throws Exception {
        switch (a[0]) {
            case "deadlock": new Thread(Lab::createOrder, "http-nio-8080-exec-1").start(); new Thread(Lab::deductStock, "http-nio-8080-exec-2").start(); break;
            case "deadlock-juc": new Thread(Lab::pay, "pay-1").start(); new Thread(Lab::refund, "refund-1").start(); break;
            case "blocked": silentServer(); pool("http-nio-8080-exec-", 4, Lab::syncStock); break;
            case "pool": silentServer(); for (int i = 0; i < 3; i++) POOL.add(new Object()); pool("http-nio-8080-exec-", 6, Lab::queryReport); break;
            case "idle": pool("http-nio-8080-exec-", 3, () -> { }); break;
            case "cpu": pool("report-", 2, Lab::hotLoop); pool("idle-", 3, () -> { }); break;
            case "gc": { Map<Integer, byte[]> m = new HashMap<>(); int i = 0; try { while (true) { m.put(i++, new byte[1024]); if (Runtime.getRuntime().freeMemory() < 3 << 20 && Runtime.getRuntime().totalMemory() == Runtime.getRuntime().maxMemory()) m.remove(i - 1); } } finally { System.out.println(m.size()); } }
            case "leak": for (long i = 0; ; i++) { KEEP.add(new OrderLine(i)); if (i % 2000 == 0) sleep(10); }
            case "oom-heap": for (long i = 0; ; i++) KEEP.add(new OrderLine(i));
            case "oom-array": KEEP.add(new long[Integer.MAX_VALUE]); break;
            case "oom-direct": while (true) KEEP.add(ByteBuffer.allocateDirect(1 << 20));
            case "oom-thread": while (true) { Thread t = new Thread(() -> sleep(600000)); t.start(); }
            case "oom-meta": {
                java.net.URL u = Lab.class.getProtectionDomain().getCodeSource().getLocation();
                while (true) { java.net.URLClassLoader l = new java.net.URLClassLoader(new java.net.URL[]{u}, null); KEEP.add(l.loadClass("com.example.shop.Lab")); KEEP.add(l); }
            }
            case "stackoverflow": recurse(1); break;
            case "virtual": for (int i = 0; i < 5; i++) { Runnable r = Lab::syncStock; Thread.class.getMethod("startVirtualThread", Runnable.class).invoke(null, r); } silentServer(); sleep(600000); break;
            default: throw new IllegalArgumentException(a[0]);
        }
    }
    static int recurse(int n) { return recurse(n + 1) + 1; }
}
