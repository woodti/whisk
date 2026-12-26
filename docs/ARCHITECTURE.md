# 架构

```text
Sources/
├── WhiskCore/          纯 Swift，可测试，不依赖界面
│   ├── Models/            CleanItem、ScanReport、JSONValue
│   ├── Rules/             CleanRule（规则数据）和 BuiltinRules（内置规则）
│   ├── Scan/              TreeWalker（并行遍历）、DiskUsage、JunkScanner、大文件 / 项目产物 / 空间透镜
│   ├── Suggest/           SmartScanner（智能扫描）、SuggestionBuilder（整理成建议）、应用内缓存 / 更新包 / 下载 / 模拟器
│   ├── Clean/             SafetyPolicy（删除前的安全闸）、Cleaner（清理与撤销）
│   ├── Apps/              AppInventory、LeftoverFinder（卸载与残留）
│   ├── Schedule/          ScheduledTask、ScheduleRunner（定时清理）
│   ├── AI/                .env 读写、模型来源、OpenAI 兼容客户端、Apple 智能、CleanAdvisor、解读缓存
│   └── Support/           存储（原子写入）、权限检测、格式化
├── Whisk/              SwiftUI 应用（AppModel + Views）
└── WhiskCLI/           命令行 whisk
```

## 扫描流程

1. `JunkScanner` 按规则顺序列出候选路径。越具体的规则越靠前；被认领的路径（以及包含它的父目录）不会再被后面的通用规则统计，避免重复。
2. 候选路径一起交给 `TreeWalker` 统计：用 `getattrlistbulk(2)` 一次取回整个文件夹的信息，以单个文件夹为单位分给最多 8 个线程（再多只会在内核里等锁）。不跟随符号链接，不跨卷，硬链接按 inode 去重，按实际占用的磁盘块计算。大文件、项目瘦身、空间透镜用同一套遍历，只是 `TreeVisitor` 不同。
3. 生成 `ScanReport`，`safe` 级别默认勾选。

空间透镜统计时边走边给出目前的结果，并把下面两层的列表一起留在 `SpaceLensCache`，点进去不用再扫。

### 智能建议

- `SmartScanner` 先跑 `JunkScanner` 并立刻给出第一批，再逐类深入查找，每类一批，通过 `onFound` 送给界面。`PathIndex` 保证同一位置只算一次。
- `AppCacheFinder` 只认浏览器内核固定的缓存目录名，并检查里面确实是缓存文件。应用是否在运行，看名字和 `SingletonLock` 里的进程号；锁还在又认不出是谁的，不列出来。
- 正在运行的应用的缓存放在 `ScanReport.blocked`，不能勾选；用户点「退出并加入」、应用真的退出后才移进 `items`。
- 更新包只有版本和已安装的完全一致才算没用。项目多久没动，看配置文件、产物和 Git 记录里最近的时间。
- 模拟器用 `simctl erase` 清空设备、`simctl runtime delete` 删除系统镜像，都不能撤销，所以从不默认勾选。每个平台最新的系统不列出来；多条登记指向同一个文件时只算一份。
- `SuggestionBuilder` 是纯计算：按来源分组，可放心清和需确认的分成两条，小于 50 MB 的不提。
- `UnknownFolderFinder` 挑出规则不认识的大文件夹交给 AI。名字或里面的内容像对话、数据库、账号的，程序本体，以及正在运行的应用的数据，都不发送。AI 说能删的也只列出，不自动勾选。

## 清理流程

所有清理入口（智能扫描、卸载、大文件、空间透镜、定时任务、CLI、AI 建议）最终都调用 `Cleaner.clean`：

1. 每个路径先过 `SafetyPolicy.check`（模拟器系统镜像不在个人目录，按编号交给 `simctl`）。
2. 默认 `FileManager.trashItem` 移到废纸篓并记下废纸篓里的位置；废纸篓条目或用户选了直接删除时才 `removeItem`。
3. 生成 `CleanRecord` 写进 `history.json`，`Cleaner.undo` 按记录放回原处。

`/Applications` 里不属于当前用户的应用会退回 `NSWorkspace.recycle`，由系统请求授权。

## AI

- `AIConfig.resolve` 按 `WHISK_AI_*` → `OPENAI_*` → `DEEPSEEK_*` 的顺序从 `.env` 读配置。
- `ChatBackend` 协议抽象了「能对话的模型」：`ChatClient`（云端或本机 OpenAI 兼容接口，本机不发密钥）和 `AppleChatClient`（Foundation Models）。`AIProvider.resolve` 按设置挑选，应用和 CLI 共用。
- `ChatClient` 是最小的 Chat Completions 客户端，支持 SSE 流式输出、JSON 模式和列出模型。
- `CleanAdvisor.review` 是扫描后的自动解读：只看规则扫出的垃圾，按体积取前 120 项（跳过废纸篓里的），命中 `AINoteCache` 的直接用，其余按模型的批大小分批（云端并发 3 批）。
- `CleanAdvisor` 负责组织提示词：路径里的个人目录替换为 `~`。AI 建议转成 `SelectionPatch`，只作用在扫描结果里真实存在的条目上，界面保留应用前的勾选用于撤销。AI 只能让清理更保守：它可以取消勾选，但只能勾选规则判为安全的条目。AI 不能直接删除任何东西。

## 定时清理

- 任务存在 `schedules.json`。到期判断：`lastRun + 频率间隔 <= 现在`。
- 应用打开时每分钟检查一次。
- 开启后台运行后，应用通过 `SMAppService.agent` 注册包内的 `Contents/Library/LaunchAgents/app.whisk.mac.schedule.plist`，由 launchd 每 30 分钟执行 `whisk schedule run`。此时应用内的检查会让给后台。
- 智能扫描任务只清理 `safe` 且非废纸篓的条目；文件夹任务的每个匹配项都过 `SafetyPolicy`，递归模式只删文件不删文件夹。

## 废纸篓提醒

- `TrashReminderController` 在应用运行时每分钟看一次 `~/.Trash` 的修改时间，变了才重新统计。没有完全磁盘访问权限时读不到，不提醒。
- 要不要提醒由 `TrashReminder.shouldRemind` 决定：达到阈值就提醒；点过「暂不清理」后，要又多出一个阈值或过 7 天。
- 提醒是不抢焦点的 `NSPanel`。清空只删弹窗里显示过的条目，之后放进废纸篓的保留；由 `TrashEmptier` 逐个删除，同样经过 `SafetyPolicy`，能看进度、能停；停下后没删到的留在废纸篓，删了一半的文件夹不能再撤销。记进清理记录，不能撤销。

## 演示目录

- `UserHome.url` 是全应用唯一的「个人目录」入口，平时等于当前用户目录。设置环境变量 `WHISK_HOME` 后换成指定目录：扫描、卸载（只列出该目录下的 `Applications`）、设置和历史都在里面，清理移到该目录自己的 `.Trash`，不碰真实数据。
- `scripts/make-demo-home.sh` 用 APFS 克隆生成虚构的应用、缓存和项目，README 和官网的截图都来自它。

## 应用内更新

- 界面层用 Sparkle（`AppUpdater`），Core 和 CLI 不依赖它。打包时只保留 arm64 和中英文，去掉沙盒才需要的 XPC 服务。
- 更新信息在 `https://woodui.com/whisk/appcast.xml`，安装包在 `https://dl.woodui.com/whisk/`（Cloudflare R2）。GitHub Release 照常发布。
- 更新包要通过两道校验：`Resources/update-public-key.txt` 对应的 EdDSA 签名，以及同一个 Developer ID 签名。私钥只在钥匙串里（账户名 `app.whisk.mac`），丢了就没法再给老版本推送更新，要备份。
- 发版：先在 `docs/CHANGELOG.md` 写好这一版的说明，`build-app.sh` 打包公证，发 GitHub Release，再跑 `publish-update.sh` 上传安装包并生成更新信息，最后部署官网。
