<p align="center">
  <img src="docs/cover.svg" width="100%" alt="WeChatLive 微信实时视窗，展示文件传输助手和鼠标指针的界面示意图">
</p>

<p align="center">
  <strong>WeChatLive 5.0　·　接近原生 Mac 微信体验的独立实时视窗，本人与 Computer Use 共用同一套交互界面。</strong>
</p>

<p align="center">
  <a href="#start">快速开始</a>　·　<a href="#native">原生交互能力</a>　·　<a href="#upload">上传文件与截图</a>　·　<a href="#files">文件导出</a>　·　<a href="#upgrade">旧版升级</a>　·　<a href="transfer/README.md">手机记录迁移</a>　·　<a href="#skill">安装 Skill</a>　·　<a href="#faq">排查问题</a>　·　<a href="LICENSE">MIT</a>
</p>

---

当 Mac 微信只能截到空白窗口时，刷新再快也看不到消息。WeChatLive 把[腾讯官方 Linux 微信](https://linux.weixin.qq.com/)运行在本机隔离的 Docker 桌面里，通过原生 60Hz GPU 渲染窗口直接呈现到 macOS。**不再区分「人用」与「AI 用」模式**——你像原生 Mac 微信一样直接点击、双击、右键、拖拽框选、中文输入、双向复制粘贴和发截图，支持 Computer Use 的 AI 也用同一个窗口完成指定任务；需要防误触时，在窗口顶栏一键切换「只读」即可，无需关窗重启。

> [!IMPORTANT]
> 这是独立的微信登录会话。扫码可能影响原有 Mac 微信登录，旧聊天记录不会自动迁移，请本人完成登录。AI 操作范围、未读保护与发送授权由你的对话指令与 Skill 规范控制；仅观摩或严格避免误操作时，可随时点击顶栏「只读」（`⌘L`）或运行 `./wxlive view`。

<a id="start"></a>
## 快速开始

需要 **macOS 13 或更高版本**、Xcode 命令行工具和正在运行的 Docker Desktop（支持自动探测 `/usr/local/bin/docker`、Homebrew 及 Docker.app 内置 CLI）。当前 Linux 微信镜像使用 `linux/amd64`。

**已有微信桌面？** 直接看[旧版升级](#upgrade)。请保留原容器和镜像，聊天数据保存在容器中。

### 1　构建本机视窗和独立桌面

```bash
git clone https://github.com/LiuJH12138/WeChatLive.git
cd WeChatLive
./build.sh
./build-linux.sh
```

首次构建会下载 Debian 依赖和腾讯官方 x86_64 安装包，校验 SHA-256 后再安装。仓库不分发微信二进制，当前锁定版本为 **4.1.13.29**。

### 2　打开微信实时视窗

```bash
./wxlive
```

也可以直接双击 **`启动微信视窗.command`**（或打开 `WeChatLive.app`）。未登录时扫码登录，已登录时会自动将微信主窗口铺满视窗，消除桌面黑边。若希望以只读锁定状态启动，运行 `./wxlive view`（窗口内仍可随时一键解锁）。

<a id="native"></a>
## 原生交互能力（5.0 升级）

- **完整鼠标与触控板**：支持单击、双击（选词/开图）、三击、右键菜单（复制/引用/撤回/多选/另存为）、按住拖拽（划词选择、拖滚动条、调分割线、移窗口）、中键、以及平滑的垂直与水平双轴滚动。
- **Mac 肌肉记忆快捷键**：完整原生 macOS 菜单栏；支持 `⌘C` 复制、`⌘X` 剪切、`⌘V` 智能粘贴、`⌘A` 全选、`⌘Z` 撤销、`⌘⇧Z` 重做、`⌘F` 微信内搜索、`⌘←/→` 行首尾、`⌥←/→` 按词移动、`⌥⌫` 按词删除、`⌘⌫` 删到行首、`Tab`、`PageUp/PageDown`、`Escape`；`Enter` 直接发送/确认，`Shift+Enter` / `Option+Enter` / `Control+Enter` 换行。
- **双向剪贴板（文字 + 图片）**：在微信里按 `⌘C` / `⌘X` 或**右键点击「复制」**，文字和图片都会自动同步到 Mac 剪贴板；在 Mac 截屏（如 `⌘⌃⇧4`）或复制图片后，切回视窗按 `⌘V` 即可直接贴图到聊天框。
- **60Hz 自适应 GPU 渲染**：有操作或画面变化时自动切至 60 FPS（JPEG 93 质量 4:4:4 + CoreAnimation GPU 合成），静止时降频省电且心跳包零编码开销；自动铺满视窗（`⌘0` 切换铺满/还原，`⌘⌥0` 切 1:1 原始像素）；Mac 休眠唤醒后自动重连，记住窗口位置与尺寸。
- **单窗一键只读**：点击顶栏「只读」（`⌘L`）即时在后端锁定键鼠并释放按键，再点即可恢复，免关窗重启。

<a id="upload"></a>
## 上传文件与粘贴截图

- **粘贴截图 / 图片**：Mac 截屏或复制图片后，在微信输入框按 `⌘V` 即可直接粘贴（支持 PNG / TIFF 自动转 PNG，上限 8 MB）。
- **上传本机文件**：
  1. 从访达直接把文件拖入微信视窗（松开即传）；
  2. 或在访达复制文件后回到视窗按 `⌘V`；
  3. 或点顶栏「上传」（`⌘U`）浏览选择，或在菜单选「按路径上传…」（`⌘⇧U`）。

每次最多 9 个不同名、非空的普通文件，总计不超过 2 GiB，传输限时 5 分钟，支持明确中文错误提示。原文件保留在 Mac，不挂载 Mac 目录；临时副本位于容器内 `~/Downloads/WeChatLive/`，24 小时后自动清理未修改副本。

<a id="home"></a>
## 回到微信主窗口

公众号文章页、导入页遮住微信或主窗口最小化时，点顶栏 **回到微信**（`⌘1`）即可置前主窗口，同时保留后台子窗口；点 **铺满**（`⌘0`）可让主窗口边缘贴合整个视窗或还原。

<a id="files"></a>
## 导出微信附件到 Mac

点顶栏 **导出**（`⌘E`）打开可自由缩放的附件面板：支持实时防抖搜索、按文件类型筛选（表格/文档/PDF/演示/图片/压缩包）、双击单行直接导出、批量勾选导出与一键打开下载目录。导出副本保存在 `~/Downloads/WeChatLive/`。

### 命令行导出（AI 与自动化常用）

在项目根目录运行（容器须已运行，Mac 视窗可以关闭）：

```bash
# 仅统计数量
./wxlive files --count --json

# 精确文件名查找
./wxlive files --exact '月报.xlsx' --json

# 关键词 + 单/多扩展名筛选
./wxlive files --query '月报' --ext xlsx,csv --limit 10 --json

# 按 id 导出指定附件，返回本机绝对路径与 sha256
./wxlive export 文件编号 --json
```

仅覆盖已下载到 Linux 微信 `xwechat_files/<账号>/msg/file/YYYY-MM/` 目录的普通文件。跳过隐藏文件、临时文件、空文件、链接和特殊文件；同名副本自动编号，逐个校验长度与 SHA-256。

## 从手机导入聊天记录

如果手机和 Mac 同网仍提示「不在同一网络」，可参考 **[临时迁移助手](transfer/README.md)**（可选实验功能）。

<a id="skill"></a>
## 让 AI 使用 WeChatLive

[**wechat-live Skill**](skills/wechat-live/SKILL.md) 提供面向 Computer Use 的窗口接入、未读保护、原生交互、双向剪贴板、文件上传/导出与发送确认指引。

```bash
skills_dir="${CODEX_HOME:-$HOME/.codex}/skills"
mkdir -p "$skills_dir"
if [ ! -e "$skills_dir/wechat-live" ] && [ ! -L "$skills_dir/wechat-live" ]; then
  ln -s "$PWD/skills/wechat-live" "$skills_dir/wechat-live"
else
  echo "已存在 wechat-live，请核对现有入口。"
fi
```

<details>
<summary><strong>技术架构与测试</strong></summary>

```text
本机 Docker Desktop (隔离非 root 容器)                 macOS 原生视窗
┌──────────────────────────────────┐               ┌──────────────────────┐
│ Linux 微信 → Xvfb → XShm → JPEG  │ ── WXL5 ───▶  │ CoreAnimation GPU 层  │
│ Linux 微信 ← XTest / XFixes 剪贴板│ ◀─ 原生键鼠 ─ │ 本人 / Computer Use   │
└──────────────────────────────────┘               └──────────────────────┘
                   本机 docker exec 双向标准输入输出管道
```

- [Linux 连接程序](linux/transport.c)（`wxpipe-5.0`）：动态读取 Xvfb 分辨率，60Hz 活跃 / 15Hz 空闲自适应采样，未变化帧零 JPEG 编码；支持完整鼠标按下/拖拽/抬起/右键/双轴滚轮、全套编辑快捷键、PNG 位图粘贴以及基于 `XFixes` 的双向文字与图片剪贴板同步。
- [Mac 视窗](mac/Main.swift)：统一交互界面、原生 macOS 菜单栏、GPU 渲染层、IME 预编辑浮卡、休眠自动恢复与断线自动重连。

| 测试命令 | 覆盖范围 |
| --- | --- |
| `./test.sh unit` | WXL5 协议帧、0 字节心跳、动态坐标换算、全套快捷键、PNG 粘贴/双向剪贴板协议、上传回执、附件面板、构建保护、进程组回收与 CLI 契约。 |
| `./test.sh offline` | 断网 X11 模拟窗口测试：点击/拖拽/右键/双轴滚轮、全套快捷键、在线只读切换与按键防卡死、文本/文件/PNG 粘贴、Linux→Mac 剪贴板回传、Openbox 主窗恢复与最大化铺满。 |
| `./test.sh files` | 断网临时容器测试附件上传、检索、多扩展名筛选、导出、SHA-256 校验与异常清理。 |
| `./test.sh transfer` | 临时迁移助手断网配对与心跳测试。 |
| `./test.sh login` / `./test.sh bench` | 仅在居中的未登录小窗运行。 |

</details>

<a id="upgrade"></a>
## 从旧版升级到 5.0

请保持原微信容器运行，不要删除或重建容器（聊天数据保存在容器中）。关闭旧版 Mac 视窗，在项目根目录执行：

```bash
./upgrade-bridge.sh
./build.sh
./wxlive doctor
./wxlive
```

`upgrade-bridge.sh` 会在容器内并排安装 `/usr/local/bin/wxpipe-5.0`，不覆盖旧版连接程序，也不中断登录会话。

<a id="faq"></a>
## 常见问题

- **连接断开或提示升级？** 运行 `./wxlive status` 和 `./wxlive doctor`；若提示升级连接程序，运行 `./upgrade-bridge.sh` 和 `./build.sh`。
- **视窗已连接但微信提示无网络？** 在微信登录页设置 `Network proxy settings`（访问宿主机代理可用 `host.docker.internal`）。
- **如何停止微信容器？** 关闭 Mac 视窗不会退出微信；如需停止容器运行 `./wxlive stop`，下次运行 `./wxlive` 会自动拉起。

---

由 [LiuJH12138](https://github.com/LiuJH12138) 维护 · [MIT](LICENSE)
