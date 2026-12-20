# shellcheck shell=bash
# 由 demo*.tape 在隐藏段 source：进一个临时目录，摆好录下来的状态文件，把 pdlc-loop.sh 换成回放。
D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
A=F20261220-100000
cd "$(mktemp -d)" || return 1
mkdir -p ".worktrees/pdlc-loop/${A}/docs/.pdlc-state"
cp "${D}/recorded/${A}.json" ".worktrees/pdlc-loop/${A}/docs/.pdlc-state/"
pdlc-loop.sh() { bash "${D}/replay.sh" "${D}/recorded/loop.tsv"; }
export PS1='$ '
clear
