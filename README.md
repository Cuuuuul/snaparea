<div align="center">

<img src="docs/hero-banner.svg" alt="SnapArea · 极轻 macOS 菜单栏区域截图工具" width="100%" />

<br />

[![Release](https://img.shields.io/github/v/release/Cuuuuul/snaparea?style=for-the-badge&color=0EA5E9&label=Release)](https://github.com/Cuuuuul/snaparea/releases)
[![Downloads](https://img.shields.io/github/downloads/Cuuuuul/snaparea/total?style=for-the-badge&color=0284C7&label=Downloads)](https://github.com/Cuuuuul/snaparea/releases)
[![macOS](https://img.shields.io/badge/macOS-13%2B-1E293B?style=for-the-badge&logo=apple&logoColor=white)](#安装)
[![Size](https://img.shields.io/badge/App%20Size-300%20KB-10B981?style=for-the-badge)](#技术实现)
[![License](https://img.shields.io/badge/License-MIT-6366F1?style=for-the-badge)](./LICENSE)

<p>
  <b><a href="https://github.com/Cuuuuul/snaparea/releases/download/v1.0/SnapArea-1.0.dmg">⬇️ 直接下载 v1.0 (DMG)</a></b> ·
  <a href="#它做什么">✨ 功能介绍</a> ·
  <a href="#和系统自带截图比">⚖️ 对比系统截图</a> ·
  <a href="#国内高速下载与技术支持">🚀 国内高速下载</a> ·
  <a href="#安装">📦 安装与权限</a> ·
  <a href="#english">🌐 English</a>
</p>

</div>

---

一个 **300 KB** 的 macOS 菜单栏小工具：按一下快捷键，框一块区域，松手图片就进了剪贴板，同时在桌面留一份，**7 天后自动清理**。开机自启，随时可用，纯本地不联网。

<div align="center">
  <img src="docs/menubar.png" alt="菜单栏里的 SnapArea" />
  <br />
  <sub>无 Dock 图标，安静常驻 macOS 顶部菜单栏</sub>
</div>

---

## 它做什么

- **⌨️ `⌥⌘A` 一键呼出框选**：快捷键可在菜单栏中直接按新组合键自定义，无需重编译。
- **📋 松手即进剪贴板**：框选松开鼠标后图片立刻写入剪贴板（同时写入 PNG + TIFF），`⌘V` 就能直接粘到微信 / 飞书 / Word / 任何应用。
- **🗂️ 桌面同步留档**：自动保存到 `~/Desktop/截图/Snap_日期_时间.png`，方便需要发文件或二次查看。
- **🧹 7 天自动清理不堆垃圾**：只删除它自己生成的 `Snap_*.png`，目录里你手动放进去的其它文件绝对不会被碰。
- **🪶 极致轻巧零打扰**：纯 Swift 原生编译仅约 300 KB，无 Dock 图标、不联网、无第三方依赖、支持登录自动启动。

---

## 和系统自带截图比

| 维度 | SnapArea | macOS 系统自带 (`⇧⌘4`) |
| :--- | :---: | :---: |
| **进剪贴板 + 同时存文件** | **✅ 一次完成** | ❌ 二选一（`⇧⌘4` 存桌面 / `⌃⇧⌘4` 进剪贴板） |
| **自定义全局快捷键** | **✅ 菜单里直接改键** | 需进系统设置层层修改 |
| **自动清理旧截图** | **✅ 7 天自动清理，桌面不乱** | ❌ 越积越多，手动清理 |
| **体积与联网** | **300 KB · 纯离线** | 系统内置 |

> SnapArea 想解决的只是「**随手截一张、马上粘贴、桌面别堆垃圾**」这一件事，所以它只有 300 KB，只有菜单栏一个图标，多一个冗余功能都没有。

---

## 安装

### 方式一：GitHub 直接下载（推荐）

| 版本 | 文件 | 说明 |
| :--- | :--- | :--- |
| **v1.0 (macOS 13+)** | [`SnapArea-1.0.dmg`](https://github.com/Cuuuuul/snaparea/releases/download/v1.0/SnapArea-1.0.dmg) | 约 133 KB，内含一键安装脚本 |

1. 下载并双击打开 `SnapArea-1.0.dmg`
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

---

## 用法

| 操作 | 说明 |
| :--- | :--- |
| `⌥⌘A` | 开始框选（可在菜单栏「设置快捷键…」随时修改） |
| 鼠标拖动 | 框出截图区域 |
| `空格` | 切换为截取整个窗口 |
| `Esc` | 取消截图 |
| `⌘V` | 粘贴刚截好的图片 |

菜单栏图标内还提供：**打开截图文件夹**、**立即清理**、**登录时自动启动**、**屏幕录制权限状态**、**退出**。

---

## 自动清理规则

- **触发时机**：每次截图后、程序启动时、以及每小时自动检查一次。
- **清理范围**：仅删除 `~/Desktop/截图` 下 **`Snap_` 开头且扩展名为 `.png`**、修改时间超过 **7 天** 的文件。
- **安全保障**：目录里其它文件一律不碰；如需自定义保存目录，可设置环境变量 `SNAP_AREA_DIR`。

---

## 技术实现与已知限制

- 纯 Swift 编写，零第三方依赖，仅使用 Cocoa + Carbon（通过 `RegisterEventHotKey` 注册全局热键，**无需辅助功能权限**）。
- 截图调用系统 `/usr/sbin/screencapture -i`，剪贴板同时写入 PNG 和 TIFF 两种格式，兼容所有主流软件粘贴。
- 开机自启采用标准 `LaunchAgent`（`~/Library/LaunchAgents/local.snaparea.plist`），设置保存在 `UserDefaults`（`local.cuul.snaparea`）。
- **已知限制**：仅支持 **macOS 13 及以上**；分发版使用自签名证书，首次打开需右键「打开」通过 Gatekeeper 拦截。

---

## 作者的其它极轻开源工具

- ⚡ **[闪传聊 · DropChat](https://github.com/Cuuuuul/DropChat)** — 局域网里的极轻「小微信」：Windows 仅 21MB / macOS 仅 41MB，微信式即时聊天 + 大文件不压缩直传 + 手机免安装扫码即连。

---

## English

**SnapArea** is a tiny (~300 KB) menu-bar region screenshot utility for macOS 13+. Press `⌥⌘A`, drag to capture a region, and the image is immediately copied to your clipboard (PNG + TIFF) while also saved to `~/Desktop/截图`, where captures older than 7 days are cleaned up automatically. Pure Swift, zero dependencies, no network access, no Dock icon.

## License

[MIT](./LICENSE)

<div align="center">
  如果 <b>SnapArea</b> 帮到了你，欢迎点一个免费的 ⭐ <b>Star</b> 支持一下！
</div>
