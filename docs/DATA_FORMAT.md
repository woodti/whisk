# 数据格式

所有数据存在 `~/Library/Application Support/Jingkong/`，JSON，原子写入。每个文件都带 `schemaVersion`，并有 `metadata` 扩展字段。解码时缺失的字段使用默认值，所以新版本总能读旧数据。

| 文件 | 内容 |
| --- | --- |
| `settings.json` | `AppSettings`：清理方式、白名单、大文件阈值、AI 地址和模型覆盖（不含密钥） |
| `history.json` | `HistoryFile { schemaVersion, records: [CleanRecord] }`，最多 200 条 |
| `schedules.json` | `ScheduleFile { schemaVersion, tasks: [ScheduledTask] }` |
| `rules.json` | 用户自定义规则 `RuleFile`，见 [RULES.md](RULES.md) |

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

`origin` 取值：`smart-scan`、`uninstall`、`leftovers`、`large-files`、`projects`、`space-lens`、`schedule`、`cli`。

## ScheduledTask

```json
{
  "id": "UUID", "name": "清理下载里的旧安装包", "enabled": true,
  "kind": "folder", "frequency": "weekly",
  "folderPath": "~/Downloads", "pattern": "*.dmg, *.pkg", "recursive": false, "minAgeDays": 14,
  "mode": "trash", "lastRun": "2026-12-08T06:00:00Z", "lastFreedBytes": 123, "lastMessage": "…", "metadata": {}
}
```

`kind`：`smartScan` | `folder`；`frequency`：`hourly` | `daily` | `weekly` | `monthly`。

## ScanReport（`jingkong scan --json`）

```json
{ "schemaVersion": 1, "createdAt": "…", "items": [CleanItem], "skipped": [{ "path": "…", "reason": "…" }], "metadata": {} }
```

`CleanItem`：`path`、`size`（字节，实际占用）、`category`、`risk`（`safe` | `caution`）、`source`（规则 ID）、`isDirectory`、`modified`、`requiresPermanentDelete`、`note`。
