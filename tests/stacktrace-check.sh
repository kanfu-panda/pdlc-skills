#!/usr/bin/env bash
# shellcheck disable=SC2016  # 断言里的反引号和 $ 是输出内容，不是命令替换
# 报错堆栈定位脚本 bin/pdlc-stacktrace.sh 的回归测试
#
# 样本是真跑出来的输出（只删掉中间重复的库栈帧，路径换成 /srv/app）：
#   Java 17 原生 printStackTrace、logback 1.5（%ex / %rEx）、JVM 省略堆栈的 NullPointerException；Python 3.9 与 3.13（异常组）；
#   Go 1.27 的 debug.Stack、http panic、未捕获 panic；Rust 1.95 的 panic（带与不带 backtrace）；Node 26 的 cause 链
# 日志外壳（docker json-file、compose、CRI、logstash JSON）按各自的格式规范把同一份堆栈包一层。
# 每条断言都用 /bin/bash（存在时）去跑脚本：它要在 macOS 自带的 bash 3.2 + BSD awk 下也对。
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1

pass=0
fail=0
BASH_BIN=bash
[ -x /bin/bash ] && BASH_BIN=/bin/bash

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ok() { echo "  ✓ $1"; pass=$((pass + 1)); }
bad() { echo "  ✗ $1"; fail=$((fail + 1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1（期望「$2」，实际「$3」）"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1（输出里没有「$2」）"; printf '%s\n' "$3" | sed 's/^/      /' ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1（输出里不该有「$2」）" ;; *) ok "$1" ;; esac; }

R="$TMP/repo"
# st <文件> [参数…]：跑脚本，输出进 OUT，退出码进 RC
#   默认带 --current（样本就是夹具里的代码跑出来的）；stv 不带，用来测「没给版本」和 --rev
st() { OUT="$("$BASH_BIN" bin/pdlc-stacktrace.sh --current --root "$R" "$@" 2>"$TMP/err")"; RC=$?; }
stv() { OUT="$("$BASH_BIN" bin/pdlc-stacktrace.sh --root "$R" "$@" 2>"$TMP/err")"; RC=$?; }
gitc() { git -C "$R" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false "$@"; }

# ---- 夹具仓库：一个仓库里放五种语言 ----
J=src/main/java/com/acme/order
mkdir -p "$R/$J" "$R/backend/app/svc" "$R/go/svc" "$R/crates/src/svc" "$R/web/src"
cat > "$R/$J/OrderService.java" <<'E'
package com.acme.order;

import java.util.*;

public class OrderService {
    static class Repo implements AutoCloseable {
        String find(Integer id) {
            return Map.of(1, "a").get(id).trim();
        }
        public void close() { throw new IllegalStateException("连接已关闭"); }
    }

    String load(Integer id) {
        try (Repo r = new Repo()) {
            return r.find(id);
        } catch (NullPointerException e) {
            throw new RuntimeException("加载订单失败 id=" + id, e);
        }
    }

    List<String> loadAll(List<Integer> ids) {
        return ids.stream().map(i -> load(i)).toList();
    }
}
E
touch "$R/backend/app/__init__.py" "$R/backend/app/svc/__init__.py"
cat > "$R/backend/app/svc/order.py" <<'E'
import json


def parse(raw):
    return json.loads(raw)["total"]


def load(raw):
    try:
        return parse(raw)
    except ValueError as e:
        raise RuntimeError(f"bad order: {raw}") from e
E
cat > "$R/backend/app/tasks.py" <<'E'
import asyncio


async def pay(i):
    raise ValueError(f"支付失败 {i}")
E
cat > "$R/go/svc/order.go" <<'E'
package svc

type Order struct{ Total int }

type Svc struct{}

func (s *Svc) Load(m map[int]*Order, id int) int {
	return m[id].Total
}
E
printf 'package main\n\nfunc main() {\n\tserve()\n}\n' > "$R/go/server.go"
cat > "$R/crates/src/svc/order.rs" <<'E'
pub fn load(v: &[i32], i: usize) -> i32 {
    let r: Result<i32, String> = v.get(i).copied().ok_or("没有订单".to_string());
    r.unwrap()
}
E
cat > "$R/web/src/order.js" <<'E'
class OrderService {
  load(o) {
    return o.items.length;
  }
}
E
git init -q "$R"
gitc add -A; gitc commit -qm '初始版本'; gitc tag v1.0.0

# ---- 样本 ----
cat > "$TMP/java.txt" <<'E'
2026-12-24 00:40:02.197 ERROR [main] com.acme.order.LogMain - 下单失败 orderId=7
java.lang.RuntimeException: 加载订单失败 id=7
	at com.acme.order.OrderService.load(OrderService.java:17)
	at com.acme.order.OrderService.lambda$loadAll$0(OrderService.java:22)
	at java.base/java.util.stream.ReferencePipeline$3$1.accept(ReferencePipeline.java:197)
	at com.acme.order.OrderService.loadAll(OrderService.java:22)
	at com.acme.order.LogMain.main(LogMain.java:22)
Caused by: java.lang.NullPointerException: Cannot invoke "String.trim()" because the return value of "java.util.Map.get(Object)" is null
	at com.acme.order.OrderService$Repo.find(OrderService.java:8)
	at com.acme.order.OrderService.load(OrderService.java:15)
	... 12 common frames omitted
	Suppressed: java.lang.IllegalStateException: 连接已关闭
		at com.acme.order.OrderService$Repo.close(OrderService.java:10)
		at com.acme.order.OrderService.load(OrderService.java:14)
		... 12 common frames omitted
E
cat > "$TMP/java-root-first.txt" <<'E'
2026-12-24 00:40:05.396 ERROR [main] com.acme.order.LogMain - 下单失败 orderId=8
java.lang.NullPointerException: Cannot invoke "String.trim()" because the return value of "java.util.Map.get(Object)" is null
	at com.acme.order.OrderService$Repo.find(OrderService.java:8)
	at com.acme.order.OrderService.load(OrderService.java:15)
	... 12 common frames omitted
	Suppressed: java.lang.IllegalStateException: 连接已关闭
		at com.acme.order.OrderService$Repo.close(OrderService.java:10)
		... 12 common frames omitted
Wrapped by: java.lang.RuntimeException: 加载订单失败 id=8
	at com.acme.order.OrderService.load(OrderService.java:17)
	at com.acme.order.OrderService.loadAll(OrderService.java:22)
E

echo "Test: pdlc-stacktrace.sh · Java"
st "$TMP/java.txt"
eq "Caused by：退出 0" 0 "$RC"
has "根因取最后一个 Caused by，不取 Suppressed" '### 1. java.lang.NullPointerException × 1（2026-12-24 00:40:02）' "$OUT"
has "异常链由外到内" '`java.lang.RuntimeException → java.lang.NullPointerException`' "$OUT"
has "定位到根因的第一行项目代码" "先看这里：\`$J/OrderService.java:8\`（\`com.acme.order.OrderService\$Repo.find\`）" "$OUT"
has "给出这一行的代码" 'return Map.of(1, "a").get(id).trim();' "$OUT"
has "给出最后的改动，并说明只是线索" '「初始版本」——只是线索，不等于它引入了问题' "$OUT"
st "$TMP/java-root-first.txt"
eq "根因在前（Wrapped by）：退出 0" 0 "$RC"
has "根因在前：取第一个异常" 'java.lang.NullPointerException × 1' "$OUT"
has "根因在前：异常链方向不变" '`java.lang.RuntimeException → java.lang.NullPointerException`' "$OUT"
st "$TMP/java.txt" "$TMP/java-root-first.txt"
has "两种格式的同一个异常合并计数，起止时间取全" '识别到 1 种异常，共 2 次' "$OUT"
has "起止时间" '（2026-12-24 00:40:02 ～ 2026-12-24 00:40:05）' "$OUT"

{ echo 'Exception in thread "main" java.lang.IllegalStateException: x'; printf '\tat com.acme.order.OrderService.load(OrderService.java:17) ~[shop.jar!/:1.0]\n'; } > "$TMP/a"
st "$TMP/a"; has "未捕获异常 + 栈帧后带 jar 包名" "$J/OrderService.java:17" "$OUT"
has "未捕获异常：类型不带线程名" '### 1. java.lang.IllegalStateException' "$OUT"

printf '2026-12-24 08:00:00 ERROR x - 快速抛出\njava.lang.NullPointerException: null\n2026-12-24 08:00:01 INFO x - 下一条\n' > "$TMP/a"
st "$TMP/a"; eq "只有异常头、没有栈帧：退出 3" 3 "$RC"
has "只有异常头：说明 JVM 会省略堆栈" 'OmitStackTraceInFastThrow' "$OUT"

cat > "$TMP/a" <<'E'
2026-12-24 08:00:00 ERROR [http-1] c.a.o.Api - 下单失败
org.springframework.jdbc.BadSqlGrammarException:
### Error querying database.  Cause: java.sql.SQLSyntaxErrorException: Unknown column 'x' in 'field list'
### The error may exist in com/acme/order/OrderMapper.xml
### SQL: select x from orders
	at org.springframework.jdbc.support.SQLExceptionTranslator.translate(SQLExceptionTranslator.java:91)
	at com.acme.order.OrderService$$EnhancerBySpringCGLIB$$1a2b.load(<generated>)
	at com.acme.order.OrderService.load(OrderService.java:15)
Caused by: java.sql.SQLSyntaxErrorException: Unknown column 'x' in 'field list'
	at com.mysql.cj.jdbc.exceptions.SQLError.createSQLException(SQLError.java:121)
	... 40 more
E
st "$TMP/a"; eq "MyBatis 多行消息：退出 0" 0 "$RC"
has "多行消息：根因认得出" '### 1. java.sql.SQLSyntaxErrorException' "$OUT"
has "根因全在驱动里：往外找到第一行项目代码" "$J/OrderService.java:15" "$OUT"

printf 'java.net.SocketTimeoutException: Read timed out\n\tat java.base/sun.nio.ch.NioSocketImpl.timedRead(NioSocketImpl.java:288)\n\tat java.base/java.lang.Thread.run(Thread.java:840)\n' > "$TMP/a"
st "$TMP/a"; eq "堆栈里没有项目代码：退出 3" 3 "$RC"
has "没有项目代码：明说" '堆栈里没有本项目的代码' "$OUT"
printf 'java.lang.IllegalStateException: x\n\tat org.other.OrderService.load(OrderService.java:8)\n' > "$TMP/a"
st "$TMP/a"; eq "依赖里的同名类不当成项目代码" 3 "$RC"
hasnt "依赖里的同名类不给位置" "先看这里" "$OUT"

printf '2026-12-24 08:00:00 ERROR [http-1] x - 失败 java.lang.IllegalStateException: 库存不足\n\tat com.acme.order.OrderService.load(OrderService.java:15)\n' > "$TMP/a"
st "$TMP/a"; has "异常头和日志前缀在同一行：类型" '### 1. java.lang.IllegalStateException × 1' "$OUT"
has "异常头和日志前缀在同一行：消息" '`库存不足`' "$OUT"
has "异常头和日志前缀在同一行：位置" "$J/OrderService.java:15" "$OUT"

echo "Test: pdlc-stacktrace.sh · Python"
cat > "$TMP/py.txt" <<'E'
2026-12-24 08:37:43,991 ERROR root 处理失败
Traceback (most recent call last):
  File "/srv/app/app/svc/order.py", line 10, in load
    return parse(raw)
  File "/srv/app/app/svc/order.py", line 5, in parse
    return json.loads(raw)["total"]
  File "/usr/lib/python3.9/json/decoder.py", line 353, in raw_decode
    obj, end = self.scan_once(s, idx)
json.decoder.JSONDecodeError: Expecting property name enclosed in double quotes: line 1 column 2 (char 1)

The above exception was the direct cause of the following exception:

Traceback (most recent call last):
  File "/srv/app/app/main.py", line 5, in <module>
    load("{oops")
  File "/srv/app/app/svc/order.py", line 12, in load
    raise RuntimeError(f"bad order: {raw}") from e
RuntimeError: bad order: {oops
Traceback (most recent call last):
  File "/srv/app/app/svc/order.py", line 5, in parse
    return json.loads(raw)["total"]
KeyError: 'total'
E
st "$TMP/py.txt"; eq "异常链 + 紧跟另一个 Traceback：退出 0" 0 "$RC"
has "两个互不相干的 Traceback 分开算" '识别到 2 种异常，共 2 次' "$OUT"
has "根因是链上最早的那个" '### 1. json.decoder.JSONDecodeError' "$OUT"
has "取最里层的项目代码，不取标准库" '`backend/app/svc/order.py:5`（`parse`）' "$OUT"
has "第二个的类型和消息" "### 2. KeyError × 1" "$OUT"
sed 's/json.loads(raw)\["total"\]/json.loads(raw)["amount"]/' "$TMP/py.txt" > "$TMP/a"
st "$TMP/a"; eq "堆栈自带的源码和仓库不一样：退出 3" 3 "$RC"
has "源码不一样：提示版本对不上" '用 `--rev <线上版本的标签或提交>` 重跑' "$OUT"
cat > "$TMP/a" <<'E'
  + Exception Group Traceback (most recent call last):
  |   File "/usr/local/lib/python3.13/asyncio/taskgroups.py", line 173, in _aexit
  |     raise BaseExceptionGroup(
  |     ...<2 lines>...
  |     ) from None
  | ExceptionGroup: unhandled errors in a TaskGroup (2 sub-exceptions)
  +-+---------------- 1 ----------------
    | Traceback (most recent call last):
    |   File "/srv/app/app/tasks.py", line 5, in pay
    |     raise ValueError(f"支付失败 {i}")
    | ValueError: 支付失败 1
    +---------------- 2 ----------------
    | Traceback (most recent call last):
    |   File "/srv/app/app/tasks.py", line 5, in pay
    |     raise ValueError(f"支付失败 {i}")
    | ValueError: 支付失败 2
    +------------------------------------
E
st "$TMP/a"; has "异常组：子异常各自定位并合并计数" '### 1. ValueError × 2' "$OUT"
has "异常组：子异常的位置" '`backend/app/tasks.py:5`（`pay`）' "$OUT"

echo "Test: pdlc-stacktrace.sh · Go"
cat > "$TMP/go.txt" <<'E'
2026/12/24 08:00:00 recovered: runtime error: invalid memory address or nil pointer dereference
goroutine 1 [running]:
runtime/debug.Stack()
	/usr/local/go/src/runtime/debug/stack.go:26 +0x64
main.main.func1.1()
	/srv/build/server.go:4 +0x2c
panic({0x104a145e8?, 0x104a96360?})
	/usr/local/go/src/runtime/panic.go:859 +0x120
acme.com/shop/svc.(*Svc).Load(...)
	/srv/build/svc/order.go:8
2026/12/24 08:37:46 http: panic serving 127.0.0.1:50504: runtime error: invalid memory address or nil pointer dereference
goroutine 33 [running]:
net/http.(*conn).serve.func1()
	/usr/local/go/src/net/http/server.go:1963 +0xac
panic({0x104a145e8?, 0x104a96360?})
	/usr/local/go/src/runtime/panic.go:859 +0x120
acme.com/shop/svc.(*Svc).Load(...)
	/srv/build/svc/order.go:8
net/http.HandlerFunc.ServeHTTP(0x0?, {0x104a53190?, 0x6f41eb2b4000?}, 0x6f41eb301ae0?)
	/usr/local/go/src/net/http/server.go:2362 +0x38
created by net/http.(*Server).Serve in goroutine 19
	/usr/local/go/src/net/http/server.go:3608 +0x3e8
panic: runtime error: invalid memory address or nil pointer dereference
[signal SIGSEGV: segmentation violation code=0x2 addr=0x0 pc=0x10471d5c8]

goroutine 1 [running]:
acme.com/shop/svc.(*Svc).Load(...)
	/srv/build/svc/order.go:8
main.main()
	/srv/build/server.go:4 +0x88
E
st "$TMP/go.txt"; eq "三种 panic：退出 0" 0 "$RC"
has "debug.Stack、http panic、未捕获 panic 合并" '识别到 1 种异常，共 3 次' "$OUT"
has "跳过 recover 处理函数，取真正出错的那一帧" '先看这里：`go/svc/order.go:8`（`acme.com/shop/svc.(*Svc).Load`）' "$OUT"
printf 'panic: x\n\ngoroutine 1 [running]:\nnet/http.(*Server).Serve(0x1)\n\t/usr/local/go/src/net/http/server.go:4 +0x1\n' > "$TMP/a"
st "$TMP/a"; eq "标准库的 server.go 不当成项目的 server.go" 3 "$RC"
printf 'panic: x\n\ngoroutine 1 [running]:\nacme.com/shop/svc.(*Svc).Load(...)\n\tacme.com/shop/svc/order.go:8 +0x1\n' > "$TMP/a"
st "$TMP/a"; eq "-trimpath 编译的路径" 0 "$RC"
printf '%s\n' '{"level":"error","ts":"2026-12-24T08:00:00Z","msg":"load failed","stacktrace":"acme.com/shop/svc.(*Svc).Load\n\t/srv/build/svc/order.go:8\nnet/http.HandlerFunc.ServeHTTP\n\t/usr/local/go/src/net/http/server.go:2362"}' > "$TMP/a"
st "$TMP/a"; eq "zap 的 JSON 堆栈（没有 goroutine 行）" 0 "$RC"
has "zap：消息取 msg 字段" '`load failed`' "$OUT"

echo "Test: pdlc-stacktrace.sh · Rust"
cat > "$TMP/rust.txt" <<'E'

thread '<unnamed>' (42097222) panicked at src/svc/order.rs:3:7:
called `Result::unwrap()` on an `Err` value: "没有订单"
stack backtrace:
   0: __rustc::rust_begin_unwind
             at /rustc/59807616e1fa2540724bfbac14d7976d7e4a3860/library/std/src/panicking.rs:689:5
   4: shop::svc::order::load
             at ./src/svc/order.rs:3:7
note: Some details are omitted, run with `RUST_BACKTRACE=full` for a verbose backtrace.

thread 'main' (42097227) panicked at src/svc/order.rs:3:7:
called `Result::unwrap()` on an `Err` value: "没有订单"
note: run with `RUST_BACKTRACE=1` environment variable to display a backtrace
thread 'main' panicked at '没有订单', src/svc/order.rs:3:7
E
st "$TMP/rust.txt"; eq "带与不带 backtrace、1.72 及以前的单行格式：退出 0" 0 "$RC"
has "三次合并" '### 1. panic × 3' "$OUT"
has "Rust 位置" '`crates/src/svc/order.rs:3`' "$OUT"
printf "thread 'main' panicked at /root/.cargo/registry/src/index.crates.io-1/foo-1.0/src/svc/order.rs:3:7:\nboom\n" > "$TMP/a"
st "$TMP/a"; eq "依赖 crate 里的同名文件不当成项目代码" 3 "$RC"

echo "Test: pdlc-stacktrace.sh · Node.js"
cat > "$TMP/node.txt" <<'E'
Error: 加载失败
    at OrderService.loadAsync (/srv/app/src/order.js:6:52)
    ... 6 lines matching cause stack trace ...
    at node:internal/main/run_main_module:33:47 {
  code: 'E_LOAD',
  [cause]: TypeError: Cannot read properties of undefined (reading 'length')
      at OrderService.load (/srv/app/src/order.js:3:20)
      at Module._compile (node:internal/modules/cjs/loader:1968:14)
}
/srv/app/src/order.js:3
    return o.items.length;
                   ^

TypeError: Cannot read properties of undefined (reading 'length')
    at async OrderService.load (file:///srv/app/src/order.js:3:20)
    at Layer.handle (/srv/app/node_modules/express/lib/router/order.js:3:5)

Node.js v26.15.1
E
st "$TMP/node.txt"; eq "cause 链与未捕获异常：退出 0" 0 "$RC"
has "Node 两次合并，根因取 cause" '### 1. TypeError × 2' "$OUT"
has "Node 位置" '`web/src/order.js:3`（`OrderService.load`）' "$OUT"

echo "Test: pdlc-stacktrace.sh · 日志外壳"
# 同一份 Java 堆栈套上各种外壳，结论都要一样
esc() { python3 -c '
import json,sys
t=open(sys.argv[1],encoding="utf-8").read(); m=sys.argv[2]; L=t.splitlines()
j=lambda o: json.dumps(o,ensure_ascii=(m=="ascii"))
if m in("logstash","ascii"): print(j({"@timestamp":"2026-12-24T08:00:00.1Z","level":"ERROR","message":L[0],"stack_trace":"\n".join(L[1:])+"\n"}))
if m=="docker":
    for l in L: print(j({"log":l+"\n","stream":"stderr","time":"2026-12-24T08:00:00.1Z"}))
if m=="nested": print(j({"log":j({"message":"x","stack_trace":"\n".join(L[1:])})+"\n","stream":"stdout","time":"2026-12-24T08:00:00Z"}))
if m=="cri":
    for l in L: print("2026-12-24T08:00:00.123456789Z stderr F "+l)
if m=="compose":
    for l in L: print("order-api-1  | "+l)
if m=="crlf": sys.stdout.write("".join(l+"\r\n" for l in L))
if m=="ansi":
    for l in L: print("\033[31m"+l+"\033[0m")
' "$TMP/java.txt" "$1"; }
for w in logstash ascii docker nested cri compose crlf ansi; do
    PYTHONIOENCODING=utf-8 esc "$w" > "$TMP/w"
    st "$TMP/w"
    eq "${w}：退出 0" 0 "$RC"
    has "${w}：根因" '### 1. java.lang.NullPointerException × 1' "$OUT"
    has "${w}：位置" "先看这里：\`$J/OrderService.java:8\`" "$OUT"
done
gzip -c "$TMP/java.txt" > "$TMP/java.log.gz"
st "$TMP/java.log.gz"; eq ".gz 直接读" 0 "$RC"
OUT="$("$BASH_BIN" bin/pdlc-stacktrace.sh --current --root "$R" - < "$TMP/java.txt")"; eq "标准输入" 0 "$?"

echo "Test: pdlc-stacktrace.sh · 线上版本与行号"
stv "$TMP/java.txt"; eq "没给版本：退出 3" 3 "$RC"
has "没给版本：位置照给，说清没核实" "可能在这里（没给线上版本，行号没核实）：\`$J/OrderService.java:8\`" "$OUT"
has "没给版本：告诉怎么补" '用 `--rev <标签或提交>` 重跑' "$OUT"
{ printf '// 版权\n// 说明\n\n'; cat "$R/$J/OrderService.java"; } > "$TMP/new.java"; cp "$TMP/new.java" "$R/$J/OrderService.java"
gitc commit -qam '加版权头'
stv "$TMP/java.txt"; eq "代码改过、没给版本：退出 3" 3 "$RC"
has "行号对不上：明说" '行号对不上' "$OUT"
hasnt "行号对不上：不给「先看这里」" '先看这里' "$OUT"
stv --rev v1.0.0 "$TMP/java.txt"; eq "--rev 线上版本：退出 0" 0 "$RC"
has "--rev：写明对照版本" '对照版本：v1.0.0（' "$OUT"
has "--rev：读的是那个版本的内容" 'return Map.of(1, "a").get(id).trim();' "$OUT"
stv --rev v9.9.9 "$TMP/java.txt"; eq "不存在的版本：退出 2" 2 "$RC"
gitc reset -q --hard v1.0.0
sed 's/get(id)/get(id + 0)/' "$TMP/new.java" | sed '1,3d' > "$R/$J/OrderService.java"
st "$TMP/java.txt"; has "没提交的改动：明说" '还没提交，是工作区里的修改' "$OUT"
gitc checkout -q -- .

mkdir -p "$R/other/$J"; cp "$R/$J/OrderService.java" "$R/other/$J/"
st "$TMP/java.txt"; eq "多模块里包名、类名都相同：退出 3" 3 "$RC"
has "同名分不清：两个都列出来" "other/$J/OrderService.java" "$OUT"
rm -r "$R/other"
sed 's|/srv/app/src/order.js|/opt/x/order.js|' "$TMP/node.txt" > "$TMP/a"
st "$TMP/a"; eq "只有文件名对得上：退出 3" 3 "$RC"
has "只有文件名对得上：标「可能」" '可能在这里' "$OUT"

git clone -q --depth 1 "file://$R" "$TMP/shallow" 2>/dev/null
OUT="$("$BASH_BIN" bin/pdlc-stacktrace.sh --current --root "$TMP/shallow" "$TMP/java.txt")"
hasnt "只有一个提交的仓库浅克隆：不误报历史不全以外的结论" '行号对不上' "$OUT"
mkdir -p "$TMP/plain"; cp -R "$R/src" "$TMP/plain/"
OUT="$("$BASH_BIN" bin/pdlc-stacktrace.sh --current --root "$TMP/plain" "$TMP/java.txt")"; eq "不是 git 仓库也能定位" 0 "$?"
hasnt "不是 git 仓库：不谈提交" '最后的改动' "$OUT"
OUT="$("$BASH_BIN" bin/pdlc-stacktrace.sh --current --root "$R/src/main" "$TMP/java.txt")"; eq "--root 给子目录" 0 "$?"

echo "Test: pdlc-stacktrace.sh · 认不出与参数"
printf '2026-12-24 08:00:00 INFO x - 一切正常\n' > "$TMP/a"
st "$TMP/a"; eq "没有堆栈：退出 3" 3 "$RC"
has "没有堆栈：不说没问题" '这不等于没有报错' "$OUT"
printf '2026-12-24 08:00:00 ERROR x - 失败 java.lang.IllegalStateException: 库存不足\n' > "$TMP/a"
st "$TMP/a"; has "只打了异常名：点明" '1 行提到异常名' "$OUT"
: > "$TMP/a"; st "$TMP/a"; eq "空文件：退出 3" 3 "$RC"
printf '\tat com.acme.order.OrderService.load(OrderService.java:15)\n' > "$TMP/a"
st "$TMP/a"; has "开头被截断：照样定位" "$J/OrderService.java:15" "$OUT"
has "开头被截断：说明看不到类型" '看不到异常类型' "$OUT"
eq "开头被截断：退出 3" 3 "$RC"
st "$TMP/nope"; eq "文件不存在：退出 2" 2 "$RC"
st --top 0 "$TMP/java.txt"; eq "--top 0：退出 2" 2 "$RC"
st --bogus "$TMP/java.txt"; eq "未知参数：退出 2" 2 "$RC"
st; eq "没给文件：退出 2" 2 "$RC"
st --top 1 "$TMP/py.txt"; has "--top 1：说明只列了一部分" '只列出次数最多的 1 种' "$OUT"
hasnt "--top 1：第二种不列" '### 2.' "$OUT"

echo "Test: pdlc-stacktrace.sh · 对抗审查补的问题"
# n3 <说明> <堆栈内容>：不能说「先看这里」还退出 0
n3() { printf '%b' "$2" > "$TMP/a"; st "$TMP/a"; eq "$1：退出 3" 3 "$RC"; hasnt "$1：不说「先看这里」" '先看这里' "$OUT"; }
# n3v 同上，但没给版本：行号没法核实
n3v() { printf '%b' "$2" > "$TMP/a"; stv "$TMP/a"; eq "$1：退出 3" 3 "$RC"; hasnt "$1：不说「先看这里」" '先看这里' "$OUT"; }
# y0 <说明> <堆栈内容> <应有的位置>
y0() { printf '%b' "$2" > "$TMP/a"; st "$TMP/a"; eq "$1：退出 0" 0 "$RC"; has "$1：位置" "先看这里：\`$3\`" "$OUT"; }
H='java.lang.IllegalStateException: x\n'
L='\tat com.acme.order.OrderService.load(OrderService.java:15)\n'
n3 "依赖模块（-trimpath 的 模块@版本）里的同名路径" 'panic: x\n\ngoroutine 1 [running]:\ngithub.com/o/lib/svc.(*Svc).Load(0x1)\n\tgithub.com/o/lib@v1.2.3/svc/order.go:8 +0x1\n'
n3v "Java：行号落在另一个方法里" "$H"'\tat com.acme.order.OrderService.loadAll(OrderService.java:15)\n'
n3 "Java：行号落在单独的右括号上" "$H"'\tat com.acme.order.OrderService.load(OrderService.java:19)\n'
n3v "Node：行号落在别的函数里" 'TypeError: x\n    at OrderService.pay (/srv/app/src/order.js:3:20)\n'
stv "$TMP/py.txt"; eq "没给版本：Python 自带源码，逐字对得上就算核实" 0 "$RC"
stv --rev v1.0.0 --current "$TMP/py.txt"; eq "--rev 和 --current 同时给：退出 2" 2 "$RC"
n3 "Node：构建产物的行号不能套到源码上" 'TypeError: x\n    at OrderService.load (/srv/app/dist/src/order.js:3:20)\n'
n3v "Node：匿名函数又没给版本" 'TypeError: x\n    at /srv/app/src/order.js:3:20\n'
n3 "Node：/usr/local/lib 下的同名文件" 'TypeError: x\n    at OrderService.load (/usr/local/lib/x/src/order.js:3:20)\n'
n3 "Python：别处的同名文件，源码碰巧一样" 'Traceback (most recent call last):\n  File "/opt/other/core/order.py", line 5, in fetch\n    return json.loads(raw)["total"]\nKeyError: 1\n'
printf 'import json\n# 说明\nX = 1\n' > "$R/backend/app/conf.py"
n3 "Python：没有源码行，仓库那一行是注释" 'Traceback (most recent call last):\n  File "/srv/app/app/conf.py", line 2, in <module>\nKeyError: 1\n'
printf 'Traceback (most recent call last):\n  File "/srv/app/app/svc/order.py", line 5, in parse\n' > "$TMP/a"
st "$TMP/a"; eq "Python：异常行被截断：退出 3" 3 "$RC"
has "Python：异常行被截断：明说" '异常类型缺失' "$OUT"

mkdir -p "$R/m1/src/main/java/com/a" "$R/m2/src/main/java/com/a"
printf 'package com.a;\nclass Dao {\n  void q() {\n    x.y();\n  }\n}\n' | tee "$R/m1/src/main/java/com/a/Dao.java" > "$R/m2/src/main/java/com/a/Dao.java"
n3 "最靠近出错点的一帧分不清时不跳过它" "$H"'\tat com.a.Dao.q(Dao.java:4)\n'"$L"
has "分不清的那一帧要说出来，并给出往外一层能确定的" "往外一层能确定的是 $J/OrderService.java:15" "$OUT"
rm -r "$R/m1" "$R/m2"

printf '%b' 'java.net.SocketTimeoutException: Read timed out\nfoo\nbar\njava.lang.NullPointerException: x is null\n'"$L" > "$TMP/a"
st "$TMP/a"; has "两个异常头：离栈帧最近的算数" 'java.lang.NullPointerException × 1' "$OUT"
has "两个异常头：前一个单列为没有栈帧" 'java.net.SocketTimeoutException × 1' "$OUT"
y0 "配置行不当成异常头" 'com.app.Config.Name: demo\njava.lang.NullPointerException: x\n'"$L" "$J/OrderService.java:15"
has "配置行不当成异常头：类型" '### 1. java.lang.NullPointerException' "$OUT"
y0 "消息里带 panic:、fatal error: 不多算" 'java.lang.IllegalStateException: panic: a\n  fatal error: b\n'"$L" "$J/OrderService.java:15"
has "消息里带 panic:：只有一种" '识别到 1 种异常，共 1 次' "$OUT"

printf 'package main\n\nfunc main() {\n\tpanic("x")\n}\n' > "$R/main.go"
y0 "仓库根目录的 main.go" 'panic: x\n\ngoroutine 1 [running]:\nmain.main()\n\t/app/main.go:4 +0x1\n' main.go:4
# gin 的格式按它 recovery.go 里的写法：文件:行 (0x…) 顶格，下一行是制表符加「函数: 源码」
y0 "gin Recovery 的格式" '2026/12/24 08:00:00 [Recovery] 2026/12/24 - 08:00:00 panic recovered:\nboom\n/usr/local/go/src/runtime/panic.go:770 (0x43c1a4)\n\tgopanic: done = true\n/srv/build/svc/order.go:8 (0x45f2a1)\n\t(*Svc).Load: return m[id].Total\n' go/svc/order.go:8
has "gin Recovery：消息" '`boom`' "$OUT"
printf '%s\n' '{"level":"error","msg":"failed","stacktrace":"svc.Load\n\t/srv/build/svc/order.go:8"}' > "$TMP/a"
st "$TMP/a"; has "zap：首行函数名不当成异常类型" '`failed`' "$OUT"
hasnt "zap：标题不是函数名" '### 1. svc.Load' "$OUT"

mkdir -p "$R/$J/target"
cat > "$R/$J/Pay.kt" <<'E'
package com.acme.order

class Pay(val r: Repo) {
    val total: Int
        get() = r.sum()!!

    suspend fun load(id: Int) {
        r.find(id)!!.trim()
    }

    fun one(id: Int) = r.find(id)!!.trim()
}
E
y0 "Kotlin 协程 invokeSuspend" "$H"'\tat com.acme.order.Pay$load$1.invokeSuspend(Pay.kt:8)\n' "$J/Pay.kt:8"
y0 "Kotlin 单表达式函数" "$H"'\tat com.acme.order.Pay.one(Pay.kt:11)\n' "$J/Pay.kt:11"
n3v "Kotlin：行号落在另一个函数里" "$H"'\tat com.acme.order.Pay.one(Pay.kt:8)\n'
printf 'package com.acme.order.target;\nclass T {\n  void q()\n  {\n    x.y("{");\n  }\n}\n' > "$R/$J/target/T.java"
y0 "包名里有 target、左括号另起一行、字符串里有括号" "$H"'\tat com.acme.order.target.T.q(T.java:5)\n' "$J/target/T.java:5"
y0 "构造函数按类名核对" "$H"'\tat com.acme.order.target.T.<init>(T.java:3)\n' "$J/target/T.java:3"

sed 's/^/2026-12-24T08:00:00.123456789Z /' "$TMP/java.txt" > "$TMP/a"
st "$TMP/a"; has "docker logs -t / kubectl --timestamps" "先看这里：\`$J/OrderService.java:8\`" "$OUT"
sed 's/^/Dec 24 10:00:00 host app[1]: /' "$TMP/py.txt" > "$TMP/a"
st "$TMP/a"; has "journalctl / syslog 前缀" '### 2. KeyError × 1' "$OUT"
sed 's/^The above exception was the direct cause of the following exception:/During handling of the above exception, another exception occurred:/' "$TMP/py.txt" > "$TMP/a"
st "$TMP/a"; has "During handling：根因是后抛的那个" 'RuntimeError × 1' "$OUT"
has "During handling：前一个留在链上" '`json.decoder.JSONDecodeError → RuntimeError`' "$OUT"
printf 'java.lang.IllegalStateException: a\033]0;title\007b\n%b' "$L" > "$TMP/a"
st "$TMP/a"; case "$OUT" in *$'\007'*|*$'\033'*) bad "消息里的终端控制字符不原样输出" ;; *) ok "消息里的终端控制字符不原样输出" ;; esac
sed 's/^/2026-01-05T10:00:00.123456+08:00 host app[12]: /' "$TMP/java.txt" > "$TMP/a"
st "$TMP/a"; has "带时区时间的 syslog" "先看这里：\`$J/OrderService.java:8\`" "$OUT"
sed 's|^|[pod/order-1/app] |' "$TMP/java.txt" > "$TMP/a"
st "$TMP/a"; has "kubectl logs --prefix" "先看这里：\`$J/OrderService.java:8\`" "$OUT"
{ printf 'Traceback (most recent call last):\n  File "/srv/app/app/svc/order.py", line 5, in parse\n    return json.loads(raw)["total"]\n'; printf '%b' "$H$L"; } > "$TMP/a"
st "$TMP/a"; has "截断的 Traceback 不吞掉后面的 Java 异常头" '异常类型缺失' "$OUT"
has "截断的 Traceback 后面的 Java 异常照常认" 'java.lang.IllegalStateException × 1' "$OUT"
# 真实写法：签名里带花括号、多行签名、多行字符串里有括号——行号可信时不能误判成对不上
cat > "$R/go/svc/multi.go" <<'E'
package svc

func save(m map[string]interface{}) (interface{}, error) {
	q := `
}
`
	return m[q].(string), nil
}
E
y0 "Go：参数是 map[string]interface{}、反引号字符串里有括号" 'panic: x\n\ngoroutine 1 [running]:\nacme.com/shop/svc.save(0x1)\n\t/srv/build/svc/multi.go:7 +0x1\n' go/svc/multi.go:7
cat > "$R/web/src/card.tsx" <<'E'
export function Card({ title, body }: Props) {
  return title.trim() + body;
}
E
y0 "TSX：参数解构" 'TypeError: x\n    at Card (/srv/app/src/card.tsx:2:16)\n' web/src/card.tsx:2
cat > "$R/backend/app/black.py" <<'E'
def save(
    a: int,
) -> None:
    raise ValueError(a)
E
printf 'Traceback (most recent call last):\n  File "/srv/app/app/black.py", line 4, in save\n    raise ValueError(a)\nValueError: 1\n' > "$TMP/a"
stv "$TMP/a"; eq "Python：black 风格的多行签名" 0 "$RC"
n3 "Python：依赖撞上仓库根目录的同名文件" 'Traceback (most recent call last):\n  File "/opt/airflow/plugins_x/thirdlib/setup.py", line 1, in get\n    import json\nKeyError: 1\n'
gitc clean -fdq

echo "Test: pdlc-stacktrace.sh · 第二轮对抗审查"
# cur <说明> <堆栈（\n、\t 转义）> <期望退出码> <期望出现的文字>…
cur() {
    local d="$1" rc="$3"; printf '%b' "$2" > "$TMP/a"; shift 3
    st "$TMP/a"; eq "${d}：退出码" "$rc" "$RC"
    while [ $# -gt 0 ]; do has "${d}：$1" "$1" "$OUT"; shift; done
}
JF='\tat com.acme.order.OrderService'
cat > "$R/backend/app/colon.py" <<'E'
def load(rows):
    for r in rows["items"]:
        print(r)
E
cur "Python：出错行以冒号结尾" 'Traceback (most recent call last):\n  File "/srv/app/backend/app/colon.py", line 2, in load\n    for r in rows["items"]:\nKeyError: 1\n' 0 "先看这里：\`backend/app/colon.py:2\`"
cat > "$R/web/src/api.js" <<'E'
export function ping() {
  return fetch("https://example.com/" + base.url);
}
E
cur "Node：出错行里有网址，不当成注释" 'TypeError: x\n    at ping (/srv/app/web/src/api.js:2:45)\n' 0 "先看这里：\`web/src/api.js:2\`"
mkdir -p "$R/web/src/(auth)" "$R/web/src/(shop)" "$R/web/src/报表"
printf 'export function load(u) {\n  return u.name;\n}\n' | tee "$R/web/src/(auth)/page.js" "$R/web/src/(shop)/page.js" > "$R/web/src/报表/导出.mjs"
cur "Node：路径里有括号" 'TypeError: x\n    at load (/srv/app/web/src/(auth)/page.js:2:12)\n' 0 "先看这里：\`web/src/(auth)/page.js:2\`（\`load\`）"
cur "Node：路径里有括号、没有函数名" 'Error: x\n    at /srv/app/web/src/(shop)/page.js:2:12\n' 0 "先看这里：\`web/src/(shop)/page.js:2\`"
cur "Node：file:// 里的中文是百分号编码" 'TypeError: x\n    at load (file:///srv/app/web/src/%E6%8A%A5%E8%A1%A8/%E5%AF%BC%E5%87%BA.mjs:2:12)\n' 0 "先看这里：\`web/src/报表/导出.mjs:2\`"
printf 'package main\n\nfunc deep() {\n\tpanic("boom")\n}\n' > "$R/main.go"
cur "--root 下的绝对路径：根目录的文件也认得准" "panic: boom\n\ngoroutine 1 [running]:\nmain.deep(...)\n\t$R/main.go:4\n" 0 "先看这里：\`main.go:4\`"

printf 'package svc\n\nfunc pay() {\n\tstep()\n}\nfunc refund() {\n\tstep()\n}\n' > "$R/go/svc/dbg.go"
GS='goroutine 1 [running]:\nruntime/debug.Stack()\n\t/usr/local/go/src/runtime/debug/stack.go:26 +0x64\n'
GP="${GS}acme.com/shop/svc.pay()\n\t/srv/app/go/svc/dbg.go:4 +0x24\n"
GR="${GS}acme.com/shop/svc.refund()\n\t/srv/app/go/svc/dbg.go:7 +0x24\n"
cur "Go：连着几次 debug.Stack()，前面的文字像函数名" "pay failed for order\n${GP}pay failed for order\n${GP}refund failed for order\n${GR}" 0 "识别到 2 种异常，共 3 次" "go/svc/dbg.go:7"
cur "Go：连着两次 debug.Stack()，中间只隔空行" "pay failed\n${GP}\n${GR}" 0 "共 2 次" "go/svc/dbg.go:7"
cur "Go：一次 panic 打出多个 goroutine 仍算一次" "panic: x\n\ngoroutine 1 [running]:\nacme.com/shop/svc.pay()\n\t/srv/app/go/svc/dbg.go:4 +0x24\n\ngoroutine 7 [chan receive]:\nacme.com/shop/svc.refund()\n\t/srv/app/go/svc/dbg.go:7 +0x24\n" 0 "识别到 1 种异常，共 1 次" "go/svc/dbg.go:4"
cur "Go：递归太深、中间的帧被省略" "panic: x\n\ngoroutine 1 [running]:\nacme.com/shop/svc.pay()\n\t/srv/app/go/svc/dbg.go:4 +0x24\n...52 frames elided...\nacme.com/shop/svc.refund()\n\t/srv/app/go/svc/dbg.go:7 +0x24\n" 0 "识别到 1 种异常，共 1 次"
printf 'fn a() {\n    x.unwrap();\n    y.unwrap();\n}\n' > "$R/crates/src/apos.rs"
cur "Rust：线程名里有撇号" "thread 'worker's' (12) panicked at crates/src/apos.rs:2:7:\nbad a\n\nthread 'main' (13) panicked at crates/src/apos.rs:3:7:\nbad b\n" 0 "共 2 次" "crates/src/apos.rs:2" "crates/src/apos.rs:3"

PT='Traceback (most recent call last):\n  File "/srv/app/backend/app/svc/order.py", line 5, in parse\n    return json.loads(raw)["total"]\n'
cur "Python：异常行被截断、后面是访问日志" "${PT}"'10.0.0.1 - - "GET /health HTTP/1.1" 200\n' 3 "异常类型缺失" "堆栈不完整"
hasnt "Python：访问日志不当成异常类型" "10.0.0.1" "$OUT"
cur "Python：异常行被截断、后面是普通文字" "${PT}"'server restarted ok\n' 3 "异常类型缺失"
cur "Python：只有类名、没有消息" "${PT}"'AssertionError\n' 0 "### 1. AssertionError × 1"
cur "Python：原因异常没有自己的 Traceback" 'ConnectionError: db refused\n\nThe above exception was the direct cause of the following exception:\n\n'"${PT}"'RuntimeError: upstream failed\n' 0 "RuntimeError → ConnectionError" "根因消息：\`db refused\`" "backend/app/svc/order.py:5"
cur "Python：同上，原因异常的类名带模块" 'requests.exceptions.ConnectionError: db refused\n\nThe above exception was the direct cause of the following exception:\n\n'"${PT}"'RuntimeError: upstream failed\n' 0 "共 1 次" "RuntimeError → requests.exceptions.ConnectionError"
cur "Java：消息以冒号结尾、下一行是异常名" "java.lang.RuntimeException: wrap failed:\ncom.acme.RemoteException: no\n${JF}.load(OrderService.java:15)\n" 0 "识别到 1 种异常，共 1 次" "### 1. java.lang.RuntimeException"

cur "compose：两个容器交错，栈帧各归各的" "a-1  | java.lang.NullPointerException: x\na-1  | ${JF}.load(OrderService.java:15)\nb-1  | java.lang.IllegalStateException: y\na-1  | ${JF}.load(OrderService.java:17)\nb-1  | ${JF}\$Repo.find(OrderService.java:8)\n" 0 "OrderService.java:15" "OrderService.java:8"
hasnt "compose：没有把另一个容器的帧当成出错点" "先看这里：\`$J/OrderService.java:17" "$OUT"
cur "「INFO | 消息」不是容器前缀" "ERROR | java.lang.IllegalStateException: y\n${JF}.load(OrderService.java:15)\n" 0 "java.lang.IllegalStateException" "OrderService.java:15"
JL='{"message":"m","stack_trace":"java.lang.IllegalStateException: lost\\n\\tat com.acme.order.OrderService.load(OrderService.java:15)\\n"}\n'
for x in 'api-1  | ' '2026-01-01T10:00:00.000000000Z stdout F ' '2026-01-01T10:00:00.000000000Z ' '[pod/a-1/app] ' '\0357\0273\0277'; do
    cur "JSON 日志带前缀「${x}」" "$x$JL" 0 "OrderService.java:15"
done
cur "JSON 与原样堆栈混在一份日志里" "java.lang.ArithmeticException: z\n${JF}.load(OrderService.java:17)\n2026-01-01T10:00:00Z stdout F $JL" 0 "识别到 2 种异常，共 2 次"
cur "CRI：长行切成几段" '2026-01-01T10:00:00Z stdout P {"message":"m","stack_trace":"java.lang.IllegalStateException: lost\\n\\tat com.acme.ord\n2026-01-01T10:00:00Z stdout F er.OrderService.load(OrderService.java:15)\\n"}\n' 0 "OrderService.java:15"
gitc clean -fdq

# 单行约 1 MB 的 JSON（十万个短字符串）：以前是平方级，200 KB 就要 12 秒
awk 'BEGIN { printf "{\"a\":["; for (i = 0; i < 100000; i++) printf "\"s%d\",", i; print "\"\"],\"stack_trace\":\"java.lang.IllegalStateException: x\\n\\tat com.acme.order.OrderService.load(OrderService.java:15)\"}" }' > "$TMP/a"
"$BASH_BIN" -c 'bin/pdlc-stacktrace.sh --current --root "$1" "$2" > "$3"; times > "$4"' _ "$R" "$TMP/a" "$TMP/bigout" "$TMP/times"
has "单行大 JSON：定位得到" "$J/OrderService.java:15" "$(cat "$TMP/bigout")"
cpu="$(awk 'NR == 2 { split($1, a, /[ms]/); split($2, b, /[ms]/); printf "%d", a[1] * 60 + a[2] + b[1] * 60 + b[2] }' "$TMP/times")"
if [ "${cpu:-99}" -le 6 ]; then ok "单行大 JSON：CPU 时间 ${cpu} 秒，不超过 6 秒"; else bad "单行大 JSON：CPU 时间 ${cpu} 秒，超过 6 秒"; fi

eq "只读：跑完仓库没有任何改动" "" "$(gitc status --porcelain)"

# 大日志：10 万行普通日志夹 2000 次异常。按 CPU 时间判断，机器忙时不误报
awk 'BEGIN { while ((getline l < ARGV[1]) > 0) s = s l "\n"; for (i = 0; i < 2000; i++) { for (j = 0; j < 50; j++) print "2026-12-24 08:00:00.000 INFO [http-" j "] c.a.o.Api - GET /orders/" i " 200 " j "ms"; printf "%s", s } }' "$TMP/java.txt" > "$TMP/big"
"$BASH_BIN" -c 'bin/pdlc-stacktrace.sh --current --root "$1" "$2" > "$3"; times > "$4"' _ "$R" "$TMP/big" "$TMP/bigout" "$TMP/times"
has "大日志：次数对" '共 2000 次' "$(cat "$TMP/bigout")"
cpu="$(awk 'NR == 2 { split($1, a, /[ms]/); split($2, b, /[ms]/); printf "%d", a[1] * 60 + a[2] + b[1] * 60 + b[2] }' "$TMP/times")"
if [ "${cpu:-99}" -le 20 ]; then ok "大日志：CPU 时间 ${cpu} 秒，不超过 20 秒"; else bad "大日志：CPU 时间 ${cpu} 秒，超过 20 秒"; fi

echo ""
echo "Final: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
