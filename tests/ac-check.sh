#!/usr/bin/env bash
# bin/pdlc-ac.sh（PRD 里每条带编号的验收标准有没有测试对应）与它在 pdlc-advance.sh 里的接线。
# 守的是：漏测的一条要被点名、不能推进；读不准就不放行；同时不误拦——旧功能、别的功能的测试、E2E 还没写到的、人确认过测不了的。
# 全部用桩项目跑，不烧模型额度。
# shellcheck disable=SC2015,SC2016  # ok / bad 恒返回 0；反引号是写进文件的字面量
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1
ADV="$SCRIPT_DIR/bin/pdlc-advance.sh"; AC="$SCRIPT_DIR/bin/pdlc-ac.sh"
BASH_BIN="bash"; [ -x /bin/bash ] && BASH_BIN="/bin/bash"
pass=0; fail=0
ok()  { echo "  ✓ $1"; pass=$((pass + 1)); }
bad() { echo "  ✗ $1${2:+（$2）}"; fail=$((fail + 1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "期望「$2」，实际「$3」"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "没找到「$2」：$3" ;; esac; }
command -v jq >/dev/null 2>&1 || { echo "⚠️  jq 未安装，无法运行本测试——这不算通过" >&2; exit 1; }
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
# 函数写错名字、用在定义之前，shell 只在 stderr 说一声就接着跑，那几条测试等于没有：stderr 收起来，结尾有内容就算失败
exec 3>&2 2>"$TMP/stderr"
FID="F20261226-090000"; PRD="docs/01_requirements/prd/$FID-calc-prd.md"; TAG="$FID"
adv() { OUT="$( cd "$P" && "$BASH_BIN" "$ADV" "$FID" "$@" . 2>"$TMP/err" )"; rc=$?; }
ac()  { OUT="$( cd "$P" && "$BASH_BIN" "$AC" "$FID" "$@" . 2>"$TMP/err" )"; rc=$?; }
q()   { jq -r "$1 | tostring" <<< "$OUT"; }
st()  { jq -r "$1 | tostring" "$P/docs/.pdlc-state/$FID.json"; }

# ─── PRD 写法 ───
new() { P="$(mktemp -d "$TMP/p-XXXXXX")"; mkdir -p "$P/docs/01_requirements/prd" "$P/docs/00_standards" "$P/tests"; }
new; BASE="$P"
prd() { printf '%b' "$1" > "$BASE/$PRD"; P="$BASE"; ac --stage requirements; }
ids()  { prd "$2"; eq "$1" "0|$3" "$rc|$(q '.ids | join(",")')"; }     # 认得出
nope() { prd "$2"; eq "$1 → 3" 3 "$rc"; [ -z "${3:-}" ] || has "  原因说清" "$3" "$(q .reason)"; }

echo "Test: 编号的各种写法"
ids "列表 - / * / +" '- AC-1：a\n* AC-2: b\n+ AC-3 c\n' AC-1,AC-2,AC-3
ids "有序列表 1. / 1)" '1. AC-1：a\n2) AC-2：b\n' AC-1,AC-2
ids "任务框" '- [ ] AC-1：a\n- [x] AC-2：b\n' AC-1,AC-2
ids "加粗、行内代码、方括号" '- **AC-1**：a\n- `AC-2`：b\n- [AC-3] c\n- **AC-4：d**\n' AC-1,AC-2,AC-3,AC-4
ids "表格第一格" '| 编号 | 标准 |\n|---|---|\n| AC-1 | a |\n| **AC-2** | b |\n' AC-1,AC-2
ids "标题" '## 验收标准\n#### AC-1 登录\n正文\n#### AC-2：退出\n' AC-1,AC-2
ids "标题下只有正文" '#### AC-1\n输入正确密码后进入首页\n' AC-1
ids "单独成段" 'AC-1：a\n\nAC-2（P0）：b\n' AC-1,AC-2
ids "引用块里" '> - AC-1：a\n' AC-1
ids "内容写在下一级" '- AC-1：\n  - 当满 100\n  - 则减 10\n' AC-1
ids "补零的是同一个" '- AC-01：a\n- AC-010：b\n' AC-1,AC-10
ids "CRLF + BOM" '\xef\xbb\xbf- AC-1：a\r\n- AC-2：b\r\n' AC-1,AC-2
ids "按数字排序" '- AC-10：a\n- AC-9：b\n' AC-9,AC-10
ids "英文 PRD" '## Acceptance criteria\n- AC-1: 10 off per 100\n- AC-2 (P0): no discount below\n' AC-1,AC-2
ids "分隔行后别的表格没有编号" '| 编号 | 标准 |\n|---|---|\n| AC-1 | a |\n\n| 里程碑 | 日期 |\n|---|---|\n| 上线 | 今天 |\n' AC-1
ids "功能表里引用编号，不算定义" '| F-1 | 满减 | P0 | AC-1、AC-2 |\n\n- AC-1：a\n- AC-2：b\n' AC-1,AC-2
ids "「AC-1、AC-2 互斥」是在说它们" '- AC-1：a\n- AC-2：b\n\n## 说明\n- AC-1、AC-2 互斥\n- AC-1 和 AC-2 二选一\n' AC-1,AC-2
ids "句子里提到" 'AC-1 要在周五前完成\n\n- AC-1：a\n' AC-1
ids "变更记录里提到删掉的" '- AC-1：a\n\n## 变更记录\n| 时间 | 影响 |\n|---|---|\n| 今天 | 删 AC-2 |\n- AC-3：旧的\n' AC-1
ids "变更记录后面的同级标题恢复" '## 变更记录\n- AC-9\n## 验收标准\n- AC-1：a\n' AC-1
ids "划掉的、注释掉的是删掉了" '- AC-1：a\n- ~~AC-2：b~~\n<!-- - AC-3：c -->\n<!--\n- AC-4：d\n-->\n' AC-1
ids "提到别的功能的编号" "- AC-1：同 F20250101-010101 AC-7\n" AC-1
ids "编号前后有别的字母不算" '- AC-1：见 MAC-7 与 RFC-AC-1x\n' AC-1
ids "没有编号" '- 满 100 减 10\n' ''
ids "标题带章节号、场景、方括号" '### 3.1 AC-1 登录\nx\n### 场景 AC-2：退出\nx\n### 【AC-3】注销\nx\n' AC-1,AC-2,AC-3
ids "列表项前面有符号、括号、说明" '- ✅ AC-1：a\n- (AC-2) b\n- 验收标准 AC-3：c\n' AC-1,AC-2,AC-3
ids "列表符后面是全角空格、不换行空格" '- AC-1：a\n-\xe3\x80\x80AC-2：b\n-\xc2\xa0AC-3：c\n' AC-1,AC-2,AC-3
ids "版本历史、更新日志里写删了哪条" '- AC-1：a\n## 文档变更记录\n| v2 | 删除 AC-2 |\n## 版本历史\n| v3 | 删除 AC-4 |\n## 9. 变更记录 / Change Log\n| v4 | AC-5 |\n## 变更记录（倒序）\n- AC-6：并入 AC-1\n' AC-1
ids "表格、代码块里的 AC-3 音频编码" '- AC-1：a\n\n| 类型 | 格式 |\n|---|---|\n| 音频 | AC-3、AAC |\n\n```\ncodec AC-3 音轨\n```\n' AC-1
ids "测试追溯表" '- AC-1：a\n\n| 编号 | 测试用例 |\n|---|---|\n| AC-1 | T1 |\n' AC-1
ids "表格末尾的合计行" '| 编号 | 标准 | 备注 |\n|---|---|---|\n| AC-1 | a | x |\n| 合计 | 1 条 | y |\n' AC-1
ids "没编号的旧 PRD 只在文字里提过" '沿用 AC-3 的说法\n' ''
ids "别的列表和它不在一节" '## 验收标准\n- AC-1：a\n## 风险\n- 时间紧\n' AC-1
ids "斜体" '- *AC-1*：a\n- _AC-2_：b\n' AC-1,AC-2
ids "标题里只是带着「变更记录」几个字" '# 订单变更历史 PRD\n- AC-1：a\n## 订单变更记录页面\n- AC-2：b\n#### AC-3 展示变更记录\n正文\n# Audit change log export\n- AC-4：d\n' AC-1,AC-2,AC-3,AC-4
ids "变更记录标题带章节号" '- AC-1：a\n## 9. 变更记录\n- AC-7：旧\n' AC-1
ids "按功能分组的列表" '- 登录\n  - AC-1：a\n- 退出\n  - AC-2：b\n' AC-1,AC-2
ids "后面另起一段说明" '- AC-1：a\n- AC-2：b\n\n不包含：\n- 退款\n- 换货\n' AC-1,AC-2
ids "表格里的分组行" '| 编号 | 标准 |\n|---|---|\n| **登录** | |\n| AC-1 | a |\n' AC-1
ids "正文里顺口提到别的 AC" '- AC-1：播放器支持 AC-3 音轨\n' AC-1
ids "编号后面跟横线和数字" '- AC-1 - 3 次失败后锁定\n- AC-2，5 分钟后解锁\n' AC-1,AC-2
ids "行内代码里的注释符号" '- AC-1：过滤 `<!--`\n- AC-2：b\n' AC-1,AC-2
ids "不相干的 AC" '- AC-DC 供电\n- AC 适配器\n' ''

echo "Test: 写得不对就不放行"
nope "同一编号写两次" '- AC-1：a\n- AC-1：b\n' 'AC-1 写了两次'
nope "补零后重复" '- AC-1：a\n- AC-01：b\n' '写了两次'
nope "AC-1.2" '- AC-1：a\n- AC-1.2：b\n' '认不出'
nope "AC-1a / AC-F1" '- AC-1a：b\n- AC-F1：c\n' '认不出'
nope "AC1、AC_1、全角横线" '- AC1：a\n- AC_2：b\n- AC－3：c\n' '认不出'
nope "AC-0" '- AC-0：a\n' '认不出'
nope "同一组里有一条没编号" '- AC-1：a\n- 退款时恢复额度\n- AC-2：b\n' '退款时恢复额度'
nope "同一张表里有一行没编号" '| 编号 | 标准 |\n|---|---|\n| AC-1 | a |\n| | 漏了编号 |\n' '漏了编号'
nope "没写内容" '- AC-1：\n- AC-2：b\n' 'AC-1 没写内容'
nope "表格里没写内容" '| 编号 | 标准 |\n|---|---|\n| AC-1 |  |\n' 'AC-1 没写内容'
nope "提到了却没有那一行" '| F-1 | 满减 | AC-1、AC-2 |\n\n- AC-1：a\n' '提到 AC-2'
nope "写在代码块里" '- AC-1：a\n```\n- AC-2：b\n```\n' '代码块'
nope "代码块没收尾" '- AC-1：a\n```\nx\n' '没有收尾'
nope "注释没收尾" '- AC-1：a\n<!-- x\n- AC-2：b\n' '没有收尾'
nope "只有表格里写了编号，没有自己的一行" '| F-1 | 登录 | AC-1：能登录；AC-2：能退出 |\n' '没有以它开头'
nope "段落里写、没冒号" 'AC-1 用户能登录\n' '没有以它开头'
nope "编号在第二列" '| 登录 | AC-1 | x |\n' '没有以它开头'
nope "两条合成一条" '- AC-1、AC-2：都要满足\n' '没有以它开头'
nope "HTML 表格" '<table>\n<tr><td>AC-1</td></tr>\n</table>\n' '没有以它开头'
nope "Gherkin 代码块" '```gherkin\nScenario: AC-1 登录\n```\n' '代码块'
nope "单元格里换行写了第二条" '| 编号 | 标准 |\n|---|---|\n| AC-1 | a<br>AC-2：b |\n' '提到 AC-2'
nope "列表里提到编号、却一条都没定义" '- 登录要满足 AC-1 的要求\n' '没有以它开头'
nope "小写、带前缀、括号" '- ac-1：a\n- US1-AC1：b\n- AC(1)：c\n' '认不出'
nope "同一组里小写的一条" '- AC-1：a\n\nac-2：b\n' '认不出'
nope "分组列表里有一组漏了编号" '- 登录\n  - AC-1：a\n- 注销后不能再下单\n' '注销后'
printf '\377\376-\0 \0A\0C\0' > "$BASE/$PRD"; P="$BASE"; ac --stage requirements; eq "UTF-16 → 3" 3 "$rc"; has "  说怎么办" "另存为 UTF-8" "$(q .reason)"
prd '- AC-1：a\n- AC-3：c\n'; has "编号中间有缺的 → 提示" "AC-2" "$(q '.notes | join("")')"
has "原因带位置" "$PRD:1" "$( prd '- AC-1a：b\n'; q .reason )"

echo "Test: 人工验证与 E2E"
m() { prd "$2"; eq "$1" "$3" "$rc|$(q '.manual | to_entries | map("\(.key)=\(.value)") | join(",")')"; }
m "括号里写理由" '- AC-1：美观（人工验证：主观判断）\n' '0|AC-1=主观判断'
m "半角、英文" '- AC-1: nice (Manual check: subjective)\n- AC-2: x (manual: y)\n' '0|AC-1=subjective,AC-2=y'
m "表格一列" '| AC-1 | 美观 | 人工验证：主观 |\n' '0|AC-1=主观'
m "写在下一级" '- AC-1：美观\n  - 人工验证：主观\n- AC-2：b\n' '0|AC-1=主观'
m "标题下的正文里" '#### AC-1 美观\n**人工验证**：主观\n#### AC-2 b\nc\n' '0|AC-1=主观'
m "写着「人工验证：否」的不算" '- AC-1：a（人工验证：否）\n' '0|'
m "内容里恰好有这几个字" '- AC-1：人工验证通过的商家可以开店\n- AC-2：b（人工验证通过后）\n' '0|'
m "业务里的「转人工验证：」不是豁免" '- AC-1：提交后转人工验证：审核员 24 小时内给结论\n  - 状态显示『人工验证：处理中』\n' '0|'
m "理由里还有括号" '- AC-1：扫码（人工验证：需要真机（iPhone）扫码）（P1）\n' '0|AC-1=需要真机（iPhone）扫码'
m "和优先级写在一起" '- AC-1（P0，人工验证：主观）：美观\n' '0|AC-1=主观'
nope "没写理由" '- AC-1：美观（人工验证）\n' '没写理由'
nope "理由是空的" '- AC-1：美观（人工验证： ）\n' '没写理由'

# ─── 测试标注 ───
echo "Test: 测试里怎么标"
new; TB="$P"; printf '%b' '- AC-1：满 100 减 10\n- AC-2：不满不减\n' > "$TB/$PRD"
mkdir -p "$TB/docs/.pdlc-state"
echo '{"current_stage":"tdd","next_step":"pdlc-implement","history":[{"stage":"requirements","criteria":{"items":{"AC-1":"满 100 减 10","AC-2":"不满不减"},"manual":{}}}]}' > "$TB/docs/.pdlc-state/$FID.json"
# t <说明> <文件> <内容，@ 代表功能ID> <期望：漏掉的编号> [期望：未知的]
t() {
    P="$TB"; rm -rf "${TB:?}/tests" "${TB:?}/src"; mkdir -p "$TB/$(dirname "$2")"
    printf '%b' "$3" | sed "s/@@/$TAG/g" > "$TB/$2"; ac --stage review
    local want=0; [ -z "$4${5:-}" ] || want=3
    eq "$1" "$want|$4|${5:-}" "$rc|$(q '.missing | join(",")')|$(q '[.unknown[].id] | join(",")')"
}
# s：这样标不算（两条都报没有测试）；has2：这样标算数
s() { t "$1" "$2" "$3" AC-1,AC-2; [ -z "${4:-}" ] || has "  $4" "$4" "$(q .reason)"; }
has2() { t "$1" "$2" "$3" ''; }
t "Python 注释" tests/test_a.py '# @@ AC-1\ndef test_a():\n    assert 1\n\n# @@ AC-2\ndef test_b():\n    assert 1\n' ''
t "几条一起写" tests/test_a.py '# @@ AC-1, AC-2\ndef test_a():\n    assert 1\n' ''
t "顿号、补零" tests/test_a.py '# @@ AC-01、AC-02\ndef test_a():\n    assert 1\n' ''
t "Java" src/test/java/ATest.java 'class ATest {\n    // @@ AC-1 AC-2\n    @Test\n    void a() {\n    }\n}\n' ''
t "Java 文档注释" src/test/java/ATest.java 'class ATest {\n    /**\n     * @@ AC-1 AC-2\n     */\n    @Test\n    void a() {}\n}\n' ''
t "Go" calc_test.go 'package calc\n\n// @@ AC-1 AC-2\nfunc TestA(t *testing.T) {\n\tt.Fatal(1)\n}\n' ''; rm "$TB/calc_test.go"
t "Rust 写在源文件里" src/lib.rs 'fn f() {}\n#[cfg(test)]\nmod tests {\n    // @@ AC-1 AC-2\n    #[test]\n    fn a() { assert!(false); }\n}\n' ''
t "JS 写进测试名" src/a.test.ts "it('@@ AC-1 AC-2 满减', () => {})\n" ''
t "Python 文档字符串" tests/test_a.py 'def test_a():\n    """@@ AC-1 AC-2"""\n    assert 1\n' ''
t "行尾注释" tests/test_a.py 'def test_a():  # @@ AC-1 AC-2\n    assert 1\n' ''
t "Shell" tests/a.sh '#!/bin/sh\n# @@ AC-1 AC-2\n[ 1 = 1 ]\n' ''
t "Gherkin" features/a.feature '# @@ AC-1 AC-2\nScenario: a\n' ''; rm -r "${TB:?}/features"
t "CRLF" tests/test_a.py '# @@ AC-1 AC-2\r\ndef test_a():\r\n    assert 1\r\n' ''
t "只标了一条" tests/test_a.py '# @@ AC-1\ndef test_a():\n    assert 1\n' AC-2
has "  点名编号和内容" "AC-2（不满不减）" "$(q .reason)"; has "  告诉怎么补" "$FID AC-2" "$(q .reason)"
t "没写功能ID" tests/test_a.py '# AC-1 AC-2\ndef test_a():\n    assert 1\n' AC-1,AC-2
t "别的功能的标注不算" tests/test_a.py '# F20250101-010101 AC-1 AC-2\ndef test_a():\n    assert 1\n' AC-1,AC-2
t "一行里两个功能各算各的" tests/test_a.py '# @@ AC-1 F20250101-010101 AC-2 AC-7\ndef test_a():\n    assert 1\n' AC-2
t "更长的ID 不是它" tests/test_a.py "# ${FID}1 AC-1 AC-2\ndef test_a():\n    assert 1\n" AC-1,AC-2
t "标了 PRD 里没有的" tests/test_a.py '# @@ AC-1 AC-2 AC-9\ndef test_a():\n    assert 1\n' '' AC-9
t "写法认不出" tests/test_a.py '# @@ AC-1 AC-2 AC-1.2\ndef test_a():\n    assert 1\n' '' AC-1.2
t "写在文件开头、下面是 import" tests/test_a.py '# @@ AC-1 AC-2\nimport os\ndef test_a():\n    assert 1\n' AC-1,AC-2
has "  说明没贴着测试" "没贴着测试" "$(q .reason)"
t "标注下面什么都没有" tests/test_a.py 'def test_a():\n    assert 1\n# @@ AC-1 AC-2\n' AC-1,AC-2
t "下面的测试被注释掉了" tests/a.test.js "describe('x', () => {\n  // @@ AC-1 AC-2\n  // it('a', () => {})\n})\n" AC-1,AC-2
t "标在业务代码里不算" src/calc.py '# @@ AC-1 AC-2\ndef f():\n    pass\n' AC-1,AC-2
has "  原因说清" "没贴着测试" "$(q .reason)"
t "写在测试目录的说明文档里不算" tests/README.md '- @@ AC-1 AC-2\n' AC-1,AC-2
t "依赖目录、隐藏目录里的不算" node_modules/x/tests/test_a.py '# @@ AC-1 AC-2\ndef test_a():\n    assert 1\n' AC-1,AC-2; rm -r "${TB:?}/node_modules"
t "构建产物里的旧副本不算" build/tests/test_a.py '# @@ AC-1 AC-2\ndef test_a():\n    assert 1\n' AC-1,AC-2; rm -r "${TB:?}/build"
printf 'unit: "sh verify/run.sh"\n' > "$TB/docs/00_standards/test-commands.yml"
t "检查命令里点名的脚本算测试" verify/run.sh '# @@ AC-1 AC-2\n[ 1 = 1 ]\n' ''; rm -r "${TB:?}/verify"
mkdir -p "$TB/real"; t "占位" tests/x.py '' AC-1,AC-2; rm -r "${TB:?}/tests"; printf '# %s AC-1 AC-2\ndef test_a():\n    assert 1\n' "$FID" > "$TB/real/test_a.py"; mv "$TB/real" "$TMP/linked"; ln -s "$TMP/linked" "$TB/tests"
ac --stage review; eq "tests 是软链也扫得到" 0 "$rc"; rm "$TB/tests"
mkdir "$TB/tests"; printf '# %s AC-1 AC-2\ndef test_a():\n    assert 1\n' "$FID" > "$TB/tests/test 中文.py"; ac --stage review; eq "文件名有空格和中文" 0 "$rc"

echo "Test: 标注下面必须是测试"
has2 "Kotlin 单行" src/test/ATest.kt 'class A {\n  // @@ AC-1 AC-2\n  @Test fun a() = check(true)\n  @Disabled @Test fun b() = 1\n}\n'
has2 "上一个是单行跳过的，不连累" src/test/ATest.java 'class A {\n  @Test @Disabled void z() {}\n  // @@ AC-1 AC-2\n  @Test void a() { ok(); }\n}\n'
has2 "Java 空测试体换行" src/test/ATest.java 'class A {\n  // @@ AC-1 AC-2\n  @Test void a() {\n  }\n}\n'
has2 "注解里写 DisplayName" src/test/ATest.java 'class A {\n  @Test\n  @DisplayName("@@ AC-1 AC-2")\n  void a() {}\n}\n'
has2 "多行注解" src/test/ATest.java 'class A {\n  // @@ AC-1 AC-2\n  @ParameterizedTest\n  @CsvSource({\n    "1, 2",\n    "3, 4"\n  })\n  void a(int x, int y) {}\n}\n'
has2 "标在测试类上" src/test/ATest.java '// @@ AC-1 AC-2\nclass A {\n  @Test\n  void a() {}\n}\n'
has2 "写在测试体里、下一行是局部 import" tests/test_a.py 'def test_a():\n    # @@ AC-1 AC-2\n    from app import login\n    assert login()\n'
has2 "写在测试体最后" src/a.test.ts "it('a', () => {\n  ok()\n  // @@ AC-1 AC-2\n})\n"
has2 "Go 表驱动的一行用例" a_test.go 'package a\n\nfunc TestA(t *testing.T) {\n\tcases := []struct{ a int }{\n\t\t// @@ AC-1 AC-2\n\t\t{100},\n\t}\n}\n'; rm "$TB/a_test.go"
has2 "pytest 参数化的一行" tests/test_a.py '@pytest.mark.parametrize("a", [\n    # @@ AC-1 AC-2\n    (100, 10),\n])\ndef test_a(a):\n    assert a\n'
has2 "it.each 里的一行" src/a.test.ts "it.each([\n  // @@ AC-1 AC-2\n  [100, 10],\n])('x %%d', (a) => {})\n"
has2 "C#" Shop.Test/ATest.cs 'public class A\n{\n    // @@ AC-1 AC-2\n    [Fact]\n    public void B()\n    {\n        items.Skip(1).Should();\n    }\n}\n'; rm -r "${TB:?}/Shop.Test"
has2 "PHP / Pest" tests/ATest.php "<?php\n// @@ AC-1\nit('a', function () {});\nclass A {\n  // @@ AC-2\n  public function testB() {}\n}\n"
has2 "Ruby" spec/a_spec.rb "describe 'x' do\n  # @@ AC-1 AC-2\n  it 'a' do\n  end\nend\n"; rm -r "${TB:?}/spec"
has2 "Rust tokio" src/lib.rs '#[cfg(test)]\nmod tests {\n    // @@ AC-1 AC-2\n    #[tokio::test]\n    async fn a() {}\n}\n'
has2 "Kotest / Spock" src/test/ASpec.kt 'class A : StringSpec({\n  // @@ AC-1 AC-2\n  "length" {\n  }\n})\n'
has2 "测试名里有 enabled=false" src/a.test.ts "describe('cfg enabled=false', () => {\n  it('@@ AC-1 AC-2 enabled=false', () => { flag.enabled = false })\n})\n"
has2 "没用框架、自己写断言的脚本" tests/test_a.js "const assert = require('assert')\n// @@ AC-1 AC-2\nassert.equal(1, 1)\n"
has2 "AC-1,2 / 范围 / 下划线" src/a.test.ts "// @@ AC-1,2\nit('a', () => {})\n"
has2 "范围" src/a.test.ts "// @@ AC-1~AC-2\nit('a', () => {})\n"
has2 "t.Run(ID_AC)" a_test.go 'package a\nfunc TestA(t *testing.T) {\n\tt.Run("@@_AC-1 AC-2", func(t *testing.T) {})\n}\n'; rm "$TB/a_test.go"
has2 "说明里提到别的 AC" src/a.test.ts "// @@ AC-1 AC-2 支持 AC-3 音轨\nit('a', () => {})\n"
mkdir -p "$TB/tests"; printf '// %s AC-1 AC-2 \262\342\312\324\n@Test void a() {}\n' "$FID" > "$TMP/gbk"; rm -rf "${TB:?}/src"; mkdir -p "$TB/src/test"; cp "$TMP/gbk" "$TB/src/test/ATest.java"; P="$TB"; ac --stage review; eq "GBK 编码的测试文件" 0 "$rc"
has2 "文件里有多行字符串赋值" tests/test_a.py 'SQL = """\nselect 1\n"""\n\n# @@ AC-1\ndef test_a():\n    body = dedent("""\ntop\n    """)\n    # @@ AC-2\n    assert 1\n'
has2 "Java 文本块、Go 反引号里有顶格内容" src/test/ATest.java 'class A {\n  @Test\n  void a() {\n    String s = """\nselect 1\n""";\n    // @@ AC-1 AC-2\n    ok();\n  }\n}\n'
has2 "JS 模板串里有顶格内容" src/a.test.ts 'it("a", () => {\n  const s = `\nselect 1\n`\n  // @@ AC-1 AC-2\n  ok(s)\n})\n'
has2 "同组里有跳过的兄弟测试" src/a.test.ts "describe('g', () => {\n  test.skip('慢', () => {})\n  // @@ AC-1 AC-2\n  test('a', () => {})\n})\n"
has2 "RSpec 同组里先写 pending" spec/a_spec.rb "describe 'x' do\n  pending 'y' do\n  end\n  # @@ AC-1 AC-2\n  it 'a' do\n  end\nend\n"; rm -r "${TB:?}/spec"
has2 "循环里生成的测试" src/a.test.ts "// @@ AC-1 AC-2\n[1, 2].forEach((n) => {\n  it('a' + n, () => {})\n})\n"
has2 "Kotest Given / When / Then、FreeSpec" src/test/ASpec.kt 'class A : BehaviorSpec({\n  // @@ AC-1\n  Given("a") {\n    When("b") { }\n  }\n  // @@ AC-2\n  "x" - {\n  }\n})\n'
has2 "自定义注解 @IntegrationTest" src/test/AIT.java 'class A {\n  // @@ AC-1 AC-2\n  @IntegrationTest\n  void a() {}\n}\n'
has2 "Playwright 自定义 fixture" e2e/a.spec.ts "// @@ AC-1 AC-2\nloggedInTest('a', async () => {})\n"; rm -r "${TB:?}/e2e"
has2 "RSpec 共享用例" spec/a_spec.rb "describe 'x' do\n  # @@ AC-1 AC-2\n  it_behaves_like 'y'\nend\n"; rm -r "${TB:?}/spec"
has2 "tests 目录下自己写断言的脚本" tests/verify.js "const assert = require('assert')\n// @@ AC-1 AC-2\nassert.equal(1, 1)\n"
s "带 Test 字样的类注解、里面没有测试" src/test/ATest.java '// @@ AC-1 AC-2\n@SpringBootTest\nclass A {\n  void a() {}\n}\n'
s "tests 目录下的断言辅助函数" tests/util.py '# @@ AC-1 AC-2\ndef check(x):\n    assert x\n'
has2 "C# SkippableFact、region" tests/ATest.cs 'public class A\n{\n    #region @@ AC-1 AC-2\n    [SkippableFact]\n    public void B() {}\n    #endregion\n}\n'
has2 "PHPUnit 文档注释里的 @test" tests/ATest.php '<?php\nclass A {\n  /**\n   * @@ AC-1 AC-2\n   * @test\n   */\n  public function b() {}\n}\n'
has2 "Shell 脚本开头、下面是 set -e" tests/a.sh '#!/bin/sh\n# @@ AC-1 AC-2\nset -e\n[ 1 = 1 ]\n'
has2 "注释里只是说到 it()" src/a.test.ts "// @@ AC-1 AC-2\n// it() 名字要和 PRD 一致\nit('a', () => {})\n"
s "写在多行字符串的内容里" tests/test_a.py 'SQL = """\n# @@ AC-1 AC-2\ndef test_x():\n"""\ndef test_a():\n    assert 1\n'
s "C# #if false" tests/ATest.cs 'public class A\n{\n#if false\n    // @@ AC-1 AC-2\n    [Fact]\n    public void B() {}\n#endif\n    [Fact]\n    public void C() {}\n}\n'
s "名字像测试、其实只有辅助函数" tests/test_util.py '# @@ AC-1 AC-2\ndef helper():\n    return 1\n'
s "整段被注释掉、后面有别的测试" tests/test_a.py '# @@ AC-1 AC-2\n# def test_a():\n#     assert 1\ndef test_b():\n    assert 1\n' "没贴着测试"
s "标注就在被注释掉的那行" src/a.test.ts "// it('@@ AC-1 AC-2', () => {})\nit('b', () => {})\n"
s "块注释里的测试" src/test/ATest.java 'class A {\n  /*\n  // @@ AC-1 AC-2\n  @Test void a() {}\n  */\n  @Test void b() {}\n}\n'
s "贴着普通函数" tests/test_a.py '# @@ AC-1 AC-2\ndef helper():\n    pass\ndef test_b():\n    pass\n'
s "贴着变量" src/a.test.ts "// @@ AC-1 AC-2\nconst user = {}\nit('b', () => {})\n"
s "贴着没有 @Test 的方法" src/test/ATest.java 'class A {\n  // @@ AC-1 AC-2\n  @BeforeEach\n  void a() {}\n  @Test void b() {}\n}\n'
s "空的 describe" src/a.test.ts "describe('@@ AC-1 AC-2', () => {\n})\n"
s "Rust 业务函数上的注释" src/lib.rs '// @@ AC-1 AC-2\nfn f() {}\n#[cfg(test)]\nmod tests {\n    #[test]\n    fn a() {}\n}\n'
s "tests 目录下的文本、数据" tests/notes.txt '@@ AC-1 AC-2 待测\n'
s "名字里碰巧有 test 的业务代码" src/contest/a.ts '// @@ AC-1 AC-2\nexport const a = 1\n'
s "业务代码里的 SQL" src/AUDIT.sql '-- @@ AC-1 AC-2\nselect 1;\n' "看着不是测试文件"

echo "Test: 跳过的测试不算"
s "@Disabled 写在标注下面" src/test/ATest.java 'class A {\n  @DisplayName("@@ AC-1 AC-2")\n  @Disabled\n  @Test\n  void a() {}\n}\n' "只有跳过的测试"
s "全限定注解、大括号换行" src/test/ATest.java '@org.junit.jupiter.api.Disabled\nclass A\n{\n  // @@ AC-1 AC-2\n  @Test\n  void a() {}\n}\n'
s "TestNG 多行 enabled = false" src/test/ATest.java 'class A {\n  // @@ AC-1 AC-2\n  @Test(\n    groups = "x",\n    enabled = false)\n  public void a() {}\n}\n'
s "C# 类上 [Ignore]" tests/ATest.cs '[Ignore("x")]\npublic class A\n{\n    // @@ AC-1 AC-2\n    [Test]\n    public void B()\n    {\n    }\n}\n'
s "C# [Test, Ignore] / Skip =" tests/ATest.cs 'public class A\n{\n    // @@ AC-1\n    [Test, Ignore("x")]\n    public void B() {}\n    // @@ AC-2\n    [Fact(Skip = "x")]\n    public void C() {}\n}\n'
s "Python 模块级" tests/test_a.py 'pytestmark = pytest.mark.skip(reason="x")\n# @@ AC-1 AC-2\ndef test_a():\n    assert 1\n'
s "Python 多行文档字符串、多行签名" tests/test_a.py '# @@ AC-1\ndef test_a():\n    """a\n\n    b\n    """\n    pytest.skip("x")\n# @@ AC-2\ndef test_b(\n    x,\n):\n    pytest.skip("x")\n'
s "Go t.Parallel 之后、外层先跳过" a_test.go 'package a\n\n// @@ AC-1\nfunc TestA(t *testing.T) {\n\tt.Parallel()\n\tt.Skip("x")\n}\nfunc TestB(t *testing.T) {\n\tt.Skip("x")\n\t// @@ AC-2\n\tt.Run("a", func(t *testing.T) {})\n}\n'; rm "$TB/a_test.go"
s "JS skip: true / skipIf(true)" src/a.test.ts "// @@ AC-1\ntest('a', { skip: true }, () => {})\n// @@ AC-2\nit.skipIf(true)('b', () => {})\n"
s "Playwright 在 describe 里 test.skip(true)" e2e/a.spec.ts "test.describe('x', () => {\n  test.skip(true, 'todo')\n  // @@ AC-1 AC-2\n  test('a', async () => {})\n})\n"; rm -r "${TB:?}/e2e"
s "PHP / Ruby" tests/ATest.php '<?php\nclass A {\n  // @@ AC-1 AC-2\n  public function testB() {\n    $this->markTestSkipped("x");\n  }\n}\n'
s "pytest.mark.skip" tests/test_a.py '# @@ AC-1 AC-2\n@pytest.mark.skip(reason="x")\ndef test_a():\n    pass\n'
s "注解在标注上面" src/test/ATest.java '    @Disabled\n    // @@ AC-1 AC-2\n    @Test\n    void a() {}\n'
s "JUnit4 @Ignore" src/test/ATest.java '    // @@ AC-1 AC-2\n    @Ignore("todo") @Test\n    public void a() {}\n'
s "整个类跳过" src/test/ATest.java '@Disabled("todo")\nclass ATest {\n\n    // @@ AC-1 AC-2\n    @Test\n    void a() {}\n}\n'
s "it.skip / test.todo" src/a.test.ts "// @@ AC-1\nit.skip('a', () => {})\n// @@ AC-2\ntest.todo('b')\n"
s "describe.skip 里面" src/a.test.ts "describe.skip('x', () => {\n  // @@ AC-1 AC-2\n  it('a', () => {})\n})\n"
s "xit" src/a.test.ts "// @@ AC-1 AC-2\nxit('a', () => {})\n"
s "Go 第一句 t.Skip" a/a_test.go '// @@ AC-1 AC-2\nfunc TestA(t *testing.T) {\n\tt.Skip("todo")\n}\n'; rm -r "${TB:?}/a"
s "Rust #[ignore]" tests/a.rs '// @@ AC-1 AC-2\n#[test]\n#[ignore]\nfn a() {}\n'
s "pytest.skip()" tests/test_a.py '# @@ AC-1 AC-2\ndef test_a():\n    pytest.skip("todo")\n'
s "文档字符串后面 skip" tests/test_a.py 'def test_a():\n    """@@ AC-1 AC-2"""\n    pytest.skip("todo")\n'
has "  原因说只有跳过的" "只有跳过的测试" "$(q .reason)"
t "带条件的跳过算测试" tests/test_a.py '# @@ AC-1 AC-2\n@pytest.mark.skipif(sys.platform == "win32", reason="x")\ndef test_a():\n    assert 1\n' ''
t "Go testing.Short 里跳过算测试" a/a_test.go '// @@ AC-1 AC-2\nfunc TestA(t *testing.T) {\n\tif testing.Short() {\n\t\tt.Skip()\n\t}\n}\n' ''; rm -r "${TB:?}/a"
t "下一个测试跳过不连累这个" src/a.test.ts "// @@ AC-1 AC-2\nit('a', () => {})\nit.skip('b', () => {})\n" ''
t "一条有真测试、另一处跳过" src/a.test.ts "// @@ AC-1 AC-2\nit('a', () => {})\n// @@ AC-1\nit.skip('b', () => {})\n" ''

# ─── 接进推进脚本 ───
echo "Test: 推进时核对"
base() {
    new; printf 'unit: "sh unit.sh"\n' > "$P/docs/00_standards/test-commands.yml"; echo 'exit "$(cat .unit_rc)"' > "$P/unit.sh"; echo 1 > "$P/.unit_rc"
    printf '%b' "$1" > "$P/$PRD"; adv --stage requirements --next pdlc-tdd --name calc --produced "$PRD"
}
tests() { printf "# $FID %s\ndef test_a():\n    assert 1\n" "$1" > "$P/tests/test_a.py"; }
base '- AC-1：a\n- AC-2：b\n'; eq "requirements 推进" 0 "$rc"
eq "  记下编号" '["AC-1","AC-2"]' "$(st '.history[0].criteria.items | keys | tojson')"
tests AC-1; adv --stage tdd --next pdlc-implement --produced tests/test_a.py; eq "漏一条 → tdd 不推进" 3 "$rc"
has "  原因写进状态机" "AC-2（b）" "$(st .last_phase_result.blocked_reason)"; eq "  停在原阶段" requirements "$(st .current_stage)"
tests "AC-1 AC-2"; adv --stage tdd --next pdlc-implement --produced tests/test_a.py; eq "补齐 → 推进" 0 "$rc"
eq "  编号没变就不重复记" null "$(st '.history[-1].criteria')"
echo 0 > "$P/.unit_rc"; adv --stage impl --next pdlc-review; eq "impl → 0" 0 "$rc"; adv --stage review --next pdlc-ship; eq "review → 0" 0 "$rc"
R="$P"; cp -R "$R" "$TMP/rev"
rm "$P/tests/test_a.py"; before="$(cat "$P/docs/.pdlc-state/$FID.json")"; adv --stage ship --next pdlc-deploy --done; eq "评审后测试没了 → ship 拦" 3 "$rc"
eq "  状态文件没动，仍是待发布" "$before" "$(cat "$P/docs/.pdlc-state/$FID.json")"
P="$TMP/rev"; adv --stage ship --next pdlc-deploy --done; eq "都在 → 发版" 0 "$rc"

base '- 满减\n'; eq "PRD 没编号 → 照常推进" 0 "$rc"; has "  有提示" "没有带编号的验收标准" "$(cat "$TMP/err")"
adv --stage tdd --next pdlc-implement; eq "  后面也不核对" 0 "$rc"
base '- AC-1：a\n- 漏编号\n'; eq "PRD 编号不全 → requirements 不推进" 3 "$rc"
echo "Test: 旧功能不突然被拦"
base '- 旧\n'; printf '%b' '- AC-1：a\n- AC-1.2：b\n' > "$P/$PRD"; adv --stage tdd --next pdlc-implement; eq "没记过编号的功能，PRD 里有编号也不核对" 0 "$rc"
eq "  也不从半路开始记" null "$(st '.history[-1].criteria')"
new; printf '%b' '- AC-1：a\n' > "$P/$PRD"; adv --stage design --next pdlc-tdd --name calc; eq "拿现成 PRD 新建状态 → 从第一次推进开始记" '0|["AC-1"]' "$rc|$(st '.history[0].criteria.items | keys | tojson')"
adv --stage tdd --next pdlc-implement; eq "  之后照常核对" 3 "$rc"
echo "Test: E2E 先欠着"
base '- AC-1：a\n- AC-2：整条流程走通（E2E）\n'; tests AC-1; adv --stage tdd --next pdlc-implement; eq "tdd 不拦" 0 "$rc"; has "  提示还欠着" "AC-2" "$(cat "$TMP/err")"
echo 0 > "$P/.unit_rc"; adv --stage impl --next pdlc-review; eq "impl 不拦" 0 "$rc"; adv --stage review --next pdlc-ship; eq "review 还没有 → 拦" 3 "$rc"
mkdir -p "$P/e2e"; printf "// %s AC-2\ntest('x', () => {})\n" "$FID" > "$P/e2e/a.spec.ts"; adv --stage review --next pdlc-ship; eq "  补上 → 推进" 0 "$rc"
echo "Test: 人工验证要人点头"
base '- AC-1：美观（人工验证：主观）\n'; eq "交互模式 → 记下理由" '0|主观' "$rc|$(st '.history[0].criteria.manual["AC-1"]')"
adv --stage tdd --next pdlc-implement --autonomous; eq "  人标过的，自主模式照常走" 0 "$rc"
new; printf '%b' '- AC-1：美观（人工验证：主观）\n' > "$P/$PRD"; adv --stage requirements --next pdlc-tdd --name calc --autonomous; eq "自主模式写 PRD 时自己标 → 不推进" 3 "$rc"; has "  原因" "人工验证" "$(st .last_phase_result.blocked_reason)"
base '- AC-1：a\n'; printf '%b' '- AC-1：a（人工验证：不好测）\n' > "$P/$PRD"; adv --stage tdd --next pdlc-implement --autonomous; eq "自主模式半路改成人工验证 → 不推进" 3 "$rc"
adv --stage tdd --next pdlc-implement; eq "  人来跑 → 推进并留档" "0|不好测" "$rc|$(st '.history[-1].criteria.manual["AC-1"]')"; has "  写进 auto_decisions" "人工验证" "$(st '.history[-1].auto_decisions')"
new; printf '%b' '- AC-1：a\n- AC-2：b（人工验证：懒得测）\n' > "$P/$PRD"; tests "AC-1"; adv --stage tdd --next pdlc-implement --name calc --autonomous; eq "没有状态文件、自主模式直接从 tdd 进 → 一样要人点头" 3 "$rc"
new; printf '%b' '- AC-1：a\n- AC-2：b\n' > "$P/$PRD"; tests "AC-1"; adv --stage tdd --next pdlc-implement --name calc; eq "  这样进来漏测也拦" 3 "$rc"
base '- AC-1：a\n- AC-2：b\n'; printf '%b' '- AC-1：a\n' > "$P/$PRD"; adv --stage requirements --next pdlc-tdd --autonomous; eq "自主模式删掉一条 → 不推进" 3 "$rc"; has "  点名" "删掉了验收标准：AC-2" "$(st .last_phase_result.blocked_reason)"
adv --stage requirements --next pdlc-tdd; eq "  人来跑 → 推进" 0 "$rc"; has "  留档" "AC-2" "$(st '.history[-1].auto_decisions')"
printf '%b' '- AC-1：a\n- AC-2：b\n' > "$P/$PRD"; adv --stage requirements --next pdlc-tdd; eq "误删的原样加回来 → 可以" 0 "$rc"
base '- AC-1：配色好看（人工验证：主观）\n'; printf '%b' '- AC-1：扣款正确（人工验证：没环境）\n' > "$P/$PRD"; adv --stage requirements --next pdlc-tdd --autonomous; eq "拿旧的人工验证换内容 → 不推进" 3 "$rc"
base '- AC-1：a\n'; printf '%b' '- AC-1：a（人工验证：真机再看一眼）\n' > "$P/$PRD"; tests AC-1; adv --stage tdd --next pdlc-implement --autonomous; eq "已经有测试、又标人工验证 → 不拦" 0 "$rc"
echo "Test: 改内容要留档；共用 PRD 不核对"
base '- AC-1：扣款金额与订单一致\n'; printf '%b' '- AC-1：页面能打开\n' > "$P/$PRD"; adv --stage requirements --next pdlc-tdd --autonomous; eq "自主模式改了某条的内容 → 推进" 0 "$rc"; has "  旧的新的都记进 auto_decisions" "扣款金额与订单一致" "$(st '.history[-1].auto_decisions')"
new; ALL=docs/01_requirements/prd/all.md; printf '%b' '- AC-1：a\n' > "$P/$ALL"; adv --stage requirements --next pdlc-tdd --name x --produced "$ALL"; eq "自己用 → 开始核对" 0 "$rc"
FA="$FID"; FID=F20261226-100000; adv --stage requirements --next pdlc-tdd --name y --produced "$ALL"; FID="$FA"
adv --stage tdd --next pdlc-implement; eq "别的功能也用了这份 PRD → 不说「找不到」" 0 "$rc"; has "  说明为什么没核对" "共用" "$(cat "$TMP/err")"
echo "Test: 和需求变更配合"
base '- AC-1：a\n- AC-2：b\n'; tests "AC-1 AC-2"; adv --stage tdd --next pdlc-implement --produced tests/test_a.py
printf '%b' '- AC-1：a\n- AC-3：c\n' > "$P/$PRD"; adv --stage requirements --next pdlc-tdd --change "去掉 b，加 c"; eq "登记变更" 0 "$rc"
adv --stage tdd --next pdlc-implement; eq "旧测试还标着删掉的、新的没测 → 拦" 3 "$rc"
r="$(st .last_phase_result.blocked_reason)"; has "  点名新增的" "AC-3（c）" "$r"; has "  点名删掉的" "AC-2（tests/test_a.py" "$r"
tests "AC-1 AC-3"; adv --stage tdd --next pdlc-implement --produced tests/test_a.py; eq "改好 → 推进" 0 "$rc"
printf '%b' '- AC-1：a\n- AC-2：别的\n- AC-3：c\n' > "$P/$PRD"; adv --stage requirements --next pdlc-tdd --change "加一条"; eq "删过的编号又拿来用 → 拦" 3 "$rc"; has "  原因" "删掉过" "$(st .last_phase_result.blocked_reason)"
base '- AC-1：a\n'; printf '没了\n' > "$P/$PRD"; adv --stage tdd --next pdlc-implement; eq "编号整个删掉 → 不能绕过" 3 "$rc"
base '- AC-1：a\n'; adv --stage tdd --next pdlc-implement --blocked "等人"; eq "主动阻塞：原因不被盖掉" "等人" "$(st .last_phase_result.blocked_reason)"
adv --stage fix --next pdlc-review; eq "fix 阶段不核对" 3 "$([ "$(cat "$P/.unit_rc")" = 1 ] && echo "$rc")"; case "$(st .last_phase_result.blocked_reason)" in *验收标准*) bad "fix 的原因不该提验收标准" ;; *) ok "  原因只说检查没过" ;; esac

echo "Test: E2E 标记的写法"
for x in '- AC-1：走通（E2E）\n' '- AC-1: x (e2e)\n' '- AC-1（P0，E2E）：x\n' '- AC-1：x（端到端测试）\n' '| 编号 | 标准 | 验法 |\n|---|---|---|\n| AC-1 | x | E2E |\n'; do
    base "$x"; adv --stage tdd --next pdlc-implement; eq "$(printf '%b' "$x" | tail -n 1)" 0 "$rc"
done
echo "Test: --table 带断言片段的对照表"
row() { grep -F "| $1 |" <<< "$OUT"; }
new; printf '%b' '- AC-1：满 100 减 10\n- AC-2：a | b\n- AC-3：美观（人工验证：主观）\n- AC-4：没人测\n- AC-5：全链路（E2E）\n- AC-6：看不出断言\n' > "$P/$PRD"
cat > "$P/tests/test_t.py" <<PY
import calc

# $TAG AC-1
@pytest.mark.parametrize("x", [1])
def test_full(
    x,
):
    # assert 注释里的不算
    r = calc.pay(100)
    assert r == 90
    with pytest.raises(ValueError):
        calc.pay(-1)

def test_other():
    assert "别的测试的断言" == 1

# $TAG AC-2
def test_pipe():
    assert calc.f("a|b") == \`x\`
    assert 1
    assert 2
    assert 3
    assert 4

# $TAG AC-6
def test_none():
    calc.run()
PY
ac --table; eq "退出 0" 0 "$rc"
eq "表头" "| 编号 | 内容 | 测试位置 | 断言片段 | 断言验的是不是这一条 |" "$(head -n 1 <<< "$OUT")"
r="$(row AC-1)"; has "写出断言" 'assert r == 90' "$r"; has "  期望抛错也算" 'pytest.raises(ValueError)' "$r"; has "  位置" "tests/test_t.py:3" "$r"; has "  结论留给评审的人" "待核对" "$r"
case "$r" in *别的测试*|*注释里*) bad "混进了别的测试或注释" "$r" ;; *) ok "不混进下一个测试和注释" ;; esac
r="$(row AC-2)"; has "竖线转义，不把表格撑坏" 'a \| b' "$r"; has "  断言里的竖线也转义" 'f("a\|b")' "$r"; has "  太多时只列前几条" "另有 2 行" "$r"
has "人工验证的" "人工验证：主观" "$(row AC-3)"; has "没测到的" "没有测试" "$(row AC-4)"; has "欠 E2E 的也写没有测试" "没有测试" "$(row AC-5)"
has "读不出断言 → 说打开看，不说没有" "没读出断言，打开看" "$(row AC-6)"
eq "每一行都是 5 列" "" "$(grep '^|' <<< "$OUT" | sed 's/\\|//g' | awk -F'|' 'NF != 7')"
cat > "$P/tests/ATest.java" <<J
class ATest {
    // $TAG AC-4
    @Test
    void pays()
    {
        assertEquals(90, calc.pay(100));
    }

    @Test
    void other() { assertTrue(false); }

    // $TAG AC-5
    @Test void one() { assertThat(x).isEqualTo(1); }
}
J
printf '%b' "describe('x', () => {\n  it('$TAG AC-6 渲染', async () => {\n    render(<A />)\n    expect(screen.getByText('好')).toBeVisible()\n  })\n  it('y', () => { expect(2).toBe(3) })\n})\n" > "$P/tests/a.test.tsx"
ac --table; has "Java，大括号另起一行" 'assertEquals(90, calc.pay(100))' "$(row AC-4)"
case "$(row AC-4)" in *'assertTrue(false)'*) bad "Java 混进了下一个测试" "$(row AC-4)" ;; *) ok "Java 不混进下一个测试" ;; esac
has "注解和方法写在一行" 'assertThat(x)' "$(row AC-5)"; has "编号写在测试名里" "expect(screen.getByText('好'))" "$(row AC-6)"
case "$(row AC-6)" in *'toBe(3)'*) bad "JS 混进了下一个测试" "$(row AC-6)" ;; *) ok "JS 不混进下一个测试" ;; esac
ac --table --stage review; eq "--table 不和 --stage 一起用 → 2" 2 "$rc"
no='没读出断言，打开看'
# one <说明> <文件名> <内容> <应有 | 空=应读不出> [不该有]
one() {
    new; printf '%b' '- AC-1：a\n' > "$P/$PRD"; printf '%b' "$3" > "$P/tests/$2"; ac --table; r="$(row AC-1)"
    has "$1" "${4:-$no}" "$r"; [ -z "${5:-}" ] || case "$r" in *"$5"*) bad "  混进了不该有的" "$r" ;; *) ok "  没混进别的" ;; esac
}
one "一行写完的测试 → 不往下读到别的测试" a.test.js "// $TAG AC-1\nit('one', () => run());\nit('other', () => {\n  expect(o).toBe(42);\n});\n" "" 'toBe(42)'
one "空测试后面跟着一行写完的" a.test.js "// $TAG AC-1\nit('empty', () => {});\nit('u', () => expect(z).toBe(1));\n" "" 'expect(z)'
one "一行写完、带断言" a.test.js "// $TAG AC-1\nit('one', () => expect(z).toBe(1));\nit('u', () => expect(y).toBe(2));\n" 'expect(z)' 'expect(y)'
one "测试名里的 should 不是断言" a.test.js "// $TAG AC-1\nit('should apply', () => {\n  apply(100);\n});\n"
one "函数名里的 should 不是断言" test_a.py "# $TAG AC-1\ndef test_should_verify():\n    apply()\n"
one "文档字符串不是断言" test_a.py "# $TAG AC-1\ndef test_a():\n    \"\"\"Should apply; verify later.\"\"\"\n    \"\"\"\n    assert 写在说明里\n    \"\"\"\n    apply()\n"
one "标注写在测试体里" test_a.py "def test_a():\n    # $TAG AC-1\n    with ctx():\n        r = f()\n\n    assert r == 3\n\ndef test_b():\n    assert 9\n" 'assert r == 3' 'assert 9'
one "Shell 脚本" test_a.sh "# $TAG AC-1\nr=\$(calc 100)\neq \"满减\" 90 \"\$r\"\n\neq 别的 1 1\n" '90 "$r"' '别的'
P="$BASE"; printf '没有编号\n' > "$P/$PRD"; ac --table; eq "没有编号 → 0" 0 "$rc"; has "  说明核对不了" "没有带编号的验收标准" "$OUT"

echo "Test: 参数与环境"
t "占位：一份完整的标注" "tests/test 中文.py" '# @@ AC-1 AC-2\ndef test_a():\n    assert 1\n' ''; ac; eq "不带 --stage 只列清单 → 0" 0 "$rc"; has "  逐条列出" "AC-1	有测试	tests/test 中文.py:1" "$OUT"
ac --stage nope; eq "阶段名写错 → 2" 2 "$rc"; ac --stage; eq "漏写值 → 2" 2 "$rc"; ac --nope; eq "未知参数 → 2" 2 "$rc"
( cd "$P" && "$BASH_BIN" "$AC" bad --stage tdd . ) >/dev/null 2>&1; eq "功能ID 不合法 → 2" 2 "$?"
cp "$P/docs/.pdlc-state/$FID.json" "$TMP/s.json"; echo '{"history":[{"stage":"requirements","criteria":"x"}]}' > "$P/docs/.pdlc-state/$FID.json"; ac --stage tdd; eq "criteria 形态不对 → 2" 2 "$rc"; cp "$TMP/s.json" "$P/docs/.pdlc-state/$FID.json"
h() { find "$P" -type f -exec cksum {} + | sort; }; b="$(h)"; ac --stage review; [ "$b" = "$(h)" ] && ok "只读：不改任何文件" || bad "改了文件"
has "登记过的功能通过体检" "0 处偏差" "$("$BASH_BIN" bin/pdlc-state-lint.sh "$TMP/rev" 2>&1)"

echo
echo "Result: $pass passed, $fail failed"
exec 2>&3
if [ -s "$TMP/stderr" ]; then echo "  ✗ 测试脚本自己报了错，有的测试可能没真的跑：" >&2; head -n 20 "$TMP/stderr" >&2; exit 1; fi
[ "$fail" -eq 0 ]
