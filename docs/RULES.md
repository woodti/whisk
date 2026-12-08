# 清理规则

规则是纯数据。内置规则在 [`BuiltinRules.swift`](../Sources/JingkongCore/Rules/BuiltinRules.swift)，你也可以在 `~/Library/Application Support/Jingkong/rules.json` 里添加自己的规则（设置 › 通用 › 自定义规则）。同 ID 的用户规则会覆盖内置规则。

```json
{
  "schemaVersion": 1,
  "rules": [
    {
      "id": "my.unity-cache",
      "category": "developer",
      "title": "Unity 缓存",
      "detail": "Unity Hub 下载的编辑器安装包缓存。",
      "risk": "safe",
      "targets": [
        { "path": "~/Library/Unity/cache", "mode": "itself" },
        { "path": "~/Downloads", "mode": "children", "pattern": "UnitySetup*" }
      ],
      "minAgeDays": 7,
      "excludes": [],
      "appBundleIDs": ["com.unity3d.unityhub"]
    }
  ]
}
```

| 字段 | 说明 |
| --- | --- |
| `category` | `systemCache` `logs` `developer` `browser` `iosData` `mail` `installers` `trash` |
| `risk` | `safe` 默认勾选；`caution` 需用户确认。用户规则不写时默认 `caution` |
| `targets[].mode` | `itself`：路径本身是一个条目；`children`：目录下每个子项各是一个条目 |
| `targets[].pattern` | 仅 `children`，按文件名匹配（fnmatch，忽略大小写） |
| `minAgeDays` | 只清理超过这么多天未修改的条目 |
| `excludes` | 跳过的子项名（fnmatch） |
| `appBundleIDs` | 这些应用运行时跳过本规则 |

规则顺序就是优先级：越具体越靠前。不论规则怎么写，删除前都要过 `SafetyPolicy`。

## 给内置规则提 PR

1. 在 `BuiltinRules.swift` 合适的分组里添加规则。
2. 拿不准删掉会不会丢数据，就用 `caution`。
3. PR 里写明这个目录是什么、删除后会怎样、资料来源（官方文档或清理命令）。
4. `swift test` 通过。
