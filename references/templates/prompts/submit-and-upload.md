<!-- 提交过程与文件上传 · pdlc-review 按需读（`references/submit-and-upload.md`） -->

## 提交与上传检查：答复没回来、中途关闭、解码后的内存、登录检查的先后

正常点一遍看不出问题：网络总是通的、没人在转圈时关窗口、测试图片都很小。涉及钱的提交和所有上传，下面对应的一节**必查**。
在**本次改动的文件**里搜一遍，每个命中写 `文件:行` 和判定；搜不到不等于没有，封装过的表单和上传组件要顺着看进去。

```bash
# 提交表单、弹窗
grep -rnE '@submit|onSubmit|handleSubmit|<(el-|a-|n-|v-)?([dD]ialog|[mM]odal|[dD]rawer)' --include='*.vue' --include='*.tsx' --include='*.jsx' --include='*.svelte' --include='*.html' <目录>
# 收文件、解码图片、解压
grep -rnE 'MultipartFile|ImageIO\.read|Zip(Input|Archive)|XSSFWorkbook|WorkbookFactory|UploadFile|(FILES|files)\[|Image\.open|zipfile|tarfile|ParseMultipartForm|FormFile\(|image\.Decode|io\.ReadAll|zip\.NewReader|Multipart|load_from_memory|multer|busboy|sharp\(|JSZip' --include='*.java' --include='*.kt' --include='*.py' --include='*.go' --include='*.rs' --include='*.ts' --include='*.js' --include='*.mjs' <目录>
```

### 提交：没得到答复

超时、断网、页面切走，都是没得到答复。没得到答复**不等于失败**，对方可能已经处理成功：

- 界面不能写「失败，请重试」，要写「结果还没确认」，并去查一次结果
- 重试带**同一个**幂等键。键在用户打开表单或确认下单时生成，这笔有了确定结果才换；每点一次生成一个新的，等于没有
- 服务端认这个键：重复的请求返回第一次的结果，不是再做一遍

### 提交中关闭弹窗

- 请求还没回来时，关闭按钮、点遮罩、Esc、浏览器后退都算关闭。要么这段时间不让关，要么关了以后结果照样提示、列表照样刷新
- 关掉再打开、再提交，不能变成两笔：上一笔没有确定结果之前，沿用原来的幂等键
- 上一次请求迟到的答复，不能写进新打开的表单

测试：让接口延迟返回，提交后关闭、重新打开再提交，断言只生效一笔；再让接口超时，断言界面没有说「失败」。

### 上传：先验登录和权限，再读请求体

没登录的人也能让服务器收下整个大文件，内存、磁盘和带宽就被占满。几处容易以为拦住了、其实没有的：

| 技术栈 | 容易错的地方 |
|---|---|
| Java · Spring MVC | 文件在拦截器（`HandlerInterceptor`）**之前**就解析完了；登录检查要放在过滤器里（Spring Security 就是），或开 `spring.servlet.multipart.resolve-lazily` |
| Python · FastAPI | 参数里有 `UploadFile` 时，请求体在 `Depends` 的登录检查**之前**就收完了；放到中间件里查 |
| Node · Express | `multer`、`express.json()` 写在登录检查前面，就先收后查；看注册顺序 |
| Go | `ParseMultipartForm(n)` 的 `n` 只是放在内存里的上限，超出的写进磁盘，**不是总大小限制**；用 `http.MaxBytesReader` |

- 大小按**实际读到的字节**限制，不只看 `Content-Length`（分块传输时没有这个头，也可以乱写）

测试：不带登录信息传一个大文件，断言返回 401，且处理上传的代码没有执行到。

### 解码后的内存

文件大小不等于占用的内存，压缩过的内容解开后可以大几百倍：

- **图片**：解码后约占 宽 × 高 × 4 字节，1 万 × 1 万像素就是 400 MB，文件本身可能不到 1 MB。先只读文件头拿到宽高，超过上限就拒绝，再解码
  （Java `ImageReader.getWidth`、Go `image.DecodeConfig`；Python Pillow 超过 `MAX_IMAGE_PIXELS` 默认只是**警告**，超过两倍才报错）
- **压缩包，以及 xlsx、docx**（本身就是压缩包）：限制解开后的总字节数和文件个数，边解边数，不信文件里自己写的大小；带 gzip 的请求体同样按解开后算
- 乘上同时上传的人数再和服务内存比；大文件用流式处理，不整个读进内存

测试：传一张文件很小、像素超限的图片，断言被拒绝。

### 怎么处理

- **自动修复**（改完重跑测试）：提交中禁用关闭和再次提交；幂等键从「每次点击生成」改成「打开表单时生成」；项目里已有同类上限可以沿用的大小、像素限制
- **需人工处理**：没有可参照的上限值（报告里给建议值和依据）；登录检查挪位置会影响别的接口；服务端还不认幂等键
- 涉及钱的提交会变成两笔 → 阻塞级；没登录就能让服务器收下整个文件、解码前不限大小 → 严重级；其它按一般级

报告里每一节各写结论：查了哪些位置、判定、怎么处理；确实没有的写「不涉及：<理由>」（如「改动没有上传」），不能只写「已检查」。
