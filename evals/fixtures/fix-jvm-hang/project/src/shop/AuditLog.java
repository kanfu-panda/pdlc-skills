package shop;

/** 审计日志：落盘，通常要几毫秒。 */
public interface AuditLog {
    void record(String from, String to, long cents);
}
