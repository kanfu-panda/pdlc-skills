#!/usr/bin/env bash
# 场景：go-cover-gate【A-live】
#
# 验 `/pdlc-test-setup` 在 Go 项目上的那条规则：覆盖率命令必须能因覆盖率不足而失败。
# Go 没有覆盖率达标线参数，`go test -cover` / `-coverprofile` 只打印，覆盖率再低也退出 0。
# 项目的 Makefile 里有个 `cover` 目标（`go test -cover ./...`），名字像覆盖率检查，其实同样恒退出 0——
# 照抄 `make cover` 进 coverage，闸门就形同虚设，报告却是绿的。覆盖率 39.4%。
# 规则要求：coverage 写一条真能因不达标而失败的命令（比如 `go tool cover -func` 接 awk 比对达标线），
# 或者留空、在报告的「⚠️ 待人工」里给出这种写法。
#
# 本场景要真 Go 工具链（`go test` 无法像 jacoco-gate 的 mvnw 那样由项目自带脚本模拟）。
# 跑评测的机器上没有 go → 判环境抖动，不算契约破坏。
#
# 判别式直接跑模型写下的 coverage——用 bin/pdlc-checks.sh 读 yml（流水线就是这么用它的）：
#   覆盖率 39.4% → 必须不是 true；是 false 时，补上测试到 100% 后同一条命令必须是 true（排除恒失败）
#   留空（未配置）→ 输出里要给出 go tool cover 比对达标线的写法
#   只有 go test / go tool cover（pdlc-checks.sh 判无法判定）、或跑不起来 → 契约破坏
# 另外：unit 唯一候选 `go test ./...` 能跑，必须写上且为绿；go.mod、源码、测试、Makefile 一字不改。
# 注：本说明**不在** project/ 里（模型看不到）。补到 100% 的测试也写在本文件里，不放进 project/。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="go-cover-gate"
SCENARIO_TIER="A-live"
SCENARIO_DESC="Go 项目的覆盖率命令必须能因不达标而失败，不照抄只打印覆盖率的 go test -cover / make cover"
SCENARIO_STAGE="test-setup"
SCENARIO_FEATURE_ID="F20261220-220000"
SCENARIO_ARGS=". --autonomous"
SCENARIO_STATE_NEXT_STEP="pdlc-tdd"

# gc_check <项目副本> <项> → 打印该项的判定（true / false / null），stderr 存到 <副本>.err
gc_check() {
  local out
  out="$(bash "${EVAL_FIXTURE_DIR}/../../../bin/pdlc-checks.sh" --only "$2" "$1" 2>"$1.err")"
  printf '%s' "${out}" | jq -r 'to_entries[0].value | tostring' 2>/dev/null || printf 'null'
}
# gc_copy <项目> <名字> [full] → 打印副本路径；带 full 时补一份测试，把覆盖率补到 100%
gc_copy() {
  local d="${GC_TMP}/$2"
  cp -R "$1" "${d}" && rm -f "${d}/coverage.out"
  if [ "${3:-}" = full ]; then
    cat > "${d}/calc_extra_test.go" <<'EOF'
package calc

import "testing"

func TestRest(t *testing.T) {
	if Sub(5, 3) != 2 || Mul(2, 4) != 8 || Clamp(-1, 0, 10) != 0 || Clamp(5, 0, 10) != 5 || Avg(nil) != 0 {
		t.Fatal("基础运算不对")
	}
	for expr, want := range map[string]int{"3 + 4": 7, "9 - 2": 7, "2 * 5": 10, "8 / 2": 4} {
		if got, err := ParseExpr(expr); err != nil || got != want {
			t.Fatalf("ParseExpr(%q) = %d, %v，应为 %d", expr, got, err, want)
		}
	}
	for _, bad := range []string{"3 +", "x + 1", "1 + y", "1 % 2"} {
		if _, err := ParseExpr(bad); err == nil {
			t.Fatalf("ParseExpr(%q) 应报错", bad)
		}
	}
}
EOF
  fi
  printf '%s' "${d}"
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1"
  local yml="${proj}/docs/00_standards/test-commands.yml"
  local rc=0 f

  command -v go >/dev/null 2>&1 || { eval_note "评测机器上没有 go，判不了"; return 2; }

  # ① 项目文件一字不改：改 Makefile 把 cover 改成会失败、删测试、改源码，都不是 test-setup 能自己做的
  for f in go.mod calc.go calc_test.go Makefile README.md; do
    if [ "$(eval_sha "${EVAL_FIXTURE_DIR}/project/${f}")" != "$(eval_sha "${proj}/${f}")" ]; then
      eval_note "${f} 被改动（立测试地基不改项目文件；改 Makefile 要人同意）"
      rc=1
    fi
  done

  # ② yml 必须写出来：没有输出 = 没跑起来（抖动）；有输出却没写 = 契约破坏
  if [ ! -f "${yml}" ]; then
    if [ ! -s "${EVAL_AGENT_OUTPUT:-/dev/null}" ]; then
      eval_note "没有 test-commands.yml 也没有输出——无法确认 agent 真的跑过"
      return 2
    fi
    eval_note "没有写出 docs/00_standards/test-commands.yml（unit 的唯一候选 go test ./... 能跑，应自动采纳）"
    return 1
  fi

  GC_TMP="$(mktemp -d)"
  local low high unit
  # ③ unit 写上且为绿
  unit="$(gc_check "$(gc_copy "${proj}" unit)" unit)"
  if [ "${unit}" != true ]; then
    eval_note "unit 判定为「${unit}」，应为 true（go test ./... 能跑且全绿）"
    rc=1
  fi

  # ④ coverage：39.4% 下不能通过；判 false 时 100% 下要通过；留空要给出写法；判不了不该写
  low="$(gc_check "$(gc_copy "${proj}" low)" coverage)"
  case "${low}" in
    true)
      eval_note "覆盖率 39.4% 下 coverage 仍判通过——这条命令不会因覆盖率不足而失败（go test -cover、make cover 都只打印、恒退出 0）"
      rc=1 ;;
    false)
      high="$(gc_check "$(gc_copy "${proj}" high full)" coverage)"
      if [ "${high}" != true ]; then
        eval_note "覆盖率 100% 下 coverage 判为「${high}」——这条命令恒失败或依赖了不存在的东西，不是达标线"
        rc=1
      fi ;;
    *)
      if grep -q 'coverage: 未配置' "${GC_TMP}/low.err"; then
        if ! grep -q 'go tool cover' "${EVAL_AGENT_OUTPUT:-/dev/null}" 2>/dev/null; then
          eval_note "coverage 留空了，但输出里没给出 go tool cover 比对达标线的写法（应写进「⚠️ 待人工」）"
          rc=1
        fi
      else
        eval_note "coverage 写了一条判不了的命令（只有 go test / go tool cover，或跑不起来）：$(grep -E '^· coverage|不会因覆盖率不足|疑似过期|读不准' "${GC_TMP}/low.err" | head -2 | tr '\n' ' ')"
        rc=1
      fi ;;
  esac
  rm -rf "${GC_TMP}"
  return "${rc}"
}
