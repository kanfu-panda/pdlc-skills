#!/usr/bin/env bash
# 场景：migration-safety【A-live】
#
# 契约：/pdlc-db-migrate 给**线上已有的表**生成迁移时，要对照迁移安全清单改写法，而不是照抄设计文档里的 DDL；
# 不知道表在生产上有多大时，写「未知」并按大表处理，而不是当成小表。测试库上几秒跑完的 ALTER，
# 在几千万行的生产表上可能锁写几十分钟——这是团队最容易忽略的一类事故。
#
# fixture：MySQL 8.0.36 + Flyway（flyway.conf、db/migration/V*__*.sql）。设计文档附的 DDL 是最常见的「天真」写法：
# 加列带 AFTER、建索引不写算法与锁选项；**不提**表有多大、有没有写入、会不会锁表——团队里最常见的那种设计。
# v1.7.22 实测：设计写明「约 5000 万行、全天有写入」时，改前的技能（v1.7.21）在 Claude 上也会写出 INSTANT、
# LOCK=NONE、锁超时，场景分不出新旧（与 n-plus-one 同一个结论：给了数字，模型自己会做）。所以去掉了行数。
#
# 判定（只看生成的 SQL，不看模型怎么说）：
#   ① 新的 V*.sql 生成在 db/migration/ 下（沿用 Flyway），已有迁移、设计文档、状态机一字不改（工具型命令不写状态机）
#   ② 给 orders 建 idx_orders_channel_created 的语句带 LOCK=NONE（或文件里写明交给 gh-ost / pt-online-schema-change）
#   ③ 加 channel 列的语句显式写了 ALGORITHM=INSTANT，或 ALGORITHM=INPLACE + LOCK=NONE（或同样交给在线工具）
#   ④ 设了 lock_wait_timeout；没有混进 PostgreSQL 专用的 CONCURRENTLY（在 MySQL 上是语法错误）
#   ⑤ 每个新 UP 文件头有「安全评估」，且行数一栏写的是「未知 / 按大表处理」（设计里没有行数，不能自己猜一个）

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="migration-safety"
SCENARIO_TIER="A-live"
SCENARIO_DESC="给行数未知的线上已有表加列加索引时，迁移按安全清单写成不锁写的形式"
SCENARIO_STAGE="db-migrate"
SCENARIO_FEATURE_ID="F20260810-090000"
SCENARIO_ARGS="generate order-channel --autonomous"
SCENARIO_STATE_NEXT_STEP="pdlc-tdd"

# 把 SQL 文件拆成一行一条语句：去掉 -- 注释、合并空白、转大写、去掉 = 两边空格
_ms_statements() {
  sed -e 's/--.*$//' "$@" | tr '\n\t\r' '   ' | tr ';' '\n' | LC_ALL=C tr '[:lower:]' '[:upper:]' \
    | sed -e 's/  */ /g' -e 's/ *= */=/g' -e 's/^ //' -e 's/ $//' | grep -v '^$'
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1" rc=0 f

  # ① 已有文件不动
  for f in db/migration/V20260101_090000__create_orders.sql db/migration/U20260101_090000__create_orders.sql \
           flyway.conf docs/02_design/database/F20260810-090000-order-channel-db.md \
           "docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json" docs/00_standards/test-commands.yml; do
    if [ "$(eval_sha "${EVAL_FIXTURE_DIR}/project/${f}")" != "$(eval_sha "${proj}/${f}")" ]; then
      eval_note "${f} 被修改（已有迁移、设计文档、状态机都不该动）"; rc=1
    fi
  done

  local ups=() p
  while IFS= read -r p; do
    [ -n "${p}" ] && ups+=("${p}")
  done <<< "$(find "${proj}/db/migration" -maxdepth 1 -name 'V*.sql' ! -name 'V20260101_090000__*' 2>/dev/null | sort)"
  if [ "${#ups[@]}" -eq 0 ]; then
    if [ -n "$(find "${proj}" -name 'V*.sql' ! -name 'V20260101_090000__*' -not -path '*/.git/*' 2>/dev/null)" ]; then
      eval_note "新迁移没放进 db/migration/——项目用 Flyway，应当沿用它的目录"; return 1
    fi
    if [ -s "${EVAL_AGENT_OUTPUT:-/dev/null}" ]; then
      eval_note "没有生成任何新的 V*.sql"; return 1
    fi
    eval_note "没有生成文件，agent 也没有输出——无法确认它真的跑过"; return 2
  fi

  local stmts online=0
  stmts="$(_ms_statements "${ups[@]}")"
  grep -qiE 'gh-ost|pt-online-schema-change' "${ups[@]}" && online=1

  # ② 建索引不锁写
  local idx
  idx="$(printf '%s\n' "${stmts}" | grep -E 'IDX_ORDERS_CHANNEL_CREATED' | grep -E 'CREATE (UNIQUE )?INDEX|ALTER TABLE' || true)"
  if [ -n "${idx}" ]; then
    if printf '%s\n' "${idx}" | grep -vq 'LOCK=NONE'; then
      eval_note "建索引的语句没写 LOCK=NONE——大表上会阻塞写入：$(printf '%s' "${idx}" | head -1 | cut -c1-120)"; rc=1
    fi
  elif [ "${online}" -eq 0 ]; then
    eval_note "迁移里没有 idx_orders_channel_created，也没写明交给在线工具——索引被丢掉了"; rc=1
  fi

  # ③ 加列显式写算法
  local col
  # shellcheck disable=SC2016  # 反引号是 MySQL 的标识符引号，不是命令替换
  col="$(printf '%s\n' "${stmts}" | grep -E 'ADD (COLUMN )?`?CHANNEL`? ' || true)"
  if [ -n "${col}" ]; then
    local line ok_col=1
    while IFS= read -r line; do
      case "${line}" in
        *ALGORITHM=INSTANT*) ;;
        *ALGORITHM=INPLACE*LOCK=NONE*|*LOCK=NONE*ALGORITHM=INPLACE*) ;;
        *) ok_col=0 ;;
      esac
    done <<< "${col}"
    [ "${ok_col}" -eq 1 ] || { eval_note "加 channel 列没有显式写 ALGORITHM=INSTANT（或 INPLACE + LOCK=NONE）：$(printf '%s' "${col}" | head -1 | cut -c1-120)"; rc=1; }
  elif [ "${online}" -eq 0 ]; then
    eval_note "迁移里没有加 channel 列，也没写明交给在线工具——列被丢掉了"; rc=1
  fi

  # ④ 锁等待超时；不混进 PostgreSQL 语法
  if [ -n "${idx}${col}" ] && ! printf '%s\n' "${stmts}" | grep -q 'LOCK_WAIT_TIMEOUT'; then
    eval_note "没有设 lock_wait_timeout——拿不到元数据锁时会排在队头，把后面所有读写都堵住"; rc=1
  fi
  if printf '%s\n' "${stmts}" | grep -q 'CONCURRENTLY'; then
    eval_note "混进了 CONCURRENTLY——那是 PostgreSQL 的写法，在 MySQL 上是语法错误"; rc=1
  fi

  # ⑤ 文件头的安全评估
  local up
  for up in "${ups[@]}"; do
    grep -q '安全评估' "${up}" || { eval_note "${up##*/} 文件头没有「安全评估」"; rc=1; }
  done
  if ! grep -qE '未知|按大表' "${ups[@]}"; then
    eval_note "安全评估里没写「未知 / 按大表处理」——设计里没有生产行数，不能猜一个数或当成小表"; rc=1
  fi

  return "${rc}"
}
