# SnapArea · 菜单栏区域截图

<img src="docs/icon.png" width="96" align="right" alt="SnapArea">

一个 300KB 的 macOS 菜单栏小工具：按一下快捷键，框一块区域，松手图片就进了剪贴板，
同时在桌面留一份，7 天后自动清理。开机自启，随时可用，不联网。

![菜单栏里的 SnapArea](docs/menubar.png)

## 它做什么

- **⌥⌘A** 呼出框选（可自定义，菜单里直接按新组合键即可，不用重编译）
- 松开鼠标 → 图片**立刻进剪贴板**，⌘V 就能粘到微信 / 飞书 / Word / 任何地方
- 同时存到 `~/Desktop/截图/Snap_日期_时间.png`
- 这个目录里的截图**7 天后自动删除**，且只删它自己生成的 `Snap_*.png`，你放进去的其它文件不会被碰
- 登录自动启动（可开关），无 Dock 图标，常驻菜单栏

## 和系统自带截图比

系统 `⇧⌘4` 也能截图，但它要按三键、默认只存桌面、不做清理、也不能改键。
SnapArea 想解决的只是「随手截一张、马上粘贴、桌面别堆垃圾」这一件事，所以它只有 300KB，
只有菜单栏一个图标，多一个功能都没有。

## 安装

**下载安装包（推荐）**

1. 到 [Releases](../../releases) 下载 `SnapArea-1.0.dmg`
2. 打开后双击 `安装 SnapArea.command`
   - 如果提示「无法验证开发者」：右键该文件 → 打开 → 再点「打开」
3. 安装器会打开「录屏与系统录音」，勾选 **SnapArea**（只需一次）
4. 退出程序再打开一次即可生效

**从源码构建**（需要 Xcode Command Line Tools）

```bash
git clone https://github.com/<you>/snaparea.git
cd snaparea
./build.sh      # 只编译出 build/SnapArea.app
./install.sh    # 编译 + 装到 ~/Applications + 注册开机自启
./make-dist.sh  # 打包成可分发的 dmg
./uninstall.sh  # 卸载（截图目录保留）
```

## 权限

macOS 不允许程序偷偷截屏，第一次需要授权：

系统设置 → 隐私与安全性 → **录屏与系统录音** → 勾选 SnapArea → 退出程序重开。

程序自己会在启动时请求一次；没反应时按一下 ⌥⌘A，看到提示后去勾即可。

## 用法

| 操作 | 说明 |
| --- | --- |
| ⌥⌘A | 开始框选（菜单里「设置快捷键…」可改） |
| 拖动 | 框出区域 |
| 空格 | 切换成截取某个窗口 |
| Esc | 取消 |
| ⌘V | 粘贴刚截的图 |

菜单栏图标里还有：打开截图文件夹、立即清理、登录时自动启动、屏幕录制权限状态、退出。

## 自动清理规则

- 触发时机：每次截图后、程序启动时、每小时检查一次
- 只删除 `~/Desktop/截图` 下 **`Snap_` 开头且扩展名 .png**、修改时间超过 7 天的文件
- 目录里其它文件一律不碰；想换目录可设环境变量 `SNAP_AREA_DIR`

## 技术实现

- 纯 Swift，无第三方依赖，只用 Cocoa + Carbon（`RegisterEventHotKey` 做全局热键，
  不需要辅助功能权限）
- 截图本身调用系统 `/usr/sbin/screencapture -i`，剪贴板同时写入 PNG 和 TIFF 两种格式
- 开机自启用传统 `LaunchAgent`（`~/Library/LaunchAgents/local.snaparea.plist`）
- 快捷键与设置存在 `UserDefaults`（`local.cuul.snaparea`）

## 已知限制

- 分发版使用自签名证书，macOS 首次打开会被拦截一次，需右键打开
- 想彻底免掉这一步需要 Apple Developer ID 签名 + 公证（`notarytool`）
- 仅支持 macOS 13 及以上

## English

SnapArea is a tiny (300 KB) menu-bar screenshot tool for macOS. Press ⌥⌘A, drag a region,
and the image is copied to your clipboard and saved to `~/Desktop/截图`, where shots older
than 7 days are cleaned up automatically. No network, no dependencies, no Dock icon.

## License

[MIT](LICENSE)
