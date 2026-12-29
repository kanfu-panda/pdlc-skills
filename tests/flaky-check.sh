#!/usr/bin/env bash
# bin/pdlc-flaky.sh 与它接进 pdlc-checks.sh / pdlc-advance.sh 之后的回归测试（A-det，不烧模型额度）。
#
# 要守住的事：重跑变绿绝不放行；真的没过不能说成不稳定；读不出名字、没真跑时如实说。
# tests/fixtures/flaky/ 是各测试框架真跑出来的输出（路径已匿名）；pytest、Surefire 2.x、gotestsum、nextest 本机没有，样例按官方文档的格式写在本文件里。
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"; cd "$SCRIPT_DIR" || exit 1
FL="$SCRIPT_DIR/bin/pdlc-flaky.sh"; CK="$SCRIPT_DIR/bin/pdlc-checks.sh"; AD="$SCRIPT_DIR/bin/pdlc-advance.sh"; FX="$SCRIPT_DIR/tests/fixtures/flaky"
RUN_BASH=bash; [ -x /bin/bash ] && RUN_BASH=/bin/bash
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export TMPDIR="$TMP"
pass=0; fail=0
ok()  { echo "  ✓ $1"; pass=$((pass + 1)); }
bad() { echo "  ✗ $1"; [ -z "${2:-}" ] || printf '    %s\n' "$2"; fail=$((fail + 1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "期望「$3」，实际「$2」"; fi; }
OUT=""; ERR=""; RC=0
run() { OUT="$("$RUN_BASH" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; if grep -v Killed "$TMP/err" > "$TMP/err2"; grep -qE 'line [0-9]+: |awk: |jq: ' "$TMP/err2"; then bad "脚本自己报错" "$ERR"; fi; }
has()   { if grep -qF -- "$2" <<< "$OUT$ERR"; then ok "$1"; else bad "$1" "没有「$2」：$OUT$ERR"; fi; }
hasnt() { if grep -qF -- "$2" <<< "$OUT$ERR"; then bad "$1" "不该有「$2」：$OUT$ERR"; else ok "$1"; fi; }
names() { printf '%s' "$2" > "$TMP/log"; run "$FL" --names "$TMP/log"; eq "$1" "$OUT" "$3"; }

echo "Test: 从真实输出里读失败的测试名"
fx() { run "$FL" --names "$FX/$1.txt"; eq "$1" "$OUT" "$2"; }
G='demo TestStable
demo TestFlip/sub_case'
fx go "$G"; fx go-v "$G"
R='demo src/lib.rs tests::flip
demo src/lib.rs tests::panics
demo src/lib.rs tests::stable'
fx cargo "$R"; fx cargo-nocapture "$R"
fx unittest 'test_err (test_a.CalcTest)
test_flip (test_a.CalcTest) (i=1)
test_flip (test_a.CalcTest) (i=2)
test_stable (test_a.CalcTest)'
fx node-spec 'a.test.mjs:2:23 stable
a.test.mjs:2:83 flip case'
fx node-tap 'stable
flip case'
# shellcheck disable=SC2016
fx surefire 'demo.CalcTest.stable
demo.CalcTest.err
demo.CalcTest.par(int)[1]
demo.CalcTest.par(int)[2]
demo.CalcTest.flip
demo.CalcTest$Inner.deep'
fx gradle 'CalcTest > stable()
CalcTest > err()
CalcTest > par(int) > [1] 1
CalcTest > par(int) > [2] 2
CalcTest > flip()
CalcTest > Inner > deep()'
fx jest29 './a.test.js › calc › stable
./a.test.js › calc › flip case > x
./b.test.js'
fx jest30 './b.test.js
./a.test.js › calc › stable
./a.test.js › calc › flip case > x'
V='b.test.js
a.test.js > calc > stable
a.test.js > calc > flip case > x'
fx vitest2 "$V"; fx vitest4 "$V"
W='t/a.spec.js:1:77 › calc › stable
t/a.spec.js:1:140 › calc › flip case'
fx playwright "$W"; fx playwright-dot "$W"

# shellcheck disable=SC2015,SC2016  # ok / bad 恒返回 0；反引号是样例里的字面量
{
echo "Test: 没执行到断言的有几条（tdd 红灯）"
# 输出「没执行到<TAB>认得出的失败总数」，编译没过输出 compile，认不出不输出
rf() { run "$FL" --reach "$FX/$1.txt"; eq "$1" "$(tr '\t' / <<< "$OUT")" "$2"; }
rs() { printf '%b' "$2" > "$TMP/r.log"; run "$FL" --reach "$TMP/r.log"; eq "$1" "$(tr '\t' / <<< "$OUT")" "$3"; }
rf unittest 1/4; rf surefire 1/6; rf gradle 1/6; rf jest29 1/3; rf jest30 1/3; rf vitest4 1/3; rf vitest2 1/3; rf node-spec 0/2; rf node-tap 0/2; rf cargo 0/2; rf go ""
rs "pytest 详细输出" '=================================== FAILURES ===================================\n____ test_a ____\n\n    def test_a():\n>       assert 1 == 2\nE       assert 1 == 2\n\ntests/test_a.py:3: AssertionError\n____ test_b ____\n\n>       calc.run()\nE       AttributeError: module has no attribute run\n\ntests/test_a.py:6: AttributeError\n____ test_c ____\n>       with pytest.raises(ValueError):\nE       Failed: DID NOT RAISE <class ValueError>\n\ntests/test_a.py:9: Failed\n' 1/3
rs "pytest 夹具和收集报错" '==================================== ERRORS ====================================\n____ ERROR collecting tests/test_a.py ____\nImportError while importing test module\nE   ModuleNotFoundError: No module named calc\n____ ERROR at setup of test_x ____\nE       RuntimeError: db\n\ntests/conftest.py:3: RuntimeError\n' 2/2
rs "pytest 异常处理里又抛断言 → 以最后那个为准" '____ test_a ____\nE       KeyError: 1\n\na.py:3: KeyError\n\nDuring handling of the above exception, another exception occurred:\nE       AssertionError: x\n\ntests/test_a.py:5: AssertionError\n' 0/1
rs "pytest --tb=no 只剩汇总行 → 认不出就不说" 'FAILED tests/test_a.py::test_a\n' ""
rs "Surefire 多模块相加，按类的那几行不重复算" '[ERROR] Tests run: 3, Failures: 1, Errors: 2, Skipped: 0, Time elapsed: 0.1 s <<< FAILURE! - in a.ATest\n[ERROR] Tests run: 3, Failures: 1, Errors: 2, Skipped: 0\n[ERROR] Tests run: 2, Failures: 0, Errors: 2, Skipped: 0\n' 4/5
rs "Maven 编译没过" '[ERROR] COMPILATION ERROR : \n[ERROR] /w/ATest.java:[3,5] cannot find symbol\n' compile
rs "Gradle 测试编译没过" '> Task :compileTestJava FAILED\n' compile
rs "Go 编译没过" '# demo [demo.test]\n./a_test.go:5:2: undefined: Pay\nFAIL\tdemo [build failed]\nFAIL\n' compile
rs "Rust 编译没过" 'error[E0425]: cannot find function\nerror: could not compile `demo` (lib test) due to 1 previous error\n' compile
rs "Rust 未实现、unwrap" "thread 'a' panicked at src/lib.rs:4:41:\nnot implemented\nthread 'b' (12) panicked at src/lib.rs:5:1:\ncalled \`Option::unwrap()\` on a \`None\` value\nthread 'c' panicked at src/lib.rs:6:1:\nassertion \`left == right\` failed\n" 1/3
rs "Rust 旧版写法" "thread 'a' panicked at 'not yet implemented', src/lib.rs:4:41\nthread 'b' panicked at 'assertion failed: x', src/lib.rs:5:1\n" 0/2
rs "Rust 自己写的断言说明不当成没执行到" "thread 'a' panicked at src/lib.rs:4:41:\n金额应为 90\n" 0/1
rs "Vitest 几条测试共用一段报错" ' FAIL  src/a.test.tsx > 列表 > 渲染\n FAIL  src/a.test.tsx > 列表 > 空\n FAIL  src/a.test.tsx > 列表 > 翻页\nError: Element type is invalid: expected a string\n FAIL  src/a.test.tsx > 列表 > 好\nTestingLibraryElementError: Unable to find an element with the text: 好\n' 3/4
rs "Jest 渲染时就报错" '  ● 列表 › 渲染\n\n    TypeError: Cannot read properties of undefined\n\n  ● 列表 › 空\n\n    Element type is invalid: expected a string\n\n  ● 列表 › 找\n\n    TestingLibraryElementError: Unable to find role="row"\n' 2/3
rs "Jest 结尾重复一遍汇总 → 不重复算" '  ● a › b\n\n    TypeError: x\n\nSummary of all failing tests\n  ● a › b\n\n    TypeError: x\n' 1/1
rs "空壳抛「未实现」不提醒：pytest" '____ test_a ____\nE       NotImplementedError\n\na.py:2: NotImplementedError\n' 0/1
rs "空壳抛「未实现」不提醒：unittest" 'Traceback (most recent call last):\n  File "a.py", line 2, in f\nNotImplementedError: x\nRuntimeError: y\n\nFAILED (errors=2)\n' 1/2
rs "空壳抛「未实现」不提醒：Surefire" '[ERROR] Errors: \n[ERROR]   ATest.a:6 » UnsupportedOperation todo\n[ERROR]   ATest.b:7 » NullPointer\n[ERROR] Tests run: 2, Failures: 0, Errors: 2, Skipped: 0\n' 1/2
rs "空壳抛「未实现」不提醒：Gradle、Jest" 'ATest > a() FAILED\n    java.lang.UnsupportedOperationException at A.java:4\n\n  ● a › b\n\n    Not implemented\n' 0/2
rs "Jest 带颜色时 FAIL 前面有空格" ' FAIL  src/a.test.js\n  ✕ adds (5 ms)\n\n  ● adds\n\n    expect(received).toBe(expected)\n' 0/1
rs "unittest 预期失败不算" 'FAILED (errors=2, expected failures=5)\n' 2/2
rs "只有预期之外的成功" 'FAILED (expected failures=1, unexpected successes=1)\n' ""
rs "带颜色码" '\033[31mFAILED (errors=3)\033[0m\n' 3/3
rs "业务日志里的字样不算" 'TypeError: x\nError: y\nE  z\n' ""
run "$FL" --reach "$TMP/没有"; eq "日志读不了 → 2" "$RC" 2
RP="$TMP/red"; mkdir -p "$RP/docs/00_standards"; printf 'unit: "cat out; exit 1"\n' > "$RP/docs/00_standards/test-commands.yml"
red() { printf '%b' "$1" > "$RP/out"; run "$CK" --red "$RP"; }
red 'FAILED (failures=1, errors=9)\n'; eq "红灯照旧成立，不改判定" "$OUT" '{"red_verified":true}' 
grep -q '10 条失败里有 9 条没执行到断言' "$TMP/err" && grep -q '⚠️' "$TMP/err" && ok "  多数没执行到断言 → 警告" || bad "  没警告" "$(cat "$TMP/err")"
red 'FAILED (failures=9, errors=1)\n'; grep -q '10 条失败里有 1 条没执行到断言' "$TMP/err" && ! grep -q '⚠️' "$TMP/err" && ok "少数 → 只写数字" || bad "少数时不对" "$(cat "$TMP/err")"
red 'FAILED (failures=9)\n'; grep -q '没执行到断言' "$TMP/err" && bad "都执行到了却还在说" "$(cat "$TMP/err")" || ok "都执行到了 → 不说"
red '[ERROR] COMPILATION ERROR : \n'; grep -q '⚠️.*编译没过' "$TMP/err" && ok "编译没过 → 警告" || bad "编译没过没警告" "$(cat "$TMP/err")"
red '看不懂的输出\n'; grep -q '读不出失败有没有执行到断言' "$TMP/err" && ok "读不出 → 明说读不出" || bad "读不出却没说" "$(cat "$TMP/err")"
}

echo "Test: 按文档格式写的样例"
names "pytest 汇总行，参数里有「 - 」和空格" '=== short test summary info ===
FAILED tests/test_a.py::test_x - AssertionError: a - b
FAILED tests/test_a.py::test_p[a - b] - ValueError
ERROR tests/test_b.py - ImportError: no module
FAILED tests/test_a.py::T::test_bare
FAILED tests/my dir/test_c.py::test_z - x
FAILED a.tavern.yaml::pay - x
=== 3 failed ===
' 'tests/test_a.py::test_x
tests/test_a.py::test_p[a - b]
tests/test_b.py
tests/test_a.py::T::test_bare
tests/my dir/test_c.py::test_z
a.tavern.yaml::pay'
names "pytest -v 没有汇总时退回逐条行" 'tests/test_a.py::test_x FAILED   [ 50%]
tests/test_a.py::test_y PASSED   [100%]
' 'tests/test_a.py::test_x'
names "Surefire 2.x（JUnit 4 与 JUnit 5 两种写法）" '[ERROR] Tests run: 2, Failures: 2, Errors: 0, Skipped: 0, Time elapsed: 0.05 s <<< FAILURE! - in demo.OrderTest
[ERROR] pays(demo.OrderTest)  Time elapsed: 0.01 s  <<< FAILURE!
[ERROR] refunds  Time elapsed: 0.01 s  <<< ERROR!
' 'demo.OrderTest.pays
demo.OrderTest.refunds'
names "gotestsum" '=== FAIL: demo/pay TestX (0.00s)
' 'demo/pay TestX'
names "Gradle 任务自己的 FAILED 不是测试" '> Task :test FAILED
FAILURE: Build failed with an exception.
BUILD FAILED in 1s
' ''
names "同名测试带上 crate / 模块名" '
running 1 test
     Running unittests src/lib.rs (target/debug/deps/a-1f)
failures:
    tests::works

test result: FAILED. 0 passed; 1 failed
     Running unittests src/lib.rs (target/debug/deps/b-2f)
failures:
    tests::works

[INFO] Reactor Build Order:
[INFO] --- surefire:3.2.5:test (default-test) @ web ---
[ERROR] demo.AppTest.boots -- Time elapsed: 0.01 s <<< FAILURE!
[INFO] --- maven-surefire-plugin:2.22.2:test (default-test) @ api ---
[ERROR] demo.AppTest.boots -- Time elapsed: 0.01 s <<< FAILURE!
' 'a src/lib.rs tests::works
b src/lib.rs tests::works
web demo.AppTest.boots
api demo.AppTest.boots'
fx surefire-retry 'demo.ATest.bad'
fx surefire-flakes 'demo.FTest.bad'
names "go 超时：从还在跑的测试里取名字" "$(printf 'panic: test timed out after 1s\n\trunning tests:\n\t\tTestA (1s)\n\ngoroutine 1 [running]:\nFAIL\tdemo\t1.2s\n')" 'demo TestA'
names "Jest 和 Vitest 在同一份输出里" 'FAIL ./b.test.js
  ● calc › bad
Test Suites: 1 failed, 1 total
 FAIL  v.test.js > vbad
 Test Files  1 failed (1)
' './b.test.js › calc › bad
v.test.js > vbad'
names "Vitest 测试名结尾的方括号不是文件名" ' FAIL  a.test.ts > handles [ a ]
 FAIL  a.test.ts > handles [ b ]
 FAIL  |web| b.test.ts [ b.test.ts ]
 Test Files  2 failed (2)
' 'a.test.ts > handles [ a ]
a.test.ts > handles [ b ]
|web| b.test.ts'
names "Jest 的内存、耗时不进名字；收尾提示不是测试" 'FAIL src/a.test.js (5.1 s, 39 MB heap size)
  ● calc › x
  ●  Cannot log after tests are done. Did you forget to wait?
FAIL src/b.test.js (39 MB heap size)
  ● Test suite failed to run
Test Suites: 2 failed, 2 total
' 'src/a.test.js › calc › x
src/b.test.js'
names "TAP 的耗时不进名字" '1..2
not ok 1 - pays # time=250.12ms
not ok 2 refunds in 123ms
' 'pays
refunds'
names "go 失败行前面有没换行的输出；父测试只留叶子" "$(printf 'processing...--- FAIL: TestStable (0.00s)\n--- FAIL: TestP (0.00s)\n    --- FAIL: TestP/a (0.00s)\nFAIL\tdemo\t0.1s\n')" 'demo TestStable
demo TestP/a'
names "nextest 只认 Summary 之后的，重试过的不重复" '        FAIL [   0.005s] demo tests::a
     Summary [   0.007s] 2 tests run: 1 passed, 1 failed
        FAIL [   0.005s] (1/2) demo tests::a
' 'demo tests::a'
names "go 编译不过、包级失败" "$(printf 'FAIL\tdemo/a [build failed]\nok  \tdemo/b\t0.1s\nFAIL\tdemo/c\t0.2s\n')" 'demo/a [build failed]
demo/c'
names "带颜色、CRLF" "$(printf '\033[0m\033[7m\033[1m\033[31m FAIL \033[39m\033[22m\033[27m\033[0m \033[2msrc/\033[22ma.test.js\r\n\033[1m\033[31m  \033[1m● \033[22m\033[1mcalc › x\033[39m\033[22m\r\nTest Suites: 1 failed\r\n')" 'src/a.test.js › calc › x'
names "业务日志里碰巧有 FAIL / ERROR 不算" 'ERROR payment gateway timeout
2026/12/26 22:37:04 transfer A > B FAILED
transfer A > B FAILED
ERROR app/pay.py timeout after 131ms
FAIL order 12 > refund 33ms
not ok response from gateway 17ms
2026-12-26 ERROR FAILED to connect
FAILED (failures=3)
' ''

printf 'log \377\376 x\n--- FAIL: TestGbk (0.00s)\nFAIL\tdemo\t0.1s\n' > "$TMP/log"
OUT="$(LC_ALL=zh_CN.UTF-8 "$RUN_BASH" "$FL" --names "$TMP/log" 2>/dev/null)"; eq "输出里有非 UTF-8 字节也读得完" "$OUT" "demo TestGbk"

echo "Test: 判定（--judge）"
# jd <每次运行一个参数：- 表示通过，其余是用 | 分隔的失败测试名，空 = 读不出名字>
jd() { local i=0 a; rm -rf "${TMP:?}/j"; mkdir "$TMP/j"; for a in "$@"; do i=$((i + 1)); : > "$TMP/j/$i.names"; if [ "$a" = - ]; then echo 0 > "$TMP/j/$i.rc"; else echo 1 > "$TMP/j/$i.rc"; [ -z "$a" ] || tr '|' '\n' <<< "$a" > "$TMP/j/$i.names"; fi; done; run "$FL" --judge "$TMP/j"; V="$(head -1 <<< "$OUT" | cut -f1)"; }
jd 'q[600519]' 'q[000001]' 'q[300750]'; eq "6 位数字是不同的参数" "$V" varies
jd 'q[2026-01-01]' 'q[2026-02-01]' 'q[2026-03-01]'; eq "日期是不同的参数" "$V" varies
jd 'q[1-2-3-4-5]' 'q[1-2-3-4-6]'; eq "用 - 连起来的参数不是 UUID" "$V" varies
jd 'q[0b9f7a52-1c2d-4e5f-8a9b-0123456789ab]' 'q[1b9f7a52-1c2d-4e5f-8a9b-0123456789ac]'; eq "UUID 是同一条" "$V" stable
jd 'q[1766700001]|q[1766700002]' 'q[1766700001]'; eq "同一次里两个都有：不能合并" "$V" varies
jd 'p T/a' 'p T'; has "父测试每次都没过" "always	2	2	p T"
jd 'demo' 'demo/c'; hasnt "包名不是父测试" "always	2"
# 分不清归属的同名测试：不能说是同一条
am() { rm -rf "${TMP:?}/j"; mkdir "$TMP/j"; for i in 1 2; do echo 1 > "$TMP/j/$i.rc"; printf '%s' "$2" > "$TMP/log"; "$RUN_BASH" "$FL" --names-raw "$TMP/log" > "$TMP/j/$i.names"; done; run "$FL" --judge "$TMP/j"; eq "$1" "$(head -1 <<< "$OUT" | cut -f1,5)" "stable	$3"; }
am "两个 crate 都有 tests/it.rs" '     Running tests/it.rs (target/debug/deps/it-1a)
     Running tests/it.rs (target/debug/deps/it-2b)
failures:
    works

test result: FAILED. 0 passed; 1 failed
' 1
am "cargo test -q 分不清是哪个目标" 'running 1 test
running 1 test
failures:
    works

test result: FAILED. 0 passed; 1 failed
' 1
am "mvn -T 分不清是哪个模块" '[INFO] Reactor Build Order:
[INFO] Using the MultiThreadedBuilder implementation with a thread count of 2
[ERROR] demo.AppTest.boots -- Time elapsed: 0.01 s <<< FAILURE!
' 1
am "go 只读得出包名" "$(printf 'panic: x\nFAIL\tdemo\t0.1s\n')" 1
am "go 编译不过是确定的" "$(printf 'FAIL\tdemo [build failed]\n')" 0
jd 'A|B' 'A' 'A|B'; has "没有证据说 B 那次过了" "maybe	2	3	B"
jd 'A|B' -; has "有一次全过：都是时好时坏" "flaky	1	2	B"

echo "Test: 重复跑（--repeat）"
P="$TMP/rp"; mkdir "$P"
run "$FL" --repeat 5 --cmd true "$P"; eq "都过 → 0" "$RC" 0; has "  说清次数" "跑了 5 次，每次都通过"
# 每次把计数加一，$1 里列出的第几次失败
# shellcheck disable=SC2016
printf '%s\n' 'n=$(($(cat n 2>/dev/null || echo 0) + 1)); echo $n > n; case " $1 " in *" $n "*) printf -- "--- FAIL: TestPay (0.00s)\nFAIL\tdemo\t0.1s\n"; exit 1 ;; esac; echo ok' > "$P/t.sh"
run "$FL" --repeat 6 --cmd 'bash t.sh "2 5"' "$P"; eq "有失败 → 1" "$RC" 1; has "  数对次数" "跑了 6 次，失败 2 次"; has "  点名" "demo TestPay：6 次里失败 2 次"
run "$FL" --repeat 3 --cmd nosuchcmd_x "$P"; eq "命令找不到 → 3" "$RC" 3
run "$FL" --repeat 3 --cmd 'kill -9 $$' "$P"; eq "被杀掉 → 3" "$RC" 3
run "$FL" --repeat 3 --cmd "printf 'ok  \tdemo\t(cached)\n'" "$P"; eq "go 缓存的结果不算通过 → 3" "$RC" 3; has "  给出改法" "-count=1"
run "$FL" --repeat 3 --cmd "cat $FX/gradle-uptodate.txt" "$P"; eq "Gradle 没真跑 → 3" "$RC" 3; has "  给出改法" "--rerun-tasks"
run "$FL" --repeat 3 --cmd "printf 'ok  \tdemo\t0.1s [no tests to run]\n'" "$P"; eq "go 一条都没跑到 → 3" "$RC" 3
run "$FL" --repeat 3 --cmd "echo 'test result: ok. 0 passed; 0 failed; 9 filtered out'" "$P"; eq "cargo 一条都没跑到 → 3" "$RC" 3
run "$FL" --repeat 2 --cmd "printf 'test result: ok. 3 passed; 0 failed\ntest result: ok. 0 passed; 0 failed\n'" "$P"; eq "cargo 有的目标没测试，正常 → 0" "$RC" 0
rp() { printf '%s\n' "$3" > "$TMP/o"; run "$FL" --repeat 2 --cmd "cat $TMP/o; exit $4" "$P"; eq "$1 → $2" "$RC" "$2"; }
rp "框架自己重试后过了（Surefire）" 1 '[WARNING] Tests run: 4, Failures: 0, Errors: 0, Skipped: 0, Flakes: 1' 0; has "  说清原因" "自己重试"
rp "框架自己重试后过了（Playwright）" 1 '  1 flaky
    a.spec.ts:1:1 › x
  3 passed (1.2s)' 0; has "  点名" "a.spec.ts:1:1 › x"
rp "框架自己重试后过了（pytest）" 1 '=== 3 passed, 1 rerun in 0.10s ===' 0
rp "管道吞掉了退出码" 3 "$(printf -- '--- FAIL: TestA (0.00s)\nFAIL\tdemo\t0.1s')" 0; has "  说清原因" "退出码"
rp "jest 没匹配到测试名" 3 'Test Suites: 1 skipped
Tests:       3 skipped, 3 total' 0
rp "jest 允许没有测试" 3 'No tests found, exiting with code 0' 0
rp "jest 没匹配到文件" 3 'No tests found, exiting with code 1' 1
rp "jest 有的跳过，正常" 0 'Test Suites: 1 passed
Tests:       1 skipped, 2 passed, 3 total' 0
rp "vitest 全跳过" 3 '      Tests  3 skipped (3)' 0
rp "vitest 正常" 0 '      Tests  3 passed | 1 skipped (4)' 0
rp "node 一条没跑" 3 'ℹ tests 0
ℹ pass 0' 0
rp "go 没有测试文件" 3 '?   	demo	[no test files]' 0
rp "maven 跳过测试" 3 '[INFO] Tests are skipped.
[INFO] BUILD SUCCESS' 0
rp "maven 没有测试插件的输出：认不出" 0 '[INFO] Building demo
[INFO] BUILD SUCCESS' 0; has "  说清" "没认出"
rp "PHPUnit 的 Tests: 行不是 Jest 的" 0 'Tests: 5, Assertions: 5, Skipped: 1.' 0
rp "pytest 全是预期失败，跑了" 0 '=== 2 xfailed in 0.02s ===' 0
rp "pytest -q 重试后过了" 1 '2 passed, 1 rerun in 0.02s' 0
rp "gotestsum 重试后过了" 1 '=== FAIL: demo TestX (0.00s)
DONE 2 runs, 3 tests, 1 failure in 0.1s' 0; has "  说成重试" "自己重试"
rp "一个包没有测试、另一个真失败" 1 'No tests found, exiting with code 0
FAIL ./b.test.js
  ● bad
Test Suites: 1 failed, 1 total' 1
rp "业务日志里的 No tests found" 1 "$(printf 'No tests found for user\n--- FAIL: TestA (0.00s)\nFAIL\tdemo\t0.1s')" 1
rp "两个框架连着跑，后一个一条没跑" 0 "$(printf 'ok  \tdemo\t0.1s\nTest Suites: 1 skipped\nTests:       3 skipped, 3 total')" 0; has "  要提示" "有一部分"
rp "go 有的包没有测试文件，正常" 0 "$(printf 'ok  \tdemo\t0.1s\n?   \tdemo/x\t[no test files]')" 0; hasnt "  不啰嗦" "有一部分"
rp "名字以 test 结尾的普通 Gradle 任务" 3 '> Task :downloadLatest
> Task :test UP-TO-DATE' 0
rp "Playwright 全跳过" 3 '  1 skipped' 0
rp "maven 只有跳过的" 3 '[WARNING] Tests run: 1, Failures: 0, Errors: 0, Skipped: 1
[INFO] BUILD SUCCESS' 0
rp "maven 测试名写错" 3 '[ERROR] No tests matching pattern "Nope" were executed!' 1
rp "unittest 测试名写错" 3 '======================================================================
ERROR: nosuch (unittest.loader._FailedTest)' 1
rp "unittest 全跳过" 3 'Ran 1 test in 0.000s
OK (skipped=1)' 0
rp "pytest 没收集到" 3 '=== no tests ran in 0.01s ===' 5
rp "pytest 全跳过" 3 '=== 2 skipped in 0.01s ===' 0
rp "pytest 正常" 0 '=== 2 passed, 1 skipped in 0.01s ===' 0
rp "cargo 带颜色也认得零测试" 3 "$(printf 'test result: \033[32mok\033[m\017. 0 passed; 0 failed; 9 filtered out')" 0
rp "gotestsum 缓存" 3 '✓  demo (cached)
DONE 3 tests in 0.1s' 0
rp "Gradle 测试任务没东西跑" 3 '> Task :test NO-SOURCE
BUILD SUCCESSFUL in 1s' 0
rp "Gradle 多模块里一个没变化、另一个真跑了" 0 '> Task :a:test UP-TO-DATE
> Task :b:test
BUILD SUCCESSFUL in 1s' 0; has "  要提示" "有一部分"
rp "turbo 只有构建命中缓存" 0 'web:build: cache hit, replaying logs 1a
web:test: cache miss, executing 2b
      Tests  3 passed (3)' 0
rp "turbo 测试命中缓存" 3 'web:test: cache hit, replaying logs 1a
web:test:       Tests  3 passed (3)' 0
rp "业务日志里的 cache hit" 0 'cache hit, replaying events
=== 2 passed in 0.01s ===' 0
rp "认不出跑了几条：过，但要说" 0 'all good' 0; has "  说清" "没认出"
rp "退出码是失败条数，不是被杀" 1 '=== short test summary info ===
FAILED t.py::a - x' 200
printf 'x\377\nok  \tdemo\t(cached)\n' > "$TMP/o"; run "$FL" --repeat 2 --cmd "cat $TMP/o" "$P"; eq "非 UTF-8 字节后面的缓存标记也看得到 → 3" "$RC" 3
run "$FL" --repeat 0 --cmd true "$P"; eq "次数不对 → 2" "$RC" 2
run "$FL" --repeat 2 "$P"; eq "没给命令 → 2" "$RC" 2
run "$FL" --repeat 2 --cmd go test ./...; eq "命令没用引号包住 → 2" "$RC" 2

echo "Test: 接进 pdlc-checks.sh"
# t.sh <哪几次失败：次数=测试名,…>：第 N 次失败时打印对应的 go 格式失败
mk() { P="$TMP/p$((++np))"; mkdir -p "$P/docs/00_standards" "$P/docs/.pdlc-state"; cp "$TMP/t.sh" "$P/"; printf 'unit: "%s"\ncoverage: "%s"\nlint: "%s"\ne2e: "%s"\n' "${1:-}" "${2:-}" "${3:-}" "${4:-}" > "$P/docs/00_standards/test-commands.yml"; }
np=0
cat > "$TMP/t.sh" <<'SH'
# 用法：t.sh <计数文件> <第1次> <第2次> <第3次>；每个参数是逗号分隔的失败测试名，- 表示通过，noname 表示失败但不报名字
c="$1"; shift; n=$(($(cat "$c" 2>/dev/null || echo 0) + 1)); echo "$n" > "$c"
eval "x=\${$n:-跑多了}"
[ "$x" = - ] && exit 0
[ "$x" = noname ] && { echo boom; exit 1; }
[ "$x" = kill ] && kill -9 $$
for t in $(echo "$x" | tr ',' ' '); do echo "--- FAIL: $t (0.00s)"; done; printf 'FAIL\tdemo\t0.1s\n'; exit 1
SH
cnt() { cat "$P/$1" 2>/dev/null || echo 0; }
mk "bash t.sh u -"; run "$CK" --only unit "$P"; eq "一次就过：不重跑" "$(cnt u)" 1; eq "  stdout" "$OUT" '{"tests_pass":true}'
mk "bash t.sh u TestA -"; run "$CK" --only unit "$P"
eq "重跑变绿仍是 false" "$OUT" '{"tests_pass":false}'; eq "  退出码不变" "$RC" 0; has "  标不稳定" "unit 不稳定"; has "  点名" "时好时坏：demo TestA（2 次里失败 1 次）"; eq "  已能说明问题，不跑第三次" "$(cnt u)" 2
mk "bash t.sh u TestA TestA TestA"; run "$CK" --only unit "$P"; eq "每次都一样：false" "$OUT" '{"tests_pass":false}'; has "  真的没过" "是真的没过"; hasnt "  不说不稳定" "不稳定"; eq "  跑了 3 次" "$(cnt u)" 3
mk "bash t.sh u TestA,TestB TestA TestA,TestB"; run "$CK" --only unit "$P"; has "每次不一样、但没有一次全过：只说可能" "可能时好时坏：demo TestB（3 次里出现 2 次）"; has "  分开点名" "每次都没过：demo TestA"
mk "bash t.sh u noname noname noname"; run "$CK" --only unit "$P"; has "读不出名字、每次都失败" "读不出测试名"; hasnt "  不说不稳定" "不稳定"
mk "bash t.sh u TestA noname noname"; run "$CK" --only unit "$P"; hasnt "后两次读不出名字：不说是同样的测试" "同样的测试"; has "  说清分不清" "分不清"
mk "bash t.sh u TestA kill" "bash t.sh c TestA TestA TestA"; run "$CK" --only unit,coverage "$P"; hasnt "unit 没核实成：覆盖率不说核实过" "已经核实过"; eq "  覆盖率自己核实" "$(cnt c)" 3
mk "bash t.sh u TestA TestA TestA" "bash t.sh c noname"; run "$CK" --only unit,coverage "$P"; has "覆盖率读不出名字：照实说" "读不出测试名，unit"
mk "bash t.sh u noname -"; run "$CK" --only unit "$P"; has "读不出名字、重跑过了" "读不出是哪条测试"; has "  仍标不稳定" "unit 不稳定"
mk "bash t.sh u TestA noname TestA"; run "$CK" --only unit "$P"; hasnt "中间一次读不出名字：不当成它过了" "时好时坏："
mk "bash t.sh u TestA kill"; run "$CK" --only unit "$P"; has "重跑时被杀：说没核实" "没有核实"; eq "  仍是 false" "$OUT" '{"tests_pass":false}'
mk "bash t.sh u kill"; run "$CK" --only unit "$P"; eq "第一次就被杀：不重跑" "$(cnt u)" 1
mk "bash t.sh u t[1766700001] t[1766700005] t[1766700009]"; run "$CK" --only unit "$P"; has "名字里带时间戳：是同一条" "是真的没过"
mk "" "" "bash t.sh l TestA -" ""; run "$CK" --only lint "$P"; eq "lint 不重跑" "$(cnt l)" 1
mk "bash t.sh u TestA -"; run "$CK" --red "$P"; eq "--red 不重跑" "$(cnt u)" 1; eq "  红灯成立" "$OUT" '{"red_verified":true}'
mk "" "" "" "bash t.sh e TestA -"; run "$CK" --only e2e "$P"; has "e2e 也核实" "e2e 不稳定"
mk "bash t.sh u TestA -" "bash t.sh c TestA"; run "$CK" --only unit,coverage "$P"; eq "覆盖率失败的测试 unit 已核实过：不再跑" "$(cnt c)" 1; eq "  两项都是 false" "$OUT" '{"tests_pass":false,"coverage_pass":false}'
mk "bash t.sh u TestA -" "bash t.sh c TestB -"; run "$CK" --only unit,coverage "$P"; eq "覆盖率里是别的测试：要核实" "$(cnt c)" 2
mk "bash t.sh u -" "bash t.sh c TestB -"; run "$CK" --only unit,coverage "$P"; has "unit 过了、覆盖率那次没过" "coverage 不稳定"
mk "sleep 1; sleep 1; bash t.sh u TestA TestA TestA"
export PDLC_RERUN_ONCE_AFTER=0; run "$CK" --only unit "$P"; eq "跑得久：只重跑一次" "$(cnt u)" 2
rm "$P/u"; export PDLC_RERUN_NONE_AFTER=0; run "$CK" --only unit "$P"; eq "跑得太久：不重跑" "$(cnt u)" 1; has "  说清没核实" "没有重跑核实"
unset PDLC_RERUN_ONCE_AFTER PDLC_RERUN_NONE_AFTER

echo "Test: 接进 pdlc-advance.sh"
ID=F20261226-100000; st() { echo "$P/docs/.pdlc-state/$ID.json"; }
adv() { run "$AD" "$ID" --stage impl --next pdlc-review --name demo "$P"; }
mk "bash t.sh u TestA -" "" true; adv
eq "不稳定：不推进" "$RC" 3; eq "  原因里点名" "$(jq -r .last_phase_result.blocked_reason "$(st)")" "检查未通过：tests_pass 为 false。测试不稳定：demo TestA（2 次里失败 1 次）。先用 /pdlc-fix 修好，重跑变绿不算通过"
eq "  另留一份给复盘" "$(jq -c '.flaky_tests | map(del(.at))' "$(st)")" '[{"stage":"impl","check":"tests_pass","test":"demo TestA","failed":1,"runs":2}]'
eq "  checks 的键不变" "$(jq -c .last_phase_result.checks "$(st)")" '{"tests_pass":false,"coverage_pass":null,"lint_clean":true}'
hasnt "  体检认得新字段" "non-contract-field"
rm "$P/u"; adv; eq "再推一次：记录是追加的" "$(jq '.flaky_tests | length' "$(st)")" 2
printf 'unit: "true"\n' > "$P/docs/00_standards/test-commands.yml"; adv; eq "修好后能推进" "$RC" 0; eq "  记录还在" "$(jq '.flaky_tests | length' "$(st)")" 2
run "$FL" --history "$P"; has "复盘能汇总" "| demo TestA | 2 | $ID |"
mk "bash t.sh u TestA TestA TestA"; adv; eq "真的没过：原因和以前一样" "$(jq -r .last_phase_result.blocked_reason "$(st)")" "检查未通过：tests_pass 为 false"; eq "  不留不稳定记录" "$(jq -c 'has("flaky_tests")' "$(st)")" false
mk "bash t.sh u TestA,TestB TestA TestA"; adv; has "原因里只说可能" "每次没过的测试不一样：demo TestB（3 次里出现 1 次）"; has "  真没过的分开说" "每次都没过的：demo TestA"; eq "  没证实的不进记录" "$(jq -c 'has("flaky_tests")' "$(st)")" false
cat > "$TMP/many.sh" <<'SH'
n=$(($(cat m 2>/dev/null || echo 0) + 1)); echo "$n" > m; [ "$n" = 1 ] || exit 0
awk 'BEGIN { for (i = 0; i < 15000; i++) printf "--- FAIL: TestWithAFairlyLongName%d (0.00s)\n", i }'; printf 'FAIL\tdemo\t0.1s\n'; exit 1
SH
mk "bash $TMP/many.sh"; adv; eq "一万五千条一起失败一次：照样写状态" "$RC" 3; eq "  只留 20 条" "$(jq '.flaky_tests | length' "$(st)")" 20
mk "bash t.sh u TestA -"; jq -n --arg id "$ID" '{feature_id:$id,feature_name:"demo",created_at:"2026-12-26T10:00:00+08:00",current_stage:"tdd",history:[],next_step:"pdlc-implement",flaky_tests:"x"}' > "$(st)"; adv; eq "flaky_tests 类型不对 → 2" "$RC" 2; has "  点明是哪个字段" "flaky_tests"
jq '.flaky_tests = [1]' "$(st)" > "$TMP/x" && cp "$TMP/x" "$(st)"; adv; eq "里面的元素不对 → 2" "$RC" 2
mk "bash t.sh u noname -"; adv; has "读不出名字也写清" "读不出名字，见日志（2 次里失败 1 次）"

echo "Test: 历史汇总（--history）"
P="$TMP/hist"; mkdir -p "$P/docs/.pdlc-state"
h() { printf '{"feature_id":"%s","flaky_tests":%s}' "$1" "$2" > "$P/docs/.pdlc-state/$1.json"; }
h F1 '[{"at":"2026-12-01T10:00:00+08:00","check":"tests_pass","test":"a|b"},{"at":"2026-12-20T10:00:00+08:00","check":"tests_pass","test":"TestX"}]'
h F2 '[{"at":"2026-12-22T10:00:00+08:00","check":"e2e_pass","test":"TestX"},{"at":"2026-12-21T10:00:00+08:00","check":"e2e_pass","test":null}]'
echo '{}' > "$P/docs/.pdlc-state/_relations.json"
run "$FL" --history "$P"; eq "退出 0" "$RC" 0; eq "按次数排，跨功能合并" "$(sed -n 3p <<< "$OUT")" "| TestX | 2 | F1、F2 | 2026-12-22 |"; has "名字里的竖线转义" 'a\|b'; has "读不出名字的也算" "（读不出名字）"
run "$FL" --history --since 2026-12-15 "$P"; hasnt "只看窗口内" 'a\|b'
echo '{bad' > "$P/docs/.pdlc-state/F3.json"; run "$FL" --history "$P"; eq "有文件读不了 → 3" "$RC" 3; has "  其余照样汇总" "TestX"
h F4 '[{"at":"2026-12-22T10:00:00+08:00","test":"App\\Tests\\Foo"}]'; run "$FL" --history "$P"; has "反斜杠不翻倍" '| App\Tests\Foo |'
h F5 '[{"at":"2026-12-22T10:00:00+08:00","test":"半份"},1]'; run "$FL" --history "$P"; hasnt "有异常元素的文件整份不算" "半份"
: > "$P/docs/.pdlc-state/F6.json"; rm "$P/docs/.pdlc-state/F3.json" "$P/docs/.pdlc-state/F5.json"; run "$FL" --history "$P"; eq "空文件 → 3" "$RC" 3
run "$FL" --history "$TMP/rp"; eq "没有状态文件 → 0" "$RC" 0

echo
echo "Result: $pass passed, $fail failed"
[ "$fail" = 0 ]
