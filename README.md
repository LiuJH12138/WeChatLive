<p align="center">
  <img src="docs/cover.svg" width="100%" alt="WeChatLive 微信实时视窗，展示文件传输助手和鼠标指针的界面示意图">
</p>

<p align="center">
  <strong>在 Mac 上，让 Computer Use 看见微信、切换会话、滚动记录、写入草稿。</strong>
</p>

<p align="center">
  <a href="#start">快速开始</a>　·　<a href="transfer/README.md">手机记录迁移</a>　·　<a href="#skill">安装 Skill</a>　·　<a href="#results">性能实测</a>　·　<a href="#faq">排查问题</a>　·　<a href="LICENSE">MIT</a>
</p>

---

当 Mac 微信只能截到空白窗口时，刷新再快也看不到消息。WeChatLive 把[腾讯官方 Linux 微信](https://linux.weixin.qq.com/)运行在本机 Docker 桌面里，把变化的画面直接送到一个原生 macOS 窗口。你可以自己操作，也可以让支持 Computer Use 的 AI 在这个窗口里完成指定任务。

| 🟢 只读 | 🟠 交互 | ✍️ 草稿 |
| --- | --- | --- |
| 查看当前画面、暂停和恢复。默认不转发键盘、鼠标或滚轮。 | 点击会话、滚动消息区。缩放窗口后自动换算坐标。 | 先点微信输入框，在底栏填入单行文字并写入，最后由你核对。 |

> [!IMPORTANT]
> 这是独立的微信登录会话。扫码可能影响原有 Mac 微信登录，旧聊天记录不会自动迁移。请本人完成登录。项目不提供发送命令，交互模式仍能触发微信界面操作。需要严格避免误操作时，请用只读模式。

<a id="start"></a>
## 快速开始

需要 **macOS 13 或更高版本**、Xcode 命令行工具和正在运行的 Docker Desktop。已在 Intel Mac 上验证。当前使用 `linux/amd64` 和 `/usr/local/bin/docker`，Apple Silicon 尚未实测。

### 1　构建本机视窗和独立桌面

```bash
git clone https://github.com/LiuJH12138/WeChatLive.git
cd WeChatLive
./build.sh
./build-linux.sh
```

首次构建会下载 Debian 依赖和腾讯官方 x86_64 安装包，校验 SHA-256 后再安装。仓库不分发微信二进制。当前锁定版本为 **4.1.13.29**。已安装的用户无需每次重新构建。

### 2　以只读模式打开

```bash
./wxlive view
```

也可以双击 **启动只读视窗.command**。先确认左上角显示「只读」，等微信加载出二维码后用手机扫码。顶部「已连接」只说明画面通道已接通。登录完成后再把窗口交给 AI。

### 3　切换到交互模式

关闭 Mac 上的视窗，保留容器，然后运行下面的命令，或双击 **启动交互视窗.command**。

```bash
./wxlive interactive
```

**试一次安全的草稿操作**　打开文件传输助手，确认标题和编辑区为空。点击微信编辑区，在窗口底栏输入文字，点一次「写入草稿」。核对文字确实出现在微信编辑区，聊天区没有新增消息。底栏是本地副本，清空它不会清空微信中的草稿。

## 从手机导入聊天记录

如果手机和 Mac 已经连上同一 Wi-Fi，微信却仍提示「不在同一网络」，可以试用 **[临时迁移助手](transfer/README.md)**。它让手机通过一条临时 WireGuard 连接访问 Docker 内的微信接收端。原来的微信容器保持运行，无需调整路由器。

| 第一步 | 第二步 | 第三步 |
| --- | --- | --- |
| [构建助手并预检](transfer/README.md#setup) | 用手机 WireGuard 扫描 Mac 上的配对码 | 微信「导出到电脑」，先试文件传输助手 |

> [!NOTE]
> 这是可选的实验功能，已在三星 Android 手机上完成一次导入验证。仅运行迁移助手时才会在 Mac 的 Wi-Fi 地址临时开放一个 UDP 端口。请在可信网络使用，导入后关闭连接。日常查看无需安装或启动它。

<a id="skill"></a>
## 让 AI 使用 WeChatLive

[**wechat-live Skill**](skills/wechat-live/SKILL.md) 包含窗口定位、模式选择、坐标操作、未读保护和草稿核验步骤。它需要能操控 macOS 原生应用的 Computer Use 工具。安装 Skill 本身不会登录微信，也不会新增控屏权限。

从项目根目录安装到 Codex 的个人技能目录。命令使用软链，遇到同名技能会保留原入口。

```bash
skills_dir="${CODEX_HOME:-$HOME/.codex}/skills"
mkdir -p "$skills_dir"
if [ ! -e "$skills_dir/wechat-live" ] && [ ! -L "$skills_dir/wechat-live" ]; then
  ln -s "$PWD/skills/wechat-live" "$skills_dir/wechat-live"
else
  echo "已存在 wechat-live，请核对现有入口。"
fi
```

新开会话后，可以直接这样说。

> 使用 `$wechat-live` 查看当前打开的微信会话，概括可见内容，不切换会话、不输入。

> 使用 `$wechat-live` 打开已读的文件传输助手，往上滚动一屏，核对后恢复原位。不要打开未读会话。

> 使用 `$wechat-live` 在文件传输助手写入「明天核对清单」，已有草稿就停下。只写草稿，不发送。

其他支持 `SKILL.md` 的宿主可注册整个 [skills/wechat-live](skills/wechat-live) 目录。若项目移至自定义位置，可把 `WECHAT_LIVE_HOME` 指向可信的项目根目录。

<a id="results"></a>
## 性能实测

测试使用 1120 × 736 独立桌面。统计只计入新画面，静止时的重复帧和心跳不算。以下是单台 Intel Mac 上的样本。

| 场景 | 观察点 | 实测结果 |
| --- | --- | ---: |
| 微信登录窗口移动，第一轮 | Mac 视窗实际绘制 | 27.8 帧/秒 |
| 暂停、重连后再次移动 | Mac 视窗实际绘制 | 29.8 帧/秒 |
| 聊天区短距离往返滚动 | 2 秒内到达 Mac 的变化画面 | 58 帧，平均 29.0 帧/秒 |
| 聊天区连续上滚再下滚 | 2 秒内到达 Mac 的变化画面 | 15 帧，平均 7.5 帧/秒 |

两次登录窗口测试中，测试指令发出至回执帧进入绘制的中位时间均为 **34 毫秒**。这个数字不包含微信处理业务的时间，也不能用来推算 AI 每秒能操作几次。不同滚动距离、内容和机器负载都会影响结果。

<details>
<summary><strong>画面和输入如何传递</strong></summary>

```text
本机 Docker Desktop                                  macOS
┌───────────────────────────────┐              ┌────────────────────┐
│ Linux 微信 → Xvfb → XShm      │ ── JPEG ──▶  │ AppKit 微信实时视窗 │
│ Linux 微信 ← XTest            │ ◀─ 操作 ───  │ 用户 / Computer Use │
└───────────────────────────────┘              └────────────────────┘
                  本机 docker exec 标准输入输出管道
```

[Linux 侧](linux/transport.c) 每秒最多采样 30 次，像素变化时用 JPEG 4:4:4 编码。[Mac 侧](mac/Stream.swift) 在后台解码，只保留最新待画帧。[视窗](mac/Surface.swift) 根据显示区域换算点击坐标，拒绝转发留白处的操作。

微信容器以非 root 账户运行，不映射主机目录、视频设备或远程桌面端口。可选的迁移助手使用独立的临时容器。微信客户端仍需联网。工具本身不写入截图，微信可能在容器中保存登录状态、缓存和聊天数据。接入外部 AI 前，请确认你有权把相应画面交给该服务处理。

</details>

<details>
<summary><strong>开发与复测</strong></summary>

| 命令 | 使用条件与检查项 |
| --- | --- |
| `./test.sh unit` | 测试缩放换算、文本边界、异常帧和定位方块识别。 |
| `./test.sh offline` | 构建测试镜像后，在断网模拟窗口中检查只读拦截、点击、滚动和中文粘贴，不启动微信。 |
| `./test.sh login` | 仅在居中的未登录小窗运行。本地检查登录提示、网络错误和三个定位方块，不解析二维码内容。 |
| `./test.sh bench` | 需要 Python 3。仅在登录页运行，移动小窗约 6 秒后复位。也可使用视窗顶部的「测试流畅度」。 |

实机验证涵盖已读会话切换、聊天滚动复位、文件传输助手草稿写入和清理。没有发送测试消息。日常使用无需运行登录页测试。

</details>

<a id="faq"></a>
## 常见问题

**视窗已连接，微信却显示无网络？**<br>
先确认 Docker 能访问网络。若 Mac 正在使用代理，并且你已确认允许独立微信使用它，可以在微信登录页的齿轮菜单中检查 Network proxy settings。容器访问宿主机可使用 `host.docker.internal`，端口以实际配置为准。不要把他人的端口、账号或密码复制进项目。

**点击或滚动没反应？**<br>
检查左上角是否为橙色「交互模式」。AI 通常只能在控件树中看到一张「Linux 微信独立桌面」图像，需要先获取最新截图，再对消息区做坐标操作。写入只支持单行文本，最多 480 个 UTF-8 字节。

**如何暂停或退出？**<br>
「暂停」会清空画面并断开取流，「继续」恢复画面。关闭视窗后微信仍在容器中运行。`./wxlive status` 查看状态，`./wxlive stop` 停止专用容器，`./wxlive start` 重新启动。停止容器不等于注销账号。删除容器可能丢失数据。

**构建时提示哈希不匹配？**<br>
腾讯下载地址可能已经换版。先核对官方版本与文件来源，再同步检查 [构建脚本](build-linux.sh) 和 [Dockerfile](linux/Dockerfile) 的版本锁定值。请保留校验，避免覆盖已登录的容器。

---

由 [LiuJH12138](https://github.com/LiuJH12138) 维护 · [MIT](LICENSE) 适用于本项目原创代码、文档和 Skill。独立社区项目，与腾讯无隶属关系。微信客户端和相关商标归各自权利人所有。封面为虚构界面示意图。
