# 中文与英文 · Localization

Pulse 的界面有简体中文和英文，在「设置 → 通用 → 语言 / Language」切换，立即生效。系统自带的菜单和面板在下次启动后跟着切换。

- 新安装跟随系统语言。系统首选语言是中文时用中文，其他语言都用英文。
- 已有数据的旧版本用户升级后仍是中文，直到自己切换。
- 设置值保存在 `display.language`（`system`、`zh-Hans`、`en`）。遇到不认识的值，按跟随系统处理。

## 文字怎么写

代码里直接写中文，中文就是查表的键：

```swift
Text(L("今日用量"))
Text(L("\(count) 个会话"))
```

插入的值在键里写作 `%@`，所以第二句的键是 `%@ 个会话`。英文放在 `Resources/Localization/en.lproj/Localizable.strings`：

```
"今日用量" = "Today";
"%@ 个会话" = "%@ {1|session|sessions}";
"已用 %@，共 %@" = "%2$@ in total, %1$@ used";
```

- `%@` 按顺序取值。语序不同时用 `%1$@`、`%2$@` 指定第几个值。
- `{1|session|sessions}` 按第 1 个值选单数或复数，值为 1 时用前一个。
- 整数会自动加千位分隔符。年份用 `Localization.year(_:)`，否则会显示成 `2,026`。
- 日期格式也是一条普通文字，例如 `M月d日` 对应 `MMM d`，通过 `Localization.dateFormatter(_:)` 使用。
- 缺少英文时显示中文原文，不会留空。

少数地方中英文长度差别较大，用 `Localization.isEnglish` 选择宽度或更短的写法。

## 存下来的文字

数据库、设置和小组件快照里的文字始终是中文，这样旧记录和 Windows 版不受影响。显示时用 `Localization.display(_:)` 转换，它能识别带数值的句子和几句拼在一起的说明。项目名、备注等用户自己的内容查不到对应条目，保持原样。

## 小组件

小组件是单独的进程，读不到应用设置，所以语言写在快照的 `language` 字段里。旧快照没有这个字段，按中文显示。小组件目标直接编译 `Localization.swift`，并带有自己的一份译文文件。

## 检查

`LocalizationTests` 会读取 `Sources` 里的全部中文文字，逐条确认有英文、插入的值数量一致。漏译会让测试失败，并列出文件和原文。

## 增加一种语言

1. 复制 `en.lproj` 为新的 `<语言>.lproj` 并翻译。
2. 在 `AppLanguage` 中增加一项，写上该语言自己的名称，并更新 `resolved(preferred:)` 和 `Localization.locale`。代码里按 `isEnglish` 区分的宽度、日期和星期写法也要一起检查。
3. 在 `scripts/build-app.sh` 的 `CFBundleLocalizations` 和 `scripts/generate-xcodeproj.py` 的资源列表中加入新目录。
