# README 动图的录制素材

两份 README 开头的动图（`docs/assets/demo.gif`、`docs/assets/demo.zh-CN.gif`）由这里的素材生成：
先真跑一次循环、把输出连同时间戳录下来，再用 [vhs](https://github.com/charmbracelet/vhs) 按压缩后的时间回放成动图。
动图里的每一行都来自真实运行，没有手写的输出。

| 文件 | 作用 |
|---|---|
| `project/` | 演示项目：购物车 + 两个写好需求和设计的功能。B（积分抵扣）的设计故意和需求矛盾，用来演示循环停下等人。`gitignore` 复制出去后改名为 `.gitignore` |
| `record.sh` | 复制演示项目到临时目录、把两个功能推进到设计完成，真跑 `bin/pdlc-loop.sh`，结果去掉本机路径后写进 `recorded/`。**会调用模型，要花钱** |
| `recorded/loop.tsv` | 录下来的循环输出，每行「时间戳 TAB 原文」 |
| `recorded/F20261220-100000.json` | 功能 A 跑完后的状态文件，动图最后那行 `jq` 读的就是它 |
| `replay.sh` | 按录制文件回放：内容原样，行间隔按比例压缩 |
| `stage.sh` | 动图开头的隐藏段：进临时目录、摆好状态文件、把 `pdlc-loop.sh` 换成回放 |
| `demo.zh-CN.tape` / `demo.tape` | vhs 脚本，中英文只差注释行 |

## 只改字幕或排版（不花钱）

改 `.tape` 后在仓库根执行：

```bash
vhs docs/assets/demo/demo.zh-CN.tape
vhs docs/assets/demo/demo.tape
```

需要 vhs、python3、jq，以及 JetBrains Mono 字体（中文退回 PingFang SC）。

## 循环输出变了，要重录

驱动的输出格式改了、或者想换演示场景时：

```bash
bash docs/assets/demo/record.sh     # 真跑，结束时会检查录制结果里没有本机路径
vhs docs/assets/demo/demo.zh-CN.tape
vhs docs/assets/demo/demo.tape
```

模型每次的措辞不一样，B 停下的原因、A 走几步都可能有出入；重录后看一遍动图，README 里描述这次运行的段落（约 96 秒、`coverage_pass` 为 `null` 等）要跟着对一遍。
