#!/usr/bin/env bash
# bin/pdlc-checks.sh 回归测试（A-det：确定性脚本，用构造的 test-commands.yml 测，不烧模型额度）。
#
# 背景：checks 的键名、布尔类型、退出码三态原先全靠模型读正文自己写。真机上同一 fixture、
# 同一模型，轮与轮之间就换一种错法——键名照抄 yml 的 unit / lint、值写成「4 passed, 1 failed」、
# 127 折成 false。这些都是确定性的事，交给脚本就不会再漂：模型只负责把脚本输出原样抄进状态机。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1

CHECKS="$SCRIPT_DIR/bin/pdlc-checks.sh"
# 与 state-lint-check 同一条：脚本会在用户机器上直接执行，必须兼容 macOS 自带的 bash 3.2
RUN_BASH="bash"
[ -x /bin/bash ] && RUN_BASH="/bin/bash"

pass=0
fail=0
ok()  { echo "  ✓ $1"; pass=$((pass + 1)); }
bad() { echo "  ✗ $1"; [ -n "${2:-}" ] && printf '    %s\n' "$2"; fail=$((fail + 1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# new_proj <yml 内容> —— 建一个带 test-commands.yml 的临时项目，打印路径
new_proj() {
    local d="$TMP/p$RANDOM$RANDOM"
    mkdir -p "$d/docs/00_standards" "$d/scripts"
    printf '%s\n' "$1" > "$d/docs/00_standards/test-commands.yml"
    printf '%s' "$d"
}

OUT=""
ERR=""
RC=0
run() { OUT="$("$RUN_BASH" "$CHECKS" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
assert_out() { if [ "$OUT" = "$2" ]; then ok "$1"; else bad "$1" "输出「${OUT}」，期望「${2}」；stderr：${ERR}"; fi; }
assert_rc()  { if [ "$RC" = "$2" ]; then ok "$1"; else bad "$1" "退出码 ${RC}，期望 $2；stderr：${ERR}"; fi; }
assert_err() { if grep -qF -- "$2" <<< "${ERR}"; then ok "$1"; else bad "$1" "stderr 未含「${2}」：${ERR}"; fi; }

echo "Test: 三态映射"
P="$(new_proj 'unit:     "exit 1"
coverage: "true"            # 行尾注释不算命令
lint:     "./scripts/missing-lint.sh"
e2e:      ""')"
run "$P"
assert_rc  "能跑就退出 0（结果好坏不影响退出码）" 0
assert_out "0→true、非 0→false、127 与空串→null；键名是状态机的不是 yml 的" \
  '{"tests_pass":false,"coverage_pass":true,"lint_clean":null,"e2e_pass":null,"perf_pass":null,"migration_safe":null}'
assert_err "跑不了的项提示 yml 疑似过期" "疑似过期"
assert_err "逐条回显退出码" "exit 127"

echo "Test: --only 只跑本阶段要的项"
run --only unit,lint "$P"
assert_out "只输出请求的键，顺序固定" '{"tests_pass":false,"lint_clean":null}'
run --only nope "$P"
assert_rc "未知项名是用法错误" 2

echo "Test: 引号、无引号与模板占位"
P2="$(new_proj "unit: 'exit 0'
lint: exit 3   # 无引号也认
coverage: \"<覆盖率命令>\"")"
run "$P2"
assert_out "单引号 / 无引号都能解析；没填的模板占位按跑不了处理；缺的项也是 null" \
  '{"tests_pass":true,"coverage_pass":null,"lint_clean":false,"e2e_pass":null,"perf_pass":null,"migration_safe":null}'

echo "Test: 引号里的转义（YAML 允许，真机踩过：在第一个 \\\" 处被截断，半截命令语法错误被记成 false）"
# shellcheck disable=SC2016  # $f 要原样写进 yml，由被测命令自己展开
P3="$(new_proj 'unit: "f=\"a b\"; test \"$f\" = \"a b\""
lint: '"'"'test '"'"''"'"'x'"'"''"'"' = x'"'"'
coverage: "for f in one two; do test -n \"$f\" || exit 1; done   # 行尾注释"')"
run --only unit,lint,coverage "$P3"
assert_out "双引号里的 \\\" 还原成 \"、单引号里的 '' 还原成 '，命令完整执行" \
  '{"tests_pass":true,"coverage_pass":true,"lint_clean":true}'
P4="$(new_proj 'unit: "test \"a\\b\" = '"'"'a\\b'"'"'"')"
run --only unit "$P4"
assert_out "双引号里的 \\\\ 还原成一个反斜杠" '{"tests_pass":true}'

echo "Test: 多行写法与重复键（只认单行；读不准就判无法判定，不能拿半截或符号本身去跑）"
# 以前 >- / | / > 被当成命令本身：bash 把 >- 当成「写空文件 -」退出 0，lint 没跑就判通过；
# 普通值续写到下一行时只取第一行，收紧用的参数被悄悄丢掉
PM="$(new_proj 'lint: >-
  false
unit: |
  true
coverage: exit 0 &&
  false
e2e: "exit 0 &&
  false"')"
run --only lint,unit,coverage,e2e "$PM"
assert_out "块写法（>- / |）与跨行的值一律 null，不执行" \
  '{"tests_pass":null,"coverage_pass":null,"lint_clean":null,"e2e_pass":null}'
assert_err "点名提示改成单行" "写成单行"
if [ -e "$PM/-" ]; then bad "块写法不该被执行（项目根多出了文件 -）"; else ok "块写法没有被当成命令执行"; fi
run --red --only unit "$(new_proj 'unit: >
  exit 0')"
assert_out "--red 下块写法也是 null，红灯守卫不会被绕过" '{"red_verified":null}'
PD="$(new_proj 'lint: "false"
lint: "true"')"
run --only lint "$PD"
assert_out "同一个键写了两次 → null（取哪个都可能和人的预期不一致）" '{"lint_clean":null}'
assert_err "点名重复的键" "写了不止一次"
P7="$(new_proj 'unit: "exit 0"
  # 缩进的注释不算续行
coverage: >-   # 块写法后面跟注释也认得出
  exit 0
lint: "true"   # 行尾注释')"
run --only unit,coverage,lint "$P7"
assert_out "单行值后面跟缩进注释仍然照常执行；块写法带注释也判 null" '{"tests_pass":true,"coverage_pass":null,"lint_clean":true}'

run --only lint "$(new_proj 'lint: # 待补')"
assert_out "冒号后只有注释 = 留空（以前把注释当命令跑，退出 0 判成通过）" '{"lint_clean":null}'

echo "Test: 其它读不准的写法（按 YAML 规范逐类列出：每一类要么照 YAML 的意思读，要么判 null）"
# 锚点 / 别名 / 标签：YAML 读出来是 true，脚本以前把 &a、*a、!!str 当命令的一部分交给 bash
PU="$(new_proj 'unit: &a true
coverage: !!str true
lint: echo a: b
e2e: "true" x
perf: "printf %s \t"
migration_lint: "exit 0 && (exit 1"')"
run "$PU"
assert_out "锚点、标签、普通值里的「冒号加空格」、引号闭合后的多余内容、\\t 等其它转义、语法错误的命令一律 null" \
  '{"tests_pass":null,"coverage_pass":null,"lint_clean":null,"e2e_pass":null,"perf_pass":null,"migration_safe":null}'
assert_err "语法错误单独点名，不当成检查没过" "语法错误"
run --only lint "$(new_proj 'lint:true')"
assert_out "冒号后没有空格不是键值对（YAML 读成一整个字符串）→ 没配置" '{"lint_clean":null}'

# 与标准 YAML 解析器对照：脚本给出 true / false 时，它执行的命令必须和 ruby 的 YAML 读出来的一字不差；
# 读不准时判 null 也算对。这样不靠「我想到了哪些写法」，写法清单再漏，对照也兜得住
echo "Test: Windows 换行（CRLF）"
# Windows 上 git 默认把检出的文件转成 CRLF。按 YAML 规范 CRLF 就是换行；
# 没去掉行尾的 \r 时，每一项都带着看不见的回车去执行（bash: true\r: command not found），全判 null，提示还把人引去 --refresh
P="$(new_proj "$(printf 'unit: "true"\r\nlint: false\r\ncoverage: exit 0   # 注释\r\ne2e: \r')")"
run --only unit,lint,coverage,e2e "$P"
assert_out "CRLF 的 yml 照常读：引号、无引号、行尾注释、空值都和 LF 一样" \
  '{"tests_pass":true,"coverage_pass":true,"lint_clean":false,"e2e_pass":null}'

echo "Test: 与标准 YAML 解析器对照（本机有 ruby 时）"
if command -v ruby >/dev/null 2>&1 && ruby -ryaml -e '' >/dev/null 2>&1; then
    agreed=0
    nonnull=0
    while IFS= read -r -d '' sample; do
        D="$(new_proj "$sample")"
        want="$(ruby -ryaml -e '
            begin
              h = YAML.load(File.read(ARGV[0]))
              v = h.is_a?(Hash) ? h["lint"] : nil
              print(v.is_a?(String) || v == true || v == false || v.is_a?(Numeric) ? "S:" + v.to_s : "N")
            rescue Exception
              print "E"
            end' "$D/docs/00_standards/test-commands.yml")"
        run --only lint "$D"
        if [ "$OUT" = '{"lint_clean":null}' ]; then
            agreed=$((agreed + 1))
            continue
        fi
        nonnull=$((nonnull + 1))
        # shellcheck disable=SC2016  # 反引号是 stderr 里的字面字符
        got="$(sed -n 's/^· lint: `\(.*\)` → exit [0-9]* → .*$/\1/p' <<< "$ERR")"
        if [ "$want" = "S:$got" ]; then
            agreed=$((agreed + 1))
        else
            bad "与 YAML 不一致：样例「${sample}」" "脚本执行了「${got}」，ruby 读出「${want}」"
        fi
    done < <(printf '%s\0' \
        'lint: true' 'lint: "true"' "lint: 'true'" 'lint:   true   ' 'lint:	true' 'lint : true' \
        'lint: true # 注释' 'lint: "true"  # 注释' "lint: 'true'	# 注释" 'lint: true#不是注释' \
        'lint: test "a  b" = "a  b"' 'lint: "test \"a b\" = \"a b\""' "lint: 'test ''x'' = x'" \
        'lint: "test \\ = \\"' "lint: 'test \\ = \\'" 'lint: "a\\b"' 'lint: test a#b = a#b' \
        'lint: "true # 引号里不是注释"' 'lint: echo "x #y"' 'lint: test x = "y: z"' 'lint: 0' 'lint: 1.5' \
        'lint: ~' 'lint: null' 'lint:' 'lint: ""' "lint: ''" 'lint: # 只有注释' \
        $'lint: >-\n  true' $'lint: |\n  true' $'lint: true\n  && false' $'lint: "true\n  x"' \
        $'lint: "false"\nlint: "true"' $'---\nlint: true' $'unit: x\nlint: true\ncoverage: y' $'lint: true\n\nunit: x' \
        'lint: &a true' 'lint: *a' 'lint: !!str true' 'lint: [true]' 'lint: {a: b}' 'lint: - true' 'lint: ? x' \
        'lint: echo a: b' 'lint: "true" x' "lint: 'true'x" 'lint: "a\tb"' 'lint: "a\nb"' 'lint: "a\x41"' \
        '"lint": true' '  lint: true' $'top:\n  lint: true' 'lint:true' 'LINT: true' \
        $'lint: true\r' $'lint: "true"\r' $'lint: true # 注释\r' $'unit: x\r\nlint: true\r\ncoverage: y\r' $'lint: >-\r\n  true\r')
    if [ "$fail" = 0 ]; then ok "与 YAML 对照：${agreed} 个样例全部一致（其中 ${nonnull} 个照常执行，其余判 null）"; fi
    if [ "$nonnull" -ge 15 ]; then ok "对照不是靠全判 null 混过去的（${nonnull} 个样例照常执行）"; else bad "照常执行的样例只有 ${nonnull} 个，单行写法被误判成读不准了"; fi
else
    echo "  - 跳过：本机没有带 YAML 库的 ruby"
fi

echo "Test: perf（性能预算，可选项）"
P5="$(new_proj 'unit: "exit 0"
perf: "exit 1"')"
run --only perf "$P5"
assert_out "超出预算（退出非 0）→ perf_pass=false" '{"perf_pass":false}'
P6="$(new_proj 'unit: "exit 0"')"
run --only unit,perf "$P6"
assert_out "老的 yml 没有 perf 这一项 → perf_pass=null，不是 false" '{"tests_pass":true,"perf_pass":null}'
echo "Test: perf 测量条件行（PDLC-PERF-CONDITIONS）"
P5C="$(new_proj 'unit: "exit 0"
perf: "bash scripts/perf.sh"')"
printf '%s\n' 'echo p95=6ms' 'echo "PDLC-PERF-CONDITIONS: rows=2000000; concurrency=32; rounds=3; cache=cold; dataset=rebuilt"' 'exit 1' > "$P5C/scripts/perf.sh"
run --only perf "$P5C"
assert_out "perf 有测量条件行：stdout 的 JSON 不变（仍按退出码判 false）" '{"perf_pass":false}'
assert_err "perf 有测量条件行：stderr 单独回显一行「测量条件：」" "测量条件：PDLC-PERF-CONDITIONS: rows=2000000; concurrency=32; rounds=3; cache=cold; dataset=rebuilt"
if grep -qF "没有测量条件行" <<< "${ERR}"; then bad "perf 有测量条件行时不应提示缺失" "$ERR"; else ok "perf 有测量条件行时不提示缺失"; fi
P5D="$(new_proj 'unit: "exit 0"
perf: "echo p95=6ms; exit 0"')"
run --only perf "$P5D"
assert_out "perf 没有测量条件行：三态不变（退出 0 → true）" '{"perf_pass":true}'
assert_err "perf 没有测量条件行：提示「perf 输出没有测量条件行」" "perf 输出没有测量条件行"
P5E="$(new_proj 'unit: "exit 0"
perf: "echo PDLC-PERF-CONDITIONS: rounds=1; echo PDLC-PERF-CONDITIONS: rounds=5; exit 0"')"
run --only perf "$P5E"
assert_err "perf 打了多行测量条件：取最后一行" "测量条件：PDLC-PERF-CONDITIONS: rounds=5"
# BSD sed 的方括号里 \t 不是制表符：曾用 [ \t]* 去前导空白，把开头的 t 一起吃掉（tps=1 → ps=1）
P5F="$(new_proj 'unit: "exit 0"
perf: "echo PDLC-PERF-CONDITIONS: tps=1200; exit 0"')"
run --only perf "$P5F"
assert_err "测量条件以 t 开头的键不被截掉" "测量条件：PDLC-PERF-CONDITIONS: tps=1200"
run --only unit "$P5D"
if grep -qF "测量条件" <<< "${ERR}"; then bad "不跑 perf 时不应出现测量条件提示" "$ERR"; else ok "不跑 perf 时不出现测量条件提示"; fi
echo "Test: migration_lint（迁移安全检查，可选项）"
P7="$(new_proj 'unit: "exit 0"
migration_lint: "exit 1"')"
run --only migration_lint "$P7"
assert_out "迁移检查报出危险操作（退出非 0）→ migration_safe=false" '{"migration_safe":false}'
run --only unit,migration_lint "$P6"
assert_out "没有 migration_lint 这一项 → migration_safe=null" '{"tests_pass":true,"migration_safe":null}'
case "$ERR" in *疑似过期*) bad "留空或缺项只是没配，不报「疑似过期」" "stderr：${ERR}" ;; *) ok "留空或缺项只是没配，不报「疑似过期」" ;; esac

echo "Test: 命令在项目根执行"
P3="$(new_proj 'unit: "test -f marker"')"
: > "$P3/marker"
run --only unit "$P3"
assert_out "工作目录是项目根" '{"tests_pass":true}'

echo "Test: --red（tdd 红灯，方向与 tests_pass 相反）"
P4="$(new_proj 'unit: "exit 1"')"
run --red "$P4"
assert_out "测试失败 = 红灯成立" '{"red_verified":true}'
P5="$(new_proj 'unit: "exit 0"')"
run --red "$P5"
assert_out "意外全绿 = 红灯不成立" '{"red_verified":false}'
assert_err "意外全绿要提示阻塞" "意外全绿"
P6="$(new_proj 'unit: "no-such-command-xyz"')"
run --red "$P6"
assert_out "命令跑不了不算红灯" '{"red_verified":null}'
P7="$(new_proj 'unit: "kill -9 $$"')"
run --red "$P7"
assert_out "测试进程被信号杀掉（退出 137）不算红灯" '{"red_verified":null}'
run --only unit "$P7"
assert_out "  非红灯模式下照常判 false" '{"tests_pass":false}'

echo "Test: 覆盖率命令必须能因覆盖率不足而失败（Go 没有达标线参数）"
# go test -cover / -coverprofile 只打印覆盖率，覆盖率再低也退出 0；go tool cover 同样只是打印。
# 只由它们组成的 coverage 命令一律判无法判定、不执行，旧版立地基时写进 yml 的这种命令不会再报「覆盖率达标」
GOBIN_STUB="$TMP/gostub"; mkdir -p "$GOBIN_STUB"
cat > "$GOBIN_STUB/go" <<'STUB'
#!/bin/sh
echo "go $*" >> "$GO_MARK"
if [ "$1" = test ]; then
    for a in "$@"; do case "$a" in -coverprofile=*) echo "mode: set" > "${a#-coverprofile=}" ;; esac; done
    echo "ok  	m	0.01s	coverage: ${COV}% of statements"
elif [ "$1 $2" = "tool cover" ]; then
    printf 'm/a.go:1:\tA\t100.0%%\n'
    [ -n "$COV" ] && printf 'total:\t\t(statements)\t%s%%\n' "$COV"
fi
exit 0
STUB
cp "$GOBIN_STUB/go" "$GOBIN_STUB/gotestsum"; chmod +x "$GOBIN_STUB/go" "$GOBIN_STUB/gotestsum"
export GO_MARK="$TMP/go-called"
gorun() { rm -f "$GO_MARK"; PATH="$GOBIN_STUB:$PATH" COV="$1" run --only "$2" "$3"; }
for c in 'go test ./... -cover' \
         'go test ./... -coverprofile=c.out && go tool cover -func=c.out' \
         'cd svc && GOFLAGS=-mod=mod go test -cover ./...' \
         'env CGO_ENABLED=0 go test -cover ./...' \
         "$GOBIN_STUB/go test -cover ./..." \
         'gotestsum -- -cover ./...'; do
    P="$(new_proj "coverage: \"$c\"")"; mkdir -p "$P/svc"
    gorun 42.9 coverage "$P"
    assert_out "只有 go test / go tool cover 的覆盖率命令 → null：$c" '{"coverage_pass":null}'
    if [ -e "$GO_MARK" ]; then bad "判无法判定的命令不该执行：$c" "$(cat "$GO_MARK")"; else ok "没有执行：$c"; fi
done
assert_err "说明原因并给出补救" "Go 没有覆盖率达标线"
GO_COV="go test ./... -coverprofile=coverage.out && go tool cover -func=coverage.out | awk '/^total:/ { t = \$NF } END { if (!length(t)) exit 2; exit (t + 0 < 85) }'"
P="$(new_proj "coverage: \"$GO_COV\"")"
gorun 42.9 coverage "$P"
assert_out "接了达标线比对的 Go 覆盖率命令照常执行：42.9% < 85 → false" '{"coverage_pass":false}'
if [ -e "$GO_MARK" ]; then ok "接了比对的命令确实执行了"; else bad "接了比对的命令没有执行"; fi
gorun 90.0 coverage "$P"
assert_out "90.0% ≥ 85 → true" '{"coverage_pass":true}'
gorun "" coverage "$P"
assert_out "go tool cover 没打出 total 行 → 比对退出 2 → false，不会因为读不到而判通过" '{"coverage_pass":false}'
P="$(new_proj 'coverage: "bash scripts/cover.sh"')"; printf 'exit 0\n' > "$P/scripts/cover.sh"
gorun 42.9 coverage "$P"
assert_out "调用项目脚本的覆盖率命令照常执行" '{"coverage_pass":true}'
P="$(new_proj 'unit: "go test ./..."')"
gorun 42.9 unit "$P"
assert_out "unit 里的 go test 不受影响" '{"tests_pass":true}'

echo "Test: 查不了就别假装查了"
run "$TMP/nowhere"
assert_rc "没有 test-commands.yml 退出 2" 2
assert_out "退出 2 时不输出 JSON（不给消费方一个看似有效的空结果）" ""
run --bogus "$P"
assert_rc "未知参数退出 2" 2

echo ""
echo "Final: $pass passed, $fail failed"
[[ "$fail" -eq 0 ]]
