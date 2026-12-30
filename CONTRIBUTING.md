# 参与 VPN Splitter

欢迎提交文档修正、可复现的问题和小范围改动。默认分支为 `main`。先查阅[验证进度](docs/acceptance-status.md)和[路线图](docs/roadmap.md)，了解哪些行为已在特定版本上得到验证。

## 报告问题

普通问题可在 [Issues](https://github.com/xiaodou997/VPN-Splitter/issues) 提交。请写明应用版本与构建号、macOS 版本、使用哪种来源、最小复现步骤、预期结果和实际表现。规则示例可用 `example.com`。请区分试算、系统选路和实际出口，只报告两条路径是否相同。

安全问题按 [SECURITY.md](SECURITY.md) 处理。不要附真实配置、密钥、签名资料、完整日志、网络快照或未脱敏截图。

## 修改和测试

1. 从最新的 `main` 创建贡献分支，围绕一个问题修改。工程约定见 [AGENTS.md](AGENTS.md)。原始范围和阶段门槛见[方案](docs/plan-v0.1.md)与[基线决策](docs/adr/ADR-001-v0.1-baseline.md)。
2. 先用合成数据复现。界面预览、协议引擎和完整构建有不同的依赖，按[开发指南](docs/development.md)选择入口。界面和规则改动可从以下离线检查开始。

   ```sh
   /bin/bash dev.sh doctor
   /bin/bash dev.sh external-test
   /bin/bash dev.sh external-flow-test
   /bin/bash dev.sh external-execution-test
   ```

3. 提交前运行 `git diff --check`，检查暂存差异和新增文件。文档修改请核对相对链接和命令，行为变更请补充相应测试。真实网络与系统权限测试请遵循[安全边界](SECURITY.md)。
4. 向 `main` 提交 PR。说明关联的任务、需求和测试编号，列出权限影响、失败及恢复方式、已执行与未执行的验证。结果可参考[证据模板](docs/evidence/template.md)。请分开记录代码实现、编译、签名和真机结果。

## 许可和依赖

提交前确认有权贡献相应内容。项目自有代码和文档按 [MIT](LICENSE) 分发。新增架构、依赖或产品保证需先更新[设计决定](docs/adr)。引入第三方内容前核实来源、版本、许可和修改要求，同步更新[第三方声明](THIRD_PARTY_NOTICES.md)、锁文件及应用内许可清单。不要把本机构建目录、安装包或下载缓存提交到源码仓库。
