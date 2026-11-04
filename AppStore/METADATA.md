# MacText · App Store Connect 填写内容

| 项目 | 内容 |
|------|------|
| 平台 | macOS |
| 名称 | MacText（被占用时用「MacText 文本编辑器」） |
| 主要语言 | 简体中文 |
| Bundle ID | `com.mactext.editor` |
| SKU | `mactext-mac` |
| 类别 | 开发者工具（Developer Tools），次要：效率（Productivity） |
| 价格 | 免费 |
| 支持 URL | https://linux503.github.io/MacText/zh/ |
| 营销 URL | https://linux503.github.io/MacText/zh/ |
| 隐私政策 URL | https://linux503.github.io/MacText/zh/ |
| 隐私问卷 | 不收集任何数据 |
| 年龄分级 | 4+（所有问题选「无」） |
| 出口合规 | 已在 Info.plist 声明不使用加密（ITSAppUsesNonExemptEncryption = NO） |

## 副标题（≤30 字）

原生 Mac 文本与代码编辑器

## 推广文本（≤170 字）

Sublime 级手感的原生 Mac 编辑器：多标签、侧边栏、查找替换、命令面板、语法高亮，退出后自动恢复未保存内容。

## 描述

MacText 是一款原生 AppKit 打造的 Mac 文本与代码编辑器，秒开、轻量，没有 Electron 的负担。

【多标签编辑】
打开、保存、另存为、关闭都有未保存提示；标签可拖出成新窗口，也能拖回合并。

【项目侧边栏】
打开文件夹浏览目录树，⌘B 一键隐藏。

【查找与替换】
内联查找栏，输入即跳转，上一个 / 下一个，Esc 关闭。

【命令面板】
⌘⇧P 切换主题、跳转行、侧边栏等常用操作。

【Sublime 式编辑】
复制行、移动行、删除行、合并行、注释切换、括号匹配、多行缩进、⌘D 选中下一个相同内容。

【语法高亮】
Swift、Python、JavaScript / TypeScript、JSON、Markdown。

【四套主题】
Ink（Monokai）、Black、Paper、Snow。

【会话恢复】
退出时保留标签、未保存内容、光标、文件夹、主题与窗口位置。

同时支持 Apple 芯片与 Intel 芯片。

## 关键词（≤100 字符，逗号分隔）

文本编辑器,代码编辑器,编辑器,记事本,markdown,json,sublime,text,editor,code

## 审核备注

MacText 是本地文本编辑器，不需要登录账号，不联网。
测试步骤：
1. 打开后直接在空白标签输入文字；
2. ⌘O 打开任意文本文件，⌘F 查找，⌘⇧P 打开命令面板；
3. 文件 → 打开文件夹，在左侧侧边栏浏览并打开文件。
App 运行在沙盒中，只访问用户通过打开面板或拖拽选择的文件和文件夹。
