package com.acme;
import java.io.*; import java.net.*; import java.util.*; import java.util.concurrent.*; import java.util.concurrent.locks.*; import java.util.stream.*;
import org.lib.*;
public class S4 {
  static ServerSocket hang; static volatile boolean flag; static volatile long sink; static volatile double dsink;
  static final Object A = new Object(), B = new Object();
  static void nap(long ms) { try { Thread.sleep(ms); } catch (InterruptedException e) {} }
  static Object remote() throws Exception { return new Socket("127.0.0.1", hang.getLocalPort()).getInputStream().read(); }
  static Object waitFlag() { while (!flag) nap(100); return 1; }
  static Object await() throws Exception { ReentrantLock l = new ReentrantLock(); Condition c = l.newCondition(); l.lock(); try { while (!flag) c.await(); } finally { l.unlock(); } return 1; }
  static Object lockout() throws Exception { synchronized (A) { synchronized (B) { while (!flag) A.wait(1); } } return 1; }
  static Object lockout2() throws Exception { synchronized (A) { return inner(); } }
  static Object inner() throws Exception { synchronized (B) { while (!flag) A.wait(1); return 1; } }
  static Object needB() { synchronized (B) { sink++; } return 1; }
  static Object compute() { synchronized (A) { while (!flag) dsink += Math.sin(sink++); } return 1; }
  static Object needA() { synchronized (A) { sink++; } return 1; }
  static class Slow { static { try { remote(); } catch (Exception e) {} } static Object x() { return 1; } }
  static Object fetch() { List<Object> l = new ArrayList<Object>(); while (true) { if (l.isEmpty()) nap(1000); } }
  static Object consume(BlockingQueue<Object> q) throws Exception { while (true) { Object o = q.poll(1, TimeUnit.SECONDS); if (o != null) sink++; } }
  static Object take(BlockingQueue<Object> q) throws Exception { while (true) { q.take(); } }
  static Object join() { return CompletableFuture.supplyAsync(() -> { try { return remote(); } catch (Exception e) { return 0; } }).join(); }
  static Object jhttp() throws Exception { Class<?> hc = Class.forName("java.net.http.HttpClient"), hr = Class.forName("java.net.http.HttpRequest"), bh = Class.forName("java.net.http.HttpResponse$BodyHandler");
    Object c = hc.getMethod("newHttpClient").invoke(null); Object b = hr.getMethod("newBuilder", URI.class).invoke(null, new URI("http://127.0.0.1:" + hang.getLocalPort() + "/")); Object r = Class.forName("java.net.http.HttpRequest$Builder").getMethod("build").invoke(b);
    return hc.getMethod("send", hr, bh).invoke(c, r, Class.forName("java.net.http.HttpResponse$BodyHandlers").getMethod("ofString").invoke(null)); }
  static void n(ExecutorService e, int n, Callable<?> c) { for (int i = 0; i < n; i++) e.submit(c); }
  public static void main(String[] a) throws Exception {
    hang = new ServerSocket(0, 500); String m = a[0]; ExecutorService h = Pool.pool("http-nio-8080-exec-", 10);
    BlockingQueue<Object> q = new LinkedBlockingQueue<Object>();
    switch (m) {
      case "pollreq": n(h, 4, () -> waitFlag()); break;
      case "httpname": n(Pool.pool("http-log-sender-", 1), 1, () -> take(q)); break;
      case "schedcond": Executors.newScheduledThreadPool(1, Pool.f("scheduling-")).scheduleWithFixedDelay(() -> { try { await(); } catch (Exception e) {} }, 0, 1, TimeUnit.SECONDS); break;
      case "schedq": Executors.newScheduledThreadPool(1, Pool.f("scheduling-")).scheduleWithFixedDelay(() -> { try { take(q); } catch (Exception e) {} }, 0, 1, TimeUnit.SECONDS); break;
      case "schednet": Executors.newScheduledThreadPool(1, Pool.f("scheduling-")).scheduleWithFixedDelay(() -> { try { remote(); } catch (Exception e) {} }, 0, 1, TimeUnit.SECONDS); break;
      case "asynctake": n(Pool.pool("task-", 8), 8, () -> take(new SynchronousQueue<Object>())); break;
      case "libpool": Pool.libTasks(Pool.pool("biz-executor-", 4), hang.getLocalPort(), 4); break;
      case "longpoll": n(h, 4, () -> LongPollingController.handle()); break;
      case "requdp": n(h, 4, () -> { DatagramSocket d = new DatagramSocket(0); d.receive(new DatagramPacket(new byte[9], 9)); return 1; }); break;
      case "reqsel": n(h, 4, () -> java.nio.channels.Selector.open().select()); break;
      case "evsleep": n(Pool.pool("reactor-http-epoll-", 4), 4, () -> { Thread.sleep(600000); return 1; }); break;
      case "evtake": n(Pool.pool("reactor-http-epoll-", 4), 4, () -> take(q)); break;
      case "lockout": case "lockout2": n(h, 1, () -> m.equals("lockout") ? lockout() : lockout2()); nap(3000); n(h, 4, () -> needB()); break;
      case "cpuhold": n(h, 1, () -> compute()); nap(500); n(h, 3, () -> needA()); break;
      case "rwread": { ReentrantReadWriteLock l = new ReentrantReadWriteLock(); n(h, 1, () -> { l.readLock().lock(); return remote(); }); nap(300); n(h, 1, () -> { l.writeLock().lock(); return 1; }); nap(300); n(h, 3, () -> { l.readLock().lock(); return 1; }); break; }
      case "rwwrite": { ReentrantReadWriteLock l = new ReentrantReadWriteLock(); n(h, 1, () -> { l.writeLock().lock(); return remote(); }); nap(300); n(h, 3, () -> { l.readLock().lock(); return 1; }); break; }
      case "stamped": { StampedLock l = new StampedLock(); n(h, 1, () -> { l.writeLock(); return remote(); }); nap(300); n(h, 4, () -> l.readLock()); break; }
      case "cond": n(h, 4, () -> await()); break;
      case "cfpool": n(h, 6, () -> join()); break;
      case "jhttp": n(h, 4, () -> jhttp()); break;
      case "nest": { ExecutorService p = Pool.pool("report-", 2); n(p, 2, () -> p.submit(() -> 1).get()); break; }
      case "clslow": n(h, 4, () -> Slow.x()); break;
      case "pstream": n(h, 1, () -> { IntStream.range(0, 8).parallel().forEach(i -> { try { remote(); } catch (Exception e) {} }); return 1; }); break;
      case "okpoll": for (int i = 1; i <= 4; i++) { new Thread(() -> fetch(), "order-poller-" + i).start(); } break;
      case "okcons": n(Pool.pool("order-consumer-", 4), 4, () -> consume(q)); n(Pool.pool("audit-", 2), 2, () -> take(q)); break;
      case "okcond": n(Pool.pool("batch-worker-", 3), 3, () -> await()); break;
      case "young": while (true) { byte[] b = new byte[20000]; sink += b.length; nap(5); }
      case "leak5": { List<Object> l = new ArrayList<Object>(); for (int i = 0; i < 3000; i++) l.add(new byte[100000]); while (true) { l.add(new Row()); if (l.size() % 1000 == 0) nap(20); } }
    }
    Thread.sleep(600000);
  }
  static class Row { long a, b, c, d; }
}
