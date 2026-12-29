#!/usr/bin/env bash
# pdlc-state-lint.sh —— 读状态机之前的契约体检（确定性、只读）
#
# 用法：bash pdlc-state-lint.sh [项目根目录]      （缺省为当前目录）
#
# 逐份读 <项目根>/docs/.pdlc-state/*.json，对照状态机契约，把每一处偏差打成一行：
#     <文件名><TAB><偏差代码><TAB><说明>
# 偏差代码的含义，以及读侧（/pdlc-status、/pdlc-retro、/pdlc-relate）该怎么处理，
# 见 references/templates/prompts/state-read.md 的偏差代码表。
#
# 为什么要有它：状态文件不一定都是 /pdlc-* 命令写的。字段对不上契约时，读侧的模型只能
# 边猜边算——曾有两个不同的命令各自拿 terminal_state（契约里没有这个字段）判终态，
# 把「目标是完成」报成了「已经完成」。把体检做成代码，同样的输入永远得到同样的偏差清单，
# 读侧只负责把它们披露在结论前面。
#
# 退出码三态（与 check 命令的三态同一条纪律——「查不了」绝不能当成「没问题」）：
#   0  已体检，全部合契约
#   1  已体检，有偏差（读侧可以继续，但结论必须先披露这些偏差）
#   2  无法体检：没有 docs/.pdlc-state/、缺 jq，或体检自身出错
#
# 只读：不写任何文件。兼容 macOS 自带的 bash 3.2（不用 mapfile / 关联数组）。
# 已知限制：同一个对象里重复的键（{"a":1,"a":2}）jq 只留后一个，这里查不出来；各家 JSON 解析器取法不一，别这么写。
set -u

# 下面三份清单由 tests/frontmatter-check.sh 断言：
#   LEGAL_STAGES / STAGE_ALIASES 必须与 state-read.md 的 stage-names 表一致；
#   FINDING_CODES 必须与 state-read.md 的偏差代码表逐一对应。
# 本脚本在目标项目里运行、读不到插件的 skills/，所以清单只能内嵌——断言保证它不漂。
LEGAL_STAGES="requirements design tdd impl review e2e ship deploy fix refactor feature"
STAGE_ALIASES="prd:requirements implement:impl implementation:impl bugfix:fix"
# shellcheck disable=SC2034  # 脚本自己不读它：它是偏差代码的声明清单，供 frontmatter-check 与片段对账
FINDING_CODES="json-invalid missing-field field-type-invalid missing-last_phase_result terminal_state-in-instance non-contract-field stage-alias stage-unknown current_stage-unknown stage-inconsistent next_step-not-command timestamp-no-time timestamp-invalid feature_id-mismatch checks-key-unknown checks-value-invalid ok-checks-mismatch done-legacy relations-not-object relations-unknown-type relations-target-not-id relations-dangling id-prefix-mismatch second-state-dir"

ROOT="${1:-.}"
STATE_DIR="$ROOT/docs/.pdlc-state"

if ! command -v jq >/dev/null 2>&1; then
    echo "pdlc-state-lint: 缺 jq，无法体检" >&2
    exit 2
fi
# Windows 上 jq.exe 默认输出 CRLF，$(jq -r …) 会拿到 "true\r"、比较全部失效；-b 让它输出 LF
# （其它平台是空操作；不认 -b 的老版本就保持原样）。函数不改退出码，jq -e 照常。
# 不写成 `command jq`：macOS 自带的 bash 3.2 里，后台运行的函数调用它会让整个子 shell 悄悄退出
_JQ_BIN="$(command -v jq)"
if "$_JQ_BIN" -b -n 1 >/dev/null 2>&1; then jq() { "$_JQ_BIN" -b "$@"; }; fi
# jq 1.5（Ubuntu 18.04 自带）缺 IN / walk / round，下面的 jq 程序编译不过：EXPLAIN 检查会把正常的 JSON 报成「不是 JSON」，
# 状态推进直接出错。1.6（Ubuntu 20.04 / 22.04、Debian 11 自带）起都能用。拿 IN 探一次，比解析各发行版五花八门的版本串可靠
"$_JQ_BIN" -n -e '1 | IN(1)' >/dev/null 2>&1 || { echo "pdlc-state-lint: jq 版本太老（$("$_JQ_BIN" --version 2>&1 | head -n 1)），需要 1.6 及以上（版本已是 1.6 以上的，检查 ~/.jq 有没有语法错误），无法体检：升级 jq（macOS: brew install jq · Linux 发行版自带的太老就装 jqlang/jq 的官方静态包 · Windows: winget install jqlang.jq）" >&2; exit 2; }
if [ ! -d "$STATE_DIR" ]; then
    echo "pdlc-state-lint: 没有 ${STATE_DIR}，无法体检" >&2
    exit 2
fi

# 与状态栏同一条规则：_ 前缀是自动生成的索引（如 _relations.json），
# statusline.json 是配置，都不是功能状态机
is_state_file() {
    case "${1##*/}" in
        _*|statusline.json) return 1 ;;
    esac
    return 0
}

# 现存的 feature ID（= 状态文件名去掉 .json），供判断关系目标是否悬空
ids=""
for f in "$STATE_DIR"/*.json; do
    [ -e "$f" ] || continue
    is_state_file "$f" || continue
    b="${f##*/}"
    ids="${ids}${b%.json}
"
done
ids_json="$(printf '%s' "$ids" | jq -R -s 'split("\n") | map(select(length > 0))')"

files=0
findings=0
broken=0

for f in "$STATE_DIR"/*.json; do
    # 悬空的符号链接 [ -e ] 不成立，以前被静默跳过、不计数；现在算「读不了」
    [ -e "$f" ] || [ -L "$f" ] || continue
    is_state_file "$f" || continue
    base="${f##*/}"
    files=$((files + 1))

    # 读不了（权限、悬空链接）不是「文件坏了」，是没体检成：退出 2
    if [ ! -e "$f" ] || [ ! -r "$f" ]; then
        echo "pdlc-state-lint: 读不了 ${base}（权限不够或是悬空的符号链接），该文件未体检" >&2
        broken=1
        continue
    fi
    # 先单独判合法性：把「文件坏了」和「体检程序自己出错」分开，后者属于无法体检。
    # jq empty 对空文件（零个 JSON 值）也成功、对 {…}{…} 逐个放行；要求恰好一个值
    if ! nvals="$(jq -s length "$f" 2>/dev/null)"; then
        printf '%s\t%s\t%s\n' "$base" "json-invalid" "不是合法 JSON，已跳过"
        findings=$((findings + 1))
        continue
    elif [ "$nvals" != 1 ]; then
        if [ "$nvals" = 0 ]; then why="是空文件"; else why="里有 ${nvals} 个并排的 JSON 值"; fi
        printf '%s\t%s\t%s\n' "$base" "json-invalid" "${why}，应恰好一个 JSON 对象，已跳过"
        findings=$((findings + 1))
        continue
    fi

    if ! out="$(jq -r --arg legal "$LEGAL_STAGES" --arg aliases "$STAGE_ALIASES" --argjson ids "$ids_json" --arg fname "${base%.json}" '
        def emit($c; $d): "\($c)\t\($d | tostring | gsub("[\t\r\n]"; " "))";
        def inarr($a; $x): ($a | map(. == $x) | any);
        def legal: ($legal | split(" "));
        def aliasmap: ($aliases | split(" ") | map(split(":") | {(.[0]): .[1]}) | add);
        def canon($v): (aliasmap[$v] // $v);
        def checkkeys: ["tests_pass", "coverage_pass", "lint_clean", "e2e_pass", "perf_pass", "migration_safe", "red_verified"];
        # 时间戳：只认 ISO 8601 扩展格式（2026-07-28T10:40:00+08:00），时区可省；以前只找子串「T时:分」，2026-13-45T99:99、garbageT12:00 都能过。
        # 正则一律用 \z 收尾：$ 在末尾换行之前也算匹配，"pdlc-ship\n" 会骗过去
        def tsre: "^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])T([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9](\\.[0-9]+)?)?(Z|[+-]([01][0-9]|2[0-3]):?[0-5][0-9])?\\z";
        def tscheck($where; $v; $nodesc):
            if ($v | type) != "string" then empty
            elif ($v | test(tsre)) then empty
            elif ($v | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}\\z")) then emit("timestamp-no-time"; "\($where)=\($v) \($nodesc)")
            else emit("timestamp-invalid"; "\($where)=\($v) 不是合法的 ISO 8601 时间（应形如 2026-07-28T10:40:00+08:00），耗时类指标不可测")
            end;
        def nextcmds: ["pdlc-tdd", "pdlc-implement", "pdlc-review", "pdlc-design", "pdlc-ship", "pdlc-deploy"];
        def checkscheck($where; $c):
            if ($c | type) != "object" then
              emit("field-type-invalid"; "\($where) 应为 object，实际是 \($c | type)，不据此判定任何 check")
            else
              $c | to_entries[]
              | ( select(inarr(checkkeys; .key) | not)
                  | emit("checks-key-unknown"; "\($where).\(.key) 不是状态机的键（只认 \(checkkeys | join(" / "))），消费方读不到它") ),
                ( select(.value != null and (.value | type) != "boolean")
                  | emit("checks-value-invalid"; "\($where).\(.key)=\(.value | tojson) 不是布尔或 null，按「无法判定」处理") )
            end;
        def sixkeys: ["extends", "depends_on", "supersedes", "resolves", "conflicts_with", "relates_to"];
        def allowed: ["feature_id", "feature_name", "created_at", "current_stage", "run_mode",
                      "history", "last_phase_result", "relations", "next_step", "flaky_tests"];
        def idre: "^[FB][0-9]{8}-([0-9]{6}|[0-9]{2})\\z";
        def hist: (.history | if type == "array" then to_entries[] | select(.value | type == "object") else empty end);
        # 字段在、类型不对：只查 has() 会把 current_stage 是数字、history 不是数组这类文件放过去
        def typecheck($k; $want):
            select(has($k)) | .[$k] as $v | select(($v | type) != $want)
            | emit("field-type-invalid"; "\($k) 应为 \($want)，实际是 \($v | type)，按缺失处理");
        def stage_check($where; $v):
            if ($v | type) != "string" then empty
            elif inarr(legal; $v) then empty
            elif aliasmap[$v] != null then
                emit("stage-alias"; "\($where)=\($v) 是别名，读侧按 \($v)→\(aliasmap[$v]) 归一化（须披露）")
            else
                emit("stage-unknown"; "\($where)=\($v) 既不是阶段短名也不是已知别名")
            end;

        if type != "object" then emit("json-invalid"; "顶层不是 JSON 对象，已跳过")
        else
          ( ["feature_id", "current_stage", "history", "next_step", "created_at"][] as $k
            | select(has($k) | not) | emit("missing-field"; "缺 \($k)") ),
          ( typecheck("feature_id"; "string"), typecheck("feature_name"; "string"),
            typecheck("created_at"; "string"), typecheck("current_stage"; "string"),
            typecheck("run_mode"; "string"), typecheck("history"; "array"), typecheck("flaky_tests"; "array"),
            typecheck("last_phase_result"; "object") ),
          ( .history | if type == "array" then
              to_entries[] | select(.value | type != "object")
              | emit("field-type-invalid"; "history[\(.key)] 应为 object，实际是 \(.value | type)，该条跳过")
            else empty end ),
          ( hist | .key as $i | .value
            | ( ["stage", "done_at"][] as $k | select(has($k) | not)
                | emit("missing-field"; "history[\($i)] 缺 \($k)，复盘的阶段计数与耗时少算这一条") ),
              ( select(has("checks")) | checkscheck("history[\($i)].checks"; .checks) ),
              ( .auto_decisions | if type == "array" then to_entries[] | select(.value | type == "object") | .key as $j
                  | tscheck("history[\($i)].auto_decisions[\($j)].at"; .value.at; "没有时刻") else empty end ),
              ( select(has("stage") and (.stage | type) != "string")
                | emit("field-type-invalid"; "history[\($i)].stage 应为 string，实际是 \(.stage | type)") ),
              ( select(has("done_at") and (.done_at | type) != "string")
                | emit("field-type-invalid"; "history[\($i)].done_at 应为 string，实际是 \(.done_at | type)") ),
              ( select(has("started_at") and (.started_at | type) != "string")
                | emit("field-type-invalid"; "history[\($i)].started_at 应为 string，实际是 \(.started_at | type)") ) ),
          ( select((.history | type) == "array" and (.history | length) == 0 and (.current_stage | type) == "string")
            | emit("missing-field"; "history 是空数组，但 current_stage=\(.current_stage)——走过的阶段一条都没记") ),
          ( .run_mode as $m | select(($m | type) == "string" and ($m != "interactive") and ($m != "autonomous"))
            | emit("field-type-invalid"; "run_mode=\($m) 只能是 interactive / autonomous，按缺失处理") ),
          ( .feature_id as $id | select(($id | type) == "string")
            | if ($id | test(idre) | not) then
                emit("feature_id-mismatch"; "feature_id=\($id) 不是 F/B<YYYYMMDD>-<HHMMSS> 格式")
              elif $id != $fname then
                emit("feature_id-mismatch"; "feature_id=\($id) 与文件名 \($fname).json 不一致（复制来的文件？）；关系与悬空判断按文件名算")
              else empty end ),
          ( select((.last_phase_result | type) == "object") | .last_phase_result
            | ( ["ok", "stage", "at"][] as $k | select(has($k) | not)
                | emit("missing-field"; "last_phase_result 缺 \($k)\(if $k == "ok" then "，循环判停读不到本阶段结果" else "" end)") ),
              ( select(has("ok") and (.ok | type) != "boolean")
                | emit("field-type-invalid"; "last_phase_result.ok=\(.ok | tojson) 应为布尔，按缺失处理（字符串 \"true\" 不算成功）") ),
              ( .run_mode as $m | select(($m | type) == "string" and ($m != "interactive") and ($m != "autonomous"))
                | emit("field-type-invalid"; "last_phase_result.run_mode=\($m) 只能是 interactive / autonomous") ),
              ( select(.ok == true and .blocked_reason != null)
                | emit("ok-checks-mismatch"; "ok=true，但 blocked_reason=\(.blocked_reason | tojson)——交还人类的阶段不该算成功") ),
              ( select(.ok == true and (canon(.stage // "") == "tdd") and ((.checks | type) == "object")
                       and (.checks | has("red_verified")) and .checks.red_verified != true
                       # 需求变更只删不加，人已同意没有新的红灯测试（pdlc-advance.sh --no-red）
                       and ((.checks.red_verified == false and (.red_waived | type) == "string" and .red_waived != "") | not))
                | emit("ok-checks-mismatch"; "tdd 阶段 ok=true，但 red_verified=\(.checks.red_verified | tojson)——红灯没验证不该推进") ),
              ( select(.advanced_to != null) | stage_check("last_phase_result.advanced_to"; .advanced_to) ),
              ( select(has("stage") and (.stage | type) != "string")
                | emit("field-type-invalid"; "last_phase_result.stage 应为 string，实际是 \(.stage | type)") ),
              ( select(has("at") and (.at | type) != "string")
                | emit("field-type-invalid"; "last_phase_result.at 应为 string，实际是 \(.at | type)") ) ),
          ( select((.last_phase_result | type) == "object") | .last_phase_result
            | select(has("checks")) | .checks as $c
            | checkscheck("checks"; $c),
              ( select(.ok == true and ($c | type) == "object") | (if canon(.stage // "") == "tdd" and (.red_waived | type) == "string" then .red_waived else "" end) as $w | $c | to_entries[] | select(.value == false and ((.key == "red_verified" and $w != "") | not))
                | emit("ok-checks-mismatch"; "ok=true，但 checks.\(.key)=false——本阶段不该算成功") ) ),
          # 本阶段成功时三处应该对得上：last_phase_result.stage = history 末条 = current_stage（ship / deploy 是 <阶段>_done）。
          # 旧版 /pdlc-feature 只在最后写一条 feature，不比
          ( select((.last_phase_result | type) == "object" and .last_phase_result.ok == true
                   and ((.last_phase_result.stage | type) == "string") and ((.history | type) == "array") and (.history | length) > 0)
            | canon(.last_phase_result.stage) as $ls
            | ([.history[] | select(type == "object")] | last | .stage // null) as $hs
            | select(($hs | type) == "string" and $hs != "feature")
            | ( select(canon($hs) != $ls)
                | emit("stage-inconsistent"; "last_phase_result.stage=\(.last_phase_result.stage) 与 history 末条 \($hs) 对不上") ),
              ( .current_stage as $cs | select(($cs | type) == "string" and $cs != $ls and $cs != "\($ls)_done" and canon($cs) != $ls)
                | emit("stage-inconsistent"; "current_stage=\($cs) 与 last_phase_result.stage=\(.last_phase_result.stage) 对不上") ) ),
          ( select(.current_stage == "deploy_done" and .next_step != null)
            | emit("stage-inconsistent"; "current_stage=deploy_done 已是终点，next_step 却是 \(.next_step | tojson)") ),
          ( select(.current_stage == "ship_done" and .next_step != null and .next_step != "pdlc-deploy")
            | emit("stage-inconsistent"; "current_stage=ship_done，next_step 只能是 pdlc-deploy 或 null，实际是 \(.next_step | tojson)") ),
          ( select(has("last_phase_result") | not)
            | emit("missing-last_phase_result"; "缺 last_phase_result（多为旧文件），不推断本阶段结果与 checks") ),
          ( select(has("terminal_state"))
            | emit("terminal_state-in-instance"; "实例含 terminal_state=\(.terminal_state)，它是目标不是事实，已忽略；判终态只看 current_stage") ),
          ( keys[] as $k | select($k != "terminal_state" and (inarr(allowed; $k) | not))
            | emit("non-contract-field"; "表外字段 \($k)，已忽略") ),
          ( hist | .key as $i | .value | stage_check("history[\($i)].stage"; .stage) ),
          ( select((.last_phase_result | type) == "object")
            | stage_check("last_phase_result.stage"; .last_phase_result.stage) ),
          ( .current_stage as $cs | select(($cs | type) == "string")
            | select(($cs | endswith("_done")) | not) | select(inarr(legal; $cs) | not)
            | emit("current_stage-unknown"; "current_stage=\($cs) 既不是阶段短名，也不以 _done 结尾") ),
          ( .current_stage as $cs | select(($cs | type) == "string")
            | select(($cs | endswith("_done")) and ($cs != "ship_done") and ($cs != "deploy_done"))
            | emit("done-legacy"; "current_stage=\($cs) 是旧版终态写法，分不清是否已发布（_done 只由 ship / deploy 写）") ),
          ( select(has("next_step")) | .next_step as $n | select($n != null)
            | if (($n | type) == "string" and ($n | test("^pdlc-[a-z][a-z-]*\\z"))) | not then
                emit("next_step-not-command"; "next_step=\($n | tojson) 不是纯命令名，不据此推断下一步")
              elif inarr(nextcmds; $n) | not then
                emit("next_step-not-command"; "next_step=\($n) 不是状态机里的下一跳（只认 \(nextcmds | join(" / "))），不据此推断下一步")
              else empty end ),
          tscheck("created_at"; .created_at; "没有时刻"),
          ( hist | .key as $i | .value | tscheck("history[\($i)].done_at"; .done_at; "没有时刻，耗时类指标不可测") ),
          ( hist | .key as $i | .value | tscheck("history[\($i)].started_at"; .started_at; "没有时刻，这一阶段的用时不可测") ),
          ( select((.last_phase_result | type) == "object") | tscheck("last_phase_result.at"; .last_phase_result.at; "没有时刻") ),
          ( select(has("relations")) | .relations as $r
            | if ($r | type) == "object" then
                tscheck("relations._updated_at"; $r._updated_at; "没有时刻"),
                ( $r | to_entries[] | select(.key != "_updated_at") | . as $e
                  | if (inarr(sixkeys; $e.key) | not) then
                      emit("relations-unknown-type"; "关系类型 \($e.key) 不在六类之内，不入图")
                    elif ($e.value | type) != "array" then
                      emit("field-type-invalid"; "relations.\($e.key) 应为 ID 数组，实际是 \($e.value | type)，该键的关系不入图")
                    else
                      $e.value[] as $t
                      | if (($t | type) == "string" and ($t | test(idre))) then
                          ( select(inarr($ids; $t) | not)
                            | emit("relations-dangling"; "\($e.key) → \($t)，没有对应的状态文件") )
                        else
                          emit("relations-target-not-id"; "\($e.key) → \($t)，目标不是 feature ID，不入图")
                        end
                    end )
              elif $r == null then empty
              else
                emit("relations-not-object"; "relations 是 \($r | type)\(if ($r | type) == "array" then "（\($r | length) 条）" else "" end)，契约要求六键对象；该文件的关系不入图")
              end ),
          ( select([hist | .value.stage | select(type == "string") | canon(.)] | inarr(.; "fix"))
            | select(((.feature_id // "") | tostring | startswith("B")) | not)
            | emit("id-prefix-mismatch"; "history 有修复阶段，feature_id=\(.feature_id // "缺") 却不以 B 开头；缺陷计数仍按 ID 前缀口径") )
        end
    ' "$f" 2>/dev/null)"; then
        echo "pdlc-state-lint: 体检 ${base} 时出错（体检自身的问题），该文件未完成体检" >&2
        broken=1
        continue
    fi

    while IFS= read -r line; do
        [ -n "$line" ] || continue
        printf '%s\t%s\n' "$base" "$line"
        findings=$((findings + 1))
    done <<< "$out"
done

# 仓库根另有一个 .pdlc-state/：常见于先有一份轻量登记、后来又照格式建了 docs/.pdlc-state/ 的项目
if [ -d "$ROOT/.pdlc-state" ]; then
    printf '%s\t%s\t%s\n' ".pdlc-state/" "second-state-dir" "仓库根另有一个 .pdlc-state/；PDLC 只读写 docs/.pdlc-state/，两处并存容易让人以为状态在另一处"
    findings=$((findings + 1))
fi

echo "pdlc-state-lint: ${files} 份状态文件，${findings} 处偏差" >&2

[ "$broken" -eq 1 ] && exit 2
[ "$findings" -gt 0 ] && exit 1
exit 0
