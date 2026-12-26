#!/usr/bin/env bash
# shellcheck disable=SC2016  # 单引号里的 $ 是 Java 内部类名、反引号是 Markdown
# Java 故障快照分析 bin/pdlc-jvm.sh 的回归测试：线程快照、线程 CPU、对象统计、内存溢出日志
#
# tests/fixtures/jvm/dumps.tar.gz 里都是真跑出来的输出（明文近 2 MB，插件会整仓装到用户机器上，所以打包）（eclipse-temurin 8 / 11 / 17 / 21，Linux 容器），文件名开头是 Java 版本；
# 造故障的程序在 tests/fixtures/jvm/src/ 与 src2/（HikariCP 4.0.3、HttpClient 4.5.14、Tomcat 10.1.34 是真组件）：
#   deadlock synchronized 死锁 · deadlock-juc ReentrantLock 死锁 · blocked 拿着锁调不返回的接口 · hikari 连接池借光
#   httppool HTTP 连接池借光 · nested 线程池里的任务等同一个池子 · cpu 死循环 · gc 堆快满反复回收 · histo 对象一直涨
#   idle / tomcat-idle 什么事都没有 · tomcat-busy 请求线程全被一把锁挡住 · oom-* 各种内存溢出 · virtual 虚拟线程导出
# 其它连接池（Druid、DBCP、Jedis、c3p0、Tomcat JDBC、HttpClient 5）本机没有，用改过栈帧的真实快照代替。
# 每条断言都用 /bin/bash（存在时）去跑脚本：它要在 macOS 自带的 bash 3.2 + BSD awk 下也对。
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1

pass=0
fail=0
BASH_BIN=bash
[ -x /bin/bash ] && BASH_BIN=/bin/bash
TMP="$(mktemp -d)"
done_=0
trap '[ "$done_" = 1 ] || cat "$TMP/stderr" >&3; rm -rf "$TMP"' EXIT
# 测试脚本自己报错（函数名写错之类）时那几条等于没跑：stderr 收起来，结尾有内容就算失败
exec 3>&2 2>"$TMP/stderr"

ok() { echo "  ✓ $1"; pass=$((pass + 1)); }
bad() { echo "  ✗ $1"; fail=$((fail + 1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1（期望「$2」，实际「$3」）"; fi; }
has() { case "$out" in *"$2"*) ok "$1" ;; *) bad "$1（输出里没有「$2」）"; printf '%s\n' "$out" | sed 's/^/      /' ;; esac; }
hasnt() { case "$out" in *"$2"*) bad "$1（输出里不该有「$2」）" ;; *) ok "$1" ;; esac; }

J="$SCRIPT_DIR/bin/pdlc-jvm.sh"
FX="$TMP/fx"
mkdir "$FX"; tar -xzf "$SCRIPT_DIR/tests/fixtures/jvm/dumps.tar.gz" -C "$FX" || { echo "素材解不开" >&3; exit 1; }
cp -R "$SCRIPT_DIR/tests/fixtures/jvm/src" "$SCRIPT_DIR/tests/fixtures/jvm/src2" "$FX/"
P="$TMP/proj"
D=src/main/java/com/example/shop
mkdir -p "$P/$D"; cp "$FX"/src/*.java "$P/$D/"
G() { git -C "$P" -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
mkdir -p "$P/src/main/java/com/acme"; cp "$FX"/src2/*.java "$P/src/main/java/com/acme/"
G init -q; G add -A; G commit -qm s; G tag v1
# run <说明> <期望退出码> <参数…>：不带 / 的文件名取自素材目录
run() {
    local name="$1" want="$2" a args=(); shift 2
    for a in "$@"; do case "$a" in [0-9]*-*) args+=("$FX/$a") ;; *) args+=("$a") ;; esac; done
    out="$("$BASH_BIN" "$J" --root "$P" "${args[@]}" 2>"$TMP/err")"; rc=$?
    eq "$name → 退出 $want" "$want" "$rc"
}

echo "Test: 死锁"
for v in 8 17 21; do
    run "Java $v synchronized 死锁，一份快照就够" 1 --current $v-deadlock.1
    has "  点名两个线程" "「http-nio-8080-exec-1」 $D/Lab.java:29"; has "  另一个的位置" "$D/Lab.java:30"
    hasnt "  不再当成普通的锁等待重复报" "等同一把锁"
done
for v in 8 11; do run "Java $v ReentrantLock 死锁" 1 --current $v-deadlock-juc.1; has "  位置" "「pay-1」 $D/Lab.java:31"; done
run "同一个死锁出现在两份快照里" 1 --current 8-deadlock.1 8-deadlock-juc.1
sed 's/12:39:44/12:39:54/' "$FX/8-deadlock.1" > "$TMP/dl2"
run "隔 10 秒还是那个死锁" 1 "$FX/8-deadlock.1" "$TMP/dl2"; eq "  只报一次" 1 "$(grep -c '⛔ 死锁' <<< "$out")"

echo "Test: 拿着锁不放"
run "Java 8 三份快照" 1 --current 8-blocked.1 8-blocked.2 8-blocked.3
has "  几个线程在等" "锁一直没放：3 个线程在等，3 份快照都这样"
has "  谁拿着、在干什么" "拿着锁的是「http-nio-8080-exec-1」 $D/Lab.java:36，它等网络对端返回数据"
has "  等锁的位置" "等锁的位置：$D/Lab.java:44"
hasnt "  拿锁的线程不在「停在同一处」里再报一遍" "停在同一处：3"
has "  线程池没有空闲的" "http-nio-N-exec-N：4 个线程全在忙"
has "  附上那一行代码" "\`static void syncStock()"
run "只有一份 → 不下「一直」的结论" 3 --current 8-blocked.1
has "  说的是这一刻" "这一刻有 3 个线程在等同一把锁"; hasnt "  不说一直" "一直没放"; has "  让人再导" "只有一份能用"
run "kill -3 打进日志的" 3 --current 21-blocked.log; has "  照样读得出" "3 个线程在等同一把锁"
run "Tomcat 请求线程全被挡住" 1 --current 21-tomcat-busy.1 21-tomcat-busy.2
has "  拿着锁在睡觉" "$D/Web.java:14，它在 Thread.sleep"; has "  请求线程没有空闲" "http-nio-N-exec-N：4 个线程全在忙"
sed 's/12:39:47/12:39:49/; s/"http-nio-8080-exec-1"/"http-nio-8080-exec-X"/; s/"http-nio-8080-exec-2"/"http-nio-8080-exec-1"/; s/exec-X/exec-2/' "$FX/8-blocked.2" \
    | awk '/^"http-nio-8080-exec-1"/ { sub(/tid=[^ ]*/, "tid=" T1) } /^"http-nio-8080-exec-2"/ { sub(/tid=[^ ]*/, "tid=" T2) } 1' \
        T1="$(sed -n 's/^"http-nio-8080-exec-1".* tid=\([^ ]*\).*/\1/p' "$FX/8-blocked.1")" T2="$(sed -n 's/^"http-nio-8080-exec-2".* tid=\([^ ]*\).*/\1/p' "$FX/8-blocked.1")" > "$TMP/churn"
run "每份快照拿锁的人都不一样 → 是抢锁，不是卡死" 1 --current 8-blocked.1 "$TMP/churn"
has "  说清是锁太热" "抢锁"; hasnt "  不说一直没放" "一直没放"
sed 's/- locked <0x[0-9a-f]*> (a java.lang.Object)/- x/' "$FX/8-blocked.1" > "$TMP/noowner"
run "看不到谁拿着锁" 3 --current "$TMP/noowner"; has "  如实说" "看不到谁拿着这把锁"

echo "Test: 连接池"
run "HikariCP 借光（Java 21）" 1 --current 21-hikari.1 21-hikari.2 21-hikari.3
has "  认出来" "等数据库连接池（HikariCP）借连接：3 份快照里都有人在等，最多 4 个线程"
has "  借连接的位置" "在等的位置：$D/OrderDao.java:23"
has "  拿着连接去调接口的" "$D/OrderDao.java:31，等 HTTP 接口返回"
has "  拿着连接在睡的，不归进「多半正常」" "- 1 个线程：$D/OrderDao.java:20，在 Thread.sleep"; hasnt "  没有那一节" "多半正常"
run "HikariCP 借光（Java 17）" 1 --current 17-hikari.1 17-hikari.2; has "  认出来" "（HikariCP）借连接"
run "HTTP 客户端连接池借光" 1 --current 21-httppool.1 21-httppool.2; has "  认出来" "等 HTTP 客户端连接池借连接"; has "  占着连接的" "2 个线程：$D/OrderDao.java:31，等 HTTP 接口返回"
swap() { # 把 Hikari 的栈帧换成别的池子
    for i in 1 2; do awk -v fr="$1" '/com\.zaxxer\.hikari/ { if (!d) { n = split(fr, a, ";"); for (k = 1; k <= n; k++) print "\tat " a[k] "(X.java:1)"; d = 1 } next } /^"/ { d = 0 } /SynchronousQueue|LinkedTransferQueue/ { next } 1' "$FX/17-hikari.$i" > "$TMP/pool.$i"; done
}
AW='java.util.concurrent.locks.AbstractQueuedSynchronizer$ConditionObject.awaitNanos'
while IFS='|' read -r label frames want; do
    swap "$frames"; run "$label" 1 --current "$TMP/pool.1" "$TMP/pool.2"; has "  认出来" "$want"
done <<POOLS
Druid（有超时）|$AW;com.alibaba.druid.pool.DruidDataSource.pollLast;com.alibaba.druid.pool.DruidDataSource.getConnectionInternal|（Druid）
Druid（一直等）|$AW;com.alibaba.druid.pool.DruidDataSource.takeLast|（Druid）
DBCP 2|$AW;org.apache.commons.pool2.impl.LinkedBlockingDeque.pollFirst;org.apache.commons.pool2.impl.GenericObjectPool.borrowObject;org.apache.commons.dbcp2.PoolingDataSource.getConnection|（DBCP）
Jedis|$AW;org.apache.commons.pool2.impl.LinkedBlockingDeque.takeFirst;org.apache.commons.pool2.impl.GenericObjectPool.borrowObject;redis.clients.jedis.JedisPool.getResource|Redis 连接池（Jedis）
Tomcat JDBC|$AW;org.apache.tomcat.jdbc.pool.FairBlockingQueue.poll;org.apache.tomcat.jdbc.pool.ConnectionPool.borrowConnection|（Tomcat JDBC）
c3p0|java.lang.Object.wait;com.mchange.v2.resourcepool.BasicResourcePool.awaitAvailable|（c3p0）
HttpClient 5|$AW;org.apache.hc.core5.pool.StrictConnPool\$1.get;org.apache.hc.client5.http.impl.io.PoolingHttpClientConnectionManager\$2.get|等 HTTP 客户端连接池
POOLS

echo "Test: 自己等自己"
for v in 8 17; do run "Java $v 任务等同一个线程池里的任务" 1 --current $v-nested.1 $v-nested.2; has "  位置和原因" "$D/OrderDao.java:36，等别的任务做完"; has "  提示可能是自己等自己" "自己等自己"; done

echo "Test: CPU"
run "Java 8 靠 top（线程号是十六进制）" 1 --current 8-cpu.1 8-cpu.2 8-cpu.top.1 8-cpu.top.2
has "  点名线程和位置" "「report-1」：$D/Lab.java:51（2/2）"; has "  来自 top" "来自 top"; hasnt "  不在「停在同一处」里重复" "停在同一处"
run "Java 21 不给 top 也算得出" 1 --current 21-cpu.1 21-cpu.2; has "  点名" "「report-2」：$D/Lab.java:51（2/2）"; has "  来源" "快照自带的累计 CPU 时间"
run "垃圾回收占 CPU（top）" 1 --current 8-gc.1 8-gc.2 8-gc.top.1; has "  说是内存不够" "垃圾回收占了"
run "垃圾回收占 CPU（快照自带）" 1 --current 21-gc.1 21-gc.2; has "  说是内存不够" "垃圾回收占了"
awk '{ if ($1 ~ /^[0-9]+$/) $1 = $1 + 70000 } 1' "$FX/8-cpu.top.1" > "$TMP/host.top"
cp "$FX/11-idle.1" "$TMP/i1"; cp "$FX/11-idle.2" "$TMP/i2"
run "top 在宿主机上导的，线程号对不上" 3 --current "$TMP/i1" "$TMP/i2" "$TMP/host.top"; has "  说清原因" "一个都对不上"; hasnt "  不瞎指线程" "最耗 CPU 的线程（"
run "只有 top 没有快照" 1 --current 8-cpu.top.1; has "  说缺什么" "没有线程快照"
sed 's/^  PID USER .*/进程号 USER      PR  NI    VIRT    RES    SHR    %CPU  %MEM     TIME+ COMMAND/; s/^ *348 \(.*\)81\.8/348 \181,8/' "$FX/8-cpu.top.1" > "$TMP/zh.top"
run "中文界面的 top（表头错列）" 1 --current 8-cpu.1 "$TMP/zh.top"; has "  照样读对" "「report-1」"
{ echo "    TID %CPU COMMAND"; awk '/^"report-/ { match($0, /nid=0x[0-9a-f]+/); print substr($0, RSTART + 6, RLENGTH - 6) }' "$FX/8-cpu.1" | while read -r h; do echo "    $((16#$h)) 97.5 java"; done; } > "$TMP/ps.txt"
run "ps -L 的输出" 1 --current 8-cpu.1 "$TMP/ps.txt"; has "  读对" "98%「report-"; has "  说明是平均值" "平均值"

{ echo "  PID  PPID USER     STAT   VSZ %VSZ CPU %CPU COMMAND"; echo "  133     1 root     S    2533m  31%   1  30% {http-nio} java -jar app.jar"; } > "$TMP/bb1"; cat "$TMP/bb1" "$TMP/bb1" > "$TMP/bb.top"
run "BusyBox 的 top 刷了两屏" 3 "$TMP/bb.top"; has "  不把两屏加起来" "- 30%"
mkdir "$TMP/a" "$TMP/b"; cp "$FX/8-cpu.top.1" "$TMP/a/top.txt"; cp "$FX/8-cpu.top.1" "$TMP/b/top.txt"; sed -i.bak 's/81\.8/10.0/; s/ [0-9][0-9]\.[0-9]   0\.4/ 20.0   0.4/' "$TMP/b/top.txt"
run "两个目录里同名的 top" 3 --current 8-cpu.1 "$TMP/a/top.txt" "$TMP/b/top.txt"; has "  两份都算，取平均" "- 4"

echo "Test: 对象统计"
for v in 8 21; do awk '{ $2 = $2 * 2; $3 = $3 * 2; if ($1 == "num") print " num     #instances         #bytes  class name"; else print } /^Total/ { }' "$FX/$v-leak.2" | sed 's/^Total \([0-9]*\) \([0-9]*\).*/Total \1 \2/' > "$TMP/$v.3"
    run "Java $v 三份一直涨" 1 --live --current $v-leak.1 $v-leak.2 "$TMP/$v.3"; has "  点名项目里的类" 'com.example.shop.Lab$OrderLine ← 项目里的类'; has "  给出涨了多少" "- 涨 "; hasnt "  数组写成人看得懂的" "[C"; done
run "总量涨得少、但项目里的类一直在涨" 1 --live --current 17-leak5.1 17-leak5.2 17-leak5.3; has "  点名" 'com.acme.S4$Row'
run "同样的文件没说带 :live → 不下结论" 3 --current 17-leak5.1 17-leak5.2 17-leak5.3; has "  照样点名" 'com.acme.S4$Row'
run "只有一份" 3 --current 8-leak.1; has "  说清看不出谁在涨" "看不出谁在涨"
run "两份一样 → 没涨" 0 --current 8-leak.1 "$FX/8-leak.1"; has "  说没涨" "没有明显增长"
run "顺序给反了" 0 --current 8-leak.2 8-leak.1; has "  提醒" "顺序给反了"
grep -v '^Total' "$FX/8-leak.1" | head -8 > "$TMP/h1"; grep -v '^Total' "$FX/8-leak.2" | head -8 > "$TMP/h2"
run "被截断的统计" 3 --current "$TMP/h1" "$TMP/h2"; has "  说明只算列出来的" "只算列出来的"

echo "Test: 内存溢出"
while IFS='|' read -r k want line; do for v in 8 21; do
    run "Java $v $k" 1 --current "$v-oom-$k.log"; has "  认出是哪一种" "$want"; [ -z "$line" ] || has "  位置" "$D/Lab.java:${line}（1 次）"
done; done <<'OOM'
direct|堆外直接内存不够|72
meta|类的元空间不够|76
thread|建不出新线程|73
array|一次要的数组太大|71
OOM
run "读太大的文件" 1 --current 17-oom-file.log; has "  认出" "一次要的数组太大"
run "压缩类空间" 1 --current 17-oom-ccs.log; has "  该调的参数" "CompressedClassSpaceSize"
run "同一次溢出打了两行" 1 --current 17-oom-list.log; has "  不说成 2 次" "出现 2 行，同一次溢出可能打多行"
echo 'io.netty.util.internal.OutOfDirectMemoryError: failed to allocate 16777216 byte(s) of direct memory (used: 1, max: 2)' > "$TMP/netty"; run "Netty 堆外内存" 1 "$TMP/netty"; has "  认出" "堆外直接内存不够"
run "Java 8 堆" 1 --current 8-oom-heap.log; has "  认出" "堆内存不够"; has "  位置" "$D/Lab.java:70"
run "Java 21 堆满到连堆栈都打不出" 1 --current 21-oom-heap.log; has "  不猜是哪一种" "没写是哪一种"
awk '{ gsub(/\t/, "\\t"); s = s (NR > 1 ? "\\n" : "") $0 } END { print "{\"level\":\"ERROR\",\"stack_trace\":\"" s "\"}" }' "$FX/8-oom-meta.log" > "$TMP/json.log"
run "一行一条的 JSON 日志" 1 --current "$TMP/json.log"; has "  位置" "$D/Lab.java:76"
echo 'java.lang.OutOfMemoryError: GC overhead limit exceeded' > "$TMP/gco"; run "GC overhead limit" 1 "$TMP/gco"; has "  认出" "几乎全部时间都在回收"

echo "Test: 请求线程停住了，停在哪都要报"
for x in 17-take 17-objwait 21-sleep; do run "请求线程全停住（${x#*-}）" 1 --current $x.1 $x.2; has "  算停住" "🟠 停在同一处"; hasnt "  结尾不说没看到" "没看到死锁"; done
for v in 8 17; do run "Java $v 两个类的静态初始化互相等" 1 --current $v-clinit.1 $v-clinit.2; has "  说清原因" "静态初始化"; done
for v in 8 21; do run "Java $v 卡在本地调用里、不耗 CPU" 1 --current $v-fifo.1 $v-fifo.2; has "  点名" "停在同一处"; done
run "主线程卡在等网络" 1 --current 17-mainhang.1 17-mainhang.2; has "  点名" "（main）"
for v in 8 21; do run "Java $v 定时任务卡死" 1 --current $v-timerhang.1 $v-timerhang.2; has "  点名" "job-timer"; done
run "虚拟线程全卡住：jstack 里看不到" 3 --current 21-vt.1 21-vt.2; has "  说清" "虚拟线程"

run "公共 jar 里的代码占满线程池" 1 --current 17-libpool.1 17-libpool.2; has "  点名" "biz-executor-"
run "项目类名里带 LongPolling" 1 --current 17-longpoll.1 17-longpoll.2; has "  点名" "http-nio-8080-exec-"
run "请求线程卡在 UDP 接收" 1 --current 17-requdp.1 17-requdp.2
run "请求线程卡在 select" 1 --current 17-reqsel.1 17-reqsel.2
run "事件循环线程被阻塞" 1 --current 17-evtake.1 17-evtake.2; has "  说清" "事件循环"
run "请求线程在轮询一个等不到的结果" 3 --current 17-pollreq.1 17-pollreq.2; hasnt "  不说不是卡死" "不是卡死"; has "  说出这种可能" "等不到的结果"
run "定时任务卡在等通知" 3 --current 17-schedcond.1 17-schedcond.2; has "  说清" "定时任务"
run "异步任务全卡在等队列" 3 --current 17-asynctake.1 17-asynctake.2
run "Java 11 自带的 HttpClient" 1 --current 21-jhttp.1 21-jhttp.2; has "  原因说对" "等 HTTP 接口返回"; hasnt "  不说自己等自己" "自己等自己"
for v in 8 17; do run "Java $v 类初始化慢，不是死锁" 1 --current $v-clslow.1 $v-clslow.2; has "  指出谁在初始化" "正在初始化的是「"; hasnt "  不说死锁" "死锁，JVM"; done

echo "Test: --root 给错了，不能静悄悄漏掉"
mkdir "$TMP/none"; out="$("$BASH_BIN" "$J" --root "$TMP/none" "$FX/21-nodigit.1" "$FX/21-nodigit.2")"; eq "没有一行对得上 → 照样按原始栈帧报" 1 "$?"
has "  点名线程" "order-sync"; has "  提醒 --root" "--root"
run "--root 对的时候" 1 --current 21-nodigit.1 21-nodigit.2; has "  点名" "order-sync"; hasnt "  不提醒" "--root"

echo "Test: 正常的服务不能报成有问题"
run "完整的对象统计里本来就有 OutOfMemoryError 这个类" 0 --current 17-histo.1 17-histo.2; hasnt "  不当成内存溢出" "内存溢出"
for v in 8 17; do run "Java $v 接了 JMX 监控" 0 --current $v-jmx.1 $v-jmx.2; hasnt "  不报" "🟠"; done
run "第三方库收消息的长连接" 0 --current 17-lib.1 17-lib.2
run "正常繁忙（Java 11 起看得出 CPU 在走）" 3 --current 17-busy.1 17-busy.2; has "  说是反复做同一件事" "在反复做同一件事"; hasnt "  不说停住" "🟠"
run "正常繁忙（Java 8 分不清）" 1 --current 8-busy.1 8-busy.2; has "  如实说分不清" "Java 8 的快照没有 CPU 时间"
run "后台线程在等信号量" 0 --current 17-semsignal.1 17-semsignal.2; hasnt "  不说锁没放" "锁一直没放"; hasnt "  不建议 -l" "jstack -l 再导"
run "UDP 接收" 0 --current 8-udp.1 8-udp.2
run "旧式线程池空闲" 0 --current 17-quartz.1 17-quartz.2; hasnt "  不说全在忙" "全在忙"
run "名字像请求线程的后台线程" 0 --current 17-httpname.1 17-httpname.2
run "后台线程每秒查一次" 0 --current 17-okpoll.1 17-okpoll.2
run "后台线程等通知" 0 --current 17-okcond.1 17-okcond.2
run "三份连涨，但可能只是还没回收" 3 --current 17-young.1 17-young.2 17-young.3; hasnt "  不报红" "🔴"; has "  说清" "还没回收"
run "对象统计两份之间波动" 3 --current 17-nolive.2 17-nolive.3; has "  让人再导一份" "两份分不清"; hasnt "  不报红" "🔴"

echo "Test: 不能指错人"
for v in 8 17; do run "Java $v 真正拿着锁的在睡觉，别人在 wait" 1 --current $v-wo2.1 $v-wo2.2; has "  指对人" "拿着锁的是「syncer」"; hasnt "  不指等通知的" "拿着锁的是「consumer"; done
for v in 8 17; do run "Java $v 拿着两把锁、只放开一把去等" 1 --current $v-lockout.1 $v-lockout.2; has "  指对持有者" "「http-nio-8080-exec-1」"; hasnt "  不说看不到" "看不到谁拿着"; has "  说清为什么没放" "只放开它等的那一把"; done
run "StampedLock 不记录持有者" 1 --current 17-stamped.1 17-stamped.2; hasnt "  不建议 -l" "带 -l 再导"
run "死锁双方同名" 1 --current 17-samename.1; has "  一个" "S.java:20"; has "  另一个" "S.java:21"
run "不带 -l 的热锁，持有者一直在换" 1 --current 17-fairlock.log; hasnt "  不断言没放" "锁一直没放"; has "  说分不清" "分不清"
run "数据库连不上，一条连接都没有" 1 --current 21-nodb.1 21-nodb.2; has "  提醒先查数据库" "连不上数据库"
run "同一个进程、线程突然多了（原来那几个也没动）" 1 --current 17-grow.1 17-grow.2; hasnt "  不说是别的进程" "不像同一个进程"; has "  说线程在涨" "线程数在涨"

echo "Test: 没事就说没事"
run "Java 11 空闲" 0 --current 11-idle.1 11-idle.2; has "  说清只代表这几秒" "只说明导出的这几秒里没有"; hasnt "  JVM 自己的线程不算卡住" "🔴"; hasnt "  空闲线程不算全忙" "没有空闲线程"
run "Tomcat 空闲" 0 --current 21-tomcat-idle.1 21-tomcat-idle.2; hasnt "  不报" "🔴"; hasnt "  接收线程不算卡住" "Acceptor"

echo "Test: 文件不完整、认不出 → 无法判定，不说没问题"
sed '/^JNI global ref/,$d' "$FX/11-idle.2" > "$TMP/cut"; run "快照被截断" 3 --current 11-idle.1 "$TMP/cut"; has "  点名" "cut 不完整"; hasnt "  不说没看到" "没看到死锁"
head -3 "$FX/8-deadlock.1" > "$TMP/headonly"; run "只有快照开头" 3 "$TMP/headonly"; has "  说一个线程都没读到" "一个线程都没读到"
run "只有一份空闲快照" 3 --current 11-idle.1
run "虚拟线程导出（文本）" 3 21-virtual.txt; has "  说清" "没有锁和状态"
run "虚拟线程导出（JSON）" 3 21-virtual.json; has "  说清" "没有锁和状态"
: > "$TMP/empty"; run "空文件" 3 "$TMP/empty"; has "  说多半导出失败" "导出命令没执行成功"
echo '38: No such process' > "$TMP/noproc"; run "导出失败的提示" 3 "$TMP/noproc"; has "  原样给出" "No such process"
echo 'hello' > "$TMP/junk"; run "无关文件" 3 "$TMP/junk"; has "  点名" "junk 认不出"
printf 'JAVA PROFILE 1.0.2\0\0\0' > "$TMP/heap.hprof"; run "完整内存转储" 3 "$TMP/heap.hprof"; has "  不读" "完整内存转储，这里不读"
printf 'Thread 12: (state = BLOCKED)\n - java.lang.Object.wait(long) @bci=0 (Interpreted frame)\n' > "$TMP/jf"; run "jstack -F" 3 "$TMP/jf"; has "  说清" "jstack -F"
printf '0SECTION       TITLE subcomponent dump routine\nNULL           ====\n' > "$TMP/j9"; run "OpenJ9 javacore" 3 "$TMP/j9"; has "  说清" "OpenJ9"
sed 's/^/[app-1] /' "$FX/8-deadlock.1" > "$TMP/pfx"; run "认不出的行前缀" 3 "$TMP/pfx"; has "  说清" "认不出的前缀"
run "有问题的同时有文件读不了 → 仍报问题" 1 --current 8-deadlock.1 "$TMP/junk"; has "  也列出没读的" "junk 认不出"
run "两份来自不同进程" 3 --current 8-blocked.1 21-blocked.log; has "  说清" "不像同一个进程"
run "同一份给了两遍" 3 --current 8-blocked.1 "$FX/8-blocked.1"; has "  只算一次" "同一份快照，只算一次"
sed 's/2026-12-26 12:39:47/2026-12-28 12:39:49/' "$FX/8-blocked.2" > "$TMP/days"; run "隔了两天" 1 --current 8-blocked.1 "$TMP/days"; has "  间隔算对" "前后隔 172805 秒"
sed 's/12:39:47/12:39:45/' "$FX/8-blocked.2" > "$TMP/near"; run "两份只隔 1 秒" 3 --current 8-blocked.1 "$TMP/near"; has "  说太近" "太近了"

echo "Test: 各种包装"
same() { has "  照样读对" "锁一直没放：3 个线程在等"; }
for i in 1 2; do f="$FX/8-blocked.$i"
    sed 's/^/2026-12-26T12:39:44.123456789Z stdout F /' "$f" > "$TMP/cri.$i"; sed 's/^/2026-12-26T12:39:44.123456789Z /' "$f" > "$TMP/ts.$i"; sed 's/^/order-1  | /' "$f" > "$TMP/compose.$i"
    sed 's/$/\r/' "$f" > "$TMP/crlf.$i"; gzip -c "$f" > "$TMP/z.$i.gz"; { printf '\377\376'; iconv -f UTF-8 -t UTF-16LE "$f"; } > "$TMP/u16.$i"
    awk '{ gsub(/"/, "\\\""); gsub(/\t/, "\\t"); gsub(/</, "\\u003c"); print "{\"log\":\"" $0 "\\n\",\"stream\":\"stdout\",\"time\":\"2026-12-26T12:39:44Z\"}" }' "$f" > "$TMP/docker.$i"
done
run "Kubernetes 日志" 1 --current "$TMP/cri.1" "$TMP/cri.2"; same
run "带时间戳的日志" 1 --current "$TMP/ts.1" "$TMP/ts.2"; same
run "docker compose 日志" 1 --current "$TMP/compose.1" "$TMP/compose.2"; same
run "docker json-file" 1 --current "$TMP/docker.1" "$TMP/docker.2"; same
run "Windows 换行" 1 --current "$TMP/crlf.1" "$TMP/crlf.2"; same
run "PowerShell 的 UTF-16" 1 --current "$TMP/u16.1" "$TMP/u16.2"; same
run "gzip" 1 --current "$TMP/z.1.gz" "$TMP/z.2.gz"; same
cat "$FX/8-blocked.1" "$FX/8-blocked.2" > "$TMP/two"; run "两份在同一个文件里" 1 --current "$TMP/two"; same
run "给的顺序反了" 1 --current 8-blocked.3 8-blocked.1; same
sed 's/"http-nio-8080-exec-1"/"job "a" #9"/' "$FX/8-blocked.1" > "$TMP/q"; run "线程名里有引号" 3 --current "$TMP/q"; has "  名字完整" '「job "a" #9」'

echo "Test: 对照代码"
run "没说版本" 1 8-deadlock.1; has "  提醒行号没核实" "行号没核实"
run "--rev" 1 --rev v1 8-deadlock.1; has "  对照的版本" "对照 v1"; hasnt "  不再说没核实" "没核实"
for i in 1 2 3 4 5 6 7 8 9 10; do echo "// 新加的行 $i"; done | cat - "$FX/src/Lab.java" > "$P/$D/Lab.java"
run "工作区改过了" 1 --current 8-deadlock.1; has "  对不上的说出来" "行号对不上这个版本"
run "工作区改过、按发布版本对照" 1 --rev v1 8-deadlock.1; hasnt "  对得上" "行号对不上"
mkdir -p "$P/b/com/example/shop"; cp "$FX/src/Lab.java" "$P/b/com/example/shop/"; run "多模块里有同包同名的文件" 1 --current 8-deadlock.1; has "  说出来" "2 个同包同名"
out="$("$BASH_BIN" "$J" --root "$TMP/none" "$FX/8-deadlock.1" 2>/dev/null)"; eq "不是 Java 项目、也不是 git 仓库 → 照样认出死锁" 1 "$?"; has "  给出原始栈帧" "com.example.shop.Lab.createOrder(Lab.java:29)"
mkdir -p "$TMP/kt/src/main/kotlin/shop"; echo x > "$TMP/kt/src/main/kotlin/shop/Lab.kt"; sed 's/Lab\.java/Lab.kt/' "$FX/8-deadlock.1" > "$TMP/ktd"
out="$("$BASH_BIN" "$J" --root "$TMP/kt" "$TMP/ktd" 2>/dev/null)"; has "Kotlin 目录省掉公共包名" "src/main/kotlin/shop/Lab.kt:29"

echo "Test: 参数与只读"
bad2() { local n="$1"; shift; "$BASH_BIN" "$J" "$@" >/dev/null 2>&1; eq "$n → 2" 2 "$?"; }
bad2 "没给文件"; bad2 "文件不存在" /nope; bad2 "未知参数" --x a; bad2 "--rev 和 --current 一起给" --rev v1 --current "$FX/8-deadlock.1"
bad2 "版本不存在" --root "$P" --rev nope "$FX/8-deadlock.1"; bad2 "--top 不是数字" --top a "$FX/8-deadlock.1"; bad2 "目录不存在" --root /nope "$FX/8-deadlock.1"
out="$("$BASH_BIN" "$J" --how)"; eq "--how → 0" 0 "$?"; has "  有线程快照命令" "jstack -l"; has "  说明会停顿" "服务会停顿"; has "  没有 jstack 时的办法" "kill -3"; has "  -Xrs 的风险" "-Xrs"
before="$(cd "$P" && find . -type f -not -path './.git/*' -exec cksum {} + | sort)"; run "再跑一次" 1 --current 8-deadlock.1
eq "不改项目里的文件" "$before" "$(cd "$P" && find . -type f -not -path './.git/*' -exec cksum {} + | sort)"
eq "素材里没有认不出的分隔符残留" 0 "$(printf '%s' "$out" | tr -dc '\001\037' | wc -c | tr -d ' ')"

echo ""
echo "Result: $pass passed, $fail failed"
done_=1; exec 2>&3
if [ -s "$TMP/stderr" ]; then echo "  ✗ 测试脚本自己报了错，有的测试可能没真的跑：" >&2; head -n 20 "$TMP/stderr" >&2; exit 1; fi
[ "$fail" -eq 0 ]
