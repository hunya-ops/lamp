<p align="center">
  <img src="Assets/Lamp.png" width="96" alt="Lamp" />
</p>

<h1 align="center">Lamp</h1>

<p align="center">
  轻量级 macOS 原生应用启动器与内联计算器<br />
  基于 Swift 6 与 AppKit 构建 · 零第三方依赖 · 支持 Apple Silicon 与 Intel 通用二进制（macOS 14.0+）
</p>

<p align="center">
  <a href="https://github.com/hunya-ops/lamp/releases/latest">下载最新版本 (Releases)</a> ·
  <a href="#安装与构建">安装与构建</a> ·
  <a href="#版本规划与发布流程">版本规划</a>
</p>

---

## 核心特性

### 应用搜索与智能排序

- **全面扫描与实时监听**：自动扫描 `/Applications`、`~/Applications`、`/System/Applications`、`/System/Library/CoreServices/Applications`、访达（Finder）及当前运行中的常规应用，并监听目录变化与系统应用启停事件实时刷新。
- **多模式模糊匹配与高亮**：支持精确匹配、前缀匹配、驼峰 / 词首链（如 `vs` / `vsc`）、子串与容错模糊匹配，支持中文、英文、全半角折叠及汉字拼音（含中文与英文混合边界分词）检索，并在结果中实时高亮命中字符或匹配别名。
- **输入法（IME）实时检索**：针对中文输入法未上屏的预编辑（marked text）做分词归一化处理，键入拼音过程即可实时筛选应用。
- **使用频率与记忆排序**：本地记录应用启动频次（7 天半衰期衰减）及「记住关键词选择」（28 天有效，可在菜单栏开关），自动将常用应用排在前面；空输入时展示**高频应用**与**推荐应用**分组。
- **细节提示**：同名应用自动展示文件名或所在路径以区分；正在运行的应用图标下方显示运行状态指示点。

### 内联计算器

无需打开独立计算器，直接在搜索框输入表达式即可高精度求值（十进制基于 `Decimal` 计算，避免常见浮点误差，自动补全末尾未闭合的右括号）：

- **基础与日常运算**：四则运算（支持全角符号与 `×` `÷` `−` `x` 归一化）、乘方（`^` / `**`）、阶乘（`!`）、隐式乘法（如 `2pi`、`3(4 + 5)`）、千位分隔符与下划线分隔（`1,000` / `1_000_000`）。
- **百分比与取模**：支持百分比加减糖（`200 + 15%`、`100 - 20%`）、`% of`（`20% of 500`）以及取模（`%` / `mod`）。
- **科学计算与统计函数**：内置常量 `pi`（`π`）、`e`、`tau`（`τ`）与角度符号 `°`，支持 `sqrt`/`√`、`cbrt`、`abs`、`sin`/`cos`/`tan`、`sind`/`cosd`/`tand`（角度制）、`asin`/`acos`/`atan`、`sinh`/`cosh`/`tanh`、`ln`、`log`（单参以 10 为底，双参支持自定义底数）、`log10`、`log2`、`exp`、`floor`、`ceil`、`trunc`、`round`、`deg`、`rad`、`pow`、`mod`、`min`、`max`、`sum`、`avg`。
- **进制与位运算**：支持 `0x` / `0b` / `0o` 前缀字面量，位运算（`&`、`|`、`<<`、`>>`），以及通过 `->` / `to` / `in` / `转` 进行二 / 八 / 十 / 十六进制互转。
- **连续计算**：支持以 `=` 开头强制求值，结果行按 `↩` 复制并关闭面板，按 `⌘C` 原地复制，按 `⌘↩` 将 `=<结果>` 回填输入框继续计算。

### 自定义全局快捷键

- 默认快捷键为 `⌥ 空格`；若被占用，启动时自动按预设列表回退注册可用快捷键。
- 通过菜单栏 **「快捷键…」** 打开可视化快捷键录制器，支持任意有效组合键（搭配 `⌘` / `⌥` / `⌃`）、独立功能键（`F1`–`F20`）以及**双击修饰键**（双击 `⌘`、`⌥`、`⌃` 或 `⇧`）。

### 原生体验与本地诊断

- 菜单栏常驻（`LSUIElement`），不占用程序坞图标；自适应浅色 / 深色毛玻璃弹窗与独立圆角阴影。
- 菜单栏支持一键开启 / 关闭 **「登录时打开」**（基于 `SMAppService`）。
- 完全本地运行，无任何网络请求；内置轻量本地日志与崩溃捕获（Objective-C 异常及致命信号），可在菜单栏 **「打开日志目录」** 快速定位排查。

---

## 快捷键与交互

| 按键 | 功能说明 |
| --- | --- |
| `⌥ 空格`（默认） | 全局呼出或收起 Lamp 面板（可在菜单栏自定义） |
| `↑` / `↓`、`Tab` / `⇧Tab`、`⌃P` / `⌃N` | 上下切换选中结果（自动跳过分组标题） |
| `⌘↑` / `⌘↓` | 跳转到首条 / 末条结果 |
| `↩` | 打开选中应用；若为计算结果则复制并关闭面板 |
| `⌘↩` | 在访达中显示选中应用；若为计算结果则填入输入框继续计算 |
| `⌘1` – `⌘9` | 快速激活前 9 条结果中的对应项 |
| `⌘C` | 输入框无选中文本且选中计算结果时，原地复制结果并提示 |
| `Esc` | 关闭搜索面板（或在快捷键录制界面退出录制） |

---

## 计算器示例

| 输入示例 | 说明 |
| --- | --- |
| `128 * (3 + 5)` | 四则与括号运算（未闭合的右括号会自动补全） |
| `200 + 15%` / `20% of 500` | 百分比加减与比例计算 |
| `sqrt(2)` / `√144` / `sind(30)` | 平方根与角度制三角函数 |
| `log(8, 2)` / `sum(10, 20, 30)` | 自定义底数对数与多参数统计函数 |
| `(1 << 10) \| 0xFF` | 程序员位运算 |
| `255 -> hex` / `0xFF 转 十进制` / `42 to bin` | 进制转换（支持 `->`、`to`、`in`、`转`） |
| `=1024`（选中结果后按 `⌘↩`） | `=` 前缀求值与结果回填连续计算 |

---

## 安装与构建

### 下载预编译版本

1. 前往 [GitHub Releases](https://github.com/hunya-ops/lamp/releases/latest) 下载对应版本的 `Lamp-<version>-macos-universal.zip` 与 `SHA256SUMS.txt`。
2. 校验压缩包完整性并解压，将 `Lamp.app` 拖入 `/Applications`（若需启用「登录时打开」，请先移入「应用程序」目录）：

   ```bash
   shasum -a 256 -c SHA256SUMS.txt
   ```

3. 若发布包使用 Ad-hoc 签名而系统拦截首次运行，可在应用上右键选择「打开」，或执行以下命令清除隔离属性：

   ```bash
   xattr -dr com.apple.quarantine /Applications/Lamp.app
   ```

### 从源码构建

环境要求：**macOS 14.0+** 与 **Xcode Command Line Tools**（支持 Swift 6 的 `swiftc`）。

```bash
# 运行单元测试（Ranking、Shortcut、CrashLogger、Calculator、CatalogSearch）
./test.sh

# 构建当前架构的 Lamp.app（输出到仓库根目录）
./build.sh

# 构建 Apple Silicon + Intel 通用二进制并输出到 dist/
ARCHS="arm64 x86_64" ./build.sh dist
```

---

## 数据与权限

- **搜索历史与偏好**：使用频次与关键词偏好保存在 `~/Library/Application Support/local.lamp/usage.json`，常规偏好由系统 `UserDefaults` 管理；可通过菜单栏 **「记住关键词选择」** 与 **「清除搜索记录」** 控制或清空。
- 从 1.0.1 起，历史记录按应用标识和实际安装路径区分副本。移动应用后，新位置会重新累计使用频次。升级时能唯一确定副本的旧记录会自动迁移，无法确定的记录会保留在本地，暂不参与排序。
- **运行与崩溃日志**：保存在 `~/Library/Logs/Lamp/`（包含滚动日志 `lamp.log` 与崩溃报告 `crash-*.log`，最多保留 20 份崩溃日志），可在菜单栏 **「打开日志目录」** 一键打开。
- **系统权限**：使用普通组合键（如 `⌥ 空格`）无需额外权限；仅当设置了**双击修饰键**（如双击 `⌘`）时，需要授予 macOS「隐私与安全性 → 输入监控」权限以监听全局修饰键事件。

---

## 版本规划与发布流程

Lamp 采用 [语义化版本 2.0.0（SemVer）](https://semver.org/lang/zh-CN/)：`MAJOR.MINOR.PATCH`，Git 发布标签格式为 `vMAJOR.MINOR.PATCH`（预发布版本可使用 `vMAJOR.MINOR.PATCH-beta.1` 等后缀）。当前首个正式基线版本为 **`v1.0.0`**。

| 字段 / 变更类型 | 规范说明 |
| --- | --- |
| `MAJOR`（主版本号） | 架构或核心交互的重大变更、不兼容的数据/配置迁移 |
| `MINOR`（次版本号） | 向下兼容的功能新增或明显体验增强（如新计算函数、新面板能力） |
| `PATCH`（修订号） | 向下兼容的问题修复、崩溃治理、性能与细节优化 |
| `vX.Y.Z-<tag>`（预发布） | 用于预览测试版本，CI 会自动标记为 GitHub Pre-release |
| `CFBundleVersion`（Build 号） | 严格单调递增的正整数，每次准备发版时 `+1`（`1.0.0` 对应 Build `8`） |

### CI 与发版策略

日常提交与推送不会再每次自动打包和覆盖发布版本，CI 与发布已拆分为两条独立工作流：

- **日常集成检查（[`.github/workflows/ci.yml`](.github/workflows/ci.yml)）**：在推送或 Pull Request 到 `main`（忽略纯 Markdown 改动）时触发，负责校验 `Info.plist` 版本号格式、运行 `./test.sh` 单元测试与验证应用编译，**不打包 zip 也不发布 Release**。
- **版本打包发布（[`.github/workflows/release.yml`](.github/workflows/release.yml)）**：仅在推送形如 `v1.0.0` 的语义化版本标签（或手动触发 `workflow_dispatch` 测试构建）时执行；会校验 `Info.plist` 与标签版本一致、运行全量单测、构建 Apple Silicon + Intel 通用二进制（可选证书签名）、生成 `Lamp-<version>-macos-universal.zip` 与 `SHA256SUMS.txt`，并在标签推送时自动创建对应的 GitHub Release。

### 标准发版步骤

1. 更新 `Info.plist` 中的 `CFBundleShortVersionString`（与目标版本一致）并递增 `CFBundleVersion`（`+1`）。
2. 提交变更并推送至 `main`，确认 `CI` 工作流全部通过。
3. 创建带注释的语义化标签并推送，触发 `Release Lamp` 完成打包与发布：

   ```bash
   git tag -a v1.0.0 -m "Lamp v1.0.0"
   git push origin v1.0.0
   ```

---

## 项目结构

```text
.
├── .github/workflows/
│   ├── ci.yml                  # main 推送与 PR 的测试和编译检查
│   └── release.yml             # v* 标签触发的通用打包与 Release 发布
├── Assets/
│   ├── Lamp.icns               # 应用图标资源
│   └── Lamp.png                # README 展示图标
├── Sources/
│   ├── AppCatalog.swift        # 应用目录扫描、拼音别名生成与目录监听
│   ├── Calculator.swift        # 表达式解析、数值计算与函数
│   ├── CalculatorLexer.swift   # 输入归一化与词法分析
│   ├── CalculatorFormatting.swift # 结果格式化与进制转换
│   ├── CrashLogger.swift       # 运行日志、异常与信号崩溃捕获
│   ├── GlobalHotKey.swift      # 全局热键与双击修饰键监听
│   ├── LampGlyph.swift         # 矢量台灯图标绘制
│   ├── LampTheme.swift         # 浅色/深色动态主题与键帽组件
│   ├── Launcher.swift          # 主面板、状态栏菜单、搜索与结果交互
│   ├── LauncherViews.swift     # 面板、输入框与结果视图
│   ├── Ranking.swift           # 文本匹配、高亮、使用历史与推荐排序
│   ├── SearchController.swift  # 后台搜索与键盘操作同步
│   ├── Shortcut.swift          # 快捷键模型、双击检测与录制状态机
│   └── ShortcutRecorder.swift  # 快捷键录制窗口
├── Tests/
│   ├── CalculatorTests.swift   # 计算器单元测试
│   ├── CatalogSearchTests.swift # 目录刷新、历史迁移与异步搜索测试
│   ├── CrashLoggerTests.swift  # 日志与崩溃报告单元测试
│   ├── RankingTests.swift      # 搜索匹配与排序单元测试
│   └── ShortcutTests.swift     # 快捷键与双击状态机单元测试
├── Info.plist                  # 应用元数据与版本号定义
├── build.sh                    # 本地构建与通用二进制打包脚本
└── test.sh                     # 单元测试编译与运行脚本
```
