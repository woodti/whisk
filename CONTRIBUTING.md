# 参与贡献

## 环境

- macOS 26+，Apple Silicon
- Xcode 26+ / Swift 6.2+

```bash
swift test
swift run jingkong-cli scan
./scripts/build-app.sh && open dist/Jingkong.app
```

## 原则

1. **安全第一**：任何删除都必须经过 `SafetyPolicy`。新增规则拿不准时标 `caution`。
2. **Core 不依赖界面**：扫描、清理、AI 都放在 `JingkongCore`，带测试；应用和命令行只是外壳。
3. **本地优先**：不加遥测；AI 只发路径和大小，不发文件内容；不提交 `.env` 和任何密钥。
4. **原生**：SwiftUI + 系统控件，遵循 macOS HIG。

## 提交 PR 前

- `swift test` 通过，没有新的编译警告
- 新规则在 `BuiltinRules.swift` 里，并在 `docs/RULES.md` 说明来源
- 改了数据格式，同步更新 `docs/DATA_FORMAT.md`，并保证能读旧数据
