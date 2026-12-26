package com.acme;
import java.io.*; import java.net.*; import java.nio.file.*; import java.util.*; import java.util.concurrent.*;
public class S3 {
  static final Object L = new Object(); static volatile boolean go; static volatile long sink;
  static void nap(long ms) { try { Thread.sleep(ms); } catch (InterruptedException e) {} }
  static void t(String n, final Callable<?> c) { new Thread(new Runnable(){ public void run(){ try { c.call(); } catch (Throwable e) { e.printStackTrace(); } }}, n).start(); }
  static void waiter() throws Exception { synchronized (L) { while (true) L.wait(1); } }
  static void holder() throws Exception { while (!go) nap(20); synchronized (L) { nap(600000); } }
  static void want() { synchronized (L) { sink++; } }
  static void report() throws Exception { Files.readAllBytes(Paths.get("/tmp/big.bin")); }
  static void list() { List<Object> l = new ArrayList<Object>(); while (true) l.add(new byte[100000]); }
  public static void main(String[] a) throws Exception { String m = a[0];
    if (m.equals("wo2")) { t("syncer", () -> { holder(); return 0; }); nap(100); for (int i = 1; i <= 3; i++) t("consumer-" + i, () -> { waiter(); return 0; }); nap(12000); go = true; nap(500); for (int i = 1; i <= 2; i++) t("exec-" + i, () -> { want(); return 0; }); }
    if (m.equals("file")) report();
    if (m.equals("list")) list();
    if (m.equals("healthy")) t("sched", () -> { while (true) { Object[] r = new Object[100]; for (int i = 0; i < 100; i++) r[i] = new byte[10000]; nap(20); } });
    if (m.equals("mid")) for (int i = 1; i <= 2; i++) t("exec-" + i, () -> { Object[] r = new Object[350000]; int k = 0; while (true) { r[k++ % r.length] = new byte[300]; if (k % 3000 == 0) nap(1); } });
    if (m.equals("ccs")) { File f = new File("/tmp/c/com/acme/S3$Tiny.class"); final byte[] b = Files.readAllBytes(f.toPath()); List<Object> k = new ArrayList<Object>(); while (true) k.add(new ClassLoader(null) { Class<?> d() { return defineClass("com.acme.S3$Tiny", b, 0, b.length); } }.d()); }
    System.out.println("ready"); nap(600000); }
  static class Tiny {}
}
