#!/usr/bin/env bash
# pdlc-flaky.sh —— 分清「真的没过」和「时好时坏」的测试
#
# 用法：bash pdlc-flaky.sh --repeat <次数> --cmd "<测试命令>" [项目根目录]   把同一条命令连跑 N 次，数失败几次、点名哪几条测试
#       bash pdlc-flaky.sh --history [--since YYYY-MM-DD] [项目根目录]      汇总状态文件里记过的不稳定测试，按次数排
#       bash pdlc-flaky.sh --names <日志>                                   从测试输出里读出失败的测试名，一行一条
#       bash pdlc-flaky.sh --judge <结果目录> | --names-raw <日志> | --reach <日志>   pdlc-checks.sh 内部调用
#
# --repeat 用在两处：修之前确认真的会时好时坏，修之后确认不再出现（10 次都通过才算）。
#   退出码：0 每次都通过 · 1 有失败（框架自己重试后才过的也算） · 2 参数错误 · 3 无法判定（命令跑不了、用的是缓存结果、
#   一条测试都没跑到、退出 0 但输出里有没过的测试）
# --history 退出码：0 汇总完（没有记录也是 0）· 2 参数错误或缺 jq · 3 有状态文件读不了，汇总不全
#
# 认得出名字的输出：JUnit（Maven Surefire / Failsafe、Gradle）、pytest、unittest、go test、gotestsum、cargo test、cargo nextest、
# Jest、Vitest、Playwright、node:test、TAP。认不出就什么都不输出，由调用方说「读不出是哪条」，不猜。
# --reach：失败的测试里有几条没执行到断言（渲染、夹具、导入时就报错），输出「没执行到<TAB>认得出的失败数」；编译没过输出 compile；
#   认不出什么都不输出。只给 tdd 红灯当提醒，不参与判定。认 unittest、pytest、Surefire、Gradle、Jest、Vitest、node:test、cargo test；
#   go test 的失败分不清是不是断言，只认编译没过。
# --names / --judge / --repeat / --reach 不依赖 jq。兼容 macOS 自带的 bash 3.2。
set -u
unset CDPATH

die() { echo "pdlc-flaky: $1" >&2; exit 2; }
usage() { sed -n '4,7p' "$0" | sed 's/^# \{0,1\}//' >&2; }

# 去掉颜色码，\r 换成换行。LC_ALL=C：输出里有 GBK 之类的字节时，macOS 的 tr / sed 会中途退出、后面全丢
clean() {
    local esc; esc="$(printf '\033')"
    LC_ALL=C tr '\r' '\n' < "$1" | LC_ALL=C tr -d '\016\017\002' | LC_ALL=C sed "s/${esc}\\[[0-9;:?]*[a-zA-Z]//g; s/${esc}(B//g"
}

# 从测试输出里取失败的测试名（输入是 clean 过的文件）。
# 读两遍：第一遍看输出里有哪些框架的标志行，第二遍只用这些框架的规则——业务日志里的「A > B FAILED」「ERROR x.py」不是测试。
# 名字前加 \002 = 分不清归属：几个模块可能有同名测试，或 go 只读得出包名。几次都是它，也不能说是同一条
# $2 = retried 时改为列出「没过、被框架自己重试成过了」的那些
names_() {
    LC_ALL=C awk -v want="${2:-failed}" '
    function add(n, amb, kind) { if (kind == "") kind = "failed"; if (kind != want) return gsub(/\t/, " ", n); sub(/^ +/, "", n); sub(/ +$/, "", n); if (length(n) > 300) n = substr(n, 1, 300); if (n != "" && !(n in seen)) { seen[n] = 1; print (amb ? "\002" : "") n; total++ } }
    # go：测试名在前，包名在这一包结尾的 FAIL 行；有子测试没过时只留子测试
    function goflush(pkg,   i, x, P) {
        for (i = 1; i <= ng; i++) { x = G[i]; while (match(x, /\/[^\/]*$/)) { x = substr(x, 1, RSTART - 1); P[x] = 1 } }
        for (i = 1; i <= ng; i++) if (!(G[i] in P)) add((pkg == "" ? "" : pkg " ") G[i])
        ng = 0
    }
    function crate(l,   c, x) {
        c = l; sub(/^ +Running (unittests )?/, "", c); x = c; sub(/ \([^(]*\)$/, "", c)
        sub(/^.*[\/\\(]/, "", x); sub(/\)$/, "", x); sub(/-[0-9a-f]+(\.exe)?$/, "", x); return x " " c
    }
    NR == FNR {
        if (/^> Task :/ || /^BUILD FAILED/) gradle = 1
        else if (/^TAP version/ || /^ *1\.\.[0-9]+( |$)/) tapsig = 1
        else if (/^Test Suites: /) jest = 1
        else if (/^ *Test Files  /) vitest = 1
        else if (/^test result: /) rust = 1
        else if (/^ +Running .*\(.*\)$/) { x = crate($0); if ((x in full) && full[x] != $0) dup[x] = 1; full[x] = $0; nrun++ }
        else if (/^running [0-9]+ tests?$/) nblk++
        else if (/Reactor Build Order:/) multi = 1
        else if (/Using the MultiThreadedBuilder/) mt = 1       # 并行构建时各模块的输出交错，分不清是哪个模块的
        next
    }
    { line = $0 }
    # ── go test / gotestsum ──（测试自己打印没换行时，前面会粘着别的字）
    match(line, /--- FAIL: [^ ]+ \([0-9.]+s\)$/) { s = substr(line, RSTART + 10); sub(/ \([0-9.]+s\)$/, "", s); G[++ng] = s; next }
    /^=== FAIL: / { s = line; sub(/^=== FAIL: /, "", s); sub(/ \([0-9.]+m?s\)$/, "", s); add(s); next }
    /^ok  ?\t/ { ng = 0; next }
    /^FAIL\t/ { split(line, F, "\t"); if (ng) goflush(F[2]); else add(F[2], F[2] !~ / \[(build|setup) failed\]$/); next }
    /^\trunning tests:$/ { gt = 1; next }
    gt && /^\t\t[^ ]+ \([0-9a-z.]+\)$/ { s = $1; G[++ng] = s; next }
    gt { gt = 0 }
    # ── cargo test：最后那份 failures 清单；带上 crate 名，各 crate 都有 src/lib.rs ──
    /^ +Running .*\(.*\)$/ { ctx = crate(line); next }
    /^ +Doc-tests / { ctx = $2; next }
    rust && /^failures:$/ { inrs = 1; next }
    inrs && /^    [^ ]/ { s = line; sub(/^ +/, "", s); add((ctx == "" ? "" : ctx " ") s, (ctx in dup) || (!nrun && nblk > 1)); next }
    inrs { inrs = 0 }
    # ── cargo nextest：Summary 之后那份清单 ──
    /^ +Summary \[/ { nx = 1; next }
    nx && /^ +(TRY [0-9]+ )?(FAIL|SIG[A-Z]+|ABORT|TIMEOUT) \[/ { s = line; sub(/^[^]]*\] +/, "", s); sub(/^\( *[0-9]+\/[0-9]+\) +/, "", s); add(s); next }
    # ── Playwright：结尾「N failed」下面那份清单（「N flaky」是它自己重试后过了的，不算） ──
    /^  [0-9]+ failed$/ { pw = 1; next }
    /^  [0-9]+ flaky$/ { pw = 2; next }
    pw && /^    [^ ].* › / { s = line; sub(/ *(─)+ *$/, "", s); add(s, 0, pw == 2 ? "retried" : "failed"); next }
    pw { pw = 0 }
    # ── Vitest / Jest ──
    vitest && /^ ?FAIL +[^ \t]/ {
        s = line; sub(/^ ?FAIL +/, "", s)
        if (match(s, / \[ .* \]$/)) { x = substr(s, RSTART + 3, RLENGTH - 5); y = substr(s, 1, RSTART - 1); if (substr(y, length(y) - length(x) + 1) == x) { add(y); next } }
        if (s ~ /^[^>]*\.[A-Za-z]+ > /) { add(s); next }
    }
    jest && /^ ?FAIL +[^ \t]/ { s = line; sub(/^ ?FAIL +/, "", s); sub(/ \([^()]*(m?s|heap size)\)$/, "", s); file = s; next }
    /^ ?PASS +[^ \t]/ { file = ""; next }
    file != "" && /^  ● / {
        s = line; sub(/^  ● /, "", s)
        if (s == "Console" || s ~ /^ *Cannot log after tests are done/) next
        add(s ~ /^Test suite failed to run/ ? file : file " › " s); next
    }
    # ── pytest：只认汇总那一段 ──
    /^=+ short test summary info =+$/ { ps = 1; next }
    ps && /^=+ .* =+$/ { ps = 0; next }
    ps && (/^(FAILED|ERROR) [^ ].*::/ || /^(FAILED|ERROR) .*\.(py|txt|rst|md)($| )/) {
        s = line; sub(/^(FAILED|ERROR) /, "", s)
        i = index(s, " - "); b = index(s, "[")
        if (i && b && b < i) { i = index(s, "] - "); if (i) i++ }     # 参数里可能也有「 - 」
        if (i) s = substr(s, 1, i - 1)
        add(s); next
    }
    /^[^ ]+\.py::.* (FAILED|ERROR)( +\[ *[0-9]+%\])?$/ { s = line; sub(/ (FAILED|ERROR)( +\[ *[0-9]+%\])?$/, "", s); PV[++npv] = s; next }
    # ── unittest / Django ──
    /^======+$/ { sep = FNR; next }
    /^(FAIL|ERROR): / && sep == FNR - 1 { s = line; sub(/^(FAIL|ERROR): /, "", s); add(s); next }
    # ── Maven Surefire / Failsafe ──
    /^\[INFO\] --- .*(surefire|failsafe).* @ [^ ]+ ---$/ { mod = $(NF - 1); next }
    /<<< (FAILURE|ERROR)!/ {
        s = line; sub(/^\[ERROR\] +/, "", s)
        if (s ~ /^Tests run:/) { cls = ""; if (match(s, /! -+ in /)) cls = substr(s, RSTART + RLENGTH); next }
        if (s !~ /Time elapsed:/) next
        fq = (s ~ / -- Time elapsed:/); sub(/ *(-- )?Time elapsed:.*$/, "", s)
        if (!fq) {
            if (match(s, /\([A-Za-z_][A-Za-z0-9_$]*(\.[A-Za-z0-9_$]+)+\)$/)) s = substr(s, RSTART + 1, RLENGTH - 2) "." substr(s, 1, RSTART - 1)
            else if (cls != "") s = cls "." s
        }
        MV[++nmv] = ((multi && !mt && mod != "") ? mod " " : "") s; next
    }
    /^\[WARNING\] Flakes: *$/ { fk = 1; next }
    fk && /^\[WARNING\] [^ ]/ { s = line; sub(/^\[WARNING\] +/, "", s); RT[((multi && !mt && mod != "") ? mod " " : "") s] = 1; next }      # 它自己重试后过了的
    fk && /Tests run: [0-9]+, Failures:/ { fk = 0; next }
    # ── Gradle ──
    gradle && /^[^> 0-9].* > .* FAILED$/ { s = line; sub(/ FAILED$/, "", s); add(s); next }
    # ── node:test（结尾 failing tests 之后）与 TAP ──
    /^✖ failing tests:$/ { nt = 1; at = ""; next }
    nt && /^test at / { at = substr(line, 9); next }
    nt && /^✖ / { s = line; sub(/^✖ /, "", s); sub(/ \([0-9.]+m?s\)$/, "", s); add((at == "" ? "" : at " ") s); at = ""; next }
    tapsig && /^ *not ok( [0-9]+( |$)| - )/ {
        match(line, /^ */); d = RLENGTH; s = line
        if (s ~ /# *([Tt][Oo][Dd][Oo]|[Ss][Kk][Ii][Pp])/) next
        sub(/^ *not ok *[0-9]* *(- )?/, "", s); sub(/ # time=.*$/, "", s); sub(/ in [0-9.]+ ?(ms|s|sec)$/, "", s)
        if (!(tap && pd > d)) add(s); pd = d; tap = 1; next      # 外层只是因为里面的没过才没过
    }
    END {
        if (ng) goflush("")
        for (i = 1; i <= nmv; i++) if (!(MV[i] in RT) || (multi && mt)) add(MV[i], multi && mt)
        for (x in RT) add(x, 0, "retried")
        if (!total) for (i = 1; i <= npv; i++) add(PV[i])
    }' "$1" "$1"
}
names() {
    local c; c="$(mktemp "${TMPDIR:-/tmp}/pdlc-names.XXXXXX")" || die "无法创建临时文件"
    clean "$1" > "$c"; names_ "$c"; rm -f "$c"
}

# 这一次到底跑了测试没有（输入是 clean 过的文件）。输出一行：
#   ran 看到至少一条测试真的跑了 · zero 一条都没跑到 · cache:<改法> 用的是缓存结果 · retried 没过、被框架自己重试成过了 · partial 有一部分没跑或用的是缓存 · unknown 认不出
evidence() {
    LC_ALL=C awk '
        function num(s, re,   x) { if (!match(s, re)) return 0; x = substr(s, RSTART, RLENGTH); gsub(/[^0-9]/, "", x); return x + 0 }
        function got(f, yes) { if (yes) R[f] = 1; else Z[f] = 1 }
        /Flakes: [1-9]/ || /^  [0-9]+ flaky$/ || /^(=+ )?([0-9]+ [a-z]+, )*[1-9][0-9]* reruns?(, [0-9]+ [a-z]+)* in [0-9.]+s/ || /tests run: .*[1-9][0-9]* flaky/ || /^DONE [2-9][0-9]* runs, / { re = 1 }
        /^ok[ \t].*\(cached\)/ || /^✓ .*\(cached\)/ { c = "go 用的是缓存的结果，没有真跑；命令加上 -count=1" }
        /^> Task .*:([A-Za-z0-9]*[a-z0-9]Test|test)$/ { R["gradle"] = 1 }
        /^> Task .*:([A-Za-z0-9]*[a-z0-9]Test|test) (UP-TO-DATE|FROM-CACHE)$/ || /actionable tasks?: [0-9]+ up-to-date$/ { gc = 1 }
        /^> Task .*:([A-Za-z0-9]*[a-z0-9]Test|test) (NO-SOURCE|SKIPPED)$/ { Z["gradle"] = 1 }
        /test[A-Za-z0-9:_-]*: cache hit, (replaying|suppressing) (logs|output)/ || /FULL TURBO/ || /nx run .*test.*\[(local cache|remote cache|existing outputs)/ {
            c = "构建工具用的是缓存的结果，没有真跑；关掉它的缓存再试（turbo 加 --force，nx 加 --skip-nx-cache）" }
        /^ok[ \t]/ && $2 !~ /^[0-9]+$/ { got("go", !/\[no tests to run\]/) }
        /\[no test files\]/ { Z["go"] = 1 }
        /^DONE ([0-9]+ runs, )?[0-9]+ tests/ { got("go", !/DONE 0 tests/) }
        /^test result: ok\. [0-9]+ passed/ { got("cargo", $4 > 0) }
        /tests run: [0-9]+ passed/ { got("cargo", num($0, "tests run: [0-9]+") > 0) }
        /^Ran [0-9]+ tests? in / { ut = $2 }
        /^OK/ && ut != "" { got("unittest", ut - num($0, "skipped=[0-9]+") > 0); ut = "" }
        /Tests run: [0-9]+, Failures:/ { got("maven", num($0, "Tests run: [0-9]+") > num($0, "Skipped: [0-9]+")) }
        /Tests are skipped\.|No tests to run\./ { Z["maven"] = 1 }
        /^Test Suites: / { js = 1 }
        js && /^Tests: / { got("jest", num($0, "[0-9]+ passed") > 0) }
        /^ +Tests  +[0-9]/ { got("vitest", num($0, "[0-9]+ passed") > 0) }
        /^No tests found, exiting with code/ { Z["jest"] = 1 }
        /^ *No test files found, exiting with code/ { Z["vitest"] = 1 }
        /^  [0-9]+ passed( |$)/ { R["playwright"] = 1 }
        /^  [0-9]+ skipped$/ { Z["playwright"] = 1 }
        /^(=+ )?([0-9]+ [a-z]+, )*[0-9]+ [a-z]+(, [0-9]+ [a-z]+)* in [0-9.]+s/ { got("pytest", match($0, /[0-9]+ (passed|xfailed|xpassed)/)) }
        /no tests ran in [0-9.]+s/ { Z["pytest"] = 1 }
        /^(ℹ|#) pass [0-9]+$/ { got("node", $3 > 0) }
        /^ *ok [0-9]+( |$)/ && !/# *([Ss][Kk][Ii][Pp]|[Tt][Oo][Dd][Oo])/ { R["tap"] = 1 }
        END {
            for (f in R) ran = 1
            for (f in Z) { z = 1; if (!(f in R)) part = 1 }     # 同一个框架里有的包没有测试是常事，不算
            if (re) print "retried"; else if (c != "") print "cache:" c
            else if (ran) print (part || gc ? "partial" : "ran")
            else if (gc) print "cache:Gradle 认为没有变化、没有真跑；命令加上 --rerun-tasks，或在前面加 cleanTest"
            else if (z) print "zero"; else print "unknown"
        }' "$1"
}

# 命令没过，但不是测试没过：一条都没匹配到，或测试没加载起来。只在读不出别的失败测试时才看
nomatch() {
    LC_ALL=C grep -qE '^(Error: |\[ERROR\] .*)?No tests? (files )?(found|matching|were executed)|\[ERROR\] .*No tests (matching|were executed)|^(=+ )?no tests ran in |^NO TESTS RAN|^ERROR: .*unittest\.loader\._FailedTest' "$1"
}

# 判定：目录里每次运行一组 <序号>.rc / <序号>.names（names 为空 = 读不出名字）
# 输出 TSV：第一行 verdict<TAB>运行次数<TAB>失败次数<TAB>读不出名字的失败次数<TAB>每次都没过、但分不清归属的条数；之后每条测试 kind<TAB>失败次数<TAB>总次数<TAB>名字
# verdict：stable 每次都没过、读得出的几次都是同样的测试 · unstable 有一次整个过了 · varies 每次都没过、但没过的不一样 · single 只跑了一次
# kind：always 每次都没过 · flaky 确实有一次过了 · maybe 有的那次没列出它——也可能是前面的失败让它没跑到（遇错即停、崩溃），不能当成过了
# 空壳抛的「还没实现」正是红灯该有的样子，不算在内。其余分不准的一律算执行到了断言（如 Rust 里自己写了说明的 assert!）：这只是提醒，宁可少说
reach() {
    clean "$1" | LC_ALL=C awk '
    function hit(r, k) { tot += k; if (!r) un += k }
    function isassert(s) { return s ~ /[Nn]ot ?(yet )?[Ii]mplemented|UnsupportedOperation|[Aa]ssert|ComparisonFailure|MultipleFailure|ConditionNotSatisfied|WantedButNotInvoked|NeverWanted|ArgumentsAreDifferent|TooManyActual|TooFewActual|TestingLibraryElementError|expect\(|expect\.|[Ss]napshot|^Failed(:|$)/ }
    function pyflush() { if (py && (ptype != "" || eline != "")) hit(isassert(ptype != "" ? ptype : eline), 1); py = 0; ptype = ""; eline = "" }
    function num(s, k,   t) { if (!match(s, k "[0-9]+")) return 0; t = substr(s, RSTART, RLENGTH); sub(/^.*[^0-9]/, "", t); return t + 0 }
    # 合计行里的 errors，减去前面见过的「还没实现」
    function errs(s, f, e,   n) { hit(1, num(s, f)); n = num(s, e); if (ni > n) ni = n; hit(1, ni); hit(0, n - ni); ni = 0 }
    /COMPILATION ERROR|^> Task .*[cC]ompile[A-Za-z]* FAILED|\[(build|setup) failed\]|^error: could not compile/ { comp = 1 }
    # 上一行说了是哪条测试没过，这一行是它的报错
    want != "" && !/^[ \t]*$/ {
        if (want == "vitest" && /^ FAIL  /) { pend++; next }      # 几条测试报同一个错时只写一遍
        if (want == "gradle" && !/^[ \t]/) want = ""
        else { t = $0; sub(/^[ \t]+/, "", t); if (want == "gradle") sub(/[ :].*$/, "", t)
            if (want == "rust") hit(t !~ /^(called `|index out of bounds|attempt to |internal error)/, 1)
            else hit(isassert(t), pend)
            want = ""; pend = 0; next }
    }
    # unittest / Django
    /^NotImplementedError(:|$)/ { ni++ }
    /^FAILED \((.*, )?(failures|errors)=[0-9]+/ { errs($0, "(\\(|, )failures=", "(\\(|, )errors="); next }
    # Surefire / Failsafe：每个模块最后的合计行，带 Time elapsed 的是单个类
    /Tests run: [0-9]+, +Failures: [0-9]+, +Errors: [0-9]+/ && !/Time elapsed/ { errs($0, "Failures: ", "Errors: "); next }
    /^(\[ERROR\])? .* » (UnsupportedOperation|NotImplemented)/ { ni++ }
    # Gradle
    /^[^ >].* > .* FAILED$/ { want = "gradle"; pend = 1; next }
    # Jest：结尾的汇总会把每条再写一遍
    /^Summary of all failing tests/ { jestend = 1 }
    /^  ● / { if (jestend || /^  ● Console$/) next; if (/^  ● Test suite failed to run/) hit(0, 1); else { want = "jest"; pend = 1 } next }
    /^ FAIL  / && / > | \[ / { want = "vitest"; pend = 1; next }
    # node:test
    /^✖ failing tests:/ { nodespec = 1; next }
    nodespec && /^✖ / { want = "node"; pend = 1; next }
    /^ *failureType: .testCodeFailure/ { tap = 1; next }
    tap && /^ *code: / { hit(/ERR_ASSERTION/, 1); tap = 0; next }
    # cargo test
    /^thread .* panicked at / {
        if (match($0, /panicked at [\047"]/)) hit($0 !~ /panicked at .(called `|index out of bounds|attempt to |internal error)/, 1)
        else { want = "rust"; pend = 1 }
        next
    }
    # pytest：一条测试一节，最后一行「文件:行: 异常类型」是真正抛出来的那个
    /^(_ )+_*$/ { next }
    /^_+ .* _+$/ { pyflush(); py = 1; next }
    /^=+ .* =+$/ { pyflush(); next }
    py && /^E  +[^ ]/ { if (eline == "") { eline = $0; sub(/^E +/, "", eline) } next }
    py && /^[^ ].*:[0-9]+: [A-Za-z_][A-Za-z0-9_.]*$/ { ptype = $0; sub(/^.*: /, "", ptype) }
    END { pyflush(); if (comp) print "compile"; else if (tot) printf "%d\t%d\n", un, tot }'
}

judge() {
    local d="$1" i=1 list=""
    [ -f "$d/1.rc" ] || die "--judge：${d} 里没有运行结果"
    while [ -f "$d/$i.rc" ]; do list="$list $i"; i=$((i + 1)); done
    for i in $list; do printf '\001%s\n' "$(cat "$d/$i.rc")"; cat "$d/$i.names" 2>/dev/null; done | LC_ALL=C awk '
        # 名字里带 UUID、内存地址、时间戳的参数化测试，每次名字都不同，其实是同一条
        function key(n) {
            gsub(/0x[0-9a-fA-F]+/, "#", n); gsub("[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-" H4 "-" H4 "-" H4 "-" H4 H4 H4, "#", n)
            gsub(/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9][T ][0-9][0-9]:[0-9:.]+/, "#", n); gsub(/[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]+/, "#", n); return n }
        BEGIN { H4 = "[0-9a-f][0-9a-f][0-9a-f][0-9a-f]" }
        /^\001/ { r++; rc[r] = substr($0, 2) + 0; if (rc[r]) bad++; next }
        { a = sub(/^\002/, ""); if (a) am[$0] = 1; n++; run[n] = r; raw[n] = $0; k = key($0); if (((r, k) in one) && one[r, k] != $0) split_[k] = 1; one[r, k] = $0 }     # 同一次里就有两个：是不同的测试
        END {
            for (j = 1; j <= n; j++) { k = key(raw[j]); if (k in split_) k = raw[j]; i = run[j]
                if (!(k in name)) { name[k] = raw[j]; ord[++nk] = k } if (!((i, k) in has)) { has[i, k] = 1; cnt[k]++; nn[i]++ } }
            # go：子测试没过，父测试也就没过，只是没单独列
            for (j = 1; j <= n; j++) { x = raw[j]; i = run[j]; while (match(x, /\/[^\/ ]*$/)) { x = substr(x, 1, RSTART - 1); if (x ~ / / && (x in cnt) && !((i, x) in has)) { has[i, x] = 1; cnt[x]++ } } }
            for (i = 1; i <= r; i++) if (rc[i] && !nn[i]) blind++
            den = r - blind       # 读不出名字的那几次，不知道这条测试过没过，不算进分母
            v = "stable"
            if (r == 1) v = "single"; else if (bad < r) v = "unstable"; else for (i = 1; i <= nk; i++) if (cnt[ord[i]] < den) v = "varies"
            for (i = 1; i <= nk; i++) if (cnt[ord[i]] >= den && (name[ord[i]] in am)) amb++
            printf "%s\t%d\t%d\t%d\t%d\n", v, r, bad, blind, amb
            for (i = 1; i <= nk; i++) { k = ord[i]; printf "%s\t%d\t%d\t%s\n", (cnt[k] >= den ? "always" : bad < r ? "flaky" : "maybe"), cnt[k], den, name[k] }
        }'
}

repeat() {
    local n="$1" cmd="$2" root="$3" d i rc e bad=0 first="" unknown=0 partial=0 retried=0 why
    case "$n" in ""|*[!0-9]*) die "--repeat 需要正整数" ;; esac
    [ "$n" -ge 1 ] || die "--repeat 需要正整数"
    [ -n "$cmd" ] || die "--repeat 需要 --cmd \"<测试命令>\""
    [ -d "$root" ] || die "没有这个目录：${root}"
    bash -n -c "$cmd" 2>/dev/null || die "命令有语法错误：${cmd}"
    d="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-flaky.XXXXXX")" || die "无法创建日志目录"
    i=1
    while [ "$i" -le "$n" ]; do
        ( cd "$root" && bash -c "$cmd" ) >"$d/$i.log" 2>&1 </dev/null; rc=$?
        clean "$d/$i.log" > "$d/clean"; names_ "$d/clean" > "$d/$i.names"; e="$(evidence "$d/clean")"; why=""
        if [ "$rc" = 126 ] || [ "$rc" = 127 ]; then why="命令没跑成（退出码 ${rc}，找不到或不能执行）"
        elif [ "$rc" != 0 ] && ! grep -qv "_FailedTest)" "$d/$i.names" && nomatch "$d/clean"; then why="没跑到测试（退出码 ${rc}）：命令里的测试名写错了，或测试没加载起来"
        elif [ "$rc" -gt 128 ] && [ ! -s "$d/$i.names" ]; then why="退出码 ${rc}，多半是进程被杀掉了"
        elif [ "$rc" = 0 ]; then
            case "$e" in
                retried) retried=1; rc=1; names_ "$d/clean" retried >> "$d/$i.names" ;;
                cache:*) why="虽然退出 0，但${e#cache:}" ;;
                zero) why="虽然退出 0，但一条测试都没跑到，检查命令里的测试名写对没有、是不是都跳过了" ;;
                *) if [ -s "$d/$i.names" ]; then why="退出 0，输出里却有没过的测试（$(head -1 "$d/$i.names" | tr -d '\002')）：命令里的管道、|| true 或忽略失败的参数吞掉了退出码，去掉再跑"
                   elif [ "$e" = unknown ]; then unknown=1; elif [ "$e" = partial ]; then partial=1; fi ;;
            esac
        fi
        if [ -n "$why" ]; then
            echo "无法判定：第 ${i} 次${why}"; tail -n 5 "$d/$i.log" | LC_ALL=C sed 's/^/    │ /'; echo "日志：$d"; exit 3
        fi
        [ "$rc" = 0 ] || { bad=$((bad + 1)); [ -n "$first" ] || first="$i"; }
        echo "$rc" > "$d/$i.rc"
        i=$((i + 1))
    done
    rm -f "$d/clean"
    echo "命令：${cmd}"
    if [ "$bad" = 0 ]; then
        echo "跑了 ${n} 次，每次都通过"
        [ "$unknown" = 0 ] || echo "⚠️ 没认出每次跑了几条测试：看一眼日志，确认真的跑到了要查的那条"
        [ "$partial" = 0 ] || echo "⚠️ 有一部分测试没跑到，或用的是上次的结果：看一眼日志，确认要查的那条真的跑了"
        echo "日志：$d"; exit 0
    fi
    echo "跑了 ${n} 次，失败 ${bad} 次（第一次失败的日志：$d/$first.log）"
    [ "$retried" = 0 ] || echo "其中有的是测试框架自己重试后才过的，算失败；先关掉它的重试再查"
    judge "$d" | awk -F'\t' 'NR > 1 { x++; if (x <= 30) print "- " $4 "：" $3 " 次里" ($1 == "maybe" ? "出现 " : "失败 ") $2 " 次" }
        END { if (!x) print "- 读不出是哪条测试，看日志"; else if (x > 30) print "- 还有 " (x - 30) " 条" }'
    exit 1
}

history_() {
    local since="$1" root="$2" dir f skipped=0 any=0 tmp
    command -v jq >/dev/null 2>&1 || die "需要 jq"
    case "$since" in ""|[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) die "--since 要写成 YYYY-MM-DD" ;; esac
    [ -d "$root" ] || die "没有这个目录：${root}"
    dir="$root/docs/.pdlc-state"
    if [ -d "$dir" ] && { [ ! -r "$dir" ] || [ ! -x "$dir" ]; }; then echo "⚠️ 读不了 ${dir}（权限？）" >&2; exit 3; fi
    tmp="$(mktemp)" || die "无法创建临时文件"
    for f in "$dir"/*.json; do
        [ -f "$f" ] || continue
        case "${f##*/}" in _*|statusline.json) continue ;; esac
        any=1
        # 时间按写入时的本地日期比较（at 的前 10 位）
        # 整份先算完再输出：中间有一条读不了，前面的也不算进来
        jq -rs --arg s "$since" 'if length != 1 or (.[0] | type) != "object" then error("x") else .[0] end
            | (.feature_id // "?" | tostring) as $id | (.flaky_tests // []) | if type == "array" and all(.[]; type == "object") then . else error("x") end
            | map(select($s == "" or (.at // "")[0:10] >= $s) | [(.test // "" | tostring | gsub("[\t\r\n]"; " ")), $id, (.at // "")[0:10]] | join("\t")) | .[]' "$f" >> "$tmp" 2>/dev/null \
            || { skipped=$((skipped + 1)); echo "⚠️ 读不了 ${f}，没算进来" >&2; }
    done
    if [ ! -s "$tmp" ]; then
        [ "$any" = 1 ] && echo "没有不稳定测试的记录${since:+（${since} 起）}" || echo "没有状态文件"
    else
        echo "| 测试 | 出现次数 | 涉及功能 | 最近一次 |"; echo "|---|---|---|---|"
        LC_ALL=C sort "$tmp" | awk -F'\t' '
            function out() { if (n) printf "%d\t%s\t| %s | %d | %s | %s |\n", n, last, t, n, ids, last }
            { x = ($1 == "" ? "（读不出名字）" : $1); gsub(/\|/, "\\|", x) }
            x != t { out(); t = x; n = 0; ids = ""; last = "" }
            { n++; if (index("、" ids "、", "、" $2 "、") == 0) ids = ids (ids == "" ? "" : "、") $2; if ($3 > last) last = $3 }
            END { out() }' | LC_ALL=C sort -t"$(printf '\t')" -k1,1nr -k2,2r | cut -f3-
    fi
    rm -f "$tmp"
    [ "$skipped" = 0 ] || exit 3
    exit 0
}

MODE=""; N=""; CMD=""; SINCE=""; ARG=""
while [ $# -gt 0 ]; do
    case "$1" in
        --repeat) [ $# -ge 2 ] || die "--repeat 需要次数"; MODE=repeat; N="$2"; shift 2 ;;
        --cmd) [ $# -ge 2 ] || die "--cmd 需要命令"; CMD="$2"; shift 2 ;;
        --since) [ $# -ge 2 ] || die "--since 需要日期"; SINCE="$2"; shift 2 ;;
        --history) MODE=history; shift ;;
        --names|--names-raw|--judge|--reach) MODE="${1#--}"; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) usage; die "未知参数：$1" ;;
        *) [ -z "$ARG" ] || die "多余的参数：$1（命令要整条用引号包住，写在 --cmd 后面）"; ARG="$1"; shift ;;
    esac
done
case "$MODE" in
    repeat)  repeat "$N" "$CMD" "${ARG:-.}" ;;
    history) history_ "$SINCE" "${ARG:-.}" ;;
    names)   [ -r "$ARG" ] || die "读不了日志：${ARG}"; names "$ARG" | LC_ALL=C tr -d '\002' ;;
    names-raw) [ -r "$ARG" ] || die "读不了日志：${ARG}"; names "$ARG" ;;
    judge)   judge "$ARG" ;;
    reach)   [ -r "$ARG" ] || die "读不了日志：${ARG}"; reach "$ARG" ;;
    *) usage; die "要给 --repeat、--history 或 --names" ;;
esac
