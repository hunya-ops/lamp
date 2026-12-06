# Lamp 仓库工作规则

## 修改后自动提交、推送与 CI 跟踪

- 在本仓库完成代码或配置修改后（除非用户明确要求暂不推送，或当前仅在提问、评审、方案确认阶段），自动执行提交、推送至 `origin main`，无需再次询问。
- 所有 Git 提交、推送与 `gh` 操作必须先遵守 `github-ops` 规范，并通过 `/home/antigravity/.local/bin/gh-repo` 指定仓库 `git@github.com:hunya-ops/lamp.git` 执行。
- 仅暂存与当前任务相关的改动并提交，推送至 `origin main`；若存在无关未提交改动、历史分叉或推送冲突，停止自动推送并先向用户报告。
- 推送 `main` **不会**打包压缩包或发布 GitHub Release。若改动包含非 Markdown 文件，推送后会自动触发 `.github/workflows/ci.yml`（`CI`），执行 `Info.plist` 版本校验、macOS 单元测试（`./test.sh`）与编译验证（`./build.sh dist`）。
- 触发 `CI` 后持续跟踪对应 commit 的 GitHub Actions 运行直至完成：
  - 成功后向用户报告 commit SHA 与 `CI` 运行结果。
  - 若失败，立即拉取失败日志（`gh run view <run-id> --log-failed`）排查修复并重新推送，或说明阻塞原因。

## 版本规划与发版流程

- 采用语义化版本 2.0.0（`MAJOR.MINOR.PATCH`），Git 发布标签格式为 `vMAJOR.MINOR.PATCH`（预发布可使用 `vMAJOR.MINOR.PATCH-<prerelease>`）。
- `Info.plist` 中的 `CFBundleShortVersionString` 必须严格遵循 `MAJOR.MINOR.PATCH` 且与目标发布标签一致；`CFBundleVersion` 为单调递增的正整数，每次发版 `+1`（`1.0.0` 基线对应 Build `8`）。
- 仅在用户明确要求发布新版本时打标签并推送 `v*` 标签（不因常规功能或文档推送自动发版）。
- 推送 `v*` 标签会触发 `.github/workflows/release.yml`（`Release Lamp`），校验版本、运行 `./test.sh`、构建通用二进制（`ARCHS="arm64 x86_64" ./build.sh dist`）、生成 `Lamp-<version>-macos-universal.zip` 与 `SHA256SUMS.txt` 并发布 GitHub Release。
- 推送发布标签后持续跟踪 `Release Lamp` 直至 `build` 与 `release` 均完成：
  - 成功后向用户报告 commit SHA、发布标签、Actions 运行结果、GitHub Release 页面与压缩包下载链接以及 SHA-256 校验和。
  - 若失败，立即拉取失败日志排查修复或说明阻塞原因。
