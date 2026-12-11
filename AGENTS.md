# EasyBar 项目开发与发版规范

## 通用规则

1. 用中文回复。
2. 不熟悉的功能别从零写，先去 GitHub 或互联网上搜开源项目，对比思路再动手。

## 发版规范

1. **CI 只创建 Draft Release**：[.github/workflows/release.yml](.github/workflows/release.yml) 负责双架构测试、代码签名、打包并创建带 `--draft` 标记的 Release，不自动拼装固定说明或原始英文 commit 列表。
2. **发版说明由 Agent 总结撰写（无固定模板）**：
   - 禁止添加「下载 / 安装」等固定模板段落，禁止直接粘贴 GitHub 自动生成的原始 commit 列表。
   - 必须由 Agent 根据上一个 tag 至当前 tag 之间的所有 commit 信息，提炼并撰写**中英双语**变更说明（包含 `## 中文`、`## English` 以及 `**Full Changelog**` 对比链接）。
3. **核对产物并正式发布**：
   - CI 跑完后，检查 Draft Release 下 6 份产物齐全（arm64 与 x86_64 的 `.dmg` 和 `.app.zip`，以及 `SHA256SUMS.txt` 和 `SHA256SUMS.txt.sig`）。
   - 执行 `gh release edit <tag> --draft=false --notes-file -` 写入总结好的中英双语变更说明并取消 Draft 状态正式发布。
