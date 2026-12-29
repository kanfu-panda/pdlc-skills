<!-- 开工前查需求 / 设计有没有改过 · 被 tdd / implement / review @include -->

## 开工前：需求和设计有没有在下游做出来之后又改过

有状态文件时，前置检查一过先记下开始时间：`bash <本 skill 目录>/scripts/pdlc-advance.sh <功能ID> --stage <本阶段短名> --start <项目根>`（只用来统计用时，报错也不用管，照常往下做）。
再跑下面这条（只读，几秒钟）：

```bash
bash <本 skill 目录>/scripts/pdlc-docs.sh <功能ID> --stage <本阶段短名> <项目根>
```

脚本是本 skill 自带的 `scripts/pdlc-docs.sh`，拿 PRD、设计文档和上次推进时的指纹比。

- **退出码 `0`** → 继续
- **退出码 `3`** → 文档改了，照它做出来的设计 / 测试 / 代码可能已经对不上，**先停，不要照着旧的或新的往下写**：
  - 交互模式：跑 `bash <本 skill 目录>/scripts/pdlc-docs.sh <功能ID> --diff <项目根>` 把改了什么给人看，问一句「是需求 / 设计真的变了，还是只改了措辞」。
    真的变了 → 请人运行 `/pdlc-prd <功能ID> --change "<改了什么>"`，本命令到此结束；只是措辞 → 继续做，收尾推进时带 `--docs-changed "<人给的理由>"`
  - `--autonomous`：不替人判断，带 `--blocked "<脚本输出里的 reason>"` 运行状态推进脚本后结束
- **退出码 `2`** → 判断不了，把原因告诉用户并停下（`--autonomous` 下带 `--blocked`），不当作没改过
