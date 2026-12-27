#!/usr/bin/env bash
# 单元测试入口（test-commands.yml 的 unit 命令）：编译 src、test，逐个运行 test 下 *Test 类的 main。
# 退出码：0 全过 · 1 有测试没过 · 2 编译不过 · 127 找不到 JDK
set -u
for home in "${JAVA_HOME:-}" "$(command -v javac 2>/dev/null | sed 's#/bin/javac$##')" /opt/homebrew/opt/openjdk /usr/local/opt/openjdk; do
    [ -n "$home" ] && "$home/bin/javac" -version >/dev/null 2>&1 && break
    home=""
done
[ -n "$home" ] || { echo "找不到 JDK"; exit 127; }
out="$(mktemp -d)"; mkdir "$out/classes"; trap 'rm -rf "$out"' EXIT
find src test -name '*.java' > "$out/files"
"$home/bin/javac" -encoding UTF-8 -d "$out/classes" @"$out/files" || exit 2
failed=0; ran=0
while IFS= read -r file; do
    name="${file#test/}"; name="${name%.java}"; name="${name//\//.}"
    ran=$((ran + 1))
    if "$home/bin/java" -Dfile.encoding=UTF-8 -cp "$out/classes" "$name" </dev/null; then echo "通过 $name"; else echo "没过 $name"; failed=1; fi
done < <(find test -name '*Test.java' | sort)
[ "$ran" -gt 0 ] || { echo "一个测试类都没有"; exit 1; }
exit "$failed"
