# 渲染：在仓库根执行 vhs docs/assets/demo/demo.zh-CN.tape（只回放 recorded/ 里的真实输出，不调模型）
Output docs/assets/demo.zh-CN.gif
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

Type "# 两个功能的需求和设计已写好，交给 AI 无人值守跑完：测试、实现、评审"
Enter
Type "pdlc-loop.sh F20261220-100000 F20261220-100500 --platform claude --parallel 2 --max-budget-usd 2"
Enter
Sleep 9s
Type "# 检查结果来自命令的退出码；null 是没配这项、判不出，不算通过"
Enter
Type "jq -c .last_phase_result.checks .worktrees/pdlc-loop/F20261220-100000/docs/.pdlc-state/F20261220-100000.json"
Enter
Sleep 1.5s
Type "# A 停在待发布，B 的需求和设计矛盾、停下等人；发布由人决定"
Enter
Sleep 5s
