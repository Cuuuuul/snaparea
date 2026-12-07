<div align="center">

<img src="docs/hero-banner.svg" alt="SnapArea · 极轻 macOS 菜单栏区域截图工具" width="100%" />

<br />

[![Release](https://img.shields.io/github/v/release/Cuuuuul/snaparea?style=for-the-badge&color=0EA5E9&label=Release)](https://github.com/Cuuuuul/snaparea/releases)
[![Downloads](https://img.shields.io/github/downloads/Cuuuuul/snaparea/total?style=for-the-badge&color=0284C7&label=Downloads)](https://github.com/Cuuuuul/snaparea/releases)
[![macOS](https://img.shields.io/badge/macOS-13%2B-1E293B?style=for-the-badge&logo=apple&logoColor=white)](#安装)
[![Size](https://img.shields.io/badge/App%20Size-965%20KB-10B981?style=for-the-badge)](#技术实现)
[![License](https://img.shields.io/badge/License-MIT-6366F1?style=for-the-badge)](./LICENSE)

<p>
  <b><a href="https://github.com/Cuuuuul/snaparea/releases/download/v1.4/SnapArea-1.4.dmg">⬇️ 直接下载 v1.4 (DMG)</a></b> ·
  <a href="#它做什么">✨ 功能介绍</a> ·
  <a href="#和系统自带截图比">⚖️ 对比系统截图</a> ·
  <a href="#国内高速下载与技术支持">🚀 国内高速下载</a> ·
  <a href="#安装">📦 安装与权限</a> ·
  <a href="#english">🌐 English</a>
</p>

</div>

---

一个 **极轻** 的 macOS 菜单栏小工具（Apple Silicon + Intel 通用二进制）：按一下快捷键，框一块区域，松手图片就进了剪贴板，同时在桌面留一份，**默认 7 天后自动清理**。开机自启，随时可用，纯本地不联网。

<div align="center">
  <img src="docs/menubar.png" alt="菜单栏里的 SnapArea" />
  <br />
  <sub>无 Dock 图标，安静常驻 macOS 顶部菜单栏</sub>
</div>

---

## 它做什么

- **⌨️ 只需记住一个 `⌥⌘A`**：按下即框选，松手立刻完成截图；OCR 与钉屏默认不占用任何全局快捷键，截完图在顶部胶囊上顺手点一下就行。
- **📋 松手即进剪贴板**：框选松开鼠标后图片立刻写入剪贴板（PNG 立即写入 + TIFF 按需生成），退出 SnapArea 后已复制的图片依然可粘贴，`⌘V` 就能直接粘到微信 / 飞书 / Word / 任何应用。
- **🗂️ 自动留档、格式可选**：默认保存无损 PNG 到 `~/Desktop/截图/Snap_日期_时间.png`，也可选 JPEG / HEIC（更小体积）；还能开启「剪贴板附带文件」，在 Finder 里直接 `⌘V` 粘贴文件。
- **🧹 保留时长可控**：1 / 3 / 7 / 30 天或永不自动清理，只删除它自己生成的 `Snap_*` 截图，目录里你手动放进去的其它文件绝对不会被碰。
- **🔍 截完顺手 OCR**：每次普通截图后，顶部胶囊提供「识别文字」按钮；点击后用**原始高清图**在本地（Apple Vision）识别中英文文字与二维码 / 条码，结果直接进剪贴板，并**自动删掉刚存盘的那张临时截图**，不留垃圾。不上传、不联网。
- **📌 截完顺手钉屏**：同一个胶囊上的「钉在屏幕」会把这张图以无边框浮窗钉在最上层，支持拖拽、滚轮缩放（`⌥`+滚轮调透明度）、双击关闭；**与普通截图一样保留落盘文件**。也可钉住剪贴板图片、最近一张截图，多张共存，一键清空。
- **⏱️ 延时截图**：菜单栏「延时截图 ▸ 3 秒 / 5 秒后截取」，适合先摆好窗口再截。
- **🖥️ 截屏态轻提示**：截图 / OCR / 钉屏进行中，屏幕四周显示对应模式色的 3pt 细边框，顶部常驻小胶囊提示当前操作与取消方式，菜单栏图标同步变色；可在「偏好设置」一键关闭。
- **🕘 最近截图**：菜单栏一键查看最近 5 张截图（时间 + 体积），点一下重新复制，或复制路径 / 在 Finder 中显示 / 钉在屏幕。
- **🎛️ 默认单快捷键，进阶可扩展**：默认只注册截图 `⌥⌘A`；如果习惯键盘流，可在「偏好设置 ▸ 快捷键」为 OCR / 贴图额外绑定独立快捷键（自动查重、可随时清除），也可统一暂停或一键恢复「仅 `⌥⌘A`」。
- **🔇 静音、仅复制、1x 降采样**：可关闭快门声、只进剪贴板不存盘、把 Retina 2x 图降采样到 1x 逻辑尺寸，减少体积与 IM 粘贴过大问题。
- **🌐 中英文自动切换**：跟随系统语言显示中文或英文，无独立设置窗口，所有配置都在菜单栏二级菜单里完成。
- **🪶 极致轻巧零打扰**：纯 Swift 原生编译的通用二进制（arm64 + x86_64），无 Dock 图标、不联网、无第三方依赖、支持登录自动启动。

---

## 和系统自带截图比

| 维度 | SnapArea | macOS 系统自带 (`⇧⌘4`) |
| :--- | :---: | :---: |
| **进剪贴板 + 同时存文件** | **✅ 一次完成** | ❌ 二选一（`⇧⌘4` 存桌面 / `⌃⇧⌘4` 进剪贴板） |
| **本地 OCR / 二维码识别** | **✅ 框选即识别、写剪贴板** | ❌ 需预览或第三方工具 |
| **贴图钉屏** | **✅ 浮窗置顶、缩放、多张共存** | ❌ 不支持 |
| **全局快捷键负担** | **✅ 默认只需记 `⌥⌘A`，进阶可加绑** | 多个快捷键需死记 |
| **自动清理旧截图** | **✅ 1/3/7/30 天或永不清理** | ❌ 越积越多，手动清理 |
| **保存格式与体积** | **✅ PNG / JPEG / HEIC 可选，可 1x 降采样** | 固定 PNG |
| **体积与联网** | **极轻 · 纯离线** | 系统内置 |

> SnapArea 想解决的只是「**随手截一张、马上粘贴、桌面别堆垃圾**」这一件事，所以它极轻、只有菜单栏一个图标，多一个冗余功能都没有。

---

## 安装

### 方式一：GitHub 直接下载（推荐）

| 版本 | 文件 | 说明 |
| :--- | :--- | :--- |
| **v1.4 (macOS 13+，Universal)** | [`SnapArea-1.4.dmg`](https://github.com/Cuuuuul/snaparea/releases/download/v1.4/SnapArea-1.4.dmg) | arm64 + x86_64，含一键安装脚本与 `.sha256` 校验 |

1. 下载并双击打开 `SnapArea-1.4.dmg`
2. 双击里面的 **`安装 SnapArea.command`**
   - 若提示「无法验证开发者」：**右键该文件 → 打开 → 再点「打开」**
3. 安装器会自动打开「录屏与系统录音」，勾选 **SnapArea**（只需一次）
4. 退出程序再打开一次即可生效

### 方式二：国内高速下载与技术支持

如果 GitHub 下载慢，或需要 **国内网盘安装包（含详细使用说明）、更新提醒、Mac 效率工具交流**，欢迎关注作者公众号 **「崔珏AI实验室」**：

<div align="center">
  <img src="docs/wechat-qr.jpg" alt="崔珏AI实验室 公众号二维码" width="220" />
  <br />
  <sub>微信扫码关注 <b>「崔珏AI实验室」</b>，回复 <b>SnapArea</b> 获取国内高速网盘安装包</sub>
</div>

### 方式三：从源码构建

需要 Xcode Command Line Tools：

```bash
git clone https://github.com/Cuuuuul/snaparea.git
cd snaparea
./build.sh      # 只编译出 build/SnapArea.app
./install.sh    # 编译 + 装到 ~/Applications + 注册开机自启
./make-dist.sh  # 打包成可分发的 dmg
./uninstall.sh  # 卸载（截图目录保留）
```

---

## 权限说明

macOS 不允许程序未经授权截屏，首次使用需要开启一次权限：

**系统设置 → 隐私与安全性 → 录屏与系统录音 → 勾选 SnapArea → 退出程序重开。**

程序在启动时会自动请求一次；如果没反应，按一下 `⌥⌘A`，看到系统提示后去勾选即可。

勾选后如果截图仍提示无权限，点菜单栏里的 **「重新启动 SnapArea」**（仅在该权限未生效时出现）即可安全重启并重新注册。也可以手动退出后重新打开。

如果自签名版重装后出现「权限已勾选但截图仍失败」的假勾选状态，在终端执行下面命令重置授权，再重新打开 SnapArea 并勾选一次：

```bash
tccutil reset All local.cuul.snaparea
```

---

## 用法

| 操作 | 说明 |
| :--- | :--- |
| `⌥⌘A` | 开始框选截图（可在菜单栏「偏好设置 ▸ 快捷键」随时修改） |
| 截图后顶部胶囊 · `识别文字` | 用原始高清图本地 OCR / 二维码，复制结果并自动删除刚存的那张截图 |
| 截图后顶部胶囊 · `钉在屏幕` | 把这张图钉在最上层，同时保留已落盘文件 |
| 鼠标拖动 | 框出截图区域 |
| `空格` | 切换为截取整个窗口 |
| `Esc` | 取消截图（`⌥⌘Esc` 等组合键不会被当成取消） |
| `⌘V` | 粘贴刚截好的图片 |

截完图 2.8 秒内把鼠标移到顶部胶囊上，它会暂停淡出，方便慢慢点；两个按钮都为单次操作，不改变任何默认偏好。若在「偏好设置 ▸ 快捷键」为 OCR / 贴图绑定了独立快捷键，也可直接框选后识别或钉屏。

贴图浮窗内：拖动任意位置移动，滚轮缩放（0.2x–4x），`⌥`+滚轮调透明度，双击 / `Esc` / `⌘W` 关闭，`⌘C` 复制图片，`⌘0` 还原 100%，右键菜单可直接对贴图做 OCR。

菜单栏图标内还提供：**延时截图**（3 / 5 秒）、**最近截图**（最近 5 张，点击重新复制 / 钉在屏幕）、**钉住剪贴板图片**、**关闭所有贴图**、**统计与清理**、**打开截图文件夹**、**偏好设置**（保存目录 / 保留时长 / 保存格式 / 静音 / 仅剪贴板 / 1x 降采样 / 附带文件链接 / 快捷键（含可选 OCR、钉屏绑定）/ 暂停热键）、**登录时自动启动**、**屏幕录制权限状态**、**重新启动（权限未生效时）**、**退出**。没有任何独立设置窗口。

---

## 自动清理规则

- **触发时机**：每次截图后、程序启动时、以及每小时自动检查一次。
- **保留时长**：菜单栏「偏好设置 ▸ 保留时长」可选 **1 / 3 / 7 / 30 天**，或 **永不自动清理**（默认 7 天）。
- **清理范围**：仅删除保存目录下 **`Snap_` 开头且扩展名为 `.png` / `.jpg` / `.jpeg` / `.heic`**、修改时间超过保留时长的文件。
- **安全保障**：目录里其它文件一律不碰；保存目录可在菜单栏中更改，或通过环境变量 `SNAP_AREA_DIR` 强制覆盖（优先级最高）。

---

## 技术实现与已知限制

- 纯 Swift 编写，零第三方依赖，仅使用 Cocoa + Carbon + 系统 ImageIO / UniformTypeIdentifiers / Vision / CoreImage（通过 `RegisterEventHotKey` 注册全局热键，**无需辅助功能权限**）。
- 发布包为 **Universal Binary**（`arm64` + `x86_64`，最低 macOS 13），同一份 DMG 在 Apple Silicon 与 Intel Mac 上都能直接运行；v1.4 主二进制约 **965 KB**。
- 截图调用系统 `/usr/sbin/screencapture -i`，剪贴板始终声明 **PNG（立即写入）+ TIFF（按需惰性生成）**，退出后仍可粘贴；落盘格式可选 PNG / JPEG / HEIC，由 ImageIO 原生编码，失败自动回退 PNG。OCR 与二维码识别使用系统 Apple Vision 框架，完全离线；贴图浮窗为原生 `NSPanel`。
- 所有偏好保存在 `UserDefaults`（`local.cuul.snaparea`），通过原生 `NSMenu` 二级菜单配置，无独立设置窗口。
- 开机自启采用标准 `LaunchAgent`（`~/Library/LaunchAgents/local.snaparea.plist`，带 `--launch-agent` 静默参数，开机不会误弹提示）。
- **已知限制**：仅支持 **macOS 13 及以上**；分发版使用自签名证书，首次打开需右键「打开」通过 Gatekeeper 拦截。

---

## 作者的其它极轻开源工具

- ⚡ **[闪传聊 · DropChat](https://github.com/Cuuuuul/DropChat)** — 局域网里的极轻「小微信」：Windows 仅 21MB / macOS 仅 41MB，微信式即时聊天 + 大文件不压缩直传 + 手机免安装扫码即连。

---

## English

**SnapArea** is a tiny, dependency-free menu-bar region screenshot utility for macOS 13+. Remember just one hotkey: `⌥⌘A`. Drag to capture; the image is immediately copied to your clipboard (PNG written instantly, TIFF generated on demand, so it survives quitting the app) while also saved to `~/Desktop/截图` as PNG, JPEG or HEIC. A small top capsule then offers two one-click actions: **OCR** recognizes text and QR/barcodes fully locally with Apple Vision, copies the result and deletes the just-saved temporary screenshot; **Pin** floats the capture as an always-on-top window while keeping the saved file. OCR and pin are unbound by default (no extra shortcuts to memorize), yet can optionally be given their own conflict-checked hotkeys in Preferences. Also includes delayed capture, the 5 most recent captures, drag/scroll-zoom/opacity pins, mute, clipboard-only mode, 1x downscaling, optional file URL, a global pause, and Chinese/English UI — with no separate settings window. Pure Swift, zero dependencies, no network access, no Dock icon.

## License

[MIT](./LICENSE)

<div align="center">
  如果 <b>SnapArea</b> 帮到了你，欢迎点一个免费的 ⭐ <b>Star</b> 支持一下！
</div>
