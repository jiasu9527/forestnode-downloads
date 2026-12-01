# Forestnode 节点程序下载

Forestnode 是兼容 UniProxy 面板的 Rust 节点服务端。本仓库提供 Linux amd64 和 arm64 节点程序、安装脚本和 SHA-256 校验清单。当前稳定版是 v0.4.1，候选版 v0.4.2-rc.4 改进了 AnyTLS 并发下载时的缓冲处理，并增加业务流队列超时统计。

## 一键安装和升级

在使用 systemd 和 journald 的 Linux 服务器上，以 root 身份运行对应版本的命令。首次安装按提示输入面板地址、节点 ID 和节点 API 密钥。已有安装会复用本机配置，更新程序时服务会重启。

**稳定版 v0.4.1**

```sh
curl -fsSL --retry 3 https://raw.githubusercontent.com/jiasu9527/forestnode-downloads/v0.4.1/install.sh -o forestnode-install.sh && bash forestnode-install.sh --version v0.4.1
```

**候选版 v0.4.2-rc.4**

```sh
curl -fsSL --retry 3 https://raw.githubusercontent.com/jiasu9527/forestnode-downloads/v0.4.2-rc.4/install.sh -o forestnode-install.sh && bash forestnode-install.sh --version v0.4.2-rc.4
```

面板模板可保留原有的 `--api-host`、`--node-id`、`--api-key` 参数，或使用 `FORESTNODE_API_KEY` 环境变量。原模板若使用 `script/install.sh`，本仓库同一版本标签也提供该入口。

## 验证下载

安装器会自动检测架构，下载对应的压缩包和同版本的校验清单，并验证 SHA-256。手动核验时，把安装包和该版本的 `SHA256SUMS` 文件放在同一目录。例如，验证本标签的安装包可执行下面的命令。

```sh
sha256sum --ignore-missing -c forestnode-0.4.2-rc.4-SHA256SUMS
```

[下载指定版本的文件](https://github.com/jiasu9527/forestnode-downloads/releases/tag/v0.4.2-rc.4)

## 许可证和对应版本源码

Forestnode 使用 Mozilla Public License 2.0。收到可执行文件的用户可以通过本仓库的 Issues 免费索取与所收版本对应的 MPL-2.0 源码。请提供版本号（例如 `v0.4.2-rc.4`），维护者会提供该版本对应源码的获取方式。请勿提交节点密钥或服务器登录信息。第三方依赖的许可证和声明随压缩包提供。

[提交源码请求](https://github.com/jiasu9527/forestnode-downloads/issues/new) · [MPL-2.0](https://www.mozilla.org/MPL/2.0/)
