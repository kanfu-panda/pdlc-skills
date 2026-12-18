-- ==============================================
-- 迁移脚本: V20260101_090000__create_orders.sql
-- 描述: 创建订单表
-- ==============================================

CREATE TABLE orders (
    id BIGINT NOT NULL AUTO_INCREMENT COMMENT '主键',
    user_id BIGINT NOT NULL COMMENT '用户',
    status VARCHAR(16) NOT NULL COMMENT '状态',
    amount DECIMAL(12, 2) NOT NULL COMMENT '金额',
    created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
    PRIMARY KEY (id),
    KEY idx_orders_user_created (user_id, created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='订单';
