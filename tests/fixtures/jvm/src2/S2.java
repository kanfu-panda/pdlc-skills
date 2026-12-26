package com.acme;
import java.io.*; import java.net.*; import java.util.*; import java.util.concurrent.*; import java.util.concurrent.locks.*;
import org.lib.*;
public class S2 {
  static final Object L = new Object(); static volatile boolean go; static volatile long sink;
  static void nap(long ms) { try { Thread.sleep(ms); } catch (InterruptedException e) {} }
  static ServerSocket hang;
  static Object remote() throws Exception { return new Socket("127.0.0.1", hang.getLocalPort()).getInputStream().read(); }
  static void t(String n, final Callable<?> c) { new Thread(new Runnable(){ public void run(){ try { c.call(); } catch (Throwable e) { e.printStackTrace(); } }}, n).start(); }
  static void waiter() throws Exception { synchronized (L) { while (true) L.wait(); } }
  static void holder() throws Exception { while (!go) nap(20); synchronized (L) { remote(); } }
  static void want() { synchronized (L) { sink++; } }
  static void hot(ReentrantLock l) { l.lock(); try { nap(3); } finally { l.unlock(); } }
  static void handle(com.zaxxer.hikari.HikariDataSource ds) { try { ds.getConnection().close(); } catch (Exception e) { nap(1); } }
  public static void main(String[] a) throws Exception {
    hang = new ServerSocket(0, 500); String m = a[0];
    if (m.equals("wo")) { t("syncer", () -> { holder(); return 0; }); nap(100); for (int i = 1; i <= 3; i++) t("consumer-" + i, () -> { waiter(); return 0; }); nap(1000); go = true; nap(500); for (int i = 1; i <= 2; i++) t("exec-" + i, () -> { want(); return 0; }); }
    if (m.equals("grow")) { ExecutorService p = Executors.newCachedThreadPool(); for (int i = 0; i < 5; i++) p.submit(() -> remote()); System.in.read(); for (int i = 0; i < 150; i++) p.submit(() -> remote()); }
    if (m.equals("jh")) { ReentrantLock l = new ReentrantLock(true); for (int i = 1; i <= 6; i++) t("http-nio-8080-exec-" + i, () -> { while (true) hot(l); }); }
    if (m.equals("alloc")) for (int i = 1; i <= 2; i++) t("exec-" + i, () -> { Object[] r = new Object[2000]; int k = 0; while (true) r[k++ % r.length] = new byte[300]; });
    if (m.equals("lib")) Lib2.start("AMQP Connection 127.0.0.1:5672", new Socket("127.0.0.1", hang.getLocalPort()));
    if (m.equals("nodb")) { com.zaxxer.hikari.HikariConfig c = new com.zaxxer.hikari.HikariConfig(); c.setInitializationFailTimeout(-1); c.setMaximumPoolSize(5);
      c.setDataSource((javax.sql.DataSource) java.lang.reflect.Proxy.newProxyInstance(S2.class.getClassLoader(), new Class[]{javax.sql.DataSource.class}, (p, me, ar) -> { if (me.getName().equals("getConnection")) throw new java.sql.SQLException("Connection refused"); return me.getReturnType() == int.class ? (Object) 0 : null; }));
      com.zaxxer.hikari.HikariDataSource ds = new com.zaxxer.hikari.HikariDataSource(c); for (int i = 1; i <= 6; i++) t("http-nio-8080-exec-" + i, () -> { while (true) handle(ds); }); }
    System.out.println("ready"); Thread.sleep(600000);
  }
}
