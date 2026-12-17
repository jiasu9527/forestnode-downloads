# Forestnode 节点程序下载

Forestnode 是兼容 UniProxy 面板的 Rust 节点服务端。**[v0.4.2-rc.5 候选版](https://github.com/jiasu9527/forestnode-downloads/releases/tag/v0.4.2-rc.5)** 修复了 AnyTLS 会话因持有长期静默子流而持续占用名额的问题。此仓库的 `main` 和 `v0.4.2-rc.5` 安装脚本默认选择 rc.5。稳定版 v0.4.1 仍可单独安装。

## 一键安装和升级

适用于使用 systemd 和 journald 的 Linux amd64 和 arm64。以 root 身份运行。首次安装会提示输入面板地址、节点 ID 和 API 密钥。升级会复用本机配置并重启服务，现有连接会中断。请先备份配置和计费状态，建议先在单台节点验证。

**候选版 v0.4.2-rc.5**

```sh
curl -fsSL --retry 3 https://raw.githubusercontent.com/jiasu9527/forestnode-downloads/v0.4.2-rc.5/install.sh -o forestnode-install.sh && bash forestnode-install.sh --version v0.4.2-rc.5
```

**稳定版 v0.4.1**

```sh
curl -fsSL --retry 3 https://raw.githubusercontent.com/jiasu9527/forestnode-downloads/v0.4.1-monitor.1/install.sh -o forestnode-install.sh && bash forestnode-install.sh --version v0.4.1
```

面板模板可保留原有的 `--api-host`、`--node-id`、`--api-key` 参数，或使用 `FORESTNODE_API_KEY` 环境变量。同一版本标签也提供 `script/install.sh` 兼容入口。使用旧标签的命令需要更新版本才能获得修复。

## rc.5 的 AnyTLS 回收策略

TCP 和 UDP-over-TCP 子流独立计时，双向任一方向有业务流量都会刷新本子流计时。其他子流、AnyTLS 心跳与系统 TCP Keepalive 不会续期。最后一条子流退出后，空会话才重新计时。Linux 的 AnyTLS 入站已启用 TCP Keepalive，底层连接连续 60 秒无法写完一批帧时会关闭整个会话。

在对应的 `Nodes` 元素中按需加入以下字段，保留其他配置。单位为秒。两个子流阈值默认分别为 7200 和 300，空会话默认关闭回收，示例将其启用为 300 秒。每项均可设为 0 独立停用。

```json
{
  "AnyTLSIdleSessionTimeout": 300,
  "AnyTLSIdleTCPStreamTimeout": 7200,
  "AnyTLSIdleUDPStreamTimeout": 300
}
```

完全静默超过两小时的 SSH 或推送连接也会到期。可增加应用层保活或调高 TCP 阈值。换用 rc.5 后，可用 `systemctl reload forestnode` 热加载三个阈值。已有子流保留静默时长，缩短阈值可能立即触发回收。

```sh
forestnode --version
journalctl -u forestnode --since '15 minutes ago' --no-pager --grep 'anytls_sessions|anytls_stream_idle_timeout|anytls_idle_reload'
```

每分钟的 `anytls_sessions` 提供静默子流数量、累计回收量和会话拒绝数。每节点每分钟最多输出 30 条子流回收明细，超出部分仍计入累计值。

## Cloudflare DDNS 与阻断检测

可选的 DDNS 监控组件沿用独立版本 `v0.4.1-monitor.1`。在面板生成的一键安装命令中，`--enable-ddns` 配合 `--cf-token`、`--cf-record` 更新指定 A 或 AAAA 记录，`--enable-block-check` 配合 `--block-check-url` 检查连通性。自动换 IP 还需要供应商提供的 `--change-ip-curl`。仅开启检测时，定时器记录连续失败次数。监控组件适用于使用 systemd、glibc 和 CPython 3.8 或更新版本的 Linux amd64、arm64。

已有 `v2node-ddns.timer` 的节点在升级时迁移旧配置和冷却状态。监控配置保存在 `/etc/forestnode/ddns.env`，权限为 600。使用 `systemctl list-timers forestnode-ddns.timer` 查看排程，使用 `forestnode-ddns status` 查看状态，使用 `journalctl -u forestnode-ddns.service -n 20` 查看最近的探测结果。

## 验证下载

安装器会自动检测架构，下载对应的压缩包和同版本的校验清单，并验证 SHA-256。手动核验时，把安装包和该版本的 `SHA256SUMS` 文件放在同一目录。例如，验证本标签的安装包可执行下面的命令。

```sh
sha256sum --ignore-missing -c forestnode-0.4.2-rc.5-SHA256SUMS
```

[下载 rc.5 安装包和校验清单](https://github.com/jiasu9527/forestnode-downloads/releases/tag/v0.4.2-rc.5)

## 许可证和对应版本源码

Forestnode 使用 Mozilla Public License 2.0。收到可执行文件的用户可以通过本仓库的 Issues 免费索取与所收版本对应的 MPL-2.0 源码。请提供版本号（例如 `v0.4.2-rc.5`），维护者会提供该版本对应源码的获取方式。请勿提交节点密钥或服务器登录信息。第三方依赖的许可证和声明随压缩包提供。

[提交源码请求](https://github.com/jiasu9527/forestnode-downloads/issues/new) · [MPL-2.0](https://www.mozilla.org/MPL/2.0/)
