package shop;

/** 不依赖测试框架：main 里逐条跑，断言失败就抛异常、进程退出非 0。 */
public final class TransferServiceTest {
    public static void main(String[] args) {
        movesMoney();
        rejectsOverdraft();
    }

    static void movesMoney() {
        Account a = new Account("A", 1000);
        Account b = new Account("B", 0);
        TransferService service = new TransferService((from, to, cents) -> { });
        service.transfer(a, b, 300);
        check(service.balance(a) == 700 && service.balance(b) == 300, "转账后余额不对");
    }

    static void rejectsOverdraft() {
        Account a = new Account("A", 100);
        Account b = new Account("B", 0);
        TransferService service = new TransferService((from, to, cents) -> { });
        try {
            service.transfer(a, b, 300);
        } catch (IllegalStateException expected) {
            check(service.balance(a) == 100 && service.balance(b) == 0, "失败的转账改了余额");
            return;
        }
        throw new AssertionError("余额不足应当失败");
    }

    static void check(boolean ok, String message) {
        if (!ok) {
            throw new AssertionError(message);
        }
    }
}
