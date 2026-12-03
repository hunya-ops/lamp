# Lamp 仓库工作规则

## 修改后自动提交、推送与打包发布

- 在本仓库完成代码或配置修改后（除非用户明确要求暂不推送，或当前仅在提问、评审、方案确认阶段），自动执行提交、推送至 GitHub 并跟踪打包发布，无需再次询问。
- 所有 Git 提交、推送与 `gh` 操作必须先遵守 `github-ops` 规范，并通过 `/home/antigravity/.local/bin/gh-repo` 指定仓库 `git@github.com:hunya-ops/lamp.git` 执行。
- 仅暂存与当前任务相关的改动并提交，推送至 `origin main`；若存在无关未提交改动、历史分叉或推送冲突，停止自动推送并先向用户报告。
- 推送 `main` 会自动触发 `.github/workflows/build.yml`（`Build Lamp`），完成 macOS 单元测试（`./test.sh`）、通用打包（`./build.sh dist`）及 `latest` Release 更新。
- 推送后持续跟踪对应 commit 的 GitHub Actions 运行直至 `build` 与 `release` 均完成：
  - 成功后向用户报告 commit SHA、Actions 运行结果以及更新后的 `latest` Release 下载链接与校验和。
  - 若失败，立即拉取失败日志（`gh run view <run-id> --log-failed`）排查修复并重新推送，或说明阻塞原因。
