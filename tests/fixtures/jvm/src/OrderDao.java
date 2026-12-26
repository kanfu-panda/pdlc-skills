package com.example.shop;

import com.zaxxer.hikari.HikariConfig;
import com.zaxxer.hikari.HikariDataSource;
import java.net.ServerSocket;
import java.sql.Connection;
import java.sql.Statement;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import org.apache.http.client.methods.HttpGet;
import org.apache.http.impl.client.CloseableHttpClient;
import org.apache.http.impl.client.HttpClients;

public class OrderDao {
    static HikariDataSource ds;
    static CloseableHttpClient http = HttpClients.custom().setMaxConnPerRoute(2).setMaxConnTotal(2).build();
    static int port;

    public static int slow() throws Exception { Thread.sleep(600000); return 1; }

    void slowReport() throws Exception {
        try (Connection c = ds.getConnection(); Statement s = c.createStatement()) {
            s.executeQuery("select slow()");
        }
    }
    // 借了连接不还，去等外部接口
    void payAndSave() throws Exception {
        try (Connection c = ds.getConnection()) { callPayment(); }
    }
    static void callPayment() throws Exception { http.execute(new HttpGet("http://127.0.0.1:" + port + "/pay")).close(); }

    // 线程池里的任务等同一个线程池里的另一个任务
    static ExecutorService biz = Executors.newFixedThreadPool(2);
    static void nested() throws Exception {
        CompletableFuture<Integer> f = CompletableFuture.supplyAsync(() -> 1, biz); Thread.sleep(300); f.get();
    }

    interface Job { void run() throws Exception; }
    static void go(String n, Job j) { new Thread(() -> { try { j.run(); } catch (Exception e) { e.printStackTrace(); } }, n).start(); }

    public static void main(String[] a) throws Exception {
        ServerSocket ss = new ServerSocket(0, 100); port = ss.getLocalPort();
        OrderDao dao = new OrderDao();
        if (a[0].equals("nested")) { for (int i = 0; i < 2; i++) biz.submit(() -> { nested(); return 1; }); return; }
        if (a[0].equals("httppool")) { for (int i = 1; i <= 5; i++) go("http-nio-8080-exec-" + i, OrderDao::callPayment); return; }
        HikariConfig c = new HikariConfig(); c.setJdbcUrl("jdbc:h2:mem:t"); c.setMaximumPoolSize(2); c.setConnectionTimeout(120000);
        ds = new HikariDataSource(c);
        try (Connection x = ds.getConnection()) { x.createStatement().execute("create alias slow for 'com.example.shop.OrderDao.slow'"); }
        go("http-nio-8080-exec-1", dao::slowReport); Thread.sleep(200); go("http-nio-8080-exec-2", dao::payAndSave); Thread.sleep(200);
        for (int i = 3; i <= 6; i++) go("http-nio-8080-exec-" + i, dao::slowReport);
    }
}
