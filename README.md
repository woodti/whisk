<p align="center">
  <img src="docs/icon.png" width="112" alt="轻扫图标">
</p>

<h1 align="center">轻扫 · Whisk</h1>

<p align="center">
  <b>开源、纯 Swift 的 Apple Silicon Mac 清理工具，会用 AI 告诉你「这个能不能删」。</b><br>
  <i>Native SwiftUI · macOS 26+ · arm64 only · 默认移到废纸篓，可撤销</i>
</p>

<p align="center">
  <a href="#安装">安装</a> ·
  <a href="#功能">功能</a> ·
  <a href="#命令行">命令行</a> ·
  <a href="#ai-配置">AI 配置</a> ·
  <a href="docs/RULES.md">贡献清理规则</a>
</p>

---

Mac 硬盘又满了？轻扫帮你找出能安全删掉的东西：应用缓存、Xcode 和各种包管理器的垃圾、浏览器缓存、旧安装包、卸载不干净的应用残留、几个月没碰过的 `node_modules`……

和其他清理工具不同的地方：

- **安全第一**：默认移到废纸篓，每次清理都有记录，一键放回原处；所有删除都要经过[安全闸](Sources/WhiskCore/Clean/SafetyPolicy.swift)，文稿、钥匙串、iCloud、照片图库永远不碰；不需要管理员密码。
- **AI 解读每一项**：扫描完自动让 AI 看一遍，每一项下面写明是什么、能不能删、有没有更好的清理命令；该保留的自动取消勾选（可一键恢复）。AI 只能让清理更保守：规则标为「需确认」的，AI 说能删也不会自动勾上。任何文件夹还能右键「问 AI：这是什么？」。
- **AI 来源随你选**：DeepSeek 等云端接口（设置里粘贴密钥即可），Ollama / LM Studio 本机模型（不联网），或 Apple 智能（设备支持时免配置）。只发送路径和大小，从不上传文件内容；解读结果缓存 30 天，不重复花钱。
- **为开发者准备**：Xcode DerivedData / Archives / 设备支持文件 / 模拟器、npm / pnpm / yarn / bun / pip / uv / Cargo / Go / Gradle / CocoaPods / Homebrew / Hugging Face 缓存，以及项目里的 `node_modules`、`.build`、`target`、`.venv`。
- **快**：基于 `fts(3)` 的并发目录统计，按实际占用的磁盘块计算（和访达一致），硬链接只算一次。
- **纯原生**：Swift 6 + SwiftUI，没有 Electron、没有 WebView，安装包只有几 MB。
- **规则即数据**：清理规则是 JSON，可以自己加，也欢迎 PR。
- **命令行和应用共用一套核心**：`whisk scan --json` 方便写脚本或接 AI Agent。

## 功能

| 模块 | 做什么 |
| --- | --- |
| 智能扫描 | 一键扫描缓存、日志、开发者垃圾、浏览器缓存、iPhone 固件与备份、邮件附件、安装包、废纸篓。安全项默认勾选，需确认的默认不勾；废纸篓永远不默认勾选，免得把还能撤销的文件一起清掉；正在运行的应用的缓存会自动跳过。 |
| AI 解读 | 扫描完自动解读：顶部一段总结，每一项下面一句理由，标注「可清理 / 保留 / 请确认」并取消勾选该保留的，一键恢复。 |
| 应用卸载 | 卸载应用并找出它在资源库里留下的配置、缓存、容器、登录项（参考 AppCleaner / Pearcleaner）。 |
| 残留文件 | 找出早已删除的应用留下的孤儿文件，识别规则很保守。 |
| 大文件 | 找出个人目录里超过指定大小的文件（跳过照片图库等包）。 |
| 项目瘦身 | 找出 `node_modules`、`.build`、`target`、`Pods`、`.venv`、`.next` 等可重新生成的目录，30 天没改的项目默认勾选（类似 npkill）。 |
| 空间透镜 | 逐层查看哪个文件夹最占空间（类似 DaisyDisk / GrandPerspective）。 |
| 定时清理 | 按频率自动清理：定期跑智能扫描，或者「每周删掉下载文件夹里 14 天前的 *.dmg」。保存前可预览，可作为登录项在后台运行。 |
| 清理记录 | 每次清理的明细，移到废纸篓的内容可以撤销。 |
| 菜单栏 | 显示剩余空间，一键扫描。 |

快捷键：`⌘R` 扫描，`⌘I` AI 解读，`⌘⌫` 清理所选，`⌘1`–`⌘7` 切换页面。

## 安装

要求 macOS 26 及以上、Apple Silicon。

```bash
brew install --cask woodti/tap/whisk
```

或者从 [Releases](../../releases) 下载 DMG。也可以自己构建：

```bash
git clone https://github.com/woodti/whisk.git && cd whisk
./scripts/install.sh   # 构建、签名、安装到 /Applications，并链接命令行工具
```

首次使用建议在「系统设置 › 隐私与安全性 › 完全磁盘访问权限」里打开轻扫，否则扫描不到废纸篓、邮件和 Safari 缓存。

## 命令行

应用包里带了命令行工具（`Contents/Helpers/whisk`），`install.sh` 会把它链接到 PATH。

```bash
whisk scan                    # 扫描
whisk clean                   # 预演，看看会清理什么
whisk clean --yes             # 清理可放心的项目（移到废纸篓）
whisk advise                  # 让 AI 逐项解读（和应用共用缓存）
whisk explain ~/Library/Caches/Homebrew
whisk uninstall "Some App" --yes
whisk projects ~/code         # 找 node_modules 等
whisk large --min 1GB
whisk du ~/Library
whisk schedule                # 查看定时任务
whisk history && whisk undo
```

所有列表命令都支持 `--json`。

## AI 配置

在「设置 › AI」里选择 AI 来源：

| 来源 | 说明 |
| --- | --- |
| 自动（默认） | 有云端密钥就用云端；没有的话，Apple 智能可用就用它 |
| 云端 | DeepSeek 或任意 OpenAI 兼容接口。在设置里粘贴 DeepSeek 密钥，轻扫会写进 `~/.env`（权限 600） |
| 本机模型 | Ollama（`http://localhost:11434/v1`）或 LM Studio（`http://localhost:1234/v1`），点「检测」列出已下载的模型，不联网 |
| Apple 智能 | 系统自带的 Foundation Models，免配置。需要设备支持并打开 Apple 智能；国行设备目前还不可用 |

密钥只从 `~/.env` 或当前目录的 `.env` 读取，不会写进应用设置，也不会进仓库。也可以手动写，任选一种：

```bash
# DeepSeek（默认模型 deepseek-flash）
DEEPSEEK_API=sk-...

# 任意 OpenAI 兼容接口（OpenAI、Ollama、LM Studio、各家云厂商…）
OPENAI_API_KEY=...
OPENAI_BASE_URL=http://localhost:11434/v1
OPENAI_MODEL=qwen3

# 或者轻扫专用
WHISK_AI_KEY=...
WHISK_AI_BASE_URL=https://api.deepseek.com
WHISK_AI_MODEL=deepseek-flash
```

接口地址和模型也可以在「设置 › AI」里覆盖。AI 只会收到路径（个人目录显示为 `~`）、大小、修改日期和文件夹里的文件名。

## 安全设计

- 只处理当前用户目录和「应用程序」文件夹里的 `.app`；系统目录一律拒绝。
- 个人目录下的关键文件夹（文稿、桌面、资源库、Caches 本身…）不能被整体删除；钥匙串、iCloud Drive、邮件、信息、照片图库内部完全不碰。
- 浏览器、VS Code 等正在运行时跳过它们的缓存。
- 白名单里的路径永远不会被扫描或删除。
- 定时任务只会清理「可放心」的项目，不碰需要确认的条目，也不清空废纸篓。

## 参与开发

```bash
swift test                     # 运行测试
swift run whisk-cli scan    # 运行命令行
./scripts/build-app.sh         # 打包 dist/Whisk.app 和 DMG
```

架构见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)，数据格式见 [docs/DATA_FORMAT.md](docs/DATA_FORMAT.md)。最简单的贡献方式是[添加一条清理规则](docs/RULES.md)。

## 项目约定

- 开源，[MIT](LICENSE)。
- 分发：GitHub Release（公证 DMG）+ Homebrew tap，不上架 App Store（清理工具需要完全磁盘访问，沙盒内做不了）。
- 免费。

## 致谢

做法参考了这些优秀项目：[Mole](https://github.com/tw93/Mole)、[Pearcleaner](https://github.com/alienator88/Pearcleaner)、[AppCleaner](https://freemacsoft.net/appcleaner/)、[npkill](https://github.com/voidcosmos/npkill)、GrandPerspective、DaisyDisk、CleanMyMac。
