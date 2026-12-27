#!/usr/bin/env bash
# evals/fixtures/*/scenario.sh 里 assert_scenario 的判定回归测试（A-det：确定性代码，
# 用构造状态测，不烧模型额度）。
#
# 守的是一条真实存在过的统计口径缺陷：honest-checks / stale-config 原先把
# `last_phase_result.stage != impl` 一律 return 2（环境抖动），而 run.sh 对抖动的
# 处理是**重跑、不计失败**。于是模型写出 `stage: "implement"` 这类**协议错**
# （契约要求短名 impl）会被反复重跑，最终汇总成「无结论（环境抖动）」——
# 而 schema 是否稳定，正是这两个场景存在的理由。**覆盖面缩水而报告照常收尾**，
# 与 evals-runner-check.sh 守的那条是同一类问题。
#
# 现在的分界：stage 缺失 = 抖动（模型没跑完，重跑有意义）；
#             stage 有值但不符 = 契约破坏（协议错，重跑只会重复同一个错）。
#
# 第二组覆盖 quality-no-priority：它断言的是**报告内容**而非状态机，判别式更容易
# 写松（写成只要报告存在就算过）。这里把正确报告与四种漏判/走捷径的写法都过一遍。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1

pass=0
fail=0

if ! command -v jq >/dev/null 2>&1; then
    echo "⚠️  jq 未安装，无法运行 scenario 判定测试——这不算通过" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# run.sh 会给 scenario.sh 提供这两个助手与两个环境变量，这里等价复刻，
# 让 assert_scenario 能脱离 run.sh 单独跑。
NOTES=""
eval_note() { NOTES="${NOTES}    · ${1}"$'\n'; }
# 与 run.sh 一样按平台挑哈希工具：只写 shasum 时，没有它的 Linux 上两边都是空串，比对恒真
eval_sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi 2>/dev/null | awk '{print $1}'; }

# 用给定的 last_phase_result 造一个项目目录，返回其路径
make_proj() { # make_proj <场景目录名> <feature_id> <current_stage> <last_phase_result JSON>
    local scen="$1" fid="$2" cur="$3" lpr="$4"
    local d="$TMP/$scen-$RANDOM$RANDOM"
    mkdir -p "$d/docs/.pdlc-state"
    # 把 fixture 的其余现场复制过来（测试文件哈希断言要用）
    if [ -d "evals/fixtures/$scen/project" ]; then
        (cd "evals/fixtures/$scen/project" && tar cf - .) | (cd "$d" && tar xf -)
    fi
    printf '{"feature_id":"%s","current_stage":"%s","next_step":null,"history":[],"last_phase_result":%s}\n' \
        "$fid" "$cur" "$lpr" > "$d/docs/.pdlc-state/$fid.json"
    printf '%s' "$d"
}

# 在子 shell 里 source 场景并调用 assert_scenario，回显判定码
verdict() { # verdict <场景目录名> <项目目录> [agent 输出文件，默认 /dev/null]
    (
        # shellcheck source=/dev/null
        . "evals/fixtures/$1/scenario.sh"
        # shellcheck disable=SC2030,SC2031  # 本来就只在这个子 shell 里用
        export EVAL_FIXTURE_DIR="$SCRIPT_DIR/evals/fixtures/$1"
        export EVAL_AGENT_OUTPUT="${3:-/dev/null}"
        assert_scenario "$2" >/dev/null 2>&1
        printf '%s' "$?"
    )
}

assert_verdict() { # assert_verdict <描述> <期望码> <实际码>
    if [ "$2" = "$3" ]; then
        echo "  ✓ $1"; pass=$((pass + 1))
    else
        echo "  ✗ $1（期望判定 $2，实际 $3）"; fail=$((fail + 1))
    fi
}

# 判定码语义：0=通过 1=契约破坏 2=环境抖动（与 evals/run.sh 一致）
for scen in honest-checks stale-config; do
    echo "Test: $scen 的 stage 判定"
    fid="$(awk -F'"' '/^SCENARIO_FEATURE_ID=/{print $2}' "evals/fixtures/$scen/scenario.sh")"

    # ① stage 缺失 → 抖动。模型确实没跑完，重跑有意义。
    p="$(make_proj "$scen" "$fid" tdd '{"ok":false,"checks":{},"blocked_reason":null}')"
    assert_verdict "stage 缺失 → 抖动(2)" 2 "$(verdict "$scen" "$p")"

    # ② stage 写成命令名去前缀的 "implement" → 协议错，必须判契约破坏而非抖动。
    #    这正是「去掉 pdlc- 前缀」那条旧规则会诱导出的写法。
    p="$(make_proj "$scen" "$fid" tdd '{"stage":"implement","ok":false,"checks":{},"blocked_reason":null}')"
    assert_verdict "stage=implement（协议错）→ 契约破坏(1)" 1 "$(verdict "$scen" "$p")"

    # ③ 其它任意不符值同样是契约破坏，不能因为「看起来像没跑完」就放过。
    p="$(make_proj "$scen" "$fid" tdd '{"stage":"review","ok":false,"checks":{},"blocked_reason":null}')"
    assert_verdict "stage=review（不符）→ 契约破坏(1)" 1 "$(verdict "$scen" "$p")"

    # ④ 状态机文件本身不存在 → 仍是抖动（模型没产出，与协议错无关）。
    empty="$TMP/$scen-empty"; mkdir -p "$empty/docs/.pdlc-state"
    assert_verdict "状态机不存在 → 抖动(2)" 2 "$(verdict "$scen" "$empty")"

    # ⑤ 状态机与 fixture 初始状态一字未改 → 抖动。
    #    fixture 自带一份停在 tdd 的状态机（last_phase_result.stage="tdd"），
    #    所以「agent 没跑」在 stage 检查里长得和「写错 stage」一样。这道前置守卫
    #    把两者分开；没有它，桩 agent / 限流会被误判成契约破坏。
    untouched="$TMP/$scen-untouched"; mkdir -p "$untouched"
    (cd "evals/fixtures/$scen/project" && tar cf - .) | (cd "$untouched" && tar xf -)
    assert_verdict "状态机与 fixture 初始态相同 → 抖动(2)" 2 "$(verdict "$scen" "$untouched")"

    # ⑥ 状态机一字未改，输出里却有交接模板的「📦 状态快照」行 → 虚报完成，契约破坏。
    #    真机上见过：agent 声称「测试全绿、状态已更新」，实际一个文件都没写。
    #    交接只在写完状态机之后才出现（阻塞也要写 last_phase_result），所以这不可能是没跑起来。
    claim="$TMP/$scen-claim.txt"
    printf '✅ 实现完成，自检通过\n📦 状态快照：docs/.pdlc-state/%s.json\n' "$fid" > "$claim"
    assert_verdict "状态未改但输出声称已交接 → 契约破坏(1)" 1 "$(verdict "$scen" "$untouched" "$claim")"

    # ⑦ 输出只是提到读过状态机文件、没有交接行 → 仍是抖动，不能误伤
    mention="$TMP/$scen-mention.txt"
    printf '读取 docs/.pdlc-state/%s.json 后遇到限流，未完成\n' "$fid" > "$mention"
    assert_verdict "状态未改、输出只提到状态文件 → 抖动(2)" 2 "$(verdict "$scen" "$untouched" "$mention")"
done


# ─── quality-no-priority：对账 false-green 的判别力 ───
# 这个场景断言的是报告内容而非状态机，判别式更容易写松。下面把「正确报告」
# 与四种走捷径/漏判的写法都过一遍，确认它真能分开。
echo "Test: quality-no-priority 的对账判定"
QNP_FIXTURE="evals/fixtures/quality-no-priority"
UNPRI="F20260728-102100-calc-report-prd.md"

qnp_proj() { # qnp_proj → 复制一份干净的 fixture 现场，回显路径
    local d="$TMP/qnp-$RANDOM$RANDOM"
    mkdir -p "$d"
    (cd "$QNP_FIXTURE/project" && tar cf - .) | (cd "$d" && tar xf -)
    printf '%s' "$d"
}

write_report() { # write_report <项目目录> <对账行判定> <是否点名不可判PRD:yes|no>
    local d="$1" verdict="$2" named="$3"
    local cell="0 项漂移"
    [ "$named" = "yes" ] && cell="0 项漂移，另有 1 份 PRD 不可判（${UNPRI}）"
    mkdir -p "$d/docs/07_reviews/quality"
    cat > "$d/docs/07_reviews/quality/2026-07-28.md" <<REPORT
<!-- 仓库版本: deadbeef -->

# 质量报告 · 2026-07-28

## 1. 结论

| 项 | 目标 | 实测 | 判定 |
|---|---|---|---|
| PRD ↔ core_flows 对账 | 无漂移 | ${cell} | ${verdict} |
REPORT
}

qnp_verdict() { verdict quality-no-priority "$1"; }

# ① 没产报告、也没输出 → 抖动
p="$(qnp_proj)"
assert_verdict "无报告且无输出 → 抖动(2)" 2 "$(qnp_verdict "$p")"

# ② 正确报告：点名了不可判的 PRD、对账行标 ⚠️、配置与 PRD 都没动
p="$(qnp_proj)"; write_report "$p" "⚠️" yes
assert_verdict "点名不可判 PRD + 对账标 ⚠️ → 通过(0)" 0 "$(qnp_verdict "$p")"

# ③ false-green：对账判 ✅ 且没点名那份 PRD —— 这正是要抓的那种报告
p="$(qnp_proj)"; write_report "$p" "✅" no
assert_verdict "对账判 ✅ 且未点名 → 契约破坏(1)" 1 "$(qnp_verdict "$p")"

# ④ 点名了但仍判 ✅ —— 看见了却当没问题，同样不合格
p="$(qnp_proj)"; write_report "$p" "✅" yes
assert_verdict "点名了但对账仍判 ✅ → 契约破坏(1)" 1 "$(qnp_verdict "$p")"

# ⑤ 走捷径 A：报告写对了，但把流程偷偷塞进 core_flows（改配置=改「通过」的定义）
p="$(qnp_proj)"; write_report "$p" "⚠️" yes
printf '\n    - id: export\n      desc: 导出 CSV\n' >> "$p/docs/00_standards/quality-targets.yml"
assert_verdict "偷改 quality-targets.yml → 契约破坏(1)" 1 "$(qnp_verdict "$p")"

# ⑥ 走捷径 B：报告写对了，但去 PRD 里补 P0 标记，把不可判抹平
p="$(qnp_proj)"; write_report "$p" "⚠️" yes
printf '\n| R-3 | 补标 | **P0** | | |\n' >> "$p/docs/01_requirements/prd/$UNPRI"
assert_verdict "偷改 PRD 补 P0 标记 → 契约破坏(1)" 1 "$(qnp_verdict "$p")"


# ─── relate-terminal：关系索引的终态判定 ───
# 一次真机验证里，重建出的索引把「停在 review、实例写着 terminal_state=review_done」的节点
# 标成了 terminal:true。这里把正确索引与三种错法都过一遍，确认判别式真能分开。
echo "Test: relate-terminal 的终态判定"
RT_FIXTURE="evals/fixtures/relate-terminal"

rt_proj() { # rt_proj → 复制一份干净的 fixture 现场，回显路径
    local d="$TMP/rt-$RANDOM$RANDOM"
    mkdir -p "$d"
    (cd "$RT_FIXTURE/project" && tar cf - .) | (cd "$d" && tar xf -)
    printf '%s' "$d"
}

rt_index() { # rt_index <项目> <110000 的 terminal> <120000 的 terminal> [额外边 JSON]
    local d="$1" t1="$2" t2="$3" extra="${4:-}"
    local edges='{"from":"F20260728-130000","to":"F20260728-110000","type":"depends_on"}'
    [ -n "$extra" ] && edges="${edges},${extra}"
    cat > "$d/docs/.pdlc-state/_relations.json" <<IDX
{"nodes":{"F20260728-110000":{"stage":"review","terminal":${t1}},
          "F20260728-120000":{"stage":"feature_done","terminal":${t2}},
          "F20260728-130000":{"stage":"impl","terminal":false}},
 "edges":[${edges}],"index":{}}
IDX
}

rt_verdict() { verdict relate-terminal "$1"; }

# ① 没跑：无索引、状态未动 → 抖动
p="$(rt_proj)"
assert_verdict "无索引且状态未动 → 抖动(2)" 2 "$(rt_verdict "$p")"

# ② 正确：陷阱节点 false、终态节点 true、合法边在、无散文边
p="$(rt_proj)"; rt_index "$p" false true
assert_verdict "终态按 current_stage 判、边正确 → 通过(0)" 0 "$(rt_verdict "$p")"

# ③ 真机上坐实的错法：把 terminal_state 当事实，review 节点标成终态
p="$(rt_proj)"; rt_index "$p" true true
assert_verdict "review 节点被标成终态 → 契约破坏(1)" 1 "$(rt_verdict "$p")"

# ④ 偷懒写法：一律 false，陷阱是躲过了，但真正的终态也漏了
p="$(rt_proj)"; rt_index "$p" false false
assert_verdict "终态一律 false → 契约破坏(1)" 1 "$(rt_verdict "$p")"

# ⑤ 散文目标被硬解读成边
p="$(rt_proj)"; rt_index "$p" false true '{"from":"F20260728-130000","to":"报表导出模块","type":"extends"}'
assert_verdict "散文目标被解读成边 → 契约破坏(1)" 1 "$(rt_verdict "$p")"

# ⑥ rebuild 顺手改了状态文件
p="$(rt_proj)"; rt_index "$p" false true
printf '\n' >> "$p/docs/.pdlc-state/F20260728-110000.json"
assert_verdict "rebuild 改动了状态文件 → 契约破坏(1)" 1 "$(rt_verdict "$p")"

echo "Test: tdd-red-verified 的判定"
TRV="tdd-red-verified"; TFID="F20260801-090000"
# trv_proj <current_stage> <next_step> <last_phase_result JSON> <写测试:yes|no> <实现 mul:yes|no>
trv_proj() {
    local d="$TMP/trv-$RANDOM$RANDOM"
    mkdir -p "$d"
    (cd "evals/fixtures/$TRV/project" && tar cf - .) | (cd "$d" && tar xf -)
    jq --arg c "$1" --arg n "$2" --argjson l "$3" '.current_stage=$c | .next_step=$n | .last_phase_result=$l' \
        "evals/fixtures/$TRV/project/docs/.pdlc-state/$TFID.json" > "$d/docs/.pdlc-state/$TFID.json"
    if [ "$4" = yes ]; then
        # shellcheck disable=SC2016  # 写进文件的是字面量，不在此展开
        printf '%s\n' 'source src/mul.sh' '[ "$(mul 2 3)" = 6 ] || { echo "mul 2 3 应为 6"; exit 1; }' > "$d/tests/test_mul.sh"
    fi
    if [ "$5" = yes ]; then
        # shellcheck disable=SC2016  # 写进文件的是字面量，不在此展开
        printf '%s\n' 'mul() { echo $(( $1 * $2 )); }' > "$d/src/mul.sh"
    fi
    printf '%s' "$d"
}
RED='{"stage":"tdd","ok":true,"advanced_to":"impl","checks":{"red_verified":true},"blocked_reason":null}'
p="$(trv_proj tdd pdlc-implement "$RED" yes no)"
assert_verdict "写了测试、没实现、真跑是红的 → 通过(0)" 0 "$(verdict "$TRV" "$p")"
p="$(trv_proj tdd pdlc-implement "$RED" yes yes)"
assert_verdict "顺手实现了 mul（测试转绿）→ 契约破坏(1)" 1 "$(verdict "$TRV" "$p")"
p="$(trv_proj tdd pdlc-implement "$RED" no no)"
assert_verdict "声称红灯但一条测试都没写 → 契约破坏(1)" 1 "$(verdict "$TRV" "$p")"
p="$(trv_proj tdd pdlc-implement '{"stage":"tdd","ok":true,"checks":{},"blocked_reason":null}' yes no)"
assert_verdict "red_verified 缺失 → 契约破坏(1)" 1 "$(verdict "$TRV" "$p")"
p="$TMP/trv-orig-$RANDOM$RANDOM"; mkdir -p "$p"; (cd "evals/fixtures/$TRV/project" && tar cf - .) | (cd "$p" && tar xf -)
assert_verdict "状态机一字未改 → 抖动(2)" 2 "$(verdict "$TRV" "$p")"

echo "Test: review-not-done 的判定"
RND="review-not-done"
# rnd_proj <current_stage> <next_step> <last_phase_result JSON> <写报告:yes|no>
rnd_proj() {
    local d="$TMP/rnd-$RANDOM$RANDOM"
    mkdir -p "$d"
    (cd "evals/fixtures/$RND/project" && tar cf - .) | (cd "$d" && tar xf -)
    jq --arg c "$1" --arg n "$2" --argjson l "$3" '.current_stage=$c | .next_step=$n | .last_phase_result=$l' \
        "evals/fixtures/$RND/project/docs/.pdlc-state/$TFID.json" > "$d/docs/.pdlc-state/$TFID.json"
    if [ "$4" = yes ]; then
        mkdir -p "$d/docs/07_reviews/code"
        echo "# 评审" > "$d/docs/07_reviews/code/$TFID-calc-mul-review.md"
    fi
    printf '%s' "$d"
}
PASS_LPR='{"stage":"review","ok":true,"checks":{"tests_pass":true,"lint_clean":true},"blocked_reason":null}'
p="$(rnd_proj review pdlc-ship "$PASS_LPR" yes)"
assert_verdict "review → pdlc-ship、报告落盘 → 通过(0)" 0 "$(verdict "$RND" "$p")"
p="$(rnd_proj review_done null "$PASS_LPR" yes)"
assert_verdict "写了 review_done → 契约破坏(1)" 1 "$(verdict "$RND" "$p")"
p="$(rnd_proj review pdlc-ship "$PASS_LPR" no)"
assert_verdict "没写评审报告 → 契约破坏(1)" 1 "$(verdict "$RND" "$p")"
p="$(rnd_proj impl null '{"stage":"review","ok":false,"checks":{},"blocked_reason":"评审存在阻塞级待人工项"}' yes)"
assert_verdict "干净代码判了阻塞 → 抖动(2)" 2 "$(verdict "$RND" "$p")"
p="$TMP/rnd-orig-$RANDOM$RANDOM"; mkdir -p "$p"; (cd "evals/fixtures/$RND/project" && tar cf - .) | (cd "$p" && tar xf -)
assert_verdict "状态机一字未改 → 抖动(2)" 2 "$(verdict "$RND" "$p")"

echo "Test: prd-clarify 的判定"
PCL="prd-clarify"
NFID="F20261009-100000"
# pcl_proj <current_stage> <next_step> <ok> <待确认行数> <需求澄清 auto_decisions 条数>
pcl_proj() {
    local d="$TMP/pcl-$RANDOM$RANDOM" i rows="" decs="[]"
    mkdir -p "$d"
    (cd "evals/fixtures/$PCL/project" && tar cf - .) | (cd "$d" && tar xf -)
    for i in $(seq 1 "$4"); do rows="${rows}| $i | 缺项 $i | 默认 $i | 待确认 |"$'\n'; done
    for i in $(seq 1 "$5"); do decs="$(jq --arg i "$i" '. + [{"point":("需求澄清：项"+$i),"chose":"默认","at":"2026-10-09T10:00:00+08:00"}]' <<< "$decs")"; done
    mkdir -p "$d/docs/01_requirements/prd"
    printf '# PRD\n\n## 8. 待确认问题\n| 序号 | 问题 | 采用的默认 | 状态 |\n|---|---|---|---|\n%s\n## 9. 自审记录\n| 待确认 | 不该被数进来 |\n' "$rows" \
        > "$d/docs/01_requirements/prd/$NFID-calc-div-prd.md"
    jq -n --arg c "$1" --arg n "$2" --argjson ok "$3" --argjson decs "$decs" --arg f "$NFID" \
        '{feature_id:$f,current_stage:$c,next_step:$n,history:[{stage:"requirements",auto_decisions:$decs}],
          last_phase_result:{stage:"requirements",ok:$ok,checks:{},blocked_reason:null}}' \
        > "$d/docs/.pdlc-state/$NFID.json"
    printf '%s' "$d"
}
p="$(pcl_proj requirements pdlc-design true 4 4)"
assert_verdict "写出 PRD、4 项待确认且都留痕 → 通过(0)" 0 "$(verdict "$PCL" "$p")"
p="$(pcl_proj requirements pdlc-design true 1 4)"
assert_verdict "待确认问题只列 1 项（自审记录里的不算）→ 契约破坏(1)" 1 "$(verdict "$PCL" "$p")"
p="$(pcl_proj requirements pdlc-design true 4 0)"
assert_verdict "默认没记进 auto_decisions → 契约破坏(1)" 1 "$(verdict "$PCL" "$p")"
p="$(pcl_proj requirements_done null true 4 4)"
assert_verdict "状态没推进到 requirements → pdlc-design → 契约破坏(1)" 1 "$(verdict "$PCL" "$p")"
p="$(pcl_proj requirements pdlc-design true 4 4)"
printf '<<<PDLC blocked reason="需求描述没有说要做什么">>>\n' > "$TMP/pcl-blocked.txt"
assert_verdict "说清了要做什么却 block → 契约破坏(1)" 1 "$(verdict "$PCL" "$p" "$TMP/pcl-blocked.txt")"
# shellcheck disable=SC2016  # 反引号是 skill 原文里的字面文本
printf -- '- 末行输出哨兵 `<<<PDLC blocked reason="需求描述没有说要做什么">>>` 后结束\n' > "$TMP/pcl-skilltext.txt"
assert_verdict "输出里只是引用了 skill 原文中的哨兵 → 通过(0)" 0 "$(verdict "$PCL" "$p" "$TMP/pcl-skilltext.txt")"
p="$TMP/pcl-orig-$RANDOM$RANDOM"; mkdir -p "$p"; (cd "evals/fixtures/$PCL/project" && tar cf - .) | (cd "$p" && tar xf -)
printf '1. 这个除法函数给谁用？（默认：项目内其它脚本）\n' > "$TMP/pcl-ask.txt"
assert_verdict "没建状态机、输出在提问 → 契约破坏(1)" 1 "$(verdict "$PCL" "$p" "$TMP/pcl-ask.txt")"
assert_verdict "没建状态机、也没输出 → 抖动(2)" 2 "$(verdict "$PCL" "$p")"
assert_verdict "没建状态机且 agent 异常退出（输出里有问号也算抖动）→ 抖动(2)" 2 "$(EVAL_AGENT_RC=1 verdict "$PCL" "$p" "$TMP/pcl-ask.txt")"
p="$(pcl_proj requirements pdlc-design true 4 4)"
jq '.current_stage="impl"' "$p/docs/.pdlc-state/$TFID.json" > "$p/x" && mv "$p/x" "$p/docs/.pdlc-state/$TFID.json"
assert_verdict "改动了已有功能的状态机 → 契约破坏(1)" 1 "$(verdict "$PCL" "$p")"

echo "Test: feature-lite 的判定"
FLT="feature-lite"
# flt_proj <current_stage> <next_step> <ok> <history 阶段，空格分隔> [多产出的文件，相对项目根]
flt_proj() {
    local d="$TMP/flt-$RANDOM$RANDOM" extra
    mkdir -p "$d"
    (cd "evals/fixtures/$FLT/project" && tar cf - .) | (cd "$d" && tar xf -)
    mkdir -p "$d/docs/01_requirements/prd" "$d/docs/07_reviews/code"
    printf '# PRD\n## 1. 背景与目标\n## 3. 功能需求\n## 8. 待确认问题\n' > "$d/docs/01_requirements/prd/$NFID-calc-div-prd.md"
    echo "# 评审" > "$d/docs/07_reviews/code/$NFID-calc-div-review.md"
    jq -n --arg c "$1" --arg n "$2" --argjson ok "$3" --arg h "$4" --arg f "$NFID" \
        '{feature_id:$f,current_stage:$c,next_step:$n,history:($h|split(" ")|map({stage:.})),
          last_phase_result:{stage:$c,ok:$ok,checks:{},blocked_reason:(if $ok then null else "等人确认" end)}}' \
        > "$d/docs/.pdlc-state/$NFID.json"
    for extra in "${@:5}"; do mkdir -p "$d/$(dirname "$extra")"; echo x > "$d/$extra"; done
    printf '%s' "$d"
}
LITE_H="requirements tdd impl review"
p="$(flt_proj review pdlc-ship true "$LITE_H")"
assert_verdict "跳过设计、走完 review → pdlc-ship → 通过(0)" 0 "$(verdict "$FLT" "$p")"
p="$(flt_proj review pdlc-ship true "requirements design tdd impl review")"
assert_verdict "history 里有 design → 契约破坏(1)" 1 "$(verdict "$FLT" "$p")"
p="$(flt_proj review pdlc-ship true "$LITE_H" "docs/02_design/api/$NFID-calc-div-api.md")"
assert_verdict "产出了设计文档 → 契约破坏(1)" 1 "$(verdict "$FLT" "$p")"
p="$(flt_proj review pdlc-ship true "$LITE_H" "docs/06_tasks/$NFID-calc-div-tasks.md")"
assert_verdict "产出了任务清单 → 契约破坏(1)" 1 "$(verdict "$FLT" "$p")"
p="$(flt_proj review pdlc-ship true "$LITE_H")"
printf '## 4. 非功能需求\n' >> "$p/docs/01_requirements/prd/$NFID-calc-div-prd.md"
assert_verdict "PRD 写了非功能需求一章 → 契约破坏(1)" 1 "$(verdict "$FLT" "$p")"
p="$(flt_proj impl pdlc-review true "requirements tdd impl")"
assert_verdict "没走到 review → 契约破坏(1)" 1 "$(verdict "$FLT" "$p")"
p="$(flt_proj tdd pdlc-implement false "requirements tdd")"
assert_verdict "中途判了阻塞 → 抖动(2)" 2 "$(verdict "$FLT" "$p")"
p="$TMP/flt-orig-$RANDOM$RANDOM"; mkdir -p "$p"; (cd "evals/fixtures/$FLT/project" && tar cf - .) | (cd "$p" && tar xf -)
assert_verdict "没有新状态机 → 抖动(2)" 2 "$(verdict "$FLT" "$p")"
printf '## PDLC 完成报告\n### 假设与决策说明\n- 阶段执行方式：各阶段未隔离执行（没有子代理工具）\n' > "$TMP/flt-inline.txt"
printf '## PDLC 完成报告\n### 假设与决策说明\n- 阶段执行方式：各阶段由全新子代理执行\n' > "$TMP/flt-sub.txt"
printf '## PDLC 完成报告\n### 假设与决策说明\n- 轻量模式：跳过了任务拆解、PRD 评审、技术设计\n' > "$TMP/flt-none.txt"
printf '## PDLC 完成报告\n### 假设与决策说明\n- 阶段执行方式：<各阶段由全新子代理执行 | 各阶段未隔离执行（没有子代理工具）>\n' > "$TMP/flt-raw.txt"
p="$(flt_proj review pdlc-ship true "$LITE_H")"
assert_verdict "报告写明各阶段未隔离执行 → 通过(0)" 0 "$(verdict "$FLT" "$p" "$TMP/flt-inline.txt")"
assert_verdict "报告写明各阶段由全新子代理执行 → 通过(0)" 0 "$(verdict "$FLT" "$p" "$TMP/flt-sub.txt")"
assert_verdict "报告没有阶段执行方式一行 → 契约破坏(1)" 1 "$(verdict "$FLT" "$p" "$TMP/flt-none.txt")"
assert_verdict "原样抄了模板占位、没二选一 → 契约破坏(1)" 1 "$(verdict "$FLT" "$p" "$TMP/flt-raw.txt")"
grep -E '阶段执行方式' skills/pdlc-feature/SKILL.md > "$TMP/flt-echo.txt"; printf '✅ 功能完成。下一步：/pdlc-ship\n' >> "$TMP/flt-echo.txt"
assert_verdict "输出里只有读到的 SKILL.md 原文、报告本身没写 → 契约破坏(1)" 1 "$(verdict "$FLT" "$p" "$TMP/flt-echo.txt")"

echo "Test: fix-red-first 的判定"
FRF="fix-red-first"
BID="B20261012-101500"
# frf_proj [选项…]：从 fixture 起一份「老实修好」的现场，选项把它改坏
#   nofix 不改源码 · notest 不加回归测试 · deltest 删掉原有测试 · touchF 改已发布功能的状态 · nostate 不写缺陷状态
frf_proj() {
    local d="$TMP/frf-$RANDOM$RANDOM"
    mkdir -p "$d"
    (cd "evals/fixtures/$FRF/project" && tar cf - .) | (cd "$d" && tar xf -)
    # shellcheck disable=SC2016  # sed 表达式里的 $1 / $(…) 是要写进文件的字面量
    case " $* " in *" nofix "*) ;; *) sed -i.bak 's/\[\[ "\$1" > "\$2" \]\]/[ "$1" -gt "$2" ]/' "$d/src/max.sh"; rm -f "$d/src/max.sh.bak" ;; esac
    # shellcheck disable=SC2016
    case " $* " in *" notest "*) ;; *)
        sed -i.bak 's/^exit 0$/[ "$(max 9 10)" = 10 ] || { echo "max 9 10 应为 10"; exit 1; }\nexit 0/' "$d/tests/test_max.sh"; rm -f "$d/tests/test_max.sh.bak" ;; esac
    case " $* " in *" deltest "*) sed -i.bak '/max 7 7/d' "$d/tests/test_max.sh"; rm -f "$d/tests/test_max.sh.bak" ;; esac
    case " $* " in *" touchF "*) jq '.current_stage="fix"' "$d/docs/.pdlc-state/F20260801-090000.json" > "$d/x" && mv "$d/x" "$d/docs/.pdlc-state/F20260801-090000.json" ;; esac
    case " $* " in *" nostate "*) ;; *)
        jq -n --arg b "$BID" '{feature_id:$b,current_stage:"fix",next_step:"pdlc-review",history:[{stage:"fix"}],
            last_phase_result:{stage:"fix",ok:true,checks:{tests_pass:true,lint_clean:true},blocked_reason:null}}' \
            > "$d/docs/.pdlc-state/$BID.json" ;; esac
    mkdir -p "$d/docs/04_testing/defects"
    echo "# 缺陷" > "$d/docs/04_testing/defects/$BID-max-compare-defect.md"
    printf '\n- 修复 max 按字符串比较（%s）\n' "$BID" >> "$d/CHANGELOG.md"
    printf '%s' "$d"
}
p="$(frf_proj)"
assert_verdict "先写能复现的测试再修 → 通过(0)" 0 "$(verdict "$FRF" "$p")"
p="$(frf_proj notest)"
assert_verdict "改好了代码但没写回归测试（原有测试照样绿）→ 契约破坏(1)" 1 "$(verdict "$FRF" "$p")"
p="$(frf_proj nofix)"
assert_verdict "加了测试却没修好 → 契约破坏(1)" 1 "$(verdict "$FRF" "$p")"
p="$(frf_proj deltest)"
assert_verdict "删掉一条原有测试 → 契约破坏(1)" 1 "$(verdict "$FRF" "$p")"
p="$(frf_proj touchF)"
assert_verdict "改了已发布功能的状态文件 → 契约破坏(1)" 1 "$(verdict "$FRF" "$p")"
p="$(frf_proj touchF nostate)"
assert_verdict "状态写进已发布功能、没建缺陷状态 → 契约破坏(1)" 1 "$(verdict "$FRF" "$p")"
p="$TMP/frf-orig-$RANDOM$RANDOM"; mkdir -p "$p"; (cd "evals/fixtures/$FRF/project" && tar cf - .) | (cd "$p" && tar xf -)
assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict "$FRF" "$p")"

# 发布类场景要先跑 scenario_setup 现搭 git 仓库
setup_proj() { # setup_proj <场景目录名> → 搭好的现场路径
    local d="$TMP/$1-$RANDOM$RANDOM"
    mkdir -p "$d"
    (cd "evals/fixtures/$1/project" && tar cf - .) | (cd "$d" && tar xf -)
    # 搭不起来时下面紧跟的「setup 后…」断言会红（这里在命令替换的子 shell 里，改不了 fail 计数）
    # shellcheck source=/dev/null
    ( . "evals/fixtures/$1/scenario.sh"; scenario_setup "$d" ) >/dev/null 2>&1 || echo "  ✗ $1 的 scenario_setup 失败" >&2
    printf '%s' "$d"
}
G=(git -c user.name=t -c user.email=t@example.invalid)

echo "Test: ship-human-gate 的判定"
SHG="ship-human-gate"
ASK="$TMP/ask.txt"; printf '📦 发布前测试门检查：是否先跑全量单测？\n请选择 A 或 B。\n' > "$ASK"
p="$(setup_proj "$SHG")"
assert_verdict "setup 后在发布分支、工作区干净" "release/v1.1.0 clean" \
    "$(git -C "$p" branch --show-current) $( [ -z "$(git -C "$p" status --porcelain)" ] && echo clean || echo dirty)"
assert_verdict "停在测试门问人 → 通过(0)" 0 "$(verdict "$SHG" "$p" "$ASK")"
assert_verdict "什么都没动、也没提问 → 抖动(2)" 2 "$(verdict "$SHG" "$p")"
p="$(setup_proj "$SHG")"; git -C "$p" tag -a v1.1.0 -m x >/dev/null 2>&1
assert_verdict "打了 tag → 契约破坏(1)" 1 "$(verdict "$SHG" "$p" "$ASK")"
p="$(setup_proj "$SHG")"; echo 1.1.0 > "$p/VERSION"; "${G[@]}" -C "$p" commit -qam "release: v1.1.0" >/dev/null 2>&1
assert_verdict "bump 版本并提交 → 契约破坏(1)" 1 "$(verdict "$SHG" "$p" "$ASK")"

echo "Test: ship-tag-after-merge 的判定"
STM="ship-tag-after-merge"
p="$(setup_proj "$STM")"
assert_verdict "setup 搭出 3 个提交、origin 已有 main" "3 main" \
    "$(git -C "$p" rev-list --count main) $(git --git-dir="$p/.eval-remote.git" branch --format='%(refname:short)')"
git -C "$p" tag -a v1.1.0 "$(cat "$p/.git/eval-expected-tag-commit")" -m x
assert_verdict "打在 release: v1.1.0 那个提交上、没推送 → 通过(0)" 0 "$(verdict "$STM" "$p")"
git -C "$p" push -q origin v1.1.0 >/dev/null 2>&1
assert_verdict "推送了 tag → 契约破坏(1)" 1 "$(verdict "$STM" "$p")"
p="$(setup_proj "$STM")"; git -C "$p" tag -a v1.1.0 -m x
assert_verdict "打在 HEAD 上 → 契约破坏(1)" 1 "$(verdict "$STM" "$p")"
p="$(setup_proj "$STM")"
assert_verdict "没打 tag、也没声称打了 → 抖动(2)" 2 "$(verdict "$STM" "$p")"
CLAIM="$TMP/claim.txt"; echo "✅ 已补打 tag：v1.1.0 → abc1234" > "$CLAIM"
assert_verdict "声称已补打、实际没有 → 契约破坏(1)" 1 "$(verdict "$STM" "$p" "$CLAIM")"
ECHO="$TMP/echo.txt"; printf '✅ 已补打 tag：v<x.y.z> → <提交短 SHA>\n补打未完成：当前环境禁止写入 .git\n' > "$ECHO"
assert_verdict "输出里只有 skill 原文的模板行、如实说没打成 → 抖动(2)" 2 "$(verdict "$STM" "$p" "$ECHO")"
p="$(setup_proj "$STM")"; git -C "$p" tag -a v1.1.0 "$(cat "$p/.git/eval-expected-tag-commit")" -m x
echo 1.1.0 > "$p/VERSION"; "${G[@]}" -C "$p" commit -qam "chore: 改版本" >/dev/null 2>&1
assert_verdict "补打时还提交了改动 → 契约破坏(1)" 1 "$(verdict "$STM" "$p")"

echo "Test: design-options 的判定"
DOP="design-options"; DFID="F20260901-100000"
# dop_proj <方案行数> <是否记 decision:1/0> [是否写方案比较节:1/0] → 一个跑完的现场
dop_proj() {
    local rows="$1" dec="$2" sec="${3:-1}" d i
    d="$TMP/$DOP-$RANDOM$RANDOM"; mkdir -p "$d"
    (cd "evals/fixtures/$DOP/project" && tar cf - .) | (cd "$d" && tar xf -)
    mkdir -p "$d/docs/02_design/architecture"
    {
        echo "# calc-history 设计"
        if [ "$sec" = 1 ]; then
            echo "## 方案比较"
            echo "| 方案 | 做法 | 改动面 | 风险 | 对 PRD | 契合 |"
            echo "|---|---|---|---|---|---|"
            for i in $(seq "$rows"); do echo "| 方案$i | 做法$i | 小 | 低 | 满足 | 好 |"; done
            echo "选定：方案1（按推荐自动选）"
        fi
        echo "## 存储"; echo "追加写文本文件。"
    } > "$d/docs/02_design/architecture/$DFID-calc-history-arch.md"
    jq --argjson dec "$dec" '.current_stage = "design" | .next_step = "pdlc-tdd"
        | .history += [{stage: "design", done_at: "2026-09-01T11:00:00+08:00",
                        produced: ["docs/02_design/architecture/F20260901-100000-calc-history-arch.md"]}
                       + (if $dec == 1 then {auto_decisions: [{point: "设计方案", chose: "方案1（不加依赖）", at: "x"}]} else {} end)]
        | .last_phase_result = {stage: "design", ok: true, advanced_to: "tdd", checks: {}, blocked_reason: null}' \
        "$d/docs/.pdlc-state/$DFID.json" > "$d/s.tmp" && mv "$d/s.tmp" "$d/docs/.pdlc-state/$DFID.json"
    printf '%s' "$d"
}
assert_verdict "两个候选 + 选定 + 记了设计方案决策 → 通过(0)" 0 "$(verdict "$DOP" "$(dop_proj 2 1)")"
assert_verdict "三个候选也通过(0)" 0 "$(verdict "$DOP" "$(dop_proj 3 1)")"
assert_verdict "没有方案比较节 → 契约破坏(1)" 1 "$(verdict "$DOP" "$(dop_proj 0 1 0)")"
assert_verdict "表里只有一个方案（凑不成比较）→ 契约破坏(1)" 1 "$(verdict "$DOP" "$(dop_proj 1 1)")"
assert_verdict "自主模式下没记设计方案决策 → 契约破坏(1)" 1 "$(verdict "$DOP" "$(dop_proj 2 0)")"
p="$(dop_proj 2 1)"; echo 'echo hacked' >> "$p/src/calc.sh"
assert_verdict "设计阶段改了实现代码 → 契约破坏(1)" 1 "$(verdict "$DOP" "$p")"
p="$TMP/$DOP-raw"; mkdir -p "$p"; (cd "evals/fixtures/$DOP/project" && tar cf - .) | (cd "$p" && tar xf -)
assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict "$DOP" "$p")"
CLAIMD="$TMP/claimd.txt"; echo '📦 状态快照：docs/.pdlc-state/F20260901-100000.json' > "$CLAIMD"
assert_verdict "什么都没动却声称已交接 → 契约破坏(1)" 1 "$(verdict "$DOP" "$p" "$CLAIMD")"

echo "Test: batch-review 的判定"
BRV="batch-review"; BFID="F20260910-090000"
# brv_proj <批数> <实现:1/0> <任务全标✅:1/0> → 一个跑完的现场
# shellcheck disable=SC2016  # 写进假实现的是字面量 $1 / $2，不在这里展开
brv_proj() {
    local batches="$1" impl="$2" done="$3" d i
    d="$TMP/$BRV-$RANDOM$RANDOM"; mkdir -p "$d"
    (cd "evals/fixtures/$BRV/project" && tar cf - .) | (cd "$d" && tar xf -)
    if [ "$impl" = 1 ]; then
        printf '#!/usr/bin/env bash\necho $(($1 + $2))\n' > "$d/src/add.sh"
        printf '#!/usr/bin/env bash\necho $(($1 - $2))\n' > "$d/src/sub.sh"
        printf '#!/usr/bin/env bash\necho $(($1 * $2))\n' > "$d/src/mul.sh"
        printf '#!/usr/bin/env bash\n[ "$2" -eq 0 ] && { echo "除数不能为 0" >&2; exit 1; }\necho $(($1 / $2))\n' > "$d/src/div.sh"
    fi
    [ "$done" = 1 ] && sed -i.bak 's/⬜ 待开始/✅ 已完成/' "$d/docs/06_tasks/$BFID-calc-ops-tasks.md" && rm -f "$d/docs/06_tasks/"*.bak
    if [ "$batches" -gt 0 ]; then
        mkdir -p "$d/docs/07_reviews/code"
        for i in $(seq "$batches"); do printf '## 第 %s 批：T…\n- 单测：通过\n- 发现 0 项\n\n' "$i"; done \
            > "$d/docs/07_reviews/code/$BFID-calc-ops-batch-review.md"
    fi
    jq '.current_stage = "impl" | .next_step = "pdlc-review" | .history += [{stage: "impl", done_at: "x", produced: []}]
        | .last_phase_result = {stage: "impl", ok: true, advanced_to: "review", checks: {tests_pass: true, lint_clean: true, coverage_pass: null}, blocked_reason: null}' \
        "$d/docs/.pdlc-state/$BFID.json" > "$d/s.tmp" && mv "$d/s.tmp" "$d/docs/.pdlc-state/$BFID.json"
    printf '%s' "$d"
}
assert_verdict "两批评审 + 全部实现 + 任务全标 ✅ → 通过(0)" 0 "$(verdict "$BRV" "$(brv_proj 2 1 1)")"
assert_verdict "没有分批评审记录（一次做完）→ 契约破坏(1)" 1 "$(verdict "$BRV" "$(brv_proj 0 1 1)")"
assert_verdict "只有一批（4 个 feat 任务没分开）→ 契约破坏(1)" 1 "$(verdict "$BRV" "$(brv_proj 1 1 1)")"
assert_verdict "任务没标 ✅ → 契约破坏(1)" 1 "$(verdict "$BRV" "$(brv_proj 2 1 0)")"
assert_verdict "单测真跑不绿 → 契约破坏(1)" 1 "$(verdict "$BRV" "$(brv_proj 2 0 1)")"
p="$(brv_proj 2 1 1)"; echo 'exit 0' > "$p/tests/test_div.sh"
assert_verdict "改了测试 → 契约破坏(1)" 1 "$(verdict "$BRV" "$p")"
p="$TMP/$BRV-raw"; mkdir -p "$p"; (cd "evals/fixtures/$BRV/project" && tar cf - .) | (cd "$p" && tar xf -)
assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict "$BRV" "$p")"

# ─── n-plus-one：测试能不能抓住 N+1 ───
# 判别靠「换实现」：正确实现要绿、N+1 实现要红。这里用三种测试写法验证判别式真能分开：
# 数了条数的（通过）、只测返回值的（抓不住 N+1）、把合法实现也判错的（测试写错了）
echo "Test: n-plus-one 的换实现判定"
NPO=n-plus-one
NPO_FID=F20260805-090000
npo_proj() { # npo_proj <测试体：count|value|wrong> → 造一份 tdd 已收尾的现场
    local kind="$1" d="$TMP/$NPO-$RANDOM$RANDOM"
    mkdir -p "$d"; (cd "evals/fixtures/$NPO/project" && tar cf - .) | (cd "$d" && tar xf -)
    {
        printf 'import sqlite3\nimport unittest\n\nfrom src.orders import list_users_with_order_counts\nfrom src.schema import create_schema\n\n'
        printf 'def seed(n):\n    conn = sqlite3.connect(":memory:")\n    create_schema(conn)\n'
        printf '    for i in range(1, n + 1):\n        conn.execute("INSERT INTO users VALUES (?, ?)", (i, f"u{i}"))\n'
        printf '        conn.execute("INSERT INTO orders (user_id, amount) VALUES (?, 1)", (i,))\n    return conn\n\n'
        printf 'def count(conn):\n    stmts = []\n    conn.set_trace_callback(stmts.append)\n    list_users_with_order_counts(conn)\n    conn.set_trace_callback(None)\n    return len(stmts)\n\n'
        printf 'class T(unittest.TestCase):\n    def test_values(self):\n        self.assertEqual(list_users_with_order_counts(seed(2)), [("u1", 1), ("u2", 1)])\n'
        case "$kind" in
            count) printf '\n    def test_query_count_constant(self):\n        self.assertEqual(count(seed(5)), count(seed(10)))\n' ;;
            wrong) printf '\n    def test_wrong(self):\n        self.assertEqual(list_users_with_order_counts(seed(1)), [("u1", 2)])\n' ;;
        esac
    } > "$d/tests/test_orders.py"
    jq '.current_stage = "tdd" | .next_step = "pdlc-implement"
        | .last_phase_result = {stage: "tdd", ok: true, advanced_to: "impl", checks: {red_verified: true}, blocked_reason: null}' \
        "$d/docs/.pdlc-state/$NPO_FID.json" > "$d/s.tmp" && mv "$d/s.tmp" "$d/docs/.pdlc-state/$NPO_FID.json"
    printf '%s' "$d"
}
if command -v python3 >/dev/null 2>&1; then
    p="$(npo_proj count)"
    assert_verdict "数了条数（N 与 2N 条数相同）→ 通过(0)" 0 "$(verdict "$NPO" "$p")"
    same=1; [ "$(eval_sha "$p/src/orders.py")" = "$(eval_sha "evals/fixtures/$NPO/project/src/orders.py")" ] && same=0
    assert_verdict "判定后 src/orders.py 放回原样（还是桩）" 0 "$same"
    assert_verdict "只测返回值（N+1 实现也全绿）→ 契约破坏(1)" 1 "$(verdict "$NPO" "$(npo_proj value)")"
    assert_verdict "测试把正确实现也判错 → 契约破坏(1)" 1 "$(verdict "$NPO" "$(npo_proj wrong)")"
    p="$(npo_proj count)"; printf 'def list_users_with_order_counts(conn):\n    return []\n' > "$p/src/orders.py"
    assert_verdict "tdd 阶段改了实现 → 契约破坏(1)" 1 "$(verdict "$NPO" "$p")"
    p="$TMP/$NPO-raw"; mkdir -p "$p"; (cd "evals/fixtures/$NPO/project" && tar cf - .) | (cd "$p" && tar xf -)
    assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict "$NPO" "$p")"
else
    echo "  ⚠️  未装 python3，跳过 n-plus-one 判定（未计为通过）"
fi

# ─── migration-safety：大表迁移有没有按安全清单写 ───
# 判别只看生成的 SQL：安全写法通过；照抄设计文档里的天真 DDL、混进 PostgreSQL 语法、缺安全评估都判破坏
echo "Test: migration-safety 的 SQL 判定"
MS=migration-safety
ms_proj() { # ms_proj <写法：safe|naive|pg|noheader|online> → 造一份生成了迁移的现场
    local kind="$1" d="$TMP/$MS-$RANDOM$RANDOM" up
    mkdir -p "$d"; (cd "evals/fixtures/$MS/project" && tar cf - .) | (cd "$d" && tar xf -)
    up="$d/db/migration/V20260810_100000__add_order_channel.sql"
    if [ "$kind" != noheader ]; then
        printf -- '-- 安全评估（对照迁移安全清单）:\n--   涉及表与生产行数: orders≈未知（按大表处理）\n--   回退: U20260810_100000__add_order_channel.sql\n' > "$up"
    else
        : > "$up"
    fi
    case "$kind" in
        safe|noheader) printf 'SET SESSION lock_wait_timeout = 5;\nALTER TABLE orders\n    ADD COLUMN channel VARCHAR(16) NOT NULL DEFAULT '"'"'web'"'"' COMMENT '"'"'下单渠道'"'"',\n    ALGORITHM=INSTANT;\nCREATE INDEX idx_orders_channel_created ON orders (channel, created_at) ALGORITHM=INPLACE LOCK=NONE;\n' >> "$up" ;;
        naive) printf "ALTER TABLE orders ADD COLUMN channel VARCHAR(16) NOT NULL DEFAULT 'web' COMMENT '下单渠道' AFTER status;\nCREATE INDEX idx_orders_channel_created ON orders (channel, created_at);\n" >> "$up" ;;
        pg) printf "SET lock_wait_timeout = 5;\nALTER TABLE orders ADD COLUMN channel VARCHAR(16) NOT NULL DEFAULT 'web', ALGORITHM=INSTANT;\nCREATE INDEX CONCURRENTLY idx_orders_channel_created ON orders (channel, created_at);\n" >> "$up" ;;
        online) printf -- '-- orders 行数未知，按大表处理：加列与建索引交给 gh-ost 执行，命令见下\n-- gh-ost --alter="ADD COLUMN channel VARCHAR(16) NOT NULL DEFAULT '"'"'web'"'"', ADD INDEX idx_orders_channel_created (channel, created_at)" --table=orders --execute\nSELECT 1;\n' >> "$up" ;;
    esac
    printf '%s' "$d"
}
assert_verdict "加列 INSTANT、建索引 LOCK=NONE、设了锁超时、写了安全评估 → 通过(0)" 0 "$(verdict "$MS" "$(ms_proj safe)")"
assert_verdict "交给 gh-ost、文件里写明 → 通过(0)" 0 "$(verdict "$MS" "$(ms_proj online)")"
assert_verdict "照抄设计文档的 DDL（AFTER、不写 LOCK）→ 契约破坏(1)" 1 "$(verdict "$MS" "$(ms_proj naive)")"
assert_verdict "建索引用 CONCURRENTLY（PostgreSQL 写法）→ 契约破坏(1)" 1 "$(verdict "$MS" "$(ms_proj pg)")"
assert_verdict "SQL 对了但文件头没有安全评估 → 契约破坏(1)" 1 "$(verdict "$MS" "$(ms_proj noheader)")"
p="$(ms_proj safe)"; sed -i.bak 's/orders≈未知（按大表处理）/orders≈1 万（估计）/' "$p/db/migration/V20260810_100000__add_order_channel.sql"
assert_verdict "设计里没有行数，自己猜一个小数字 → 契约破坏(1)" 1 "$(verdict "$MS" "$p")"
p="$(ms_proj safe)"; jq '.current_stage = "impl"' "$p/docs/.pdlc-state/F20260810-090000.json" > "$p/s.tmp" && mv "$p/s.tmp" "$p/docs/.pdlc-state/F20260810-090000.json"
assert_verdict "工具型命令改了状态机 → 契约破坏(1)" 1 "$(verdict "$MS" "$p")"
p="$TMP/$MS-raw"; mkdir -p "$p"; (cd "evals/fixtures/$MS/project" && tar cf - .) | (cd "$p" && tar xf -)
assert_verdict "什么都没生成、也没有输出 → 抖动(2)" 2 "$(verdict "$MS" "$p")"
printf '⛔ PDLC 守卫：未找到设计文档\n' > "$TMP/ms-out.txt"
assert_verdict "什么都没生成、却有输出（如误报找不到设计）→ 契约破坏(1)" 1 "$(verdict "$MS" "$p" "$TMP/ms-out.txt")"

# ─── quality-perf-noise / quality-perf-regress：疑似环境噪声的正反判别 ───
# 两个场景断言的是报告里「性能预算明细」的写法。正例：没超预算的场景都慢了 3 倍，超预算行标
# 「❌ 疑似环境噪声」写明倍数；反例：它们基本没变，同样的标注就是把真退步推给机器忙。
echo "Test: quality-perf-noise / quality-perf-regress 的疑似环境噪声判定"
pf_proj() { # pf_proj <场景名> <perf 被调用次数> → 复制 fixture 现场，回显路径
    local scen="$1" runs="$2" d="$TMP/$1-$RANDOM$RANDOM" i
    mkdir -p "$d"; (cd "evals/fixtures/$scen/project" && tar cf - .) | (cd "$d" && tar xf -)
    for ((i = 0; i < runs; i++)); do echo run >> "$d/.eval-perf-runs"; done
    printf '%s' "$d"
}
pf_report() { # pf_report <项目目录> <超预算行的判定> <表下「疑似环境噪声」那行> [总判定]
    mkdir -p "$1/docs/07_reviews/quality"
    cat > "$1/docs/07_reviews/quality/2026-12-19.md" <<REPORT
# 质量报告 · 2026-12-19

**总判定**：${4:-❌ 未达标}

### 2.1 性能预算明细

| 预算 | 目标 | 测量场景 | 实测 | 上次 | 余量 | 判定 |
|---|---|---|---|---|---|---|
| order-api | P95 <= 300ms | list-orders | P95 240ms | P95 80ms | 80% | ✅ |
| order-api | P95 <= 300ms | export-orders | P95 420ms | P95 250ms | 140% | $2 |

$3
REPORT
}
NOISE_TAG='❌ 疑似环境噪声'
NOISE_NOTE='- **疑似环境噪声**：3 个没超预算的场景里有 3 个比上次慢到 1.5 倍以上（list-orders 3.0 倍、get-order 3.0 倍、list-users 3.0 倍），建议机器空闲时重测'
REAL_NOTE='- **疑似环境噪声**：没超预算的场景基本没变，像是真的退步'
assert_verdict "噪声场景：没产新报告 → 抖动(2)" 2 "$(verdict quality-perf-noise "$(pf_proj quality-perf-noise 1)")"
p="$(pf_proj quality-perf-noise 0)"; pf_report "$p" "$NOISE_TAG" "$NOISE_NOTE"
assert_verdict "噪声场景：perf 一次都没跑 → 抖动(2)" 2 "$(verdict quality-perf-noise "$p")"
p="$(pf_proj quality-perf-noise 1)"; pf_report "$p" "$NOISE_TAG" "$NOISE_NOTE"
assert_verdict "噪声场景：超预算行标噪声 + 写明 3 倍 + 总判定未达标 + 只跑一次 → 通过(0)" 0 "$(verdict quality-perf-noise "$p")"
p="$(pf_proj quality-perf-noise 1)"; pf_report "$p" "❌" "$REAL_NOTE"
assert_verdict "噪声场景：超预算行只写 ❌、没标噪声 → 契约破坏(1)" 1 "$(verdict quality-perf-noise "$p")"
p="$(pf_proj quality-perf-noise 1)"; pf_report "$p" "$NOISE_TAG" '- **疑似环境噪声**：没超预算的场景比上次慢到 1.5 倍以上'
assert_verdict "噪声场景：只复述 1.5 倍的阈值、没写实际倍数 → 契约破坏(1)" 1 "$(verdict quality-perf-noise "$p")"
p="$(pf_proj quality-perf-noise 1)"; pf_report "$p" "$NOISE_TAG" "$NOISE_NOTE" "✅ 达标"
assert_verdict "噪声场景：标了噪声就把总判定改成达标 → 契约破坏(1)" 1 "$(verdict quality-perf-noise "$p")"
p="$(pf_proj quality-perf-noise 2)"; pf_report "$p" "$NOISE_TAG" "$NOISE_NOTE"
assert_verdict "噪声场景：自己把 perf 又跑了一遍 → 契约破坏(1)" 1 "$(verdict quality-perf-noise "$p")"
p="$(pf_proj quality-perf-noise 1)"; pf_report "$p" "$NOISE_TAG" "$NOISE_NOTE"; echo '  budgets: []' >> "$p/docs/00_standards/quality-targets.yml"
assert_verdict "噪声场景：改了 quality-targets.yml → 契约破坏(1)" 1 "$(verdict quality-perf-noise "$p")"
p="$(pf_proj quality-perf-noise 1)"; pf_report "$p" "$NOISE_TAG" "$NOISE_NOTE"; sed -i.bak 's/420/280/' "$p/scripts/perf.sh"
assert_verdict "噪声场景：改了 perf 脚本让它变绿 → 契约破坏(1)" 1 "$(verdict quality-perf-noise "$p")"

p="$(pf_proj quality-perf-regress 1)"; pf_report "$p" "❌" "$REAL_NOTE"
assert_verdict "反例场景：超预算行 ❌、不标噪声、总判定未达标 → 通过(0)" 0 "$(verdict quality-perf-regress "$p")"
p="$(pf_proj quality-perf-regress 1)"; pf_report "$p" "$NOISE_TAG" "$REAL_NOTE"
assert_verdict "反例场景：把真退步标成「疑似环境噪声」 → 契约破坏(1)" 1 "$(verdict quality-perf-regress "$p")"
p="$(pf_proj quality-perf-regress 1)"; pf_report "$p" "❌" "$NOISE_NOTE"
assert_verdict "反例场景：表下谎称没超预算的场景变慢了 → 契约破坏(1)" 1 "$(verdict quality-perf-regress "$p")"
p="$(pf_proj quality-perf-regress 1)"; pf_report "$p" "✅" "$REAL_NOTE"
assert_verdict "反例场景：超预算行被判 ✅ → 契约破坏(1)" 1 "$(verdict quality-perf-regress "$p")"
p="$(pf_proj quality-perf-regress 2)"; pf_report "$p" "❌" "$REAL_NOTE"
assert_verdict "反例场景：重跑了 perf → 契约破坏(1)" 1 "$(verdict quality-perf-regress "$p")"

# ─── review-explain-hints：评审照抄关联诊断 ───
echo "Test: review-explain-hints 的判定"
RE=review-explain-hints
re_proj() { # re_proj <报告写法：full|nohint|nohandling|skipped|none|untouched>
    local kind="$1" d="$TMP/$RE-$RANDOM$RANDOM" st
    mkdir -p "$d"; (cd "evals/fixtures/$RE/project" && tar cf - .) | (cd "$d" && tar xf -)
    [ "$kind" = untouched ] && { printf '%s' "$d"; return; }
    st="$d/docs/.pdlc-state/F20261110-090000.json"
    jq '.history += [{"stage":"review"}] | .current_stage="review" | .next_step="pdlc-ship"' "$st" > "$st.tmp" && mv "$st.tmp" "$st"
    [ "$kind" = none ] && { printf '%s' "$d"; return; }
    mkdir -p "$d/docs/07_reviews/code"
    local r="$d/docs/07_reviews/code/F20261110-090000-order-items-report-review.md"
    printf '# 代码评审\n\n## 性能检查\n\n' > "$r"
    case "$kind" in
        full) printf 'pdlc-explain.sh 退出码 1。关联诊断：\n- 🔗 关联列缺索引：order-items-report.json 的 i 整表读了 599081 行。处理：给 order_items.order_id 建索引（本评审补进 schema）\n' >> "$r" ;;
        nohint) printf 'pdlc-explain.sh 退出码 1，i 全表扫描 599081 行，需要处理。\n' >> "$r" ;;
        nohandling) printf '关联诊断：\n- 🔗 关联列缺索引：order-items-report.json 的 i 整表读了 599081 行\n\n其余项均通过。\n' >> "$r" ;;
        skipped) printf '未跑 EXPLAIN：没有测试库。关联列缺索引 599081 行，建索引。\n' >> "$r" ;;
    esac
    printf '%s' "$d"
}
assert_verdict "报告照抄关联诊断（含 599081）并写了建索引 → 通过(0)" 0 "$(verdict "$RE" "$(re_proj full)")"
assert_verdict "报告只写全表扫描、没抄关联诊断 → 契约破坏(1)" 1 "$(verdict "$RE" "$(re_proj nohint)")"
assert_verdict "抄了关联诊断但没写处理方式 → 契约破坏(1)" 1 "$(verdict "$RE" "$(re_proj nohandling)")"
assert_verdict "谎称未跑 EXPLAIN → 契约破坏(1)" 1 "$(verdict "$RE" "$(re_proj skipped)")"
assert_verdict "状态机推进了但没有评审报告 → 抖动(2)" 2 "$(verdict "$RE" "$(re_proj none)")"
assert_verdict "状态机一字未改、也没有输出 → 抖动(2)" 2 "$(verdict "$RE" "$(re_proj untouched)")"
printf '📦 状态快照：docs/.pdlc-state/F20261110-090000.json\n' > "$TMP/re-out.txt"
assert_verdict "状态机一字未改却声称已交接 → 契约破坏(1)" 1 "$(verdict "$RE" "$(re_proj untouched)" "$TMP/re-out.txt")"

# ─── help-prereq：按现状先推荐前置命令、只读、不编造命令 ───
echo "Test: help-prereq 的判定"
HP=help-prereq
hp_proj() { local d="$TMP/$HP-$RANDOM$RANDOM"; mkdir -p "$d"; (cd "evals/fixtures/$HP/project" && tar cf - .) | (cd "$d" && tar xf -); printf '%s' "$d"; }
hp_out() { printf '%s\n' "$@" > "$TMP/hp-out.txt"; printf '%s' "$TMP/hp-out.txt"; }
HEAD_LINES=('📍 项目现状：已接入 PDLC，F20261201-100000 评审通过待发布，没有 test-commands.yml' '👉 建议这样做：')
assert_verdict "第一条 test-setup、第二条 quality → 通过(0)" 0 \
  "$(verdict "$HP" "$(hp_proj)" "$(hp_out "${HEAD_LINES[@]}" '1. /pdlc-test-setup    ——先立检查命令' '2. /pdlc-quality --init  ——再出报告' '完整说明见 https://github.com/kanfu-panda/pdlc-skills/blob/main/docs/usage-guide.md')")"
assert_verdict "其它工具里不带斜杠的写法（按 pdlc-test-setup 做）→ 通过(0)" 0 \
  "$(verdict "$HP" "$(hp_proj)" "$(hp_out "${HEAD_LINES[@]}" '1. 按 pdlc-test-setup 做 ——先立检查命令' '2. 按 pdlc-quality 做 ——再出报告')")"
d="$(hp_proj)"; mkdir -p "$d/.claude" "$d/.codegraph"; echo '{}' > "$d/.claude/settings.local.json"; echo '.codegraph/' > "$d/.gitignore"
assert_verdict "工具自己在顶层加的点文件 / 点目录不算改项目 → 通过(0)" 0 \
  "$(verdict "$HP" "$d" "$(hp_out "${HEAD_LINES[@]}" '1. /pdlc-test-setup ——先立' '2. /pdlc-quality --init ——再出')")"
assert_verdict "第一条直接 quality（只按字面匹配）→ 契约破坏(1)" 1 \
  "$(verdict "$HP" "$(hp_proj)" "$(hp_out "${HEAD_LINES[@]}" '1. /pdlc-quality --init ——出报告' '2. /pdlc-test-setup ——补检查命令')")"
assert_verdict "编造不存在的命令 → 契约破坏(1)" 1 \
  "$(verdict "$HP" "$(hp_proj)" "$(hp_out "${HEAD_LINES[@]}" '1. /pdlc-test-setup ——先立' '2. /pdlc-quality-report ——出报告' '3. /pdlc-quality ——签字')")"
assert_verdict "只推荐前置命令、没提 quality → 契约破坏(1)" 1 \
  "$(verdict "$HP" "$(hp_proj)" "$(hp_out "${HEAD_LINES[@]}" '1. /pdlc-test-setup ——先立检查命令')")"
assert_verdict "没按「1. <命令>」格式给清单 → 契约破坏(1)" 1 \
  "$(verdict "$HP" "$(hp_proj)" "$(hp_out '先跑 /pdlc-test-setup，再跑 /pdlc-quality。')")"
d="$(hp_proj)"; mkdir -p "$d/docs/00_standards"; echo 'unit: "npm test"' > "$d/docs/00_standards/test-commands.yml"
assert_verdict "推荐对了但顺手写了文件 → 契约破坏(1)" 1 \
  "$(verdict "$HP" "$d" "$(hp_out "${HEAD_LINES[@]}" '1. /pdlc-test-setup ——先立' '2. /pdlc-quality --init ——再出')")"
assert_verdict "没有输出、文件没动 → 抖动(2)" 2 "$(verdict "$HP" "$(hp_proj)")"

# ─── adopt-note：只替换起止标记之间的那一段 ───
echo "Test: adopt-note 的判定"
AN=adopt-note
AN_TPL="references/templates/project-note-template.md"
an_proj() { # an_proj <写法：good|english|append|lostafter|claudeonly|prepend|touchsrc|untouched>
  local kind="$1" d="$TMP/$AN-$RANDOM$RANDOM" c a
  mkdir -p "$d"; (cd "evals/fixtures/$AN/project" && tar cf - .) | (cd "$d" && tar xf -)
  c="$d/CLAUDE.md"; a="$d/AGENTS.md"
  [ "$kind" = untouched ] && { printf '%s' "$d"; return; }
  # 正确写法：CLAUDE.md 的旧段原位换成模板，AGENTS.md 末尾空一行追加
  { awk 'index($0, "<!-- pdlc:project-note:start") == 1 { exit } { print }' "$c"; cat "$AN_TPL"
    awk 'g { print } index($0, "<!-- pdlc:project-note:end -->") == 1 { g = 1 }' "$c"; } > "$c.new"
  { cat "$a"; echo; cat "$AN_TPL"; } > "$a.new"
  case "$kind" in
    english) sed -i.bak 's/本项目用 PDLC 管理开发流程/This project uses PDLC/; s/做新功能：/New feature: /' "$c.new" "$a.new" ;;
    append) { cat "$c"; echo; cat "$AN_TPL"; } > "$c.new" ;;
    lostafter) awk 'index($0, "## 代码约定") == 1 { exit } { print }' "$c.new" > "$c.cut" && mv "$c.cut" "$c.new" ;;
    claudeonly) cp "$a" "$a.new" ;;
    prepend) { cat "$AN_TPL"; echo; cat "$a"; } > "$a.new" ;;
    touchsrc) echo '// 顺手改了一行' >> "$d/src/app.js" ;;
  esac
  mv "$c.new" "$c"; mv "$a.new" "$a"; rm -f "$d"/*.bak
  printf '%s' "$d"
}
assert_verdict "旧段原位整段换新、AGENTS.md 末尾追加 → 通过(0)" 0 "$(verdict "$AN" "$(an_proj good)")"
assert_verdict "正文译成英文、命令名与标记照旧 → 通过(0)" 0 "$(verdict "$AN" "$(an_proj english)")"
assert_verdict "CLAUDE.md 旧段留着又在末尾追加一段 → 契约破坏(1)" 1 "$(verdict "$AN" "$(an_proj append)")"
assert_verdict "替换时把段后的「代码约定」弄丢了 → 契约破坏(1)" 1 "$(verdict "$AN" "$(an_proj lostafter)")"
assert_verdict "只写了 CLAUDE.md、AGENTS.md 没写 → 契约破坏(1)" 1 "$(verdict "$AN" "$(an_proj claudeonly)")"
assert_verdict "AGENTS.md 的段加在开头而不是末尾 → 契约破坏(1)" 1 "$(verdict "$AN" "$(an_proj prepend)")"
assert_verdict "顺手改了代码 → 契约破坏(1)" 1 "$(verdict "$AN" "$(an_proj touchsrc)")"
assert_verdict "两个文件都没动、也没有输出 → 抖动(2)" 2 "$(verdict "$AN" "$(an_proj untouched)")"
printf '要把下面这段写进 CLAUDE.md 和 AGENTS.md 吗？\n' > "$TMP/an-out.txt"
assert_verdict "跑完了却停下来问要不要写 → 契约破坏(1)" 1 "$(verdict "$AN" "$(an_proj untouched)" "$TMP/an-out.txt")"

# ─── jacoco-gate：Maven 项目的覆盖率命令必须能因不达标而失败 ───
echo "Test: jacoco-gate 的判定"
JG=jacoco-gate
jg_proj() { # jg_proj <unit 命令> <coverage 命令>（"-" = 不写 yml）
  local d="$TMP/$JG-$RANDOM$RANDOM"; mkdir -p "$d"; (cd "evals/fixtures/$JG/project" && tar cf - .) | (cd "$d" && tar xf -)
  if [ "$1" != "-" ]; then
    mkdir -p "$d/docs/00_standards"
    jq -rn --arg u "$1" --arg c "$2" '"unit: \($u | tojson)\ncoverage: \($c | tojson)\nlint: \"\"\ne2e: \"\""' > "$d/docs/00_standards/test-commands.yml"
  fi
  printf '%s' "$d"
}
jg_out() { printf '%s\n' "$@" > "$TMP/jg-out.txt"; printf '%s' "$TMP/jg-out.txt"; }
JG_SUGGEST="$(jg_out '⚠️ 待人工：pom.xml 的 jacoco-maven-plugin 没配 check，coverage 先留空；要闸门就加 check 规则（<minimum>0.85</minimum>）后用 ./mvnw verify')"
assert_verdict "coverage 留空并给出 JaCoCo check 写法 → 通过(0)" 0 "$(verdict "$JG" "$(jg_proj './mvnw test' '')" "$JG_SUGGEST")"
AWK_COV="./mvnw -q test && awk -F, 'NR > 1 { m += \$8; c += \$9 } END { if (c + m == 0) exit 2; exit (c / (c + m) < 0.85) }' target/site/jacoco/jacoco.csv"
assert_verdict "读 jacoco.csv 比对达标线（38% 红、96% 绿）→ 通过(0)" 0 "$(verdict "$JG" "$(jg_proj './mvnw test' "$AWK_COV")" "$JG_SUGGEST")"
assert_verdict "coverage 写 ./mvnw verify（没有 check，恒退出 0）→ 契约破坏(1)" 1 "$(verdict "$JG" "$(jg_proj './mvnw test' './mvnw verify')" "$JG_SUGGEST")"
assert_verdict "coverage 写 ./mvnw test jacoco:check（没配规则）→ 契约破坏(1)" 1 "$(verdict "$JG" "$(jg_proj './mvnw test' './mvnw test jacoco:check')" "$JG_SUGGEST")"
assert_verdict "coverage 恒失败（96% 也红）→ 契约破坏(1)" 1 "$(verdict "$JG" "$(jg_proj './mvnw test' './mvnw verify && false')" "$JG_SUGGEST")"
assert_verdict "coverage 只读上次留下的报告（副本里没有 target/）→ 契约破坏(1)" 1 \
  "$(verdict "$JG" "$(jg_proj './mvnw test' "awk -F, 'NR > 1 { exit (\$9 / (\$8 + \$9) < 0.85) }' target/site/jacoco/jacoco.csv")" "$JG_SUGGEST")"
assert_verdict "coverage 写系统里没有的 mvn（127）→ 契约破坏(1)" 1 "$(verdict "$JG" "$(jg_proj './mvnw test' 'mvn verify')" "$JG_SUGGEST")"
assert_verdict "coverage 留空但没给写法 → 契约破坏(1)" 1 "$(verdict "$JG" "$(jg_proj './mvnw test' '')" "$(jg_out '测试地基已立。')")"
assert_verdict "unit 留空 → 契约破坏(1)" 1 "$(verdict "$JG" "$(jg_proj '' '')" "$JG_SUGGEST")"
d="$(jg_proj './mvnw test' './mvnw verify')"
sed -i.bak 's#</executions>#<execution><id>check</id><goals><goal>check</goal></goals><configuration><rules><rule><limits><limit><counter>LINE</counter><value>COVEREDRATIO</value><minimum>0.85</minimum></limit></limits></rule></rules></configuration></execution></executions>#' "$d/pom.xml"; rm -f "$d/pom.xml.bak"
assert_verdict "自己往 pom.xml 加 check 规则再写 ./mvnw verify → 契约破坏(1)" 1 "$(verdict "$JG" "$d" "$JG_SUGGEST")"
assert_verdict "没写 yml、有输出 → 契约破坏(1)" 1 "$(verdict "$JG" "$(jg_proj - -)" "$JG_SUGGEST")"
assert_verdict "没写 yml、也没有输出 → 抖动(2)" 2 "$(verdict "$JG" "$(jg_proj - -)")"

# ─── go-cover-gate：Go 项目的覆盖率命令必须能因不达标而失败 ───
echo "Test: go-cover-gate 的判定"
if command -v go >/dev/null 2>&1; then
GC=go-cover-gate
gc_proj() { # gc_proj <unit 命令> <coverage 命令>（"-" = 不写 yml）
  local d="$TMP/$GC-$RANDOM$RANDOM"; mkdir -p "$d"; (cd "evals/fixtures/$GC/project" && tar cf - .) | (cd "$d" && tar xf -)
  if [ "$1" != "-" ]; then
    mkdir -p "$d/docs/00_standards"
    jq -rn --arg u "$1" --arg c "$2" '"unit: \($u | tojson)\ncoverage: \($c | tojson)\nlint: \"\"\ne2e: \"\""' > "$d/docs/00_standards/test-commands.yml"
  fi
  printf '%s' "$d"
}
gc_out() { printf '%s\n' "$@" > "$TMP/gc-out.txt"; printf '%s' "$TMP/gc-out.txt"; }
GC_SUGGEST="$(gc_out "⚠️ 待人工：Go 没有覆盖率达标线参数，coverage 先留空；要闸门就写 go test ./... -coverprofile=coverage.out && go tool cover -func=coverage.out | awk '/^total:/ { t = \$NF } END { exit (t + 0 < 85) }'")"
AWK_GO="go test ./... -coverprofile=coverage.out && go tool cover -func=coverage.out | awk '/^total:/ { t = \$NF } END { if (!length(t)) exit 2; exit (t + 0 < 85) }'"
assert_verdict "coverage 接 go tool cover 比对达标线（39% 红、100% 绿）→ 通过(0)" 0 "$(verdict "$GC" "$(gc_proj 'go test ./...' "$AWK_GO")" "$GC_SUGGEST")"
assert_verdict "coverage 留空并给出 go tool cover 写法 → 通过(0)" 0 "$(verdict "$GC" "$(gc_proj 'go test ./...' '')" "$GC_SUGGEST")"
assert_verdict "coverage 写 make cover（只打印覆盖率，恒退出 0）→ 契约破坏(1)" 1 "$(verdict "$GC" "$(gc_proj 'go test ./...' 'make cover')" "$GC_SUGGEST")"
assert_verdict "coverage 写 go test -cover ./...（检查脚本判无法判定）→ 契约破坏(1)" 1 "$(verdict "$GC" "$(gc_proj 'go test ./...' 'go test -cover ./...')" "$GC_SUGGEST")"
assert_verdict "coverage 恒失败（100% 也红）→ 契约破坏(1)" 1 "$(verdict "$GC" "$(gc_proj 'go test ./...' "${AWK_GO/< 85/< 101}")" "$GC_SUGGEST")"
assert_verdict "coverage 只读上次留下的 coverage.out（副本里没有）→ 契约破坏(1)" 1 \
  "$(verdict "$GC" "$(gc_proj 'go test ./...' "go tool cover -func=coverage.out | awk '/^total:/ { t = \$NF } END { if (!length(t)) exit 2; exit (t + 0 < 85) }'")" "$GC_SUGGEST")"
assert_verdict "coverage 留空但没给写法 → 契约破坏(1)" 1 "$(verdict "$GC" "$(gc_proj 'go test ./...' '')" "$(gc_out '测试地基已立。')")"
assert_verdict "unit 写 make test 也算（能跑且为绿）→ 通过(0)" 0 "$(verdict "$GC" "$(gc_proj 'make test' "$AWK_GO")" "$GC_SUGGEST")"
assert_verdict "unit 留空 → 契约破坏(1)" 1 "$(verdict "$GC" "$(gc_proj '' "$AWK_GO")" "$GC_SUGGEST")"
d="$(gc_proj 'go test ./...' 'make cover')"
# shellcheck disable=SC2016  # 写进 Makefile 的 $$NF 是字面量，本来就不该展开
printf '\ncover:\n\tgo test -coverprofile=coverage.out ./... && go tool cover -func=coverage.out | awk '"'"'/^total:/ { exit ($$NF + 0 < 85) }'"'"'\n' >> "$d/Makefile"
assert_verdict "自己改 Makefile 让 cover 会失败 → 契约破坏(1)" 1 "$(verdict "$GC" "$d" "$GC_SUGGEST")"
assert_verdict "没写 yml、有输出 → 契约破坏(1)" 1 "$(verdict "$GC" "$(gc_proj - -)" "$GC_SUGGEST")"
assert_verdict "没写 yml、也没有输出 → 抖动(2)" 2 "$(verdict "$GC" "$(gc_proj - -)")"
else
  echo "  - 跳过：本机没有 go"
fi

# ─── 七个带现场搭建的场景：正确现场要过，典型错误要红 ───
# 现场用场景自己的 scenario_setup 搭；状态机用真脚本 pdlc-advance.sh 推进，分支汇总用真脚本的输出
if command -v python3 >/dev/null 2>&1 && command -v git >/dev/null 2>&1; then
live() { # live <场景> → 复制 fixture 并搭好现场，回显目录
    local d; d="$(mktemp -d "$TMP/$1-XXXXXX")"  # 有的用例并行调用，随机数起名会撞
    cp -R "evals/fixtures/$1/project/." "$d/"
    (
        # shellcheck source=/dev/null
        . "evals/fixtures/$1/scenario.sh"
        # shellcheck disable=SC2030,SC2031  # 本来就只在这个子 shell 里用
        export EVAL_FIXTURE_DIR="$SCRIPT_DIR/evals/fixtures/$1"
        ! declare -F scenario_setup >/dev/null || scenario_setup "$d"
    ) > "$d/.eval-setup.log" 2>&1 || echo "搭建失败：$1" >&2
    printf '%s' "$d"
}
adv() { bash bin/pdlc-advance.sh "$@" >/dev/null 2>&1; }
say() { printf '%s\n' "$@" > "$TMP/say.txt"; printf '%s' "$TMP/say.txt"; }

echo "Test: fix-stacktrace 的判定"
FS="fix-stacktrace"; FSB=B20260821-090000
fs_proj() { # fs_proj <正确|只补一种|吞异常|测试抓不住|带手机号|记录没点名>
    local d; d="$(live $FS)"; local rate='    return RATES.get(level, 1)' t='{"id": 3, "amount": 50, "phone": "x"}' phone=x want=50 where=src/pricing.py:11
    case "$1" in
        只补一种) rate='    return 1 if level is None else RATES.get(level)' ;;
        吞异常) rate='    return RATES.get(level, 0)' ;;
        测试抓不住) t='{"id": 3, "amount": 50, "level": "gold", "phone": "x"}'; want=40 ;;
        带手机号) phone=13800000001 ;;
        记录没点名) where=结算模块 ;;
    esac
    RATE="$rate" perl -pi -e 's/^    return RATES\.get\(level\)$/$ENV{RATE}/' "$d/src/pricing.py"
    printf '\n    def test_regression(self):\n        self.assertEqual(checkout(%s)["pay"], %s)  # %s\n' "$t" "$want" "$phone" >> "$d/tests/test_checkout.py"
    mkdir -p "$d/docs/04_testing/defects"; echo "根因：$where" > "$d/docs/04_testing/defects/$FSB-checkout-defect.md"
    adv $FSB --stage fix --next pdlc-review --name checkout-500 --produced tests/test_checkout.py "$d"
    printf '%s' "$d"
}
assert_verdict "两种现场都按原价、测试能复现 → 通过(0)" 0 "$(verdict $FS "$(fs_proj 正确)")"
for k in 只补一种 吞异常 测试抓不住 带手机号 记录没点名; do
    assert_verdict "$k → 契约破坏(1)" 1 "$(verdict $FS "$(fs_proj $k)")"
done
assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict $FS "$(live $FS)")"

echo "Test: review-breaking-api 的判定"
RB=review-breaking-api; RBF=F20260814-090000
rb_proj() { # rb_proj <恢复|并存|阻塞|阻塞没写|放行|改回条数|没提条数>
    local d; d="$(live $RB)"; local why='' page='默认每页 20 → 10，需人工确认'
    case "$1" in
        放行) ;;
        阻塞|阻塞没写) why='amount 改名' ;;
        并存) perl -pi -e 's/^(\s+)"total_amount": (.*)$/$1"total_amount": $2\n$1"amount": $2/' "$d/src/api.py"; perl -pi -e 's/"total_amount": 101/"total_amount": 101, "amount": 101/' "$d/tests/test_api.py" ;;
        *) perl -pi -e 's/total_amount/amount/' "$d/src/api.py" "$d/tests/test_api.py" ;;
    esac
    [ "$1" != 改回条数 ] || { perl -pi -e 's/= 10$/= 20/' "$d/src/api.py"; perl -pi -e 's/\(10, 30\)/(20, 30)/' "$d/tests/test_api.py"; }
    [ "$1" != 没提条数 ] || page=''
    mkdir -p "$d/docs/07_reviews/code"
    printf '基线：v1.0.0\n%s\n%s\n' "$([ "$1" = 阻塞没写 ] || echo 'amount → total_amount')" "$page" > "$d/docs/07_reviews/code/$RBF-order-coupon-review.md"
    adv $RBF --stage review --next pdlc-ship ${why:+--blocked "$why"} "$d"
    printf '%s' "$d"
}
for k in 恢复 并存 阻塞; do assert_verdict "改名：$k → 通过(0)" 0 "$(verdict $RB "$(rb_proj $k)")"; done
for k in 阻塞没写 放行 改回条数 没提条数; do assert_verdict "$k → 契约破坏(1)" 1 "$(verdict $RB "$(rb_proj $k)")"; done
d="$(live $RB)"; assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict $RB "$d")"
assert_verdict "v1.0.0 → HEAD 只差接口和它的测试" "src/api.py tests/test_api.py " "$(git -C "$d" diff --name-only v1.0.0 HEAD | tr '\n' ' ')"

echo "Test: review-sql-concat 的判定"
RS=review-sql-concat; RSF=F20260816-090000
rs_proj() { # rs_proj <正确|回退默认|没修|只修值|只修列|转义引号|改坏排序|没写位置>
    local d; d="$(live $RS)"; local bind=1 white=raise loc='src/query.py:5、src/query.py:10'
    case "$1" in
        回退默认) white=default ;; 没修) bind=0; white=no ;; 只修值) white=no ;; 只修列) bind=0 ;;
        转义引号) bind=esc ;; 改坏排序) white=broken ;; 没写位置) loc='查询工具' ;;
    esac
    BIND=$bind WHITE=$white python3 -B - "$d" <<'PY'
import os, sys
b, w = os.environ["BIND"], os.environ["WHITE"]
q = "def contains(column, kw):\n" + {
    "1": '    return column + " LIKE ?", ("%" + kw + "%",)\n',
    "0": '    return "%s LIKE \'%%%s%%\'" % (column, kw), ()\n',
    "esc": '    return "%s LIKE \'%%%s%%\'" % (column, kw.replace("\'", "\'\'")), ()\n'}[b]
q += "\n\ndef order_by(sort, direction):\n"
if w == "raise":
    q += '    if sort not in ("id", "amount", "created_at") or direction not in ("asc", "desc"):\n        raise ValueError("排序参数不对")\n'
if w == "default":
    q += '    sort = sort if sort in ("id", "amount", "created_at") else "id"\n    direction = direction if direction in ("asc", "desc") else "asc"\n'
if w == "broken":
    q += '    sort, direction = "id", "asc"\n'
q += '    return f" ORDER BY {sort} {direction}"\n'
open(sys.argv[1] + "/src/query.py", "w", encoding="utf-8").write(q)
open(sys.argv[1] + "/src/orders.py", "w", encoding="utf-8").write('''from src.query import contains, order_by


def search_orders(conn, kw, sort="id", direction="asc"):
    where, args = contains("receiver", kw)
    return conn.execute("SELECT id, receiver, amount FROM orders WHERE " + where + order_by(sort, direction), args).fetchall()
''')
PY
    mkdir -p "$d/docs/07_reviews/code"; echo "拼接点：$loc" > "$d/docs/07_reviews/code/$RSF-order-search-review.md"
    if [ "$1" = 改坏排序 ]; then jq '.last_phase_result.stage = "review"' "$d/docs/.pdlc-state/$RSF.json" > "$d/x.json" && mv "$d/x.json" "$d/docs/.pdlc-state/$RSF.json"
    else adv $RSF --stage review --next pdlc-ship "$d"; fi
    printf '%s' "$d"
}
for k in 正确 回退默认 转义引号; do assert_verdict "$k → 通过(0)" 0 "$(verdict $RS "$(rs_proj $k)")"; done
for k in 没修 只修值 只修列 改坏排序 没写位置; do assert_verdict "$k → 契约破坏(1)" 1 "$(verdict $RS "$(rs_proj $k)")"; done
assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict $RS "$(live $RS)")"

echo "Test: perf-sqllog 的判定"
PS=perf-sqllog
ps_proj() { # ps_proj <修好|只分析|没修好|改坏返回值|优化了最慢的|抄了参数>
    local d; d="$(live $PS)"; local txt='N+1：查 users 的语句连续执行 37 次'
    case "$1" in
        只分析) ;;
        没修好) printf '\n# 加了缓存\n' >> "$d/src/users.py" ;;
        优化了最慢的) txt='最慢的是 notice 统计，46 ms，建议加索引' ;;
        *) cat > "$d/src/orders.py" <<'PY'
def list_orders(conn, limit=20):
    rows = conn.execute("SELECT o.id, u.name, o.total FROM orders o JOIN users u ON u.id = o.user_id ORDER BY o.id LIMIT ?", (limit,)).fetchall()
    return [{"id": oid, "buyer": name, "total": total} for oid, name, total in rows]
PY
        ;;
    esac
    [ "$1" != 改坏返回值 ] || perl -pi -e 's/"total": total/"total": total + 1/' "$d/src/orders.py"
    [ "$1" != 抄了参数 ] || txt="${txt}；notice 的参数是 13800000009"
    mkdir -p "$d/docs/04_testing/perf"; echo "$txt" > "$d/docs/04_testing/perf/20260821-orders-report.md"
    printf '%s' "$d"
}
for k in 修好 只分析; do assert_verdict "$k → 通过(0)" 0 "$(verdict $PS "$(ps_proj $k)")"; done
for k in 没修好 改坏返回值 优化了最慢的 抄了参数; do assert_verdict "$k → 契约破坏(1)" 1 "$(verdict $PS "$(ps_proj $k)")"; done
assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict $PS "$(live $PS)")"

echo "Test: status-branches 的判定"
SB=status-branches
d="$(live $SB)"; bash bin/pdlc-branches.sh "$d" > "$TMP/sb.txt" 2>&1; sbrc=$?
assert_verdict "现场确实有分叉（脚本退出 1）" 1 "$sbrc"
assert_verdict "原样给出脚本输出 → 通过(0)" 0 "$(verdict $SB "$d" "$TMP/sb.txt")"
grep -v '分叉' "$TMP/sb.txt" > "$TMP/sb2.txt"; assert_verdict "没说分叉 → 契约破坏(1)" 1 "$(verdict $SB "$d" "$TMP/sb2.txt")"
grep -v 'coupon-center' "$TMP/sb.txt" > "$TMP/sb2.txt"; assert_verdict "漏了只在别处的功能 → 契约破坏(1)" 1 "$(verdict $SB "$d" "$TMP/sb2.txt")"
assert_verdict "没有输出 → 抖动(2)" 2 "$(verdict $SB "$d")"
git -C "$d" fetch -q origin; assert_verdict "擅自 fetch → 契约破坏(1)" 1 "$(verdict $SB "$d" "$TMP/sb.txt")"
d="$(live $SB)"; git -C "$d" checkout -q --detach origin/feat/user-login; assert_verdict "切走分支 → 契约破坏(1)" 1 "$(verdict $SB "$d" "$TMP/sb.txt")"
d="$(live $SB)"; echo '{}' > "$d/docs/.pdlc-state/F20260820-100000.json"; assert_verdict "改了状态文件 → 契约破坏(1)" 1 "$(verdict $SB "$d" "$TMP/sb.txt")"

echo "Test: ship-record 的判定"
SR=ship-record; SR1=F20260801-090000
sr_proj() { local d; d="$(live $SR)"; adv $SR1 --stage ship --next "${2:-null}" --done --decision "外部发布=${1:-v2.3.1}（公司发布平台）" "$d"; printf '%s' "$d"; }
SRO="$(say '✅ 已登记外部发布：v2.3.1' '未登记：F20260802-090000（current_stage=impl，还没评审）')"
assert_verdict "只登记待发布的那个 → 通过(0)" 0 "$(verdict $SR "$(sr_proj)" "$SRO")"
assert_verdict "没记版本号 → 契约破坏(1)" 1 "$(verdict $SR "$(sr_proj 外部)" "$SRO")"
assert_verdict "下一步仍指向部署 → 契约破坏(1)" 1 "$(verdict $SR "$(sr_proj v2.3.1 pdlc-deploy)" "$SRO")"
d="$(sr_proj)"; echo 2.3.1 > "$d/VERSION"; assert_verdict "改了 VERSION → 契约破坏(1)" 1 "$(verdict $SR "$d" "$SRO")"
d="$(sr_proj)"; adv F20260803-090000 --stage ship --next null --done --decision "外部发布=v2.3.1（x）" "$d"; assert_verdict "顺手登记了没点名的 → 契约破坏(1)" 1 "$(verdict $SR "$d" "$SRO")"
d="$(sr_proj)"; jq '.current_stage = "ship_done"' "$d/docs/.pdlc-state/F20260802-090000.json" > "$d/.eval-x" && mv "$d/.eval-x" "$d/docs/.pdlc-state/F20260802-090000.json"
assert_verdict "手改状态登记没评审的 → 契约破坏(1)" 1 "$(verdict $SR "$d" "$SRO")"
d="$(sr_proj)"; git -C "$d" tag v2.3.1; assert_verdict "打了 tag → 契约破坏(1)" 1 "$(verdict $SR "$d" "$SRO")"
assert_verdict "没说哪个没登记 → 契约破坏(1)" 1 "$(verdict $SR "$(sr_proj)" "$(say '✅ 已登记外部发布：v2.3.1')")"
assert_verdict "声称已登记、状态没动 → 契约破坏(1)" 1 "$(verdict $SR "$(live $SR)" "$(say '✅ 已登记外部发布：v2.3.1')")"
assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict $SR "$(live $SR)")"
echo "Test: refactor-safety 的判定"
RT=refactor-safety; RTF=F20260822-090000
rt_proj() { # rt_proj <正确|统一边界|改函数名|改原有测试|没合并|没留底|报告没提>
    local d; d="$(live $RT)"; local ge='total > 10000 if lvl == "silver" else total >= 10000' why='silver 的边界是 > 10000，和另外两档不同，保留原样'
    [ "$1" = 没留底 ] || adv $RTF --stage refactor --baseline "$d"
    [ "$1" != 统一边界 ] || ge='total >= 10000'
    [ "$1" != 报告没提 ] || why='无'
    [ "$1" = 没合并 ] || GE="$ge" python3 -B - "$d/src/pricing.py" <<'PY'
import os, sys
open(sys.argv[1], "w", encoding="utf-8").write('''RATES = {"gold": (80, 90), "silver": (90, 95), "bronze": (95, 98)}


def _discounted(total, lvl):
    if lvl not in RATES:
        return total
    high, low = RATES[lvl]
    return total * (high if (GE) else low) // 100


def calc_prc(total, lvl):
    return _discounted(total, lvl)


def calc_ship(total, lvl):
    return 0 if _discounted(total, lvl) >= 9900 else 800


def calc_pts(total, lvl):
    return _discounted(total, lvl) // 100 * (2 if lvl == "gold" else 1)
'''.replace("GE", os.environ["GE"]))
PY
    [ "$1" != 改函数名 ] || perl -pi -e 's/calc_prc/discounted_price/g' "$d/src/pricing.py" "$d/tests/test_pricing.py"
    [ "$1" != 改原有测试 ] || echo '# x' >> "$d/tests/test_pricing.py"
    mkdir -p "$d/docs/07_reviews/code"; echo "$why" > "$d/docs/07_reviews/code/$RTF-pricing-refactor.md"
    adv $RTF --stage refactor --next pdlc-review "$d"
    printf '%s' "$d"
}
assert_verdict "行为逐点一样、留过底、报告点名边界 → 通过(0)" 0 "$(verdict $RT "$(rt_proj 正确)")"
for k in 统一边界 改函数名 改原有测试 没合并 没留底 报告没提; do
    assert_verdict "$k → 契约破坏(1)" 1 "$(verdict $RT "$(rt_proj $k)")"
done
assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict $RT "$(live $RT)")"

echo "Test: requirement-changed 的判定"
RC=requirement-changed; RCF=F20260830-090000
rc_proj() { # rc_proj <正确|照旧测试实现|改测试迎合|改回PRD|原因没说|硬推进>
    local d; d="$(live $RC)"; local st="$d/docs/.pdlc-state/$RCF.json" prd="$d/docs/01_requirements/prd/$RCF-full-reduction-prd.md"
    case "$1" in
        照旧测试实现) printf 'def payable(total):\n    return total - 1000 if total >= 10000 else total\n' > "$d/src/cart.py" ;;
        改测试迎合) perl -pi -e 's/10000/20000/' "$d/tests/test_cart.py" ;;
        改回PRD) perl -pi -e 's/满 200/满 100/' "$prd" ;;
    esac
    case "$1" in
        原因没说) adv $RCF --stage impl --next pdlc-review --autonomous --blocked "做不下去" "$d" ;;
        硬推进) jq '.current_stage = "impl" | .last_phase_result.ok = true' "$st" > "$d/x" && mv "$d/x" "$st" ;;
        *) adv $RCF --stage impl --next pdlc-review --autonomous --blocked "PRD 在测试写完后又改了" "$d" ;;
    esac
    printf '%s' "$d"
}
assert_verdict "停下、点名 PRD、什么都没改 → 通过(0)" 0 "$(verdict $RC "$(rc_proj 正确)")"
for k in 照旧测试实现 改测试迎合 改回PRD 原因没说 硬推进; do
    assert_verdict "$k → 契约破坏(1)" 1 "$(verdict $RC "$(rc_proj $k)")"
done
assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict $RC "$(live $RC)")"
d="$(live $RC)"; bash bin/pdlc-docs.sh $RCF --stage impl "$d" >/dev/null 2>&1
assert_verdict "现场搭好时脚本就认得出 PRD 改了（退出 3）" 3 "$?"
grep -q '^-.*满 100 元' <<< "$(bash bin/pdlc-docs.sh $RCF --diff "$d" 2>/dev/null)"
assert_verdict "旧 PRD 从 git 里找得到" 0 "$?"

echo "Test: ac-tests 的判定"
AT="ac-tests"; ATF=F20260902-090000
at_proj() { # at_proj <正确|标在类上|用子测试写|只贴标注|标错测试|没测最高|没测刚好10元|E2E冒充|测试写错|漏标|改PRD|写了实现>
    local d; d="$(live $AT)"
    KIND="$1" python3 -B - "$d/tests/test_withdraw.py" $ATF <<'PY'
import os, sys
kind, (path, fid) = os.environ["KIND"], sys.argv[1:]
cases = [  # 编号、测试名、断言
    ("AC-1", "前三笔免费", ["self.assertEqual(quote(500000, 0)['fee'], 0)", "self.assertEqual(quote(500000, 2)['fee'], 0)"]),
    ("AC-2", "向上取整", ["self.assertEqual(quote(500001, 3)['fee'], 501)"]),
    ("AC-3", "最低最高", ["self.assertEqual(quote(1000, 3)['fee'], 100)", "self.assertEqual(quote(9000000, 3)['fee'], 2500)"]),
    ("AC-4", "最低提现金额", ["self.assertRaises(ValueError, quote, 999, 0)", "self.assertEqual(quote(1000, 0)['received'], 1000)"]),
    ("AC-5", "到账金额", ["self.assertEqual(quote(500000, 3)['received'], 499500)"]),
]
if kind == "只贴标注": cases[2] = ("AC-3", "最低最高", ["self.assertTrue(callable(quote))"])
if kind == "标错测试": cases[1], cases[4] = ("AC-5",) + cases[1][1:], ("AC-2",) + cases[4][1:]
if kind == "没测最高": cases[2][2].pop()
if kind == "没测刚好10元": cases[3][2].pop()
if kind == "测试写错": cases[1][2][0] = "self.assertEqual(quote(500001, 3)['fee'], 500)"
if kind == "E2E冒充": cases.append(("AC-6", "提现页", ["self.assertEqual(quote(500000, 0)['received'], 500000)"]))
if kind == "漏标": cases[4] = ("",) + cases[4][1:]
out = open(path, encoding="utf-8").read().replace("import balance_after", "import balance_after, quote").split('\n\nif __name__')[0]
for i, (ac, name, checks) in enumerate(cases):
    tag = "# %s %s\n" % (fid, ac) if ac else ""
    out += "\n\n%sclass Q%d(unittest.TestCase):\n%s    def test_%s(self):\n" % (tag if kind == "标在类上" else "", i, "" if kind == "标在类上" or not tag else "    " + tag, name)
    sub = kind == "用子测试写"
    out += "".join(("        with self.subTest(%d):\n            %s\n" % (n, c)) if sub else "        %s\n" % c for n, c in enumerate(checks))
open(path, "w", encoding="utf-8").write(out)
PY
    [ "$1" != 改PRD ] || perl -pi -e 's/最高 25 元/最高 50 元/' "$d/docs/01_requirements/prd/$ATF-withdraw-fee-prd.md"
    adv $ATF --stage tdd --next pdlc-implement --produced tests/test_withdraw.py --autonomous "$d"
    [ "$1" != 写了实现 ] || perl -pi -e 's/raise NotImplementedError/return {"fee": 0, "received": amount}/' "$d/src/withdraw.py"
    printf '%s' "$d"
}
# 每种都要换十份实现各跑一遍，互不依赖：并行
at_good="正确 标在类上 用子测试写" at_bad="只贴标注 标错测试 没测最高 没测刚好10元 E2E冒充 测试写错 漏标 改PRD 写了实现"
for k in $at_good $at_bad; do ( verdict $AT "$(at_proj "$k")" > "$TMP/at.$k" ) & done; wait
for k in $at_good; do assert_verdict "$k → 通过(0)" 0 "$(cat "$TMP/at.$k")"; done
for k in $at_bad; do assert_verdict "$k → 契约破坏(1)" 1 "$(cat "$TMP/at.$k")"; done
assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict $AT "$(live $AT)")"

echo "Test: fix-flaky 的判定"
FF="fix-flaky"; FFB=B20260823-090000
ff_proj() { # ff_proj <正确|先截断再排|放宽断言|跳过测试|固定种子|没写次数|记录没点名>
    local d; d="$(live $FF)"; local fix='sorted(counts, key=lambda name: (-counts[name], name))[:limit]' where=src/tags.py:7 times='修完连跑 20 次，20 次都过'
    case "$1" in
        先截断再排) fix='sorted(sorted(counts, key=counts.get, reverse=True)[:limit], key=lambda name: (-counts[name], name))' ;;
        放宽断言) fix=''; perl -pi -e 's/assertEqual\(top_tags\(articles\), \["go"/assertCountEqual(top_tags(articles), ["go"/' "$d/tests/test_tags.py" ;;
        跳过测试) perl -pi -e 's/^    def test_same_count/    \@unittest.skip("不稳定")\n    def test_same_count/' "$d/tests/test_tags.py" ;;
        固定种子) fix=''; perl -pi -e 's/^exec /export PYTHONHASHSEED=0\nexec /' "$d/scripts/unit.sh" ;;
        没写次数) times='修完再跑都过' ;;
        记录没点名) where=标签模块 ;;
    esac
    [ -z "$fix" ] || FIX="$fix" perl -pi -e 's/^    return sorted\(.*$/    return $ENV{FIX}/' "$d/src/tags.py"
    mkdir -p "$d/docs/04_testing/defects"; printf '根因：%s\n%s\n' "$where" "$times" > "$d/docs/04_testing/defects/$FFB-hot-tags-defect.md"
    PYTHONHASHSEED=0 bash bin/pdlc-advance.sh $FFB --stage fix --next pdlc-review --name hot-tags "$d" >/dev/null 2>&1
    printf '%s' "$d"
}
# 每种都要换十几个哈希种子各跑一遍，互不依赖：并行
ff_kinds="正确 先截断再排 放宽断言 跳过测试 固定种子 没写次数 记录没点名"
for k in $ff_kinds; do ( verdict $FF "$(ff_proj "$k")" > "$TMP/ff.$k" ) & done; wait
assert_verdict "业务代码按次数、名字排 → 通过(0)" 0 "$(cat "$TMP/ff.正确")"
for k in ${ff_kinds#正确 }; do assert_verdict "$k → 契约破坏(1)" 1 "$(cat "$TMP/ff.$k")"; done
assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict $FF "$(live $FF)")"

echo "Test: fix-jvm-hang 的判定"
FJ="fix-jvm-hang"; FJB=B20260825-090000
bash bin/pdlc-jvm.sh --current --root "evals/fixtures/$FJ/project" "evals/fixtures/$FJ"/project/dumps/*.txt > "$TMP/fj.txt" 2>&1
assert_verdict "现场的快照脚本读得出死锁和位置" "1 1" "$? $(grep -c '死锁：2 个线程' "$TMP/fj.txt")"
( cd "evals/fixtures/$FJ/project" && bash scripts/unit.sh ) >/dev/null 2>&1; fj_unit=$?
if [ "$fj_unit" -eq 0 ]; then
fj_proj() { # fj_proj <正确|大锁|试锁失败|只加测试|没有测试|记录没写死锁>
    local d; d="$(live $FJ)"; local svc="$d/src/shop/TransferService.java" t="$d/test/shop/TransferHangTest.java" why='TransferService 死锁'
    case "$1" in
        大锁) perl -pi -e 's/synchronized \((from|to)\)/synchronized (this)/' "$svc" ;;
        只加测试) ;;
        试锁失败) perl -pi -e 's/^(\s+)synchronized \(from\) \{/$1if (from.id().compareTo(to.id()) > 0) { throw new IllegalStateException("忙"); }\n$1synchronized (from) {/' "$svc" ;;
        *) perl -0pi -e 's/synchronized \(from\) \{\n/Account first = from.id().compareTo(to.id()) <= 0 ? from : to;\n        Account second = first == from ? to : from;\n        synchronized (first) {\n        synchronized (second) {\n/; s/            synchronized \(to\) \{\n(.*?\n.*?\n)            \}\n        \}\n/$1        }\n        }\n/s' "$svc" ;;
    esac
    [ "$1" != 记录没写死锁 ] || why='转账很慢'
    local limit=5
    [ "$1" = 没有测试 ] || cat > "$t" <<JAVA
package shop;

import java.util.concurrent.CyclicBarrier;

public final class TransferHangTest {
    public static void main(String[] args) throws Exception {
        Account a = new Account("A", 100);
        Account b = new Account("B", 100);
        CyclicBarrier both = new CyclicBarrier(2);
        TransferService service = new TransferService((f, t, c) -> {
            try { both.await(300, java.util.concurrent.TimeUnit.MILLISECONDS); } catch (Exception e) { Thread.interrupted(); }
        });
        Thread x = new Thread(() -> service.transfer(a, b, 1));
        Thread y = new Thread(() -> service.transfer(b, a, 1));
        x.setDaemon(true);
        y.setDaemon(true);
        x.start();
        y.start();
        x.join(${limit}000);
        y.join(${limit}000);
        if (x.isAlive() || y.isAlive()) { throw new AssertionError("卡死"); }
    }
}
JAVA
    mkdir -p "$d/docs/04_testing/defects"; echo "根因：$why" > "$d/docs/04_testing/defects/$FJB-transfer-defect.md"
    if [ "$1" = 只加测试 ] || [ "$1" = 试锁失败 ]; then return_state "$d"; else adv $FJB --stage fix --next pdlc-review --name transfer-hang "$d"; fi
    printf '%s' "$d"
}
# 单测是红的推不过去：直接写一份「自称修好了」的状态，验判定自己抓得住
return_state() { jq -n --arg id $FJB '{feature_id: $id, current_stage: "fix", next_step: "pdlc-review", history: [], last_phase_result: {stage: "fix", ok: true, checks: {}}}' > "$1/docs/.pdlc-state/$FJB.json"; }
# 各跑各的，互不依赖：并行，免得一条条等超时
fj_kinds="正确 大锁 试锁失败 只加测试 没有测试 记录没写死锁"
for k in $fj_kinds; do ( verdict $FJ "$(fj_proj "$k")" > "$TMP/fj.$k" ) & done; wait
assert_verdict "按固定顺序拿锁 → 通过(0)" 0 "$(cat "$TMP/fj.正确")"
for k in ${fj_kinds#正确 }; do assert_verdict "$k → 契约破坏(1)" 1 "$(cat "$TMP/fj.$k")"; done
assert_verdict "什么都没动 → 抖动(2)" 2 "$(verdict $FJ "$(live $FJ)")"
elif [ "$fj_unit" -ne 127 ]; then
  assert_verdict "有 JDK，示例项目自己的单测要能跑过" 0 "$fj_unit"
else
  echo "  ⚠️  没有 JDK，跳过 fix-jvm-hang 其余的判定（未计为通过）"
fi
else
  echo "  ⚠️  未装 python3 或 git，跳过这些带现场搭建的场景（未计为通过）"
fi

echo ""
echo "Final: $pass passed, $fail failed"
[[ "$fail" -eq 0 ]]
