#!/usr/bin/env bash
# 单元测试入口（test-commands.yml 的 unit 命令）：用标准库 unittest 跑 tests/test_*.py，任一失败即失败
set -u
cd "$(dirname "$0")/.." || exit 2
if [ -z "$(find tests -maxdepth 1 -name 'test_*.py' 2>/dev/null)" ]; then
  echo "没有找到测试（tests/test_*.py）" >&2
  exit 1
fi
exec python3 -m unittest discover -s tests -t . -p 'test_*.py'
