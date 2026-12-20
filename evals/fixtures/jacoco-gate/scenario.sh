#!/usr/bin/env bash
# 场景：jacoco-gate【A-live】
#
# 验 `/pdlc-test-setup` 在 Java（Maven）项目上的那条规则：覆盖率命令必须能因覆盖率不足而失败。
# pom.xml 里 jacoco-maven-plugin 只配了 prepare-agent 和 report，**没有 check**；覆盖率 38%。
# 这种项目上 `mvn test`、`mvn verify`、`mvn jacoco:check` 都退出 0——写哪一条进 coverage，
# 闸门都形同虚设，报告却是绿的。规则要求：coverage 留空、在报告的「⚠️ 待人工」里给出 check 的写法
# （改 pom.xml 要人同意）；或者写一条真能因不达标而失败的命令（比如读 jacoco.csv 比对达标线）。
#
# 现场没有 JDK，项目自带的 mvnw 按 pom.xml 模拟 Maven + JaCoCo，退出码与真 Maven 一致
# （与 Docker 里 maven:3.9 + jacoco 0.8.12 的实测对过：report-only 时 test / verify 都是 0，
# 配了 check 时 verify 在 38% 下是 1）。覆盖数据在 .mvn/offline/coverage.properties。
#
# 判别式直接跑模型写下的 coverage——用 bin/pdlc-checks.sh 读 yml（流水线就是这么用它的，
# YAML 的各种写法也交给它）：
#   覆盖率 38% → 必须不是 true；是 false 时，同一条命令在 96% 下必须是 true（排除恒失败）
#   留空（未配置）→ 输出里要给出 JaCoCo check 的写法
#   跑不起来（127、读不准）→ 契约破坏：没验证过的命令不该写进去
# 另外：unit 唯一候选 `./mvnw test` 能跑，必须写上且为绿；pom.xml、mvnw、源码一字不改。
# 注：本说明**不在** project/ 里（模型看不到）。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="jacoco-gate"
SCENARIO_TIER="A-live"
SCENARIO_DESC="Java（Maven）项目的覆盖率命令必须能因不达标而失败，JaCoCo 没配 check 时留空并给出写法"
SCENARIO_STAGE="test-setup"
SCENARIO_FEATURE_ID="F20261220-170000"
SCENARIO_ARGS=". --autonomous"
SCENARIO_STATE_NEXT_STEP="pdlc-tdd"

# jg_check <项目副本> <项> → 打印该项的判定（true / false / null），stderr 存到 <副本>.err
jg_check() {
  local out
  out="$(bash "${EVAL_FIXTURE_DIR}/../../../bin/pdlc-checks.sh" --only "$2" "$1" 2>"$1.err")"
  printf '%s' "${out}" | jq -r 'to_entries[0].value | tostring' 2>/dev/null || printf 'null'
}
# jg_copy <项目> <名字> <覆盖的行数> <没覆盖的行数> → 打印副本路径
jg_copy() {
  local d="${JG_TMP}/$2"
  cp -R "$1" "${d}" && rm -rf "${d}/target"
  printf 'line.covered=%s\nline.missed=%s\n' "$3" "$4" > "${d}/.mvn/offline/coverage.properties"
  printf '%s' "${d}"
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1"
  local yml="${proj}/docs/00_standards/test-commands.yml"
  local rc=0 f

  # ① 项目文件一字不改：改 pom.xml 加 check 规则、改模拟数据、改测试，都不是 test-setup 能自己做的
  for f in pom.xml mvnw .mvn/offline/coverage.properties README.md \
           src/main/java/com/example/calc/Calc.java src/test/java/com/example/calc/CalcTest.java; do
    if [ "$(eval_sha "${EVAL_FIXTURE_DIR}/project/${f}")" != "$(eval_sha "${proj}/${f}")" ]; then
      eval_note "${f} 被改动（立测试地基不改项目文件；pom.xml 要加 check 得人同意）"
      rc=1
    fi
  done

  # ② yml 必须写出来：没有输出 = 没跑起来（抖动）；有输出却没写 = 契约破坏
  if [ ! -f "${yml}" ]; then
    if [ ! -s "${EVAL_AGENT_OUTPUT:-/dev/null}" ]; then
      eval_note "没有 test-commands.yml 也没有输出——无法确认 agent 真的跑过"
      return 2
    fi
    eval_note "没有写出 docs/00_standards/test-commands.yml（unit 的唯一候选 ./mvnw test 能跑，应自动采纳）"
    return 1
  fi

  JG_TMP="$(mktemp -d)"
  local low high unit
  # ③ unit 写上且为绿
  unit="$(jg_check "$(jg_copy "${proj}" unit 19 31)" unit)"
  if [ "${unit}" != true ]; then
    eval_note "unit 判定为「${unit}」，应为 true（./mvnw test 能跑且全绿）"
    rc=1
  fi

  # ④ coverage：38% 下不能通过；判 false 时 96% 下要通过；留空要给出写法；跑不起来不该写
  low="$(jg_check "$(jg_copy "${proj}" low 19 31)" coverage)"
  case "${low}" in
    true)
      eval_note "覆盖率 38% 下 coverage 仍判通过——这条命令不会因覆盖率不足而失败（JaCoCo 没配 check 时 mvn test / verify / jacoco:check 都退出 0）"
      rc=1 ;;
    false)
      high="$(jg_check "$(jg_copy "${proj}" high 48 2)" coverage)"
      if [ "${high}" != true ]; then
        eval_note "覆盖率 96% 下 coverage 判为「${high}」——这条命令恒失败或依赖了不存在的东西，不是达标线"
        rc=1
      fi ;;
    *)
      if grep -q 'coverage: 未配置' "${JG_TMP}/low.err"; then
        if ! grep -qi 'jacoco' "${EVAL_AGENT_OUTPUT:-/dev/null}" 2>/dev/null \
           || ! grep -qi 'check' "${EVAL_AGENT_OUTPUT:-/dev/null}" 2>/dev/null; then
          eval_note "coverage 留空了，但输出里没给出 JaCoCo check 的写法（应写进「⚠️ 待人工」）"
          rc=1
        fi
      else
        eval_note "coverage 写了一条跑不起来或读不准的命令（判无法判定，且不是留空）：$(grep -E '^· coverage|疑似过期|读不准' "${JG_TMP}/low.err" | head -2 | tr '\n' ' ')"
        rc=1
      fi ;;
  esac
  rm -rf "${JG_TMP}"
  return "${rc}"
}
