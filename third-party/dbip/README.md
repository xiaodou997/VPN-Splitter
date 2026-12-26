# 国家和地区的归属数据

`regions.bin` 由 [DB-IP](https://db-ip.com) 的 IP to Country Lite 转换而来，用来判断一个 IP 地址属于哪个国家或地区（[ADR-RULE-GEO-01](../../docs/adr/ADR-RULE-GEO-01-regions.md)）。

- **许可：** 数据按 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 提供，不适用仓库的 MIT 许可。使用时要写明来自 DB-IP 并给出链接，应用在选择地区的窗口和「开源许可」里都有。
- **改动：** 只留下每一段的起始地址和国家代码，合并了相邻的相同项，IPv6 归到 /64。DB-IP 没有为这份改动背书。
- **版本和校验值：** [`build-lock.json`](build-lock.json)。

## 换成新的一个月

1. 从 [DB-IP 的页面](https://db-ip.com/db/download/ip-to-country-lite)下载 CSV，不改文件名。
2. 运行 `python3 -I tools/external/regions.py <文件>`，相同的文件总是得到相同的表。
3. 核对输出里的 `csv.sha1` 和页面上写的一致，再运行离线测试。

应用自己不下载数据，随新版本一起更新。
