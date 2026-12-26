<p align="center">
  <img src="docs/icon.png" width="112" alt="轻扫清理图标">
</p>

<h1 align="center">轻扫清理 · Whisk</h1>

<p align="center">
  一个又小又快的 Mac 清理工具。安装包不到 3 MB，2 秒内出结果。<br>
  <sub>macOS 26+ · Apple Silicon · 免费开源</sub>
</p>

<p align="center">
  <a href="https://woodui.com/whisk/"><img src="https://img.shields.io/badge/Website-woodui.com%2Fwhisk-0A84FF?style=flat-square" alt="Official Website" /></a>
  <a href="https://woodui.com/whisk/docs/"><img src="https://img.shields.io/badge/Docs-%E6%93%8D%E4%BD%9C%E8%AF%B4%E6%98%8E-0EA5E9?style=flat-square" alt="User Guide" /></a>
  <a href="https://github.com/woodti/whisk/releases/latest"><img src="https://img.shields.io/github/v/release/woodti/whisk?style=flat-square&color=0A84FF&label=Release" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/macOS-26%2B%20Apple%20Silicon-111827?style=flat-square&logo=apple&logoColor=white" alt="macOS 26+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-Pure%20Native-F05138?style=flat-square&logo=swift&logoColor=white" alt="Pure Swift" />
  <img src="https://img.shields.io/badge/Size-%3C3%20MB-0CA678?style=flat-square" alt="Under 3 MB" />
  <img src="https://img.shields.io/badge/Apple-Notarized-0CA678?style=flat-square&logo=apple&logoColor=white" alt="Apple Notarized" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-7950F2?style=flat-square" alt="GPL-3.0 License" /></a>
  <a href="https://linux.do/"><img src="https://img.shields.io/badge/LINUX%20DO-%E6%96%B0%E7%9A%84%E7%90%86%E6%83%B3%E5%9E%8B%E7%A4%BE%E5%8C%BA-f8c12c?style=flat-square" alt="LINUX DO" /></a>
  <a href="#交流群"><img src="https://img.shields.io/badge/%E5%BE%AE%E4%BF%A1-%E4%BA%A4%E6%B5%81%E7%BE%A4-07C160?style=flat-square&logo=wechat&logoColor=white" alt="微信交流群" /></a>
</p>

<p align="center">
  <img src="docs/images/scan.gif" width="820" alt="扫描和清理">
</p>

---

点一下「开始扫描」，它会告诉你空间被什么占了、哪些值得先清、删了会怎样。能放心删的已经勾好，再点「清理」就完事。

几个特点：

- **小**。安装包 3.2 MB，装好不到 7 MB，开起来不卡。
- **会给建议**。不只扫缓存，还能找出放着没动的模拟器和项目、应用装完没删的更新包、Notion 和飞书这类应用藏起来的缓存、重复下载的文件。正开着的应用不会动，会告诉你退出后还能清多少。
- **快**。常规垃圾不到 2 秒就列出来，更深的在后面接着找；看一百多 GB 的个人目录占用，边统计边显示，不用干等。
- **删了能找回**。默认进废纸篓，清理记录里一键放回原处。文稿、钥匙串、iCloud、照片图库这些从来不碰，也不用输管理员密码。只有清空模拟器和废纸篓不能撤销，会单独提醒你。
- **看不懂的可以问**。可选接上 AI，问它某个文件夹是什么、能不能删。

## 截图

### 智能扫描

先看「智能建议」：能放心清的排在前面并勾好，占得多但要你决定的放在后面，每条都写明理由。想逐项看，切到「按类别」。

<table>
  <tr>
    <td width="50%"><img src="docs/images/01-welcome.png" alt="欢迎页"></td>
    <td width="50%"><img src="docs/images/03-scan-top.png" alt="扫描结果"></td>
  </tr>
  <tr>
    <td align="center">点一下开始</td>
    <td align="center">按类别汇总</td>
  </tr>
</table>

### 清理与撤销

清理前会再确认一次；清理完顶部出现「撤销」，清理记录里也能逐次放回。

<p align="center"><img src="docs/images/clean.gif" width="820" alt="清理并撤销"></p>

### 应用卸载与残留

卸载应用时一并找出它在资源库里的数据、缓存、沙盒容器和偏好设置；「残留文件」找出早已删掉的应用留下的东西。

<p align="center"><img src="docs/images/uninstall.gif" width="820" alt="卸载应用和它的相关文件"></p>

<p align="center"><img src="docs/images/06-leftovers.png" width="820" alt="残留文件"></p>

### 大文件、项目瘦身、空间透镜

<table>
  <tr>
    <td width="50%"><img src="docs/images/07-large-files.png" alt="大文件"></td>
    <td width="50%"><img src="docs/images/08-projects.png" alt="项目瘦身"></td>
  </tr>
  <tr>
    <td align="center">个人目录里的大文件，标出多久没改过</td>
    <td align="center">30 天没动过的项目，依赖和构建产物默认勾选</td>
  </tr>
</table>

<p align="center"><img src="docs/images/lens.gif" width="820" alt="空间透镜逐层查看"></p>

### 看不懂的问一下 AI

配好 AI 后，扫描结果每一项下面会多一句说明。单独某一项点右边的 <kbd>?</kbd>，能问它是什么、删了会怎样。

<p align="center"><img src="docs/images/ai-review.gif" width="820" alt="AI 说明每一项"></p>

<p align="center"><img src="docs/images/explain.gif" width="820" alt="问 AI 这是什么"></p>

### 定时清理、清理记录、设置

<table>
  <tr>
    <td width="50%"><img src="docs/images/10-schedule-editor.png" alt="定时清理"></td>
    <td width="50%"><img src="docs/images/12-history.png" alt="清理记录"></td>
  </tr>
  <tr>
    <td align="center">保存前预览这次会清理什么</td>
    <td align="center">每次清理都有明细，可撤销</td>
  </tr>
</table>

<p align="center"><img src="docs/images/11-settings-ai.png" width="420" alt="AI 设置"></p>

## 能做什么

- **智能扫描**：缓存、日志、Xcode 和各种包管理器的缓存、浏览器缓存、iPhone 备份、邮件附件、下载里的旧安装包，一次找全。
- **应用卸载**：连同它留在资源库里的缓存和设置一起删干净。
- **残留文件**：找出早就删掉的应用留下的东西。
- **大文件**：按大小排好，标出多久没动过。
- **项目瘦身**：找出很久没碰的项目里的 `node_modules`、`target`、`.venv`。
- **空间透镜**：一层层点进去，看空间都去哪了；在不同文件夹里勾选要删的，最后一起移到废纸篓。
- **定时清理**：比如每周自动清一次下载里的旧安装包。
- **废纸篓提醒**：废纸篓超过 1 GB 时弹个小窗问你要不要清空，大小可以自己改，也可以关掉。
- **清理记录**：每次清了什么都记着，随时放回。
- **AI 说明（可选）**：看不懂的条目问一下，告诉你是什么、能不能删。

常用快捷键：`⌘R` 扫描，`⌘⌫` 清理，`⌘1`–`⌘7` 切换页面，`⌘?` 打开使用手册。更详细的用法见[使用手册](https://woodui.com/whisk/docs/)。

## 安装

```bash
brew install --cask woodti/tap/whisk
```

或者去[官网](https://woodui.com/whisk/download/)下载 DMG，拖进「应用程序」。需要 macOS 26 及以上、Apple Silicon。

以后有新版本，在菜单栏「轻扫清理 › 检查更新…」里点一下就能装好。

第一次打开建议在「系统设置 › 隐私与安全性 › 完全磁盘访问权限」里打开轻扫清理，不然扫不到废纸篓、邮件附件和 Safari 缓存。

## 会不会删错？

- 默认移到废纸篓，删错了在清理记录里一键放回。
- 系统文件、文稿、钥匙串、iCloud、照片图库都不会碰，也不需要输管理员密码。
- 拿不准的标着「需确认」，不会默认勾上。
- 浏览器之类的应用开着时，不动它们的缓存。
- 不想被清理的文件夹，加进白名单就行。

## 关于 AI

AI 是可选的，不配也能正常用。第一次点 <kbd>?</kbd> 时直接粘贴密钥就行，也可以在「设置 › AI」里选一种：

- 粘贴 DeepSeek 的密钥（一次扫描通常几分钱）
- 用本机的 Ollama 或 LM Studio，完全不联网
- 设备支持的话，直接用 Apple 智能

AI 只看得到文件路径和大小，看不到文件内容。

## 命令行

Homebrew 安装会顺带装好 `whisk` 命令，喜欢终端的可以直接用：

```bash
whisk scan          # 扫描
whisk clean --yes   # 清理能放心删的
whisk large         # 找大文件
```

## 交流群

用着有问题、想要什么新功能，或者想聊聊 Mac 清理，微信扫码进群。

<p align="center">
  <img src="docs/images/wechat-group.png" width="220" alt="微信交流群二维码"><br>
  <sub>二维码过期了可以在 <a href="https://github.com/woodti/whisk/issues">Issues</a> 里说一声，我来更新。</sub>
</p>

## 致谢

本项目分享于 [LINUX DO](https://linux.do/) —— 真诚、友善、团结、专业的技术社区。

做法参考了这些优秀项目：[Mole](https://github.com/tw93/Mole)、[Pearcleaner](https://github.com/alienator88/Pearcleaner)、[AppCleaner](https://freemacsoft.net/appcleaner/)、[npkill](https://github.com/voidcosmos/npkill)、GrandPerspective、DaisyDisk、CleanMyMac。
