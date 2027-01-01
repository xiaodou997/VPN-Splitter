# 第三方组件与数据声明

VPN Splitter 自有代码和文档采用 [MIT](LICENSE)。第三方代码、补丁中的上游内容、测试夹具和地区数据各自保留原许可与版权声明。请在分发副本时保留适用的声明。[MIT 原文](https://opensource.org/license/mit)要求在软件副本或实质性部分中保留版权和许可声明。

## 随应用分发的内容

下表对应同时编入 WireGuard 和 OpenVPN 的构建。只编入部分协议时，清单会相应缩减。在带扩展的应用内打开「设置 → 通用 → 关于 → 开源许可」可离线查看。具体版本与校验值以各自的锁文件为准。

| 组件 | 许可与原文 | 来源和改动 |
| --- | --- | --- |
| DB-IP IP to Country Lite | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) · [声明](third-party/dbip/NOTICE.txt) | [数据锁](third-party/dbip/build-lock.json)与[转换方式](third-party/dbip/README.md) |
| WireGuardKit | [MIT](third-party/wireguard-apple/COPYING.reference) | [wireguard-apple](https://github.com/WireGuard/wireguard-apple) · [本项目补丁](third-party/wireguard-apple/patches) |
| wireguard-go | [MIT](third-party/wireguard-go/LICENSE.reference) | [wireguard-go](https://github.com/WireGuard/wireguard-go) · [引擎与模块锁](third-party/wireguard-go/build-lock.json) · [macOS 单报文收发补丁](third-party/wireguard-go/patches/0001-darwin-single-datagram.patch) · [单对端数据协程补丁](third-party/wireguard-go/patches/0002-packet-flow-data-workers.patch) |
| Go 标准库及 `golang.org/x/crypto`、`x/net`、`x/sys` | [BSD-3-Clause](third-party/wireguard-go/go.LICENSE.reference) | [Go](https://go.dev/) · 版本见引擎与模块锁 |
| OpenVPN 3 Core | [MPL-2.0](third-party/openvpn/openvpn3.LICENSE.reference) | 本项目选用 MPL-2.0，取得源码的方式见下节 |
| OpenVPN 3 Core 中的 Unicode 转换代码 | [Unicode 声明](third-party/openvpn/unicode.LICENSE.reference) | 随 OpenVPN 3 Core 源码提供 |
| Asio | [Boost Software License 1.0](third-party/openvpn/asio.LICENSE.reference) | [Asio](https://github.com/chriskohlhoff/asio) · 应用 OpenVPN 3 Core 自带的补丁 |
| OpenSSL | [Apache-2.0](third-party/openvpn/openssl.LICENSE.reference) | [OpenSSL](https://github.com/openssl/openssl) · 版本及构建选项见 [OpenVPN 构建锁](third-party/openvpn/build-lock.json) |

[IP Geolocation by DB-IP](https://db-ip.com) — [IP to Country Lite](https://db-ip.com/db/download/ip-to-country-lite)。转换后的 `regions.bin` 仅保留各段起始地址和地区代码，合并相邻同类区间，并将 IPv6 归到 /64。DB-IP 未对本应用或转换结果背书。

## OpenVPN 3 Core 源码

1.3.0 和 1.4.0 使用未经修改的 OpenVPN 3 Core 3.11.9。可免费下载 [对应版本源码归档](https://codeload.github.com/OpenVPN/openvpn3/tar.gz/268396ca6762d0fbc29f3a5fa619765c3a664fa1)，或浏览[该提交](https://github.com/OpenVPN/openvpn3/tree/268396ca6762d0fbc29f3a5fa619765c3a664fa1)。核对 [构建锁](third-party/openvpn/build-lock.json) 中的 `sources.openvpn3.sha256`。Asio 补丁位于该归档的 `deps/asio/patches`。分发可执行文件时请保留对应源码的获取说明，详见 [MPL 2.0 第 3 节](https://www.mozilla.org/en-US/MPL/2.0/)。

## 开发和再分发

- [上游测试夹具](tests/packet_flow/fixtures/upstream/README.md)保留 [wireguard-apple 的 COPYING](tests/packet_flow/fixtures/upstream/COPYING) 和 [wireguard-go 的 LICENSE](tests/packet_flow/fixtures/upstream/LICENSE-go)。
- 构建工具依据[许可清单](tools/external/licenses.py)及锁文件生成包内 `Contents/Resources/Licenses/components.json`。上游模块图还含未链接的依赖，详见[核对记录](docs/adr/ADR-DIST-LIC-01-licenses-in-the-app.md)。
- 升级或新增组件时，请一并核对实际编译文件、静态链接内容、数据署名、补丁、许可原文和对应源码的可获取性，再更新清单和本文。

## V2Fly domain-list-community

The website catalog contains selected, regrouped domain entries from [domain-list-community](https://github.com/v2fly/domain-list-community/tree/6b562c47662274fd1c274e0ff6add469d31e3d14/data). Copyright (c) 2018-2019 V2Ray. [MIT license](third-party/geosite/LICENSE.reference). See [selection and compatibility](docs/adr/ADR-RULE-SITE-01-website-groups.md).
