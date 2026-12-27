package shop;

/** 转账与查余额。 */
public final class TransferService {
    private final AuditLog audit;

    public TransferService(AuditLog audit) {
        this.audit = audit;
    }

    public void transfer(Account from, Account to, long cents) {
        synchronized (from) {
            if (from.cents() < cents) {
                throw new IllegalStateException("余额不足");
            }
            audit.record(from.id(), to.id(), cents);
            synchronized (to) {
                from.add(-cents);
                to.add(cents);
            }
        }
    }

    public long balance(Account account) {
        synchronized (account) {
            return account.cents();
        }
    }
}
