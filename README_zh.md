<p align="center">
  <img src="assets/icon.png" width="128" height="128" alt="Ledge 应用图标" />
</p>

<h1 align="center">Ledge</h1>

<p align="center">
  <strong>为 macOS 打造的原生 Windows 风格桌面工具：底部任务栏、开始菜单式启动器、贴边分栏、窗口右上角按钮与常亮隐私锁屏。</strong>
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README_zh.md">简体中文</a>
</p>

---

## 简介

**Ledge** 用纯 Swift 与原生 AppKit 将熟悉的 **Windows 风格桌面体验**带到 macOS：底部任务栏、类开始菜单应用启动器、窗口右上角最小化/最大化/关闭按钮、拖边分栏、全屏拖出自动还原以及 Windows 风格常亮隐私锁屏全部集成在一个轻量原生进程中。

所有最大化与分栏窗口都会精准停在任务栏上沿，完整记住各自的还原尺寸与位置，不遮挡内容，也不在后台随意修改窗口。

## 核心功能

### Windows 风格底部任务栏
- **左对齐应用分组**：固定应用保持原位不跳动，未固定的运行中应用按打开顺序稳定排在右侧。
- **连续跟手拖拽排序**：按住固定图标即可一次拖过任意多格，相邻图标实时平滑滑位。
- **清晰状态指示与未读角标**：底部胶囊条区分当前激活、后台运行与已最小化状态；多窗口应用显示叠层提示；同步显示 Dock 未读红点数字。
- **悬停预览卡片与右键 Jump List**：悬停已打开应用直接切换、最小化、最大化/还原或关闭单个窗口；右键支持新建窗口、批量关闭、退出及分别管理固定状态。
- **细节可定制**：全屏 Space 自动隐藏；支持 `36–56 pt` 高度调节、自动隐藏、右侧时间日期及**秒数独立开关**、右下角“显示桌面”热区。

### 类开始菜单应用启动器
- **与底部任务栏完全独立的固定网格**：启动器固定与任务栏固定互不影响。
- **实时应用搜索与一键固定**：支持中英文应用名与 Bundle ID 搜索，方向键选择、回车或单击直启，每行右侧提供独立的固定按钮。
- **A–Z 分组全部应用 + 推荐的项目 + 悬浮电源菜单**：虚拟化滚动列表、最近使用的应用与桌面/下载/文稿文件、目录快捷入口，以及独立悬浮的亚克力电源面板（隐私锁屏、系统锁屏、睡眠、重启、关机）。

### Windows 风格右上角按钮、贴边分栏与拖出还原
- **右上角窗口控制按钮（支持独立开关）**：悬浮在窗口右上角的最小化、最大化/还原、关闭按钮，不侵入应用内容（使用 Xcode 26 / Swift 6.2+ 构建时自动启用 macOS 26 Liquid Glass 材质）。
- **贴边分栏与最大化**：拖窗口到屏幕顶边最大化、左右边缘半屏分栏、四角 1/4 分屏，底部始终精准贴合任务栏上沿。
- **全屏/分栏拖标题栏自动还原**：从最大化或分栏窗口的空白标题栏向下拖动即可平滑缩回原尺寸并跟随鼠标，同时精准放行标签页、工具栏、按钮、输入框与双击操作（兼容原生 AppKit、Chrome/Chromium 与 Electron 应用）。
- **铺满窗口避让与防冲突开关**：自动让自行铺满桌面的窗口避开底部任务栏（真全屏 Space 则自动隐藏任务栏），并可在设置中一键关闭 macOS 原生拖边平铺。

### Windows 风格隐私锁屏（防休眠 / 保持后台运行）
- **全屏多显示器锁屏**（默认全局快捷键 `⇧⌘L`，支持自定义录制，也可从菜单栏或启动器电源菜单一键触发）：Windows 风格大号居中时钟与日期、桌面壁纸模糊或深色极简背景、可选自定义状态提示条。
- **屏内 Windows 风格登录界面（零桌面泄露）**：锁屏与验证全过程始终保持在最高覆盖层级，并自动隐藏任务栏与右上角按钮，绝不露出桌面或 Dock；直接在锁屏内嵌支持 **触控 ID / Apple Watch**（`LocalAuthenticationEmbeddedUI`）与 **macOS 登录密码**（`OpenDirectory`）解锁。
- **后台常亮防休眠**：锁屏期间通过 `IOPMAssertion` 防止屏幕休眠与屏保，离开电脑时 Agent、编译、下载任务不中断。
- **键鼠防误触与快捷键防护**：锁屏期间拦截键鼠误触，输入密码时同时屏蔽 `⌘Tab`、`⌘Space`、调度中心等切窗快捷键，并始终放行系统应急键（`⌘⌥Esc`、`⌃⌘Q`）。

### 初次安装引导与原生程序坞一键调整
- **首次启动向导**：首次安装运行（或随时从菜单栏 / 设置窗口重新打开）时，集中引导开启辅助功能、完全磁盘访问及关闭系统拖边平铺，并实时显示生效状态。
- **macOS 原生程序坞（Dock）一键侧边隐藏**：提供一键将系统原生程序坞移至**左侧或右侧并开启自动隐藏**，避免与底部任务栏重叠；修改前会自动备份原有程序坞设置，随时可一键恢复原状。

## 环境要求

- **macOS 13.0+**（Apple Silicon / Intel）
- **Xcode / Swift 5.10+**
- **辅助功能权限**（必需，用于读取窗口状态并执行窗口操作）
- **可选权限**：完全磁盘访问（用于启动器“推荐的项目”读取最近文件且不再逐目录弹窗）、自动化权限（用于启动器电源菜单控制 System Events）

## 构建与运行

```bash
git clone https://github.com/OEOTYAN/Ledge.git
cd Ledge
./script/build_and_run.sh run
```

常用命令：

```bash
./script/build_and_run.sh run              # 编译 Release、签名、安装到 ~/Applications/Ledge.app 并启动
./script/build_and_run.sh build            # 仅构建到 outputs/Ledge.app
./script/build_and_run.sh launch           # 不重新编译，直接重启已安装版本
./script/build_and_run.sh install-login    # 配置登录自启（LaunchAgent）
./script/build_and_run.sh uninstall-login  # 移除登录自启
swift test                                  # 运行核心单元测试
```

可通过环境变量自定义签名身份与 Bundle ID：

```bash
LEDGE_SIGN_IDENTITY="-" ./script/build_and_run.sh build
LEDGE_BUNDLE_ID="com.example.Ledge" ./script/build_and_run.sh run
```

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
