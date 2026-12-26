# ADR-DIST-LIC-01 · 应用内的开源许可

2026-12-26 · Accepted（用户要求）· DIST-LIC-01、DIST-02、T-U06

应用里静态链接了第三方代码，许可要求随应用附上声明，OpenVPN 部分还要说明源码怎么取得。以前应用里没有这些内容。

## 决定

1. **放在“设置 → 通用 → 关于 → 开源许可”。** 先列组件，点开看版本、版权、来源和许可全文。不联网，不打开浏览器，链接可以选中复制。
2. **内容在构建时生成，进应用包，随应用签名。** 版本和来源取自 `third-party/` 的锁定文件，不另外手写一份。没有编进去的协议不列出。
3. **只列真正编进应用的组件。** 按静态库的符号和编译依赖核对，结果是下表。wireguard-go 锁定文件里的 gVisor、btree、wintun 和 `x/time` 没有链接，不列。
4. **OpenVPN 3 Core 选 MPL-2.0。** 页面写明源码没有改动、准确的提交号和下载地址。上游自带的 asio 补丁在同一份源码里。
5. **缺少许可内容时构建失败**，制作 DMG 时也会检查。

| 组件 | 许可 | 随哪种构建 |
| --- | --- | --- |
| VPN Splitter | MIT | 全部 |
| WireGuardKit、wireguard-go | MIT | `--wireguard` |
| Go 标准库，`golang.org/x` 的 crypto、net、sys | BSD-3-Clause | `--wireguard` |
| OpenVPN 3 Core | MPL-2.0 | `--openvpn` |
| Unicode 转换代码（在 OpenVPN 3 Core 里） | Unicode 声明 | `--openvpn` |
| asio | BSL-1.0 | `--openvpn` |
| OpenSSL | Apache-2.0 | `--openvpn` |

## 权限、失败和恢复

没有新增权限、依赖和下载。读不到内容时不显示这一行，其他功能不受影响。

## 限制

- 升级第三方组件时要重新核对这张表。版本号会自动跟随锁定文件，新带进来的组件不会自动发现。
- OpenVPN 的下载地址在 GitHub。对外发布时应自己保留一份同样的源码包，以防地址失效。
- 这里记录的是工程核对，不是法律意见。
