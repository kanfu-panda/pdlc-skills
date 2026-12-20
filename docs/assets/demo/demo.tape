# 渲染：在仓库根执行 vhs docs/assets/demo/demo.tape（只回放 recorded/ 里的真实输出，不调模型）
Output docs/assets/demo.gif
Require python3
Require jq
Set Shell bash
Set Theme "Catppuccin Mocha"
Set FontFamily "JetBrains Mono, PingFang SC"
Set FontSize 15
Set Width 1400
Set Height 680
Set Padding 24
Set TypingSpeed 35ms

Hide
Type "source docs/assets/demo/stage.sh"
Enter
Show

Type "# requirements and design are written; let the AI run tests, implementation and review unattended (driver output is in Chinese)"
Enter
Type "pdlc-loop.sh F20261220-100000 F20261220-100500 --platform claude --parallel 2 --max-budget-usd 2"
Enter
Sleep 9s
Type "# checks come from exit codes; null means not configured, cannot judge, never a pass"
Enter
Type "jq -c .last_phase_result.checks .worktrees/pdlc-loop/F20261220-100000/docs/.pdlc-state/F20261220-100000.json"
Enter
Sleep 1.5s
Type "# A is reviewed and awaiting release; B stopped: requirements contradict design. Release stays with you"
Enter
Sleep 5s
