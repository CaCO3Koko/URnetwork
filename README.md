# URnetwork 住宅节点云端刷新器

把原来依赖本机 mihomo 与 DSH 的节点刷新，迁到 GitHub Actions 的 Windows runner。仓库只保存运行程序与脚本；账号 JWT、Sub-Store 发布配置都不在 Git 历史里。

## 云端流程

1. `actions/checkout` 固定到不可变提交，且不把仓库令牌写入 Git 配置。
2. `scripts/refresh-cloud.ps1` 把 `UrRefresh.exe`、`residential.ps1`、`publish.ps1` 复制到本次 job 的 `RUNNER_TEMP` 临时目录，并解码两个 Actions Secret。
3. 以 `--proxy "" --tries 6` 直连 URnetwork API；先复用仍存活的绑定，死节点才解绑重绑。
4. 要求至少生成 1 个去重存活节点；住宅过滤脚本的处理总数必须等于存活数，才继续发布。
5. 用 HTTP `PATCH` 更新 `publish.config.json` 指定的 Sub-Store 订阅（带 `noCache=true`），随后 `GET` 回读：节点数一致且规范化换行后的 YAML SHA-256 完全一致，才输出 `publish OK`。
6. 无论成功、失败，`finally` 都删除含账号、配置和节点凭据的临时目录。工作流不上传 artifact，不打印 JWT、节点 token 或后端密钥路径。

## 仓库文件

- `UrRefresh.exe`：现有刷新器，保持与本机版本同一构建。
- `residential.ps1`：按 ISP 注释剔除机房线路，生成住宅过滤产物。
- `publish.ps1`：云端使用的加固版；拒绝空节点列表，并把回读哈希不一致当作失败（不再只打印 `False`）。
- `scripts/refresh-cloud.ps1`：解码 Secret、执行、校验退出码与产物、汇总于一步的入口。
- `.github/workflows/refresh.yml`：只读仓库权限、Windows runner、串行并发、75 分钟超时。
- `.gitignore`：防止账号、配置、节点产物与日志被误提交。

## Actions Secrets

在仓库的 Actions Secrets 中配置：

| Secret | 内容 |
| --- | --- |
| `UR_ACCOUNTS_GZIP_B64` | 现有 `accounts.json` 原始字节 → gzip → 单行 Base64。仅复用现有账号池，不在云端建号。 |
| `UR_PUBLISH_CONFIG_JSON` | 现有 `publish.config.json` 的原始 JSON：`backend`、`subName`、`file`。当前发布 `nodes-clash.yaml`，与原定时任务一致。 |

两个值只在 job 运行时注入；日志中不会输出。`UR_PUBLISH_CONFIG_JSON` 中的后端地址与订阅名都属于敏感配置。

## 触发与定时

- 手动：Actions → Refresh URnetwork residential nodes → Run workflow。
- 自动：`30 20 * * 1,3,5`（UTC 周一/三/五 20:30）= 北京时间周二/四/六 04:30，间隔 2、2、3 天。仅默认分支生效。
- 同一组并发串行，不取消正在进行的刷新；失败不会推送半成品。

## 验证标志

一次云端运行成功时，日志与 job summary 应包含：

- `Alive deduplicated nodes: N`（N > 0）
- `Residential-filtered nodes: R / N`
- `PATCH sent: N proxies`、`remote now: N proxies`
- `content hash match: True`
- `publish OK -> …` 与 `Cloud refresh completed successfully.`

日志中的节点出口 IP、国家、城市、ISP、延迟用于排障；节点认证信息不会输出。
