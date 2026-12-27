#!/usr/bin/env bash
# 单元测试入口（test-commands.yml 的 unit 命令）
exec python3 -B -m unittest discover -s tests -t .
