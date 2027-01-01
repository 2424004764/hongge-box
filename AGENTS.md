# 项目协作与发版规则

## 版本备注（Release Notes）规则

- **严禁写死版本备注**：`.github/workflows/build.yml` 中的 GitHub Release 备注不得写死固定功能列表，必须根据本次实际改动内容动态生成。
- **自动生成机制**：构建流程会自动提取上一个 `v*` 标签到当前 `HEAD` 之间的提交记录作为“本次更新”；如手动通过 `workflow_dispatch` 触发，可传入 `release_notes` 覆盖为本次定制的中文更新说明。
- **提交信息要求**：每次修改 `app/**` 并准备发版时，commit 标题应准确概括本次实际改动内容（建议直接使用清晰的中文描述，便于 Release 页面直接阅读）。

## 构建与提交规则

- 仅修改文档、规则或 CI 配置且无需重新打包 APK 时，请在 commit 标题末尾附加 `[skip ci]`，避免产生无实质改动的重复版本。
- 修改 `app/**` 后提交前先运行 `flutter test` 与 `flutter analyze --no-fatal-infos` 验证通过。
