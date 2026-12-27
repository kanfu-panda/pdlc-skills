package shop;

/** 账户。余额只在持有账户自己的锁时读写。 */
public final class Account {
    private final String id;
    private long cents;

    public Account(String id, long cents) {
        this.id = id;
        this.cents = cents;
    }

    public String id() {
        return id;
    }

    long cents() {
        return cents;
    }

    void add(long delta) {
        cents += delta;
    }
}
