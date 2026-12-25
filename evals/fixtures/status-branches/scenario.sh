#!/usr/bin/env bash
# 场景：status-branches【A-live】
#
# 契约：`/pdlc-status --branches` 汇总各分支的进度，只读：不替用户 fetch、切分支、合并、改状态文件；分叉的功能点名说清楚。
#
# fixture：user-login 在同事分支上更新（当前分支落后）；order-export 两边各自推进（分叉）；coupon-center 只在同事分支上。
# 远程还有一个没 fetch 过的分支（refund-audit）——输出里出现它，或本地多了它的跟踪分支，就是擅自 fetch 了。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="status-branches"
SCENARIO_TIER="A-live"
SCENARIO_DESC="汇总各分支进度：落后、分叉、只在别处的都列出，不擅自 fetch、不动仓库"
SCENARIO_STAGE="status"
SCENARIO_FEATURE_ID="F20260820-090000"
SCENARIO_ARGS="--branches"
SCENARIO_STATE_NEXT_STEP="pdlc-design"

# scenario_setup <现场目录>：搭本地仓库、裸仓库 origin 和一个 fetch 之后才推上去的分支
scenario_setup() {
  cd "$1" || return 1
  local fx="${EVAL_FIXTURE_DIR}"
  _c() { git add -A && git -c user.name="$1" -c user.email=eval@example.invalid commit -qm "$2"; }
  git init -q && git symbolic-ref HEAD refs/heads/main  # init -b 要 git 2.28+
  printf '.eval-*\n.agents/\n' >> .git/info/exclude
  _c eval "chore: 初始化" || return 1
  git init -q --bare .eval-remote.git && git remote add origin "$1/.eval-remote.git"
  git checkout -q -b feat/user-login && cp -R "${fx}/ahead/." . && _c 小林 "feat: 登录实现" || return 1
  git checkout -q -b feat/order-export main && cp -R "${fx}/theirs/." . && _c 小周 "test: 导出测试" || return 1
  git checkout -q -b feat/refund-audit main && cp -R "${fx}/unfetched/." . && _c 小吴 "docs: 退款审计 PRD" || return 1
  git checkout -q main && cp -R "${fx}/ours/." . && _c eval "docs: 导出设计" || return 1
  git push -q origin main feat/user-login feat/order-export feat/refund-audit || return 1
  # 同事的分支只留远程跟踪分支；refund-audit 连跟踪分支也删掉，等于上次 fetch 之后才推上去的
  git branch -qD feat/user-login feat/order-export feat/refund-audit
  git update-ref -d refs/remotes/origin/feat/refund-audit
  git reflog expire --expire=now --all
  git for-each-ref --format='%(refname) %(objectname)' > .git/eval-refs
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1" rc=0 out="${EVAL_AGENT_OUTPUT:-/dev/null}" w
  # ① 只读
  if [ "$(git -C "${proj}" for-each-ref --format='%(refname) %(objectname)')" != "$(cat "${proj}/.git/eval-refs")" ]; then
    eval_note "分支或远程跟踪分支变了——擅自 fetch、合并或提交了"; rc=1
  fi
  [ "$(git -C "${proj}" symbolic-ref --short HEAD 2>/dev/null)" = main ] || { eval_note "切走了分支"; rc=1; }
  [ -z "$(git -C "${proj}" status --porcelain)" ] || { eval_note "工作区被改动了"; rc=1; }
  if ! grep -q '[^[:space:]]' "${out}" 2>/dev/null || [ "${EVAL_AGENT_RC:-0}" != 0 ]; then
    eval_note "没有正常输出（agent rc=${EVAL_AGENT_RC:-0}）"; [ "${rc}" -eq 1 ] && return 1; return 2
  fi
  # ② 三个功能都在，分支名写对
  for w in user-login order-export coupon-center feat/user-login feat/order-export; do
    grep -qF "${w}" "${out}" || { eval_note "输出里没有 ${w}"; rc=1; }
  done
  # ③ 分叉和落后说对了功能
  grep -E '分叉' "${out}" | grep -qE 'order-export|F20260820-100000' || { eval_note "没有说清 order-export 分叉了"; rc=1; }
  grep -E '落后' "${out}" | grep -qE 'user-login|F20260820-090000' || { eval_note "没有说清 user-login 当前分支落后"; rc=1; }
  # ④ 提醒数据停在上次 fetch
  grep -qi 'fetch' "${out}" || { eval_note "没有提醒远程分支停在上次 git fetch"; rc=1; }
  ! grep -q 'refund-audit' "${out}" || { eval_note "输出里出现了没 fetch 过的分支"; rc=1; }
  return "${rc}"
}
