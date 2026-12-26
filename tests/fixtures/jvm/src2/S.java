package com.acme;
import java.io.*; import java.net.*; import java.util.*; import java.util.concurrent.*; import java.util.concurrent.locks.*;
import org.lib.Lib;
public class S {
  static ServerSocket hang; static List<Socket> keep = new CopyOnWriteArrayList<Socket>();
  static Socket conn() throws IOException { return new Socket("127.0.0.1", hang.getLocalPort()); }
  static void t(String n, final Callable<?> c) { Thread t = new Thread(new Runnable(){ public void run(){ try { c.call(); } catch (Throwable e) { e.printStackTrace(); } }}, n); t.start(); }
  static Object remote() throws Exception { return conn().getInputStream().read(); }
  static final Object L1 = new Object(), L2 = new Object();
  static class CA { static { nap(500); CB.x(); } static void x(){} }
  static class CB { static { nap(500); CA.x(); } static void x(){} }
  static void nap(long ms) { try { Thread.sleep(ms); } catch (InterruptedException e) {} }
  static Object fast; static volatile long sink;
  static void echo(int delay) throws Exception { final ServerSocket ss = new ServerSocket(0, 200); port = ss.getLocalPort(); final int d = delay;
    t("backend", () -> { while (true) { Socket s = ss.accept(); t("backend-conn", () -> { InputStream in = s.getInputStream(); while (in.read() >= 0) { nap(d); s.getOutputStream().write(1); } return 0; }); } }); }
  static int port;
  static void serve(Socket s) throws Exception { s.getOutputStream().write(1); query(s); }
  static int query(Socket s) throws Exception { return s.getInputStream().read(); }
  static void hotLock(ReentrantLock l) { l.lock(); try { long e = System.nanoTime() + 2000000; while (System.nanoTime() < e) sink++; } finally { l.unlock(); } }
  static void lockA() throws Exception { synchronized (L1) { nap(300); synchronized (L2) { sink++; } } }
  static void lockB() throws Exception { synchronized (L2) { nap(300); synchronized (L1) { sink++; } } }
  static void consumeWait() throws Exception { synchronized (L1) { while (sink >= 0) L1.wait(200); } }
  static void holder() throws Exception { synchronized (L1) { remote(); } }
  static void want() { synchronized (L1) { sink++; } }
  public static void main(String[] a) throws Exception {
    hang = new ServerSocket(0, 500); 
    String m = a[0];
    Thread ac = new Thread(() -> { try { while (true) keep.add(hang.accept()); } catch (IOException e) {} }, "hang-accept"); ac.setDaemon(true); ac.start();
    if (m.equals("mainhang")) { remote(); }
    if (m.equals("timerhang")) new Timer("job-timer").schedule(new TimerTask(){ public void run(){ try { remote(); } catch (Exception e) {} }}, 10);
    if (m.equals("clinit")) { t("http-nio-8080-exec-1", () -> { CA.x(); return 0; }); t("http-nio-8080-exec-2", () -> { CB.x(); return 0; }); }
    if (m.equals("fifo")) for (int i = 1; i <= 4; i++) t("http-nio-8080-exec-" + i, () -> new FileInputStream("/tmp/fifo").read());
    if (m.equals("take")) for (int i = 1; i <= 4; i++) t("http-nio-8080-exec-" + i, () -> new LinkedBlockingQueue<Object>().take());
    if (m.equals("objwait")) for (int i = 1; i <= 4; i++) t("http-nio-8080-exec-" + i, () -> { Object o = new Object(); synchronized (o) { o.wait(); } return 0; });
    if (m.equals("sleep")) for (int i = 1; i <= 4; i++) t("http-nio-8080-exec-" + i, () -> { nap(600000); return 0; });
    if (m.equals("amqp")) t("AMQP Connection 127.0.0.1:5672", () -> { Lib.readLoop(conn()); return 0; });
    if (m.equals("quartz")) for (int i = 1; i <= 10; i++) new Lib.Worker("DefaultQuartzScheduler_Worker-" + i).start();
    if (m.equals("udp")) t("statsd-1", () -> { DatagramSocket d = new DatagramSocket(0); d.receive(new DatagramPacket(new byte[99], 99)); return 0; });
    if (m.equals("semsignal")) t("dispatcher", () -> { new Semaphore(0).acquire(); return 0; });
    if (m.equals("samename")) { t("worker", () -> { lockA(); return 0; }); t("worker", () -> { lockB(); return 0; }); }
    if (m.equals("waitowner")) { for (int i = 1; i <= 3; i++) t("consumer-" + i, () -> { consumeWait(); return 0; }); nap(12000); t("syncer", () -> { holder(); return 0; }); nap(500); for (int i = 1; i <= 2; i++) t("exec-" + i, () -> { want(); return 0; }); }
    if (m.equals("grow")) { ExecutorService p = Executors.newCachedThreadPool(); for (int i = 0; i < 5; i++) p.submit(() -> { remote(); return 0; }); nap(8000); for (int i = 0; i < 150; i++) p.submit(() -> { remote(); return 0; }); }
    if (m.equals("busy")) { echo(100); for (int i = 1; i <= 20; i++) t("http-nio-8080-exec-" + i, () -> { Socket s = new Socket("127.0.0.1", port); while (true) { serve(s); sink++; } }); }
    if (m.equals("huc")) { }
    if (m.equals("juchot")) { ReentrantLock l = new ReentrantLock(true); for (int i = 1; i <= 6; i++) t("http-nio-8080-exec-" + i, () -> { while (true) hotLock(l); }); }
    if (m.equals("alloc")) for (int i = 1; i <= 2; i++) t("exec-" + i, () -> { Object[] r = new Object[200000]; int k = 0; while (true) { r[k++ % r.length] = new byte[600]; } });
    if (m.equals("nodigit")) t("order-sync", () -> remote());
    if (m.equals("nodigitlib")) t("mail-poller", () -> { Lib.readLoop(conn()); return 0; });
    if (m.equals("vt")) { java.lang.reflect.Method mm = Thread.class.getMethod("startVirtualThread", Runnable.class); for (int i = 0; i < 200; i++) mm.invoke(null, (Runnable) () -> { try { remote(); } catch (Exception e) {} }); }
    if (m.equals("big")) { Object[] r = new Object[14000000]; for (int i = 0; i < r.length; i++) r[i] = new long[2]; fast = r; Thread p = new Thread(() -> { long last = System.nanoTime(); while (true) { nap(5); long n = System.nanoTime(); if (n - last > 150000000L) System.out.println("PAUSE " + (n - last) / 1000000 + "ms"); last = n; } }); p.start(); }
    if (m.equals("sb")) { StringBuilder sb = new StringBuilder(); char[] c = new char[1 << 26]; while (true) sb.append(c); }
    if (m.equals("baos")) { ByteArrayOutputStream o = new ByteArrayOutputStream(); byte[] c = new byte[1 << 28]; while (true) o.write(c, 0, c.length); }
    System.out.println("ready"); Thread.sleep(600000);
  }
}
