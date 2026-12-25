## 1. 变更目的与业务描述（改了什么 / 为什么）

- **改了什么**：
- **为什么改**：
- **关联验收场景 / ADR**（如 `S-07` / `ADR-0003`）：

## 2. 影响模块与风险评估

- **涉及 Target / 模块**：
- **是否涉及高敏模块**（`Shell.swift` / `SensitiveGuard.swift` / `PasteboardGuard.swift` / `ConfigStore.swift` / `UpdateCore.swift` / `CMetrics/` / 权限与签名）：
  - [ ] 否
  - [ ] 是（已完成独立安全与缺陷 Review）
- **主要风险与回滚方式**：

## 3. 验证证据

- [ ] 已运行 `make verify` 且全部通过（请粘贴关键摘要：静态检查、零警告、单测总数、Debug 构建）
- **需真机手动点检的项**：

## 4. 测试文件改动说明

- [ ] 未修改已有测试断言
- [ ] 修改了已有测试文件（请在下方逐条说明改动原因，禁止静默弱化断言）：

## 5. 文档同步清单

- [ ] 已更新 `docs/verification-scenarios.md`（如有新行为或边界变化）
- [ ] 已更新 `docs/architecture.md` 或运行 `make arch-update`（如有模块/依赖/大文件变化）
- [ ] 已新增 `docs/adr/` 记录（如有重要架构或安全决策）
- [ ] 本次为小改动，无需更新上述文档
