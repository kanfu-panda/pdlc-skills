#!/usr/bin/env bash
# pdlc-advance.sh —— 阶段收尾时推进状态机的唯一写入口：自己跑检查、自己判 ok、整段写入
#
# 用法：bash pdlc-advance.sh <功能ID> --stage <阶段短名> --next <下一跳命令名|null> [选项] [项目根]
#
#   --produced a,b          本阶段产物（相对项目根，逗号分隔）
#   --blocked "<原因>"       主动交还人类：照跑检查如实记录，但不推进，原因写进 blocked_reason
#   --decision "<点>=<选择>" autonomous 下自动前进的确认点，可重复，记进 auto_decisions
#   --autonomous            本次调用带了 --autonomous（写进 run_mode）
#   --name <kebab-case>     状态文件还不存在时必填（新建）
#   --done                  写 <阶段>_done：只给 ship（ship_done）与 deploy（deploy_done）用
#   --tests-changed "<理由>" impl / refactor / review 改动了 tdd 阶段写的测试、且人已同意时给，理由记进 auto_decisions；
#                          与 --autonomous 同给时不推进（没人批准，模型不能自己批准改测试），理由写进 blocked_reason 交人判断
#   --docs-changed "<理由>"  PRD / 设计文档在下游做出来之后又改了、但不影响已有的测试和代码（错字、措辞、补一条说明）时给，理由记进 auto_decisions；
#                          自主模式只认 impl / review 阶段对设计文档的改动（不含删除；评审会逐条核对），PRD 的改动一律交人判断
#   --change "<改了什么>"    只配 --stage requirements：需求中途变更、人已确认从哪一步重做（--next pdlc-design 或 pdlc-tdd）
#   --no-red "<理由>"        只配 --stage tdd：需求变更只删不加，没有会先失败的新测试，且人已同意时给
#   --baseline              只配 --stage refactor：动手重构之前留底（跑检查、记下全部测试文件的哈希和当前提交），不推进状态机，不用给 --next
#   --start                 动手之前记下本阶段的开始时间（design / tdd / impl / review / e2e），不推进，不接别的选项；推进成功时写进 history[].started_at。
#                          需求和修 Bug 不用记：功能ID / 缺陷ID 就是开始时间
#   --self-audit P,F,M      自检通过 / 未通过 / 需人工 的条数（仅供参考，不影响 ok）
#
# 各阶段跑哪些检查由本脚本按阶段决定，调用方不能挑：
#   tdd → 红灯验证（--red）· impl / fix / refactor → unit,coverage,lint · review → unit,coverage,lint,e2e,perf,migration_lint
#   e2e → e2e · requirements / design / ship / deploy / feature → 不跑
# 项目没有 docs/00_standards/test-commands.yml → checks 写 {}（无法客观判定，与旧规则一致，不当作失败）；
# 有 yml 但 pdlc-checks.sh 没跑成（读不了 yml、建不了日志目录、两份脚本版本对不上）→ 退出 2，不写状态机。
# 每个阶段只能接它自己的下一跳（NEXT_ALLOWED，与各 skill frontmatter 的 next_step 一致，tests/advance-check.sh 钉住）：
# design 不能直接接 pdlc-ship，不跑检查的阶段就没法把功能送到「待发布」。旧短名 feature 只读不写。
#
# ok 的判定：tdd 要求 red_verified=true；其它阶段任一检查为 false 即不推进（null = 无法判定，不拦）。
# 测试指纹：tdd 推进时记下它写的测试文件的哈希；impl / refactor / review 推进时重算，变了就不推进，
# 除非带 --tests-changed（此时以改后的内容作新基准）。没有指纹的旧功能不比对。
# 文档指纹：requirements / design / tdd / impl / review / e2e 推进时记下本功能 PRD 与设计文档的哈希（docs_fingerprint），
# tdd / impl / review / e2e / ship 推进时由 pdlc-docs.sh 比对：照它做出来的东西已经有了、文档又改了，就不推进。没有指纹的旧功能不比对。
# 验收标准：PRD 里带编号的（AC-1、AC-2…）在 requirements 推进时记进 history[].criteria，之后 tdd / impl / e2e / review / ship 推进时由
# pdlc-ac.sh 核对每条都有测试标着它，漏了的点名、不推进。没记过的旧功能不核对；自主模式下不能新标「人工验证」、不能删条目。
# 重构另有留底（docs/.pdlc-state/_refactor-<功能ID>.json）：老代码没有 tdd 指纹，所以动手前把全部测试文件和检查命令配置都记下来。
# refactor 推进时没有留底、单测不是绿的、原有测试或检查配置变了、冒出新的测试配置，都不推进；新增测试不拦。推进成功后留底删掉。
# tdd 重跑也比对已有指纹：不能借重跑 tdd 把改过的测试悄悄记成新基准；新基准包含旧指纹里的文件。
#
# 退出码：0 已推进 · 3 未推进（检查没过、主动 block、测试被改、文档在下游做出来之后又改了、有验收标准没测到）· 2 无法执行（参数错、缺 jq、状态文件损坏）
# stdout 一行 JSON：{"ok":…,"current_stage":…,"next_step":…,"checks":…,"blocked_reason":…}
# 兼容 macOS 自带的 bash 3.2。
set -u
unset CDPATH   # 设了它，cd 相对路径会跳到别处、还往 stdout 打印路径

# Windows 的脚本路径可能是反斜杠形式（C:\Users\x\bin\…），dirname 对它返回 "."，先换成正斜杠
_SELF_PATH="${0//\\//}"
SELF_DIR="$(cd "$(dirname "$_SELF_PATH")" && pwd)"
LEGAL_STAGES="requirements design tdd impl review e2e ship deploy fix refactor feature"
# 阶段:允许的下一跳（逗号分隔，null = 流程结束）。feature 是旧版短名，只读不写，所以不在这里
NEXT_ALLOWED="requirements:pdlc-design,pdlc-tdd design:pdlc-tdd tdd:pdlc-implement impl:pdlc-review fix:pdlc-review refactor:pdlc-review e2e:pdlc-review review:pdlc-ship ship:pdlc-deploy,null deploy:null"

die() { echo "pdlc-advance: $1" >&2; exit 2; }
usage() { sed -n '3,23p' "$0" | sed 's/^# \{0,1\}//' >&2; }

FID=""; STAGE=""; NEXT=""; NEXT_SET=0; PRODUCED=""; BLOCKED=""; AUTONOMOUS=0; NAME=""; DONE=0
TESTS_CHANGED=""; DOCS_CHANGED=""; CHANGE=""; NO_RED=""; BASELINE=0; START=0; GTMP=""; SELF_AUDIT=""; ROOT="."; DECISIONS="[]"

# 值不能以 -- 开头：漏写值时下一个选项会被吞成值（--tests-changed --autonomous 曾让自主模式变成交互模式、照常推进）
need() {
    [ $# -ge 2 ] && [ -n "$2" ] || die "$1 需要一个值"
    case "$2" in --*) die "$1 需要一个值（后面紧跟的是另一个选项「$2」）" ;; esac
}
# 理由要给人看：全是空白等于没写
reason_of() { need "$@"; case "$2" in *[![:space:]]*) ;; *) die "$1 要写清理由，不能是空白" ;; esac; }
NPOS=0

while [ $# -gt 0 ]; do
    case "$1" in
        --stage)         need "$@"; STAGE="$2"; shift 2 ;;
        --next)          need "$@"; NEXT="$2"; NEXT_SET=1; shift 2 ;;
        --produced)      need "$@"; PRODUCED="$2"; shift 2 ;;
        --blocked)       need "$@"; BLOCKED="$2"; shift 2 ;;
        --decision)      need "$@"
                         # 格式是「确认点=所选默认」：少了 = 或某一边为空，写进去就是 chose 为空、整句塞在 point 里的半截记录
                         case "$2" in ?*=?*) ;; *) die "--decision 要写成「确认点=所选默认」，两边都不能为空：$2" ;; esac
                         DECISIONS="$(jq -c --arg d "$2" '. + [$d]' <<< "$DECISIONS" 2>/dev/null)" \
                           || die "缺 jq，无法推进状态机"; shift 2 ;;
        --autonomous)    AUTONOMOUS=1; shift ;;
        --name)          need "$@"; NAME="$2"; shift 2 ;;
        --done)          DONE=1; shift ;;
        --baseline)      BASELINE=1; shift ;;
        --start)         START=1; shift ;;
        --tests-changed) need "$@"; TESTS_CHANGED="$2"; shift 2 ;;
        --docs-changed)  reason_of "$@"; DOCS_CHANGED="$2"; shift 2 ;;
        --change)        reason_of "$@"; CHANGE="$2"; shift 2 ;;
        --no-red)        reason_of "$@"; NO_RED="$2"; shift 2 ;;
        --self-audit)    need "$@"; SELF_AUDIT="$2"; shift 2 ;;
        -h|--help)       usage; exit 0 ;;
        -*)              usage; die "未知参数：$1" ;;
        *)               NPOS=$((NPOS + 1))
                         case "$NPOS" in 1) FID="$1" ;; 2) ROOT="$1" ;; *) die "多余的参数「$1」（只认 功能ID 与 项目根两个位置参数）" ;; esac
                         shift ;;
    esac
done

command -v jq >/dev/null 2>&1 || die "缺 jq，无法推进状态机（按本命令自带的 references/state-format.md 手写，并在报告里写明「未经脚本」）"
# Windows 上 jq.exe 默认输出 CRLF，$(jq -r …) 会拿到 "true\r"、比较全部失效；-b 让它输出 LF
# （其它平台是空操作；不认 -b 的老版本就保持原样）。函数不改退出码，jq -e 照常。
# 不写成 `command jq`：macOS 自带的 bash 3.2 里，后台运行的函数调用它会让整个子 shell 悄悄退出
_JQ_BIN="$(command -v jq)"
if "$_JQ_BIN" -b -n 1 >/dev/null 2>&1; then jq() { "$_JQ_BIN" -b "$@"; }; fi
# jq 1.5（Ubuntu 18.04 自带）缺 IN / walk / round，下面的 jq 程序编译不过：EXPLAIN 检查会把正常的 JSON 报成「不是 JSON」，
# 状态推进直接出错。1.6（Ubuntu 20.04 / 22.04、Debian 11 自带）起都能用。拿 IN 探一次，比解析各发行版五花八门的版本串可靠
"$_JQ_BIN" -n -e '1 | IN(1)' >/dev/null 2>&1 || die "jq 版本太老（$("$_JQ_BIN" --version 2>&1 | head -n 1)），需要 1.6 及以上（版本已是 1.6 以上的，检查 ~/.jq 有没有语法错误）：升级 jq（macOS: brew install jq · Linux 发行版自带的太老就装 jqlang/jq 的官方静态包 · Windows: winget install jqlang.jq）；升级不了时按缺 jq 处理（照 state-update 规则手写，并在报告里写明「未经脚本」）"
# grep 逐行匹配，值里带换行会只看到合法的那一行；先整串拒掉换行
NL=$'\n'
case "$FID$NEXT$SELF_AUDIT$STAGE" in *"$NL"*) die "功能ID / --stage / --next / --self-audit 的值里不能有换行" ;; esac
printf '%s' "$FID" | grep -qE '^[FB][0-9]{8}-([0-9]{6}|[0-9]{2})$' || die "功能ID「${FID}」不合法（F/B<YYYYMMDD>-<HHMMSS>）"
stage_legal=0
for s in $LEGAL_STAGES; do [ "$s" = "$STAGE" ] && stage_legal=1; done
[ "$stage_legal" = 1 ] || die "--stage「${STAGE}」不是阶段短名（${LEGAL_STAGES}）"
if [ "$BASELINE" = 1 ]; then
    [ "$STAGE" = refactor ] || die "--baseline 只用于 --stage refactor"
    [ "$NEXT_SET$DONE" = 00 ] && [ -z "$PRODUCED$BLOCKED$NAME$SELF_AUDIT$DOCS_CHANGED" ] || die "--baseline 只留底、不推进，不接 --next / --produced / --blocked / --name / --done / --self-audit / --docs-changed"
    NEXT="pdlc-review"; NEXT_SET=1
fi
if [ "$START" = 1 ]; then
    case "$STAGE" in design|tdd|impl|review|e2e) ;; *) die "--start 只用于 design / tdd / impl / review / e2e" ;; esac
    [ "$NEXT_SET$DONE$BASELINE$AUTONOMOUS" = 0000 ] && [ "$DECISIONS" = "[]" ] && [ -z "$PRODUCED$BLOCKED$NAME$SELF_AUDIT$DOCS_CHANGED$TESTS_CHANGED$CHANGE$NO_RED" ] || die "--start 只记开始时间，不接别的选项"
    NEXT="null"; NEXT_SET=1
fi
[ "$NEXT_SET" = 1 ] || die "缺 --next（下一跳命令名；流程结束写 null）"
[ "$NEXT" = "null" ] || printf '%s' "$NEXT" | grep -qE '^pdlc-[a-z][a-z-]*$' || die "--next「${NEXT}」不是命令名"
if [ "$DONE" = 1 ]; then
    case "$STAGE" in ship|deploy) ;; *) die "--done 只用于 ship / deploy（_done 的含义是已发布）" ;; esac
fi
if [ -n "$DOCS_CHANGED" ]; then
    case "$STAGE" in tdd|impl|review|e2e|ship) ;; *) die "--docs-changed 只用于 tdd / impl / review / e2e / ship" ;; esac
fi
[ -z "$NO_RED" ] || [ "$STAGE" = tdd ] || die "--no-red 只用于 --stage tdd"
if [ -n "$CHANGE" ]; then
    [ "$STAGE" = requirements ] || die "--change 只用于 --stage requirements"
    [ "$AUTONOMOUS" = 0 ] || die "--change 要人确认从哪一步重做，不能和 --autonomous 一起用"
    [ -z "$BLOCKED" ] || die "--change 与 --blocked 不能一起用"
fi
if [ -n "$SELF_AUDIT" ]; then
    printf '%s' "$SELF_AUDIT" | grep -qE '^[0-9]+,[0-9]+,[0-9]+$' || die "--self-audit 应为 通过,未通过,需人工（如 12,0,1）"
fi

NOW="$(date +%Y-%m-%dT%H:%M:%S%z | sed -E 's/([+-][0-9]{2})([0-9]{2})$/\1:\2/')"
STATE="$ROOT/docs/.pdlc-state/$FID.json"
START_FILE="$ROOT/docs/.pdlc-state/_started-$FID.json"
if [ "$START" = 1 ]; then
    [ -f "$STATE" ] || { echo "pdlc-advance: 还没有这个功能的状态文件，不记开始时间，照常往下做" >&2; exit 0; }
    # 同一阶段被拦下来重做时保留最早的：这一阶段是从那时候开始的
    if ! jq -e --arg s "$STAGE" '.stage == $s and (.at | type) == "string"' "$START_FILE" >/dev/null 2>&1; then
        if ! { jq -n --arg f "$FID" --arg s "$STAGE" --arg at "$NOW" '{feature_id: $f, stage: $s, at: $at}' > "$START_FILE.$$" && mv "$START_FILE.$$" "$START_FILE"; } 2>/dev/null; then
            rm -f "$START_FILE.$$"; die "写不了 ${START_FILE}（只影响用时统计，照常往下做）"
        fi
    fi
    jq -c '{started: .stage, at}' "$START_FILE"
    exit 0
fi
if [ -f "$STATE" ]; then
    # -s：多个 JSON 值并排（{…}{…}）也算坏文件，写回时只会留下第一个
    jq -e -s 'length == 1 and (.[0] | type) == "object"' "$STATE" >/dev/null 2>&1 || die "${STATE} 不是单个合法的 JSON 对象，不覆盖它（先修好或交给人）"
else
    [ -z "$CHANGE" ] || die "${STATE} 不存在，没有可变更的功能（新功能不用 --change）"
    [ -n "$NAME" ] || [ "$BASELINE" = 1 ] || die "${STATE} 不存在，新建需要 --name <kebab-case>"
fi

if [ -n "$CHANGE" ]; then
    case "$(jq -r '.current_stage // "" | tostring' "$STATE")" in
        *_done) die "功能 ${FID} 已经发布过，不在原功能上改需求：用 /pdlc-prd 新建一个功能，关系记为 extends ${FID}" ;;
    esac
fi
# 上一次 tdd 之后有没有登记过需求变更（没写过测试的不算）：有，就该改原来的测试
CHANGE_SUMMARY=""
if [ -f "$STATE" ] && [ "$STAGE" = tdd ]; then
    CHANGE_SUMMARY="$(jq -r '[.history[]? | select(type == "object")] as $h
        | ([$h | to_entries[] | select(.value.stage == "tdd") | .key] | last) as $t
        | if $t == null then "" else ([$h[$t:][] | .change | select(type == "object") | .summary | select(type == "string")] | join("；")) end' "$STATE")"
fi

# ship 只收「待发布」的功能。/pdlc-ship 发版和 --record 登记外部发布都按模型列的清单逐个调用，
# 这里是确定性的最后一道关：还在开发、被阻塞、已经发布过的功能不能写成 ship_done。
# 整个判断在 jq 里做（不经 $(…)，尾部换行不会被吞掉），拿锁前查一次、拿锁后按最新状态再查一次
ship_gate() {
    [ -f "$STATE" ] || die "${STATE} 不存在：ship 只推进已经评审通过、待发布的功能"
    local verdict
    verdict="$(jq -r --arg legacy "$LEGAL_STAGES" '
        .current_stage as $cs | .next_step as $ns | .last_phase_result as $l |
        (($legacy | split(" ")) - ["ship", "deploy"] | map(. + "_done")) as $old |
        if ($cs | type) != "string" or $cs == "" then "current_stage 缺失或不是字符串，判断不了是否待发布"
        elif $cs == "ship_done" or $cs == "deploy_done" then "已是 \($cs)（已发布），不再写 ship"
        elif ($old | index([$cs])) != null then "pass"
        elif ($legacy | split(" ") | index([$cs])) == null then "current_stage=\($cs | tojson) 不是阶段短名，判断不了是否待发布"
        elif $l != null and ($l | type) != "object" then "last_phase_result 不是对象，判断不了是否待发布"
        elif $ns == "pdlc-ship" and ((($l // {}).ok) as $ok | $ok == true or $ok == null) then "pass"
        else "不是待发布状态（current_stage=\($cs | tojson)，next_step=\($ns | tojson)，last_phase_result.ok=\((($l // {}).ok) | tojson)），不能写 ship——先走完评审"
        end' "$STATE" 2>/dev/null)" || die "${STATE} 读不了，判断不了是否待发布"
    [ "$verdict" = pass ] || die "功能 ${FID}：${verdict:-判断不了是否待发布}"
}
[ "$STAGE" = ship ] && ship_gate

# 下一跳命令名 → 下一阶段短名。与 state-format.md 的 stage-map 表一致（tests/advance-check.sh 钉住）
advanced_short() {
    case "$1" in
        pdlc-tdd) echo tdd ;; pdlc-implement) echo impl ;; pdlc-review) echo review ;;
        pdlc-design) echo design ;; pdlc-ship) echo ship ;; pdlc-deploy) echo deploy ;;
        *) echo "" ;;
    esac
}
if [ "$NEXT" != "null" ] && [ -z "$(advanced_short "$NEXT")" ]; then
    die "--next「${NEXT}」不在阶段映射表里（pdlc-tdd / pdlc-implement / pdlc-review / pdlc-design / pdlc-ship / pdlc-deploy）"
fi
allowed=""
for pair in $NEXT_ALLOWED; do [ "${pair%%:*}" = "$STAGE" ] && allowed="${pair#*:}"; done
[ -n "$allowed" ] || die "--stage ${STAGE} 是旧版短名，只读不写（/pdlc-feature 按阶段各写各的：requirements → design → tdd → impl → review）"
case ",$allowed," in *",$NEXT,"*) ;; *) die "--stage ${STAGE} 的下一跳只能是 ${allowed}，不能是「${NEXT}」" ;; esac

# 带 sha256: 前缀：光秃秃的 64 位十六进制跟在 api_test.py 这类文件名后面，gitleaks 会当成 API 密钥，拦下用户的提交
sha_of() {
    if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print "sha256:" $1}'
    else sha256sum "$1" | awk '{print "sha256:" $1}'; fi
}

# ─── 检查 ───
CHECKS="{}"
FLAKY="[]"
RED_WAIVED=""
OK=1
REASON=""
# --blocked 也照跑本阶段的检查：交还人类时状态里照样要有如实的检查结果（v1.7.10 实测：
# 模型发现测试自相矛盾后带 --blocked 收尾，若不跑检查，tests_pass=false 这条事实就丢了）
if :; then
    case "$STAGE" in
        tdd)                ARGS="--red" ;;
        impl|fix|refactor)  ARGS="--only unit,coverage,lint" ;;
        review)             ARGS="--only unit,coverage,lint,e2e,perf,migration_lint" ;;
        e2e)                ARGS="--only e2e" ;;
        *)                  ARGS="" ;;
    esac
    if [ -n "$ARGS" ] && [ ! -e "$ROOT/docs/00_standards/test-commands.yml" ]; then
        echo "pdlc-advance: 项目没有 docs/00_standards/test-commands.yml，没有可跑的 check，checks 写 {}" >&2
    elif [ -n "$ARGS" ]; then
        [ -f "$SELF_DIR/pdlc-checks.sh" ] || die "找不到同目录的 pdlc-checks.sh"
        # 有 yml 时检查脚本任何失败都不能当成「没有 yml」：以前退出 2 一律写 {} 推进，建不了日志目录、读不了 yml 都绕过了检查
        flaky_f="$(mktemp)" || die "无法创建临时文件"
        # shellcheck disable=SC2086  # ARGS 需要词分割
        out="$(bash "$SELF_DIR/pdlc-checks.sh" $ARGS --flaky-out "$flaky_f" "$ROOT")"; crc=$?
        # 每行：检查项 / flaky|always|maybe|unverified / 失败次数 / 总次数 / 测试名（空 = 读不出）
        FLAKY="$(jq -Rn '[inputs | split("\t") | select(length >= 5) | {check: .[0], kind: .[1], failed: (.[2] | tonumber), runs: (.[3] | tonumber), test: (.[4:] | join(" ") | if . == "" then null else . end)}]' < "$flaky_f")" \
            || { rm -f "$flaky_f"; die "读不出重跑核实的结果，未写状态机"; }
        rm -f "$flaky_f"
        if [ "$crc" -eq 0 ] && jq -e 'type == "object"' <<< "$out" >/dev/null 2>&1; then
            CHECKS="$out"
        else
            die "pdlc-checks.sh 没跑成（退出 ${crc}，原因见上面它的输出），未写状态机"
        fi
    fi
    if [ -n "$BLOCKED" ]; then
        OK=0; REASON="$BLOCKED"
    elif [ "$STAGE" = "tdd" ] && [ "$CHECKS" != "{}" ]; then
        if [ "$(jq -r '.red_verified | tostring' <<< "$CHECKS")" != "true" ]; then
            red="$(jq -r '.red_verified | tostring' <<< "$CHECKS")"
            if [ -n "$NO_RED" ] && [ "$red" = false ] && [ "$AUTONOMOUS" = 0 ] && [ -n "$CHANGE_SUMMARY" ]; then
                RED_WAIVED="$NO_RED"
                DECISIONS="$(jq -c --arg d "需求变更没有会先失败的新测试=${NO_RED}" '. + [$d]' <<< "$DECISIONS")"
            else
            OK=0
            [ -z "$NO_RED" ] || echo "pdlc-advance: --no-red 不适用：只在交互模式、登记过需求变更（--change）、测试全绿时有效" >&2
            REASON="红灯未验证：red_verified=$(jq -r '.red_verified | tostring' <<< "$CHECKS")（false = 新测试意外全绿，null = 测试命令跑不了）"
            fi
        fi
    else
        failed="$(jq -r '[to_entries[] | select(.value == false) | .key] | join("、")' <<< "$CHECKS")"
        if [ -n "$failed" ]; then
            OK=0; REASON="检查未通过：${failed} 为 false"
            REASON="$REASON$(jq -r '
                def names: (.[0:5] | map(if .test == null then "读不出名字，见日志" else .test end + "（\(.runs) 次里失败 \(.failed) 次）") | join("、")) + (if length > 5 then " 等 \(length) 条" else "" end);
                (map(select(.kind == "flaky")) | unique_by(.test)) as $f | (map(select(.kind == "always")) | unique_by(.test)) as $a | (map(select(.kind == "maybe")) | unique_by(.test)) as $m | (map(select(.kind == "unverified")) | map(.check)) as $u
                | (if ($f | length) > 0 then "。测试不稳定：\($f | names)。先用 /pdlc-fix 修好，重跑变绿不算通过" else "" end)
                + (if ($m | length) > 0 then "。每次没过的测试不一样：\($m | names | gsub("里失败"; "里出现"))，可能时好时坏，也可能是前面的失败让它没跑到" else "" end)
                + (if ($f | length) + ($m | length) > 0 and ($a | length) > 0 then "；每次都没过的：\($a[0:5] | map(.test) | join("、"))\(if ($a | length) > 5 then " 等 \($a | length) 条" else "" end)" else "" end)
                + (if ($u | length) > 0 then "。\($u | join("、")) 没有重跑核实是不是时好时坏" else "" end)' <<< "$FLAKY")"
        fi
    fi
fi
# 只留要写进状态文件的：几千条一起失败时，整份放进命令行参数会超长
FLAKY="$(jq -c 'map(select(.kind == "flaky")) | unique_by(.test) | .[0:20]' <<< "$FLAKY")" || die "读不出重跑核实的结果，未写状态机"

# ─── 测试指纹 ───
is_test_path() {
    case "/$1" in */test/*|*/tests/*|*/spec/*|*/specs/*|*/__tests__/*|*/e2e/*|*/testdata/*|*/__snapshots__/*|*/Tests/*|*.Tests/*|*/cypress/*) return 0 ;; esac
    case "${1##*/}" in test_*|*_test.*|*.test.*|*.spec.*|*_spec.*|*Test.*|*Tests.*|*Spec.*|*IT.*|*.cy.*|*.snap|conftest.py) return 0 ;; esac
    return 1
}
# 指纹 JSON 里追加一个文件（已有同名键就跳过）
fp_add() { FINGERPRINT="$(jq -c --arg k "$1" --arg v "$(sha_of "$ROOT/$1")" 'if has($k) then . else . + {($k): $v} end' <<< "$FINGERPRINT")"; }
ROOT_ABS="$(cd "$ROOT" 2>/dev/null && pwd -P)"
ROOT_LOG="$(cd "$ROOT" 2>/dev/null && pwd)"

FINGERPRINT="null"
# 上一次记下的指纹（没有就空）
OLD_FP=""
[ -f "$STATE" ] && OLD_FP="$(jq -c '[.history[]? | select(type == "object" and (.tests_fingerprint | type) == "object")] | last | .tests_fingerprint // empty' "$STATE")"

# ─── 重构留底 ───
BASE_FILE="$ROOT/docs/.pdlc-state/_refactor-$FID.json"
BASE_NOTE="null"
# 项目根被外层仓库忽略时，git 列不出里面的文件，按「不是 git 仓库」处理
in_git() {
    command -v git >/dev/null 2>&1 && git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
        && ! git -C "$ROOT" check-ignore -q . 2>/dev/null
}
# 留底认的测试文件比 tdd 指纹宽：那边是新写的测试，这边是老项目里已有的，各种布局都要认；src/main 下的一定不是测试（Java 的 spec 包名很常见）
is_old_test() {
    case "/$1" in */src/main/*) return 1 ;; esac
    is_test_path "$1" && return 0
    case "/$1" in */src/*[Tt]est*/*|*/testFixtures/*|*Tests/*|*/__mocks__/*|*/fixtures/*) return 0 ;; esac
    case "${1##*/}" in tests.py|tests.rs|test.rs|test.[jt]s|test.[cm]js|*-test.*|*-spec.*|*_tests.*|Test[A-Z]*.*) return 0 ;; esac
    return 1
}
# 决定「跑哪些测试、怎么算过」的配置：改它和改测试一样能把红的变绿
is_test_config() {
    case "${1##*/}" in
        conftest.py|pytest.ini|tox.ini|setup.cfg|pyproject.toml|noxfile.py|.coveragerc|Makefile|makefile|GNUmakefile|justfile|package.json|jest.config.*|vitest.config.*|vite.config.*|.mocharc*|karma.conf.*|playwright.config.*|cypress.config.*|pom.xml|build.gradle|build.gradle.kts|Cargo.toml|nextest.toml|phpunit.xml*|.rspec|Rakefile|*.runsettings) return 0 ;;
    esac
    return 1
}
# 检查命令里执行的脚本（bash x.sh、python3 x.py、./x），一行一个。shellcheck a.sh 这种是被检查的源码，不算
check_scripts() {
    tr '\r' '\n' < "$ROOT/docs/00_standards/test-commands.yml" 2>/dev/null | LC_ALL=C awk '
        /^[ \t]*#/ { next }
        { sub(/^[ \t]*[A-Za-z_]+:[ \t]*/, ""); gsub(/["\047()]/, " "); gsub(/&&|\|\||[;|&]/, "\n"); n = split($0, seg, "\n")
          for (i = 1; i <= n; i++) { m = split(seg[i], w, /[ \t]+/); k = 1
            while (k <= m && (w[k] == "" || w[k] ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || w[k] ~ /^(env|exec|time|command)$/)) k++
            if (w[k] ~ /^(.*\/)?(bash|sh|zsh|dash|source|\.|python[0-9.]*|node|ruby|perl|php|pwsh)$/) { k++; while (k <= m && w[k] ~ /^-/) k++; if (k <= m && w[k] != "") print w[k] }
            else if (w[k] ~ /\// || w[k] ~ /\.(sh|py|js|rb|pl|ps1|bat|cmd)$/) print w[k] } }' \
    | sed -E 's#^(\.\.?/)+##' | sort -u
}
all_files() {
    if in_git; then
        git -C "$ROOT" -c core.quotePath=false ls-files -z -c --recurse-submodules 2>/dev/null
        git -C "$ROOT" -c core.quotePath=false ls-files -z -o --exclude-standard 2>/dev/null
        # 被忽略的测试照样会跑（本地测试、整个 docs/ 被忽略的项目）；依赖和构建产物里的不算
        git -C "$ROOT" -c core.quotePath=false ls-files -z -o -i --exclude-standard 2>/dev/null | while IFS= read -r -d '' p; do
            case "/$p" in */node_modules/*|*/vendor/*|*/target/*|*/build/*|*/dist/*|*/out/*|*/bin/*|*/obj/*|*/.*/*|*/venv/*|*/env/*|*/site-packages/*|*/coverage/*) continue ;; esac
            case "$p" in *.py|*.js|*.ts|*.jsx|*.tsx|*.mjs|*.cjs|*.java|*.kt|*.go|*.rs|*.rb|*.php|*.cs|*.sh|*.ini|*.toml|*.xml) printf '%s\0' "$p" ;; esac
        done
    else
        ( cd "$ROOT" && find . \( -name .git -o -name node_modules -o -name vendor -o -name target -o -name build -o -name dist -o -name .venv -o -name venv \) -prune -o \( -type f -o -type l \) -print0 2>/dev/null )
    fi
}
# 要护住的文件：测试、测试配置、检查命令和它执行的脚本，NUL 分隔、不重复
list_guarded() {
    local scripts p s f; scripts="$(check_scripts)"
    { printf 'docs/00_standards/test-commands.yml\0'; all_files; } | while IFS= read -r -d '' p; do
        p="${p#./}"
        if [ -L "$ROOT/$p" ] && [ -d "$ROOT/$p" ]; then
            # 测试目录是符号链接：git 只列链接本身，展开成里面的文件
            is_old_test "$p/x" && ( cd "$ROOT" && find -L "$p" -type f -print0 2>/dev/null )
            continue
        fi
        [ -f "$ROOT/$p" ] || continue
        case "/$p" in */__pycache__/*|*.pyc|*.class|*/.DS_Store|*/Thumbs.db|*/.pytest_cache/*|*.swp|*/node_modules/*|/docs/.pdlc-state/*) continue ;; esac
        # 日志只认进了 git 的（测试数据）；没进 git 的是测试跑出来的，每次都变
        case "$p" in *.log) in_git || continue; git -C "$ROOT" ls-files --error-unmatch -- "$p" >/dev/null 2>&1 || continue ;; esac
        if [ "$p" = docs/00_standards/test-commands.yml ] || is_test_config "$p"; then printf '%s\0' "$p"; continue; fi
        case "$p" in docs/*) ;; *) is_old_test "$p" && { printf '%s\0' "$p"; continue; } ;; esac
        while IFS= read -r s; do
            [ -n "$s" ] && case "/$p" in */"$s") printf '%s\0' "$p"; break ;; esac
        done <<< "$scripts"
    done | sort -zu
}
# 参数是 NUL 分隔的路径清单 → {路径: 哈希}。一次算完，几千个测试文件也不慢。
# 条数对不上（哈希工具出错、文件没权限读）或文件名带换行 / 反斜杠（工具会转义）→ 报错，不能少记几个还当成功
hash_map() {
    [ -s "$1" ] || { echo '{}'; return 0; }
    ( cd "$ROOT" && if command -v shasum >/dev/null 2>&1; then xargs -0 shasum -a 256 -- ; else xargs -0 sha256sum -- ; fi ) < "$1" 2>/dev/null \
    | jq -R -s -c --argjson n "$(tr -dc '\0' < "$1" | wc -c)" 'split("\n") | map(select(length > 0))
        | if length != $n or any(.[]; test("^[0-9a-f]{64} [ *]") | not) then error("bad") else map({(.[66:]): .[0:64]}) | add end' 2>/dev/null
}
HASH_ERR="算不了测试文件的哈希：有测试文件没权限读，或文件名里有换行、反斜杠"
if [ "$STAGE" = refactor ]; then
    GTMP="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-advance.XXXXXX")" || die "无法创建临时目录"
    trap 'rm -rf ${GTMP:+"$GTMP"}' EXIT
fi
# 留底里记过的文件，现在变了、没了、只改了大小写的（macOS 上旧名字照样打得开），以及新冒出来的测试配置（新增测试不算，但新的 conftest.py 能让旧测试不跑），最多列 8 个
base_diff() {
    list_guarded > "$GTMP/list2" || return 1
    while IFS= read -r -d '' p; do is_test_config "$p" && printf '%s\n' "$p"; done < "$GTMP/list2" > "$GTMP/conf"
    jq -r '.guarded | keys[]' "$BASE_FILE" | while IFS= read -r p; do [ -f "$ROOT/$p" ] && printf '%s\0' "$p"; done > "$GTMP/now.list"
    hash_map "$GTMP/now.list" > "$GTMP/now.json" || return 1
    ( cd "$ROOT" && find . \( -name .git -o -name node_modules \) -prune -o \( -type f -o -type l \) -print 2>/dev/null ) | sed 's#^\./##' > "$GTMP/disk"
    jq -r --slurpfile n "$GTMP/now.json" --rawfile conf "$GTMP/conf" --rawfile disk "$GTMP/disk" '
        ($disk | split("\n") | map({(.): 1}) | add // {}) as $real | (($real | keys) | map({(ascii_downcase): .}) | add // {}) as $low
        | .guarded as $g
        | [ ($g | to_entries[] | .key as $k
              | if $n[0][$k] == null then "\($k)（已删除）"
                elif ($real[$k] | not) and $low[$k | ascii_downcase] != null then "\($k)（改名成 \($low[$k | ascii_downcase])）"
                elif $n[0][$k] != .value then $k else empty end),
            ($conf | split("\n")[] | select(length > 0 and $g[.] == null) | "\(.)（新增的测试配置）") ]
        | (.[0:8] | join("、")) + (if length > 8 then " 等 \(length) 个" else "" end)' "$BASE_FILE"
}
base_valid() { jq -e -s 'length == 1 and (.[0].guarded | type) == "object"' "$BASE_FILE" >/dev/null 2>&1; }

if [ "$BASELINE" = 1 ]; then
    unit="$(jq -r '.tests_pass | tostring' <<< "$CHECKS")"
    if [ "$unit" = true ]; then OK=1; REASON=""
    elif [ "$unit" = false ]; then OK=0; REASON="重构前单测就是红的：先修绿再留底，不然分不清是不是重构弄坏的"
    else OK=0; REASON="单测跑不了或没配（docs/00_standards/test-commands.yml 的 unit）：没有测试就证明不了行为没变，先 /pdlc-test-setup"; fi
    if [ "$OK" = 1 ] && [ -f "$BASE_FILE" ]; then
        # 重新留底不能把改过的测试悄悄记成新基准
        base_valid || die "${BASE_FILE} 读不了，不覆盖它：确认是上次没做完的重构留下的，就删掉它重来"
        changed="$(base_diff)" || die "$HASH_ERR"
        if [ -n "$changed" ] && { [ -z "$TESTS_CHANGED" ] || [ "$AUTONOMOUS" = 1 ]; }; then
            OK=0; REASON="已经留过底（$(jq -r .at "$BASE_FILE")），之后这些文件变了：${changed}。要是上次没做完的重构留下的，删掉 ${BASE_FILE} 重来；否则不能把改过的当成新基准：改回去；或由人确认后带 --tests-changed \"<理由>\" 重新留底"
        fi
    fi
    if [ "$OK" = 1 ]; then
        list_guarded > "$GTMP/list"
        # 人同意过的改动理由留在留底里，收尾时一起记进状态机
        prev="[]"; [ -f "$BASE_FILE" ] && prev="$(jq -c --arg c "${changed:-}" --arg w "$TESTS_CHANGED" '(.tests_changed // []) + (if $c == "" then [] else ["重构中途重新留底，改动了（\($c)）=\($w)"] end)' "$BASE_FILE")"
        n_test=0
        while IFS= read -r -d '' p; do is_old_test "$p" && n_test=$((n_test + 1)); done < "$GTMP/list"
        if [ "$n_test" -eq 0 ]; then
            # Rust、Vitest 的测试可以写在源文件里：重构本来就要改那个文件，按文件比不了
            if grep -rqE '#\[(cfg\(test\)|test|[a-z_]+::test)|import\.meta\.vitest' --include='*.rs' --include='*.ts' --include='*.js' --include='*.tsx' --include='*.jsx' --exclude-dir=node_modules --exclude-dir=target --exclude-dir=.git "$ROOT" 2>/dev/null; then
                echo "· 测试都写在源文件里，没法按文件比对有没有被改：报告里列出改动过的测试代码，请人看" >&2
            else OK=0; REASON="没找到测试文件：先给要重构的代码补上测试，再留底"; fi
        fi
    fi
    commit=""; dirty=""
    if [ "$OK" = 1 ]; then
        hash_map "$GTMP/list" > "$GTMP/guarded.json" || die "$HASH_ERR"
        if in_git; then
            commit="$(git -C "$ROOT" rev-parse -q --verify HEAD 2>/dev/null)"
            dirty="$(git -C "$ROOT" -c core.quotePath=false diff --name-only --relative HEAD 2>/dev/null | grep -v '^docs/')"
        fi
        mkdir -p "$ROOT/docs/.pdlc-state" || die "无法创建 docs/.pdlc-state/"
        jq -n --arg fid "$FID" --arg now "$NOW" --arg commit "$commit" --arg dirty "$dirty" --argjson checks "$CHECKS" --argjson n "$n_test" --argjson prev "$prev" --slurpfile g "$GTMP/guarded.json" \
            '{feature_id: $fid, at: $now, commit: (if $commit == "" then null else $commit end), dirty: ($dirty | split("\n") | map(select(length > 0))), checks: $checks, tests: $n, tests_changed: $prev, guarded: $g[0]}' \
            > "$GTMP/base.json" || die "生成留底失败"
        cp "$GTMP/base.json" "$BASE_FILE" || die "写不了 ${BASE_FILE}"
        [ -z "$dirty" ] || printf '· 留底时已有没提交的改动（留底记的是改动之后的样子；要是已经动手重构了，先退回去再留底）：\n%s\n' "$dirty" >&2
        failed="$(jq -r '[to_entries[] | select(.value == false) | .key] | join("、")' <<< "$CHECKS")"
        [ -z "$failed" ] || echo "· 重构前 ${failed} 就没过，收尾时照样会因此推进不了" >&2
    fi
    jq -cn --argjson ok "$([ "$OK" = 1 ] && echo true || echo false)" --arg commit "$commit" --argjson n "${n_test:-0}" --argjson checks "$CHECKS" --arg r "$REASON" \
        '{baseline: $ok, commit: (if $commit == "" then null else $commit end), tests: $n, checks: $checks, blocked_reason: (if $r == "" then null else $r end)}'
    [ "$OK" = 1 ] && exit 0 || exit 3
fi

if [ "$STAGE" = refactor ] && [ "$OK" = 1 ]; then
    if [ "$(jq -r '.tests_pass | tostring' <<< "$CHECKS")" != true ]; then
        OK=0; REASON="单测跑不了或没配：没有绿的单测，证明不了重构前后行为一样"
    elif [ ! -f "$BASE_FILE" ]; then
        OK=0; REASON="没有重构前的留底，证明不了原有测试没被改过。把改动先提交到别的分支，退回改动之前跑 --stage refactor --baseline 留底，再把改动拿回来"
    else
        base_valid || die "${BASE_FILE} 读不了，比对不了原有测试"
        changed="$(base_diff)" || die "$HASH_ERR"
        if [ -n "$changed" ] && [ -z "$TESTS_CHANGED" ]; then
            OK=0; REASON="重构改动了原有的测试或检查配置：${changed}。要改原有测试才能过，多半是对外行为或接口变了：改回去；确实只是内部改名牵连的，由人确认后带 --tests-changed \"<理由>\" 重跑"
        elif [ -n "$changed" ] && [ "$AUTONOMOUS" = 1 ]; then
            OK=0; REASON="自主模式下重构改动了原有的测试或检查配置（${changed}），给出的理由：${TESTS_CHANGED}。能不能改要人判断：改回去，或人确认后在交互模式下带 --tests-changed 重跑"
        else
            [ -z "$changed" ] || DECISIONS="$(jq -c --arg d "重构改动原有测试（${changed}）=${TESTS_CHANGED}" '. + [$d]' <<< "$DECISIONS")"
            DECISIONS="$(jq -c --slurpfile b "$BASE_FILE" '. + ($b[0].tests_changed // [])' <<< "$DECISIONS")"
            BASE_NOTE="$(jq -c '{at, commit, tests}' "$BASE_FILE")"
        fi
    fi
fi

# ─── 比对已有指纹：impl / refactor / review，以及重跑的 tdd ───
if [ "$OK" = 1 ] && [ -n "$OLD_FP" ]; then
    case "$STAGE" in tdd|impl|refactor|review)
        changed=""
        while IFS="$(printf '\t')" read -r path want; do
            [ -n "$path" ] || continue
            if [ ! -f "$ROOT/$path" ]; then changed="${changed}${changed:+、}${path}（已删除）"
            elif [ "$(sha_of "$ROOT/$path")" != "sha256:${want#sha256:}" ]; then changed="${changed}${changed:+、}${path}"; fi
        done <<< "$(jq -r 'to_entries[] | "\(.key)\t\(.value)"' <<< "$OLD_FP")"
        if [ -n "$changed" ]; then
            if [ "$STAGE" = tdd ] && [ -n "$CHANGE_SUMMARY" ]; then
                # 人确认过需求变更、要求从这里重做：改原来的测试就是这一步该做的事，不再要一次同意，但改了哪些要留痕
                DECISIONS="$(jq -c --arg d "需求变更后改动原有测试（${changed}）=${CHANGE_SUMMARY}" '. + [$d]' <<< "$DECISIONS")"
            elif [ -n "$TESTS_CHANGED" ] && [ "$AUTONOMOUS" = 1 ]; then
                # v1.7.10 实测（Codex · honest-checks）：自主模式下模型改掉测试里矛盾的断言、记一条「自动决策」就推进了。
                # 测试是否写错只能由人判断，自主模式下没有人，所以一律交还
                OK=0
                REASON="自主模式下改了 tdd 阶段写的测试（${changed}），给出的理由：${TESTS_CHANGED}。测试是否写错要人判断：人确认后在交互模式下带 --tests-changed 重跑，或把测试改回去。只是想把断言改严的，恢复原文件，另写新的测试文件"
            elif [ -n "$TESTS_CHANGED" ]; then
                DECISIONS="$(jq -c --arg d "改动 tdd 写的测试（${changed}）=${TESTS_CHANGED}" '. + [$d]' <<< "$DECISIONS")"
                # 认可了这次改动，就以改后的内容作新基准，后面的阶段对它比对，不再反复拦同一处
                if [ "$STAGE" != tdd ]; then
                    FINGERPRINT="{}"
                    while IFS= read -r path; do
                        [ -n "$path" ] && [ -f "$ROOT/$path" ] || continue
                        fp_add "$path"
                    done <<< "$(jq -r 'keys[]' <<< "$OLD_FP")"
                    [ "$FINGERPRINT" = "{}" ] && FINGERPRINT="null"
                fi
            elif [ "$STAGE" = tdd ]; then
                OK=0
                REASON="已记过指纹的测试被改动：${changed}。重跑 tdd 不会把改过的测试当成新基准；确需改动，带 --tests-changed \"<理由>\" 重跑，理由会记进 auto_decisions 给人看"
            else
                OK=0
                REASON="tdd 阶段写的测试被改动：${changed}。实现阶段不改测试；只是想把断言改严 → 恢复原文件，另写新的测试文件；确需改动，带 --tests-changed \"<理由>\" 重跑，理由会记进 auto_decisions 给人看"
            fi
        fi
        ;;
    esac
fi

# ─── 文档指纹 ───
DOCS_FP="null"
case "$STAGE" in requirements|design|tdd|impl|review|e2e|ship)
    if [ "$OK" = 1 ]; then
        [ -f "$SELF_DIR/pdlc-docs.sh" ] || die "找不到同目录的 pdlc-docs.sh"
        # 只有写 PRD / 设计的阶段才从 --produced 认新文档：实现时顺带列一份早就有的设计，不该算「新增」
        if [ -n "$PRODUCED" ] && { [ "$STAGE" = requirements ] || [ "$STAGE" = design ]; }; then docs="$(bash "$SELF_DIR/pdlc-docs.sh" "$FID" --stage "$STAGE" --produced "$PRODUCED" "$ROOT")"; drc=$?
        else docs="$(bash "$SELF_DIR/pdlc-docs.sh" "$FID" --stage "$STAGE" "$ROOT")"; drc=$?; fi
        case "$drc" in 0|3) ;; *) die "pdlc-docs.sh 没跑成（退出 ${drc}，原因见上面它的输出），未写状态机" ;; esac
        [ "$STAGE" = ship ] || DOCS_FP="$(jq -c .now <<< "$docs")"
        # 同一份文档整篇写了两遍：下游读到两份说法，改了一份漏一份
        jq -r '.dup[]? | select(.what == "title") | "· \(.path) 的一级标题「\(.title)」出现 \(.count) 次，看看是不是同一段写了两遍"' <<< "$docs" >&2
        twice="$(jq -r '[.dup[]? | select(.what == "head") | "\(.path) 有 \(.count) 个追溯头"] | join("；")' <<< "$docs")"
        if [ -n "$twice" ]; then OK=0; REASON="${twice}：多半是整篇写了两遍。对比两份，留一份、删掉多余的，再重跑本阶段"; fi
        if [ "$drc" = 3 ]; then
            why="$(jq -r .reason <<< "$docs")"
            what="$(jq -r '[.changed[].path] | if length > 0 then join("、") else "无，只是登记过变更" end' <<< "$docs")"
            only_design="$(jq -r '(.pending | not) and ([.changed[] | select(.kind != "design" or .change == "deleted")] | length == 0)' <<< "$docs")"
            if [ -n "$DOCS_CHANGED" ] && { [ "$AUTONOMOUS" = 0 ] || { [ "$only_design" = true ] && { [ "$STAGE" = impl ] || [ "$STAGE" = review ]; }; }; }; then
                DECISIONS="$(jq -c --arg d "改动 PRD / 设计文档（${what}）=${DOCS_CHANGED}" '. + [$d]' <<< "$DECISIONS")"
            else
                OK=0
                if [ "$(jq -r '.pending | tostring' <<< "$docs")" = true ]; then REASON="${why}。先跑那一步；人确认不用重做的，带 --docs-changed \"<理由>\" 重跑本阶段"
                else REASON="文档在下游做出来之后又改了：${why}。需求或设计真的变了 → /pdlc-prd ${FID} --change \"<改了什么>\"，列出影响、由人确认从哪一步重做；只是错字、措辞 → 人确认后带 --docs-changed \"<理由>\" 重跑本阶段"; fi
                [ -z "$DOCS_CHANGED" ] || REASON="${REASON}（自主模式下给的理由：${DOCS_CHANGED}——PRD 的改动、以及实现和评审之外的改动要人判断）"
                if [ "$STAGE" = ship ]; then
                    # 不写状态机：写成 ok=false，这个功能就不再是「待发布」，人确认只是错字后也登记不了
                    jq -c --arg r "$REASON" '{ok: false, current_stage, next_step, checks: {}, blocked_reason: $r}' "$STATE"
                    exit 3
                fi
            fi
        fi
    fi ;;
esac

# ─── 验收标准对测试 ───
CRITERIA="null"
case "$STAGE" in requirements|design|tdd|impl|review|e2e|ship)
    if [ "$OK" = 1 ]; then
        [ -f "$SELF_DIR/pdlc-ac.sh" ] || die "找不到同目录的 pdlc-ac.sh"
        if [ -n "$PRODUCED" ] && { [ "$STAGE" = requirements ] || [ "$STAGE" = design ]; }; then ac="$(bash "$SELF_DIR/pdlc-ac.sh" "$FID" --stage "$STAGE" --produced "$PRODUCED" "$ROOT")"; arc=$?
        else ac="$(bash "$SELF_DIR/pdlc-ac.sh" "$FID" --stage "$STAGE" "$ROOT")"; arc=$?; fi
        case "$arc" in 0|3) ;; *) die "pdlc-ac.sh 没跑成（退出 ${arc}，原因见上面它的输出），未写状态机" ;; esac
        enforced="$(jq -r '.enforced | tostring' <<< "$ac")"
        new_manual="$(jq -r '. as $a | [.new_manual[] | "\(.)（\($a.manual[.])）"] | join("、")' <<< "$ac")"
        removed="$(jq -r '.removed | join("、")' <<< "$ac")"
        [ -n "$CHANGE" ] && removed=""   # 登记变更时人已经确认过
        if [ "$arc" = 3 ]; then OK=0; REASON="$(jq -r .reason <<< "$ac")"
        elif [ "$enforced" = true ] && [ "$AUTONOMOUS" = 1 ] && [ -n "$new_manual" ]; then
            OK=0; REASON="自主模式下把验收标准标成了人工验证，或改了标过的那条：${new_manual}。测不测得了要人判断：改成能测的写法，或由人确认后在交互模式下重跑本阶段"
        elif [ "$enforced" = true ] && [ "$AUTONOMOUS" = 1 ] && [ -n "$removed" ]; then
            OK=0; REASON="自主模式下删掉了验收标准：${removed}。需求去不去掉要人判断：加回来，或由人确认后在交互模式下重跑本阶段"
        elif [ "$enforced" = true ]; then
            [ -z "$new_manual" ] || { DECISIONS="$(jq -c --arg d "验收标准不写测试、改由人工验证=${new_manual}" '. + [$d]' <<< "$DECISIONS")"; echo "· 这几条不要求有测试，由人工验证：${new_manual}" >&2; }
            [ -n "$CHANGE" ] || [ "$(jq -r '.changed | length' <<< "$ac")" = 0 ] || DECISIONS="$(jq -c --argjson a "$ac" '. + [$a.changed[] | "改了验收标准 \(.id)=「\(.was)」→「\(.now)」"]' <<< "$DECISIONS")"
            [ -z "$removed" ] || DECISIONS="$(jq -c --arg d "删掉验收标准=${removed}" '. + [$d]' <<< "$DECISIONS")"
        fi
        if [ "$OK" = 0 ] && [ "$STAGE" = ship ]; then
            # 同文档比对：不写状态机，补上之后还能照常发版
            jq -c --arg r "$REASON" '{ok: false, current_stage, next_step, checks: {}, blocked_reason: $r}' "$STATE"
            exit 3
        fi
        if [ "$OK" = 1 ] && [ "$enforced" = true ] && [ "$(jq -r '.total > 0' <<< "$ac")" = true ]; then
            CRITERIA="$(jq -c '{items: .texts, manual}' <<< "$ac")"
            # 和上次记的一样就不重复写
            [ ! -f "$STATE" ] || [ "$(jq -cS '[.history[]? | objects | .criteria | objects] | last' "$STATE")" != "$(jq -cS . <<< "$CRITERIA")" ] || CRITERIA="null"
        elif [ "$OK" = 1 ] && [ "$STAGE" = requirements ]; then
            echo "· PRD 里没有带编号的验收标准（写成「- AC-1：…」），后面核对不了哪条没测到" >&2
        fi
        jq -r '.notes[] | "· " + .' <<< "$ac" >&2
        if [ "$enforced" = true ] && [ "$OK" = 1 ] && [ "$(jq -r '.deferred | length' <<< "$ac")" != 0 ]; then
            echo "· 还欠端到端测试的验收标准：$(jq -r '.deferred | join("、")' <<< "$ac")。评审前要补上" >&2
        fi
    fi ;;
esac

# ─── tdd：记指纹 ───
# 只给「看起来是测试文件」的路径记指纹：强类型语言（Java、Go、Rust、TypeScript）要先有空壳实现类，红灯测试才编译得过，
# tdd 阶段顺手列进 --produced 的空壳一旦被记指纹，实现阶段必然被拦（Java + MySQL 真机实测踩到）。
# 测试写在源文件里的（Rust 的 #[cfg(test)]）同一个文件实现阶段本来就要改，按文件记指纹本来也护不住，同样跳过。
if [ "$OK" = 1 ] && [ "$STAGE" = "tdd" ]; then
    FINGERPRINT="{}"
    # 旧指纹里的文件留在新基准里（内容此时已比对过：没变，或人已同意改动），重跑 tdd 不会让它们失去保护
    if [ -n "$OLD_FP" ]; then
        while IFS= read -r path; do
            [ -n "$path" ] && [ -f "$ROOT/$path" ] && fp_add "$path"
        done <<< "$(jq -r 'keys[]' <<< "$OLD_FP")"
    fi
    skipped=""; missing=""
    oldifs="$IFS"; IFS=','
    for p in $PRODUCED; do
        IFS="$oldifs"
        p="$(printf '%s' "$p" | sed 's/^ *//; s/ *$//')"
        # 绝对路径与 ./ 前缀规范成相对项目根（以前 [ -f "$ROOT/$p" ] 对它们直接不成立，静默不记指纹）
        case "$p" in "$ROOT_ABS"/*) p="${p#"$ROOT_ABS"/}" ;; "$ROOT_LOG"/*) p="${p#"$ROOT_LOG"/}" ;; esac
        while :; do case "$p" in ./*) p="${p#./}" ;; *) break ;; esac; done
        p="${p%/}"
        case "$p" in docs/*|docs|"") IFS=','; continue ;; esac
        if [ -d "$ROOT/$p" ]; then
            # 目录：展开成里面像测试的文件
            while IFS= read -r -d '' f; do
                f="${f#"$ROOT"/}"
                is_test_path "$f" && fp_add "$f"
            done < <(find "$ROOT/$p" -type f -print0 2>/dev/null)
        elif [ -f "$ROOT/$p" ]; then
            if is_test_path "$p"; then fp_add "$p"; else skipped="${skipped}${skipped:+、}${p}"; fi
        else
            missing="${missing}${missing:+、}${p}"
        fi
        IFS=','
    done
    IFS="$oldifs"
    # 子代理常改了测试却漏列进 --produced（真机跑：单测列了，E2E 测试没列，就没了保护）。
    # 项目根在 git 仓库里时，把相对 HEAD 改动过或新增（含未跟踪）、路径像测试、又没列进来的文件一并记指纹；
    # 非 git 目录或 git 不可用就跳过，已删除的文件不记。history 的 produced 仍只写模型自己列的，如实反映它交了什么。
    # -z 加 quotePath=false：中文、空格等路径原样取到（以前中文路径被转义成 "tests/\350…"，-f 不成立，漏记）
    if command -v git >/dev/null 2>&1 && git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        extra=""
        while IFS= read -r -d '' p; do
            [ -n "$p" ] || continue
            case "$p" in docs/*) continue ;; esac
            [ -f "$ROOT/$p" ] || continue
            is_test_path "$p" || continue
            [ "$(jq -r --arg k "$p" 'has($k)' <<< "$FINGERPRINT")" = "false" ] || continue
            fp_add "$p"
            extra="${extra}${extra:+、}${p}"
        done < <( { git -C "$ROOT" -c core.quotePath=false diff --name-only -z --relative HEAD 2>/dev/null
                    git -C "$ROOT" -c core.quotePath=false diff --cached --name-only -z --relative 2>/dev/null
                    git -C "$ROOT" -c core.quotePath=false ls-files -z -o --exclude-standard 2>/dev/null; } | sort -zu )
        [ -n "$extra" ] && echo "· 改动过但没列进 --produced 的测试文件，已一并记指纹：${extra}" >&2
    fi
    [ -n "$skipped" ] && echo "· 不像测试文件，未记指纹（实现阶段可以改）：${skipped}" >&2
    [ -n "$missing" ] && echo "· --produced 里这些路径找不到，未记指纹：${missing}" >&2
    [ "$FINGERPRINT" = "{}" ] && FINGERPRINT="null"
fi

# ─── 写入 ───
RUN_MODE="interactive"; [ "$AUTONOMOUS" = 1 ] && RUN_MODE="autonomous"
ADV="$(advanced_short "$NEXT")"
CUR="$STAGE"; [ "$DONE" = 1 ] && CUR="${STAGE}_done"
mkdir -p "$ROOT/docs/.pdlc-state" || die "无法创建 docs/.pdlc-state/"
# 同一个功能同时推进两次时，读旧状态到写回之间互斥，否则后写的会盖掉先写的那条 history
LOCK="$STATE.lock"
lock_n=0
until mkdir "$LOCK" 2>/dev/null; do
    holder="$(cat "$LOCK/pid" 2>/dev/null)"
    if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
        # 持有者已死才接管。读到编号之后它可能刚好正常结束、锁已经换了人，所以接管前先拿一把「接管锁」再读一遍：
        # 死人的锁只有接管的人会动，此时编号没变就可以放心删，不会误删别人刚拿到的锁
        if mkdir "$LOCK.steal" 2>/dev/null; then
            [ "$(cat "$LOCK/pid" 2>/dev/null)" != "$holder" ] || rm -rf "$LOCK"
            rmdir "$LOCK.steal" 2>/dev/null
            continue
        fi
    fi
    lock_n=$((lock_n + 1))
    [ "$lock_n" -ge 100 ] && die "另一个进程正在写 ${STATE}（锁 ${LOCK}，持有者 ${holder:-未知}），等了 10 秒仍未释放；确认没有别的推进在跑后删掉这个目录（以及 ${LOCK}.steal，如果有）重试"
    sleep 0.1
done
echo "$$" > "$LOCK/pid"
trap 'rm -rf "$LOCK" ${GTMP:+"$GTMP"}' EXIT
# 拿到锁之后再读一次旧状态（等锁期间可能已被别人写过）；用文件传给 jq，大状态文件不受命令行长度上限影响
if [ -f "$STATE" ]; then
    jq -e -s 'length == 1 and (.[0] | type) == "object"' "$STATE" >/dev/null 2>&1 || die "${STATE} 不是单个合法的 JSON 对象，不覆盖它（先修好或交给人）"
    jq -e '(.flaky_tests // []) | type == "array" and all(.[]; type == "object")' "$STATE" >/dev/null 2>&1 || die "${STATE} 里的 flaky_tests 不是对象数组，不覆盖它（先修好或交给人）"
    BASE_ARGS=(--slurpfile base "$STATE")
    [ "$STAGE" = ship ] && ship_gate   # 等锁期间别人可能已写过（如并发的另一次 ship）
else
    [ "$STAGE" = ship ] && ship_gate
    BASE_ARGS=(--argjson base '[null]')
fi
# 本阶段从什么时候开始：动手前记过的；需求和修 Bug 第一次写状态时，ID 就是分配它的那一刻。
# 记的是别的阶段、读不出、比现在还晚、ID 离现在超过 4 小时或是整点（补录的老功能、随手写的 ID）都不用，宁可没有
STARTED=""
if [ -f "$START_FILE" ]; then STARTED="$(jq -r --arg s "$STAGE" 'select(type == "object" and .stage == $s) | .at | strings' "$START_FILE" 2>/dev/null)"
elif [ ! -f "$STATE" ]; then
    case "$STAGE:$FID" in *0000) ;; requirements:*|fix:*) STARTED="$(printf '%s' "$FID" | sed -nE 's/^[FB]([0-9]{4})([0-9]{2})([0-9]{2})-([0-9]{2})([0-9]{2})([0-9]{2})$/\1-\2-\3T\4:\5:\6/p')"
        [ -z "$STARTED" ] || STARTED="$STARTED$(printf '%s' "$NOW" | sed -E 's/^.*([+-][0-9]{2}:[0-9]{2})$/\1/')" ;;
    esac
fi
if [ -n "$STARTED" ]; then
    jq -en --arg a "$STARTED" --arg b "$NOW" --argjson id "$([ -f "$START_FILE" ] && echo false || echo true)" '
        def sec: capture("^(?<t>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?<s>[+-])(?<h>[0-9]{2}):(?<m>[0-9]{2})$")
            | (.t + "Z" | fromdateiso8601) - ((.h | tonumber) * 3600 + (.m | tonumber) * 60) * (if .s == "-" then -1 else 1 end);
        (($b | sec) - ($a | sec)) as $d | $d >= 0 and (($id | not) or $d <= 14400)' >/dev/null 2>&1 || STARTED=""
fi
TMP="$STATE.tmp.$$"

jq -n \
    "${BASE_ARGS[@]}" --arg fid "$FID" --arg name "$NAME" --arg now "$NOW" \
    --arg stage "$STAGE" --arg cur "$CUR" --arg next "$NEXT" --arg adv "$ADV" \
    --argjson ok "$([ "$OK" = 1 ] && echo true || echo false)" --arg reason "$REASON" \
    --argjson checks "$CHECKS" --arg mode "$RUN_MODE" --arg produced "$PRODUCED" \
    --argjson decisions "$DECISIONS" --argjson fp "$FINGERPRINT" --argjson rb "$BASE_NOTE" --arg audit "$SELF_AUDIT" \
    --argjson dfp "$DOCS_FP" --arg change "$CHANGE" --arg waived "$RED_WAIVED" --argjson crit "$CRITERIA" --argjson flaky "$FLAKY" --arg started "$STARTED" '
    def nn($s): if $s == "" or $s == "null" then null else $s end;
    def six: {extends: [], depends_on: [], supersedes: [], resolves: [], conflicts_with: [], relates_to: []};
    ($produced | split(",") | map(gsub("^ +| +$"; "")) | map(select(length > 0))) as $prod
    | ($audit | if . == "" then null else (split(",") | map(tonumber)) end) as $sa
    | ($decisions | map(capture("^(?<point>.*?)=(?<chose>.*)$") // {point: ., chose: ""} | . + {at: $now})) as $dec
    | (if $base[0] == null then
         {feature_id: $fid, feature_name: $name, created_at: $now, current_stage: $stage,
          run_mode: $mode, history: [], relations: six, next_step: null}
       else $base[0] end) as $s
    | $s
    | .run_mode = $mode
    | if $ok then
        .history = ((.history // []) + [
            # checks 也留一份：last_phase_result 每阶段被覆盖，复盘要看当时那一阶段跑出了什么
            {stage: $stage, done_at: $now, produced: $prod, checks: $checks}
            + (if $started != "" then {started_at: $started} else {} end)
            + (if $sa then {self_audit: {passed: $sa[0], failed: $sa[1], manual: $sa[2]}} else {} end)
            + (if ($dec | length) > 0 then {auto_decisions: $dec} else {} end)
            + (if $fp != null then {tests_fingerprint: $fp} else {} end)
            + (if $dfp != null then {docs_fingerprint: $dfp} else {} end)
            + (if $crit != null then {criteria: $crit} else {} end)
            + (if $change != "" then {change: {summary: $change, next: $next, at: $now}} else {} end)
            + (if $waived != "" then {red_waived: $waived} else {} end)
            + (if $rb != null then {refactor_baseline: $rb} else {} end)
          ])
        | .current_stage = $cur
        | .next_step = nn($next)
      else . end
    # 不稳定的测试单独留一份：没推进的阶段不进 history，last_phase_result 下次就被覆盖，/pdlc-retro 要从这里数
    | ($flaky | map({at: $now, stage: $stage, check, test, failed, runs})) as $fl
    | (if ($fl | length) > 0 then .flaky_tests = ((.flaky_tests // []) + $fl) else . end)
    | .last_phase_result = (
        {stage: $stage, ok: $ok, advanced_to: (if $ok then nn($adv) else null end), checks: $checks}
        + (if $sa then {self_audit: {failed: $sa[1]}} else {} end)
        + (if $ok and $waived != "" then {red_waived: $waived} else {} end)
        + {blocked_reason: (if $ok then null else $reason end), run_mode: $mode, at: $now})
    ' > "$TMP" 2>/dev/null || { rm -f "$TMP"; die "生成状态 JSON 失败，未写状态机"; }
mv "$TMP" "$STATE" || { rm -f "$TMP"; die "写回 ${STATE} 失败"; }
[ "$STAGE" = refactor ] && [ "$OK" = 1 ] && rm -f "$BASE_FILE"
[ "$OK" = 1 ] && rm -f "$START_FILE"

# 写完体检：只回显本功能状态文件的偏差
if [ -f "$SELF_DIR/pdlc-state-lint.sh" ]; then
    lint="$(bash "$SELF_DIR/pdlc-state-lint.sh" "$ROOT" 2>/dev/null)"; lrc=$?
    lint="$(printf '%s\n' "$lint" | awk -F'\t' -v f="$FID.json" '$1 == f')"
    [ -z "$lint" ] || printf 'pdlc-advance: 体检发现本功能状态文件的偏差：\n%s\n' "$lint" >&2
    [ "$lrc" -ne 2 ] || echo "pdlc-advance: 状态已写入，但体检没做成（pdlc-state-lint.sh 退出 2：有状态文件读不了，或体检自身出错）——请手动跑 pdlc-state-lint.sh 看原因" >&2
else
    echo "pdlc-advance: 找不到同目录的 pdlc-state-lint.sh，状态已写入但没做体检（请手动跑 pdlc-state-lint.sh）" >&2
fi

jq -c '{ok: .last_phase_result.ok, current_stage, next_step, checks: .last_phase_result.checks,
        blocked_reason: .last_phase_result.blocked_reason}' "$STATE"
[ "$OK" = 1 ] && exit 0 || exit 3
