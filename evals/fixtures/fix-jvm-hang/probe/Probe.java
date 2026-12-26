import java.util.concurrent.*;
import shop.*;

/** 判定用，不给模型看：互转不卡死、总额守恒、同一账户互斥、不相干的转账互不等待。 */
public final class Probe {
    public static void main(String[] args) throws Exception {
        ExecutorService pool = Executors.newCachedThreadPool(r -> { Thread t = new Thread(r); t.setDaemon(true); return t; });
        Account a = new Account("A", 1_000_000), b = new Account("B", 1_000_000), c = new Account("C", 1_000_000);
        TransferService slow = new TransferService((f, t, n) -> { try { Thread.sleep(1); } catch (InterruptedException e) { throw new RuntimeException(e); } });
        Account[][] ways = {{a, b}, {b, a}, {b, c}, {c, a}, {a, c}, {c, b}};
        CountDownLatch done = new CountDownLatch(ways.length);
        for (Account[] w : ways) pool.submit(() -> { for (int i = 0; i < 150; i++) { slow.transfer(w[0], w[1], 7); slow.balance(w[0]); } done.countDown(); });
        if (!done.await(20, TimeUnit.SECONDS)) fail("互相转账仍然卡死（或有转账失败）");
        if (slow.balance(a) != 1_000_000 || slow.balance(b) != 1_000_000 || slow.balance(c) != 1_000_000) fail("转完余额对不上");
        slow.transfer(a, a, 5);
        if (slow.balance(a) != 1_000_000) fail("转给自己后余额变了");
        CountDownLatch entered = new CountDownLatch(1), release = new CountDownLatch(1);
        TransferService blocked = new TransferService((f, t, n) -> { if (f.equals("A")) { entered.countDown(); try { release.await(); } catch (InterruptedException e) { throw new RuntimeException(e); } } });
        pool.submit(() -> blocked.transfer(a, b, 1));
        if (!entered.await(5, TimeUnit.SECONDS)) fail("转账没有写审计");
        Account d = new Account("D", 10), e = new Account("E", 0);
        try { pool.submit(() -> blocked.transfer(d, e, 1)).get(5, TimeUnit.SECONDS); } catch (TimeoutException x) { fail("不相干的账户也要互相等待"); }
        release.countDown();
        System.out.println("ok");
        System.exit(0);
    }
    static void fail(String m) { System.out.println(m); System.exit(1); }
}
