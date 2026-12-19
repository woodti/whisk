# 数据格式

所有数据存在 `~/Library/Application Support/Whisk/`，JSON，原子写入。每个文件都带 `schemaVersion`，并有 `metadata` 扩展字段。解码时缺失的字段使用默认值，所以新版本总能读旧数据。

| 文件 | 内容 |
| --- | --- |
| `settings.json` | `AppSettings`：清理方式、白名单、大文件阈值、AI 设置（不含密钥）、废纸篓提醒的开关 `trashReminderEnabled`（默认 `true`）和大小 `trashReminderThresholdMB`（默认 `1000`） |
| `trash-reminder.json` | `TrashReminder`：上次点「暂不清理」的时间和当时废纸篓的大小，清空后重置 |
| `ai-notes.json` | `AINoteCache`：AI 对每个路径的解读缓存，30 天过期，最多 2000 条 |
| `history.json` | `HistoryFile { schemaVersion, records: [CleanRecord] }`，最多 200 条 |
| `schedules.json` | `ScheduleFile { schemaVersion, tasks: [ScheduledTask] }` |
| `rules.json` | 用户自定义规则 `RuleFile`，见 [RULES.md](RULES.md) |

## AppSettings 里的 AI 字段

| 字段 | 默认 | 说明 |
| --- | --- | --- |
| `aiEnabled` | `true` | 总开关 |
| `aiProvider` | `"auto"` | `auto` / `cloud` / `local` / `apple`。读到不认识的值按 `auto` 处理 |
| `aiBaseURL`、`aiModel` | `""` | 覆盖云端接口地址和模型 |
| `aiLocalBaseURL`、`aiLocalModel` | `""` | 本机 OpenAI 兼容接口，地址为空时用 `http://localhost:11434/v1` |
| `aiAutoReview` | `true` | 扫描完成后自动解读 |

## AINoteCache

```json
{
  "schemaVersion": 1,
  "entries": {
    "/Users/demo/.npm/_cacache": { "action": "clean", "reason": "npm 缓存，删后按需重新下载", "date": "2026-12-09T07:26:00Z" }
  },
  "metadata": {}
}
```

`action` 是 `clean` / `keep` / `review`。只存路径、建议和理由，不含文件内容。

## CleanRecord

```json
{
  "schemaVersion": 1,
  "id": "UUID",
  "date": "2026-12-08T06:00:00Z",
  "mode": "trash",
  "origin": "smart-scan",
  "entries": [
    { "originalPath": "/Users/me/Library/Caches/com.example", "trashedPath": "/Users/me/.Trash/com.example",
      "size": 1048576, "category": "systemCache", "restored": false }
  ],
  "failures": [ { "path": "...", "reason": "..." } ],
  "metadata": { "taskName": "每周智能清理" }
}
```

`origin` 取值：`smart-scan`、`uninstall`、`leftovers`、`large-files`、`projects`、`space-lens`、`trash`、`schedule`、`cli`。

## ScheduledTask

```json
{
  "id": "UUID", "name": "清理下载里的旧安装包", "enabled": true,
  "kind": "folder", "frequency": "weekly",
  "folderPath": "~/Downloads", "pattern": "*.dmg, *.pkg", "recursive": false, "minAgeDays": 14,
  "mode": "trash", "hour": 10, "minute": 0, "weekday": 2, "dayOfMonth": 1, "createdAt": "2026-12-08T06:00:00Z",
  "lastRun": "2026-12-08T06:00:00Z", "lastFreedBytes": 123, "lastMessage": "…", "metadata": {}
}
```

`kind`：`smartScan` | `folder`；`frequency`：`hourly` | `daily` | `weekly` | `monthly`。

运行时刻：每小时只看 `minute`；每天看 `hour:minute`；每周再看 `weekday`（1 = 周日 … 7 = 周六）；每月再看 `dayOfMonth`（1–28）。
下次运行 = `max(lastRun, createdAt)` 之后的第一个预定时刻。错过的（电脑睡眠或关机）醒来后补跑一次，不会连补多次。
旧数据没有这些字段时按每天/每周一/每月 1 日 10:00 处理。

## ScanReport（`whisk scan --json`）

```json
{ "schemaVersion": 1, "createdAt": "…", "items": [CleanItem], "skipped": [{ "path": "…", "reason": "…" }], "metadata": {} }
```

`CleanItem`：`path`、`size`（字节，实际占用）、`category`、`risk`（`safe` | `caution`）、`source`（规则 ID）、`isDirectory`、`modified`、`requiresPermanentDelete`、`note`。
