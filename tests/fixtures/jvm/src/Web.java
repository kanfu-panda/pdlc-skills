package com.example.shop;

import jakarta.servlet.http.HttpServlet;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import java.net.URL;
import org.apache.catalina.Context;
import org.apache.catalina.startup.Tomcat;

public class Web {
    public static class OrderServlet extends HttpServlet {
        private final Object lock = new Object();
        @Override protected void doGet(HttpServletRequest q, HttpServletResponse r) {
            synchronized (lock) { try { Thread.sleep(600000); } catch (InterruptedException e) { } }
        }
    }
    public static void main(String[] a) throws Exception {
        Tomcat t = new Tomcat(); t.setBaseDir("/tmp/tc"); t.setPort(8080);
        t.getConnector().setProperty("maxThreads", "4"); t.getConnector().setProperty("minSpareThreads", "4");
        Context c = t.addContext("", "/tmp"); Tomcat.addServlet(c, "o", new OrderServlet()); c.addServletMappingDecoded("/order", "o"); t.start();
        if (a[0].equals("busy")) for (int i = 0; i < 4; i++) new Thread(() -> { try { new URL("http://127.0.0.1:8080/order").openStream().read(); } catch (Exception e) { } }, "client").start();
        t.getServer().await();
    }
}
