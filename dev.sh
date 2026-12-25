#!/bin/bash
# SPDX-License-Identifier: MIT
# One development entrypoint. No installation, Git writes or implicit downloads.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
MODE=${1:-doctor}
if [[ $# -gt 0 ]]; then shift; fi
usage() {
    cat <<'TEXT'
用法：/bin/bash dev.sh [doctor [app|engine]|run|test|engine [--fetch]|engine-flow [--fetch]|engine-test|provider-test|packet-flow-test|provider-build [--fetch] [--sign] [--unified [--route-trial]]|provider-runtime-test|external-run|external-build|external-test|external-executor-build|external-execution-test|external-helper-build [--identity NAME --team-id TEAM] [--route-trial [--sustained]]|external-helper-test|external-flow-signing-preflight [--team-id TEAM]|external-flow-build [--applications [--wireguard [--openvpn] [--fetch]]] [--sign --identity NAME --team-id TEAM --app-profile NAME --extension-profile NAME]|external-flow-test|openvpn-engine-build [--fetch]|openvpn-test]
  doctor          只读检查，一次列出全部环境问题；默认检查界面开发环境
  doctor engine   检查原生引擎构建环境，包括 Go；不下载、不构建
  run             构建并打开 LocalDev；不需要 Go，不连接 VPN
  test            运行 LocalDev 的离线回归
  engine --fetch  下载固定公开源码/模块，编译链接候选；不运行产物
  engine          仅使用已有缓存构建候选，缺缓存即停止
  engine-flow     编译公共 packetFlow 数据通道候选；可加 --fetch；不运行产物
  engine-test     运行设置完成门控和构建工具离线测试；不需要 Go
  provider-test   运行正式启动元数据与入口离线测试；不连接 VPN
  packet-flow-test 运行数据包桥接离线测试；需要已有 Go/Swift/C 编译器，不安装工具
  provider-build  构建集成 packetFlow 的正式 App/扩展，默认 unsigned；--fetch 下载固定依赖，--sign 使用本地签名；不安装、不启动
  加 --unified 构建统一窗口内部候选，--route-trial 仅配合 --unified --sign 编入显式试用权限\n  provider-runtime-test 运行正式生命周期、设置门控与运行授权离线回归；不修改网络
  external-run    构建并打开第三方 VPN 只读识别/规则预览；无需开发签名或 Go
  external-build  只编译 External 开发预览，不打开、不检测网络
  external-test   External 纯逻辑与入口离线回归，不修改网络
  external-executor-build 仅编译有限前台路由执行器，不运行、不提权、不安装 Helper
  external-execution-test 运行有限执行/撤销与持久化标记离线回归，不修改网络
  external-helper-build 构建独立控制 App/受限 Helper；默认不可授权、不安装、不运行；签名/试写显式选择
  external-helper-test 会话、身份合同、客户端/界面与构建离线回归，不注册服务或修改网络
  external-flow-signing-preflight 只读列出 Developer ID identity 与匹配 Flow Probe 的 provisioning profile 候选
  external-flow-build 加 --applications 构建 VPN Splitter、网络扩展与内嵌路由服务；再加 --wireguard 编入 WireGuard 连接（需要 Go），再加 --openvpn 编入 OpenVPN 连接；首次用 --fetch 下载固定依赖；默认 unsigned；--sign 显式 Developer ID 签名；永不安装/激活
  external-flow-test 规则 first-match、wire、签名合同离线回归；不激活 Network Extension
  openvpn-engine-build 编译固定版本的 OpenVPN 核心与本机测试服务端；首次用 --fetch 下载；不安装
  openvpn-test    OpenVPN 离线合同、扩展会话与真实协议回归；只用本机 127.0.0.1，不修改网络
不需要历史补丁或 ZIP；本入口不执行 git pull 或安装任何软件。
TEXT
}
require_python() {
    if ! command -v python3 >/dev/null 2>&1; then
        echo 'E_PYTHON：开发工具需要 Python 3.9+；请先安装或检查 PATH。应用运行不需要 Python。' >&2
        exit 2
    fi
    if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)'; then
        echo 'E_PYTHON：当前 Python 版本低于 3.9；请使用受支持的 Python 3。不会自动安装。' >&2
        exit 2
    fi
    export PYTHONDONTWRITEBYTECODE=1
}
case "$MODE" in
    doctor)
        [[ $# -le 1 && ${1:-app} =~ ^(app|engine)$ ]] || { usage >&2; exit 2; }
        require_python
        exec python3 "$ROOT/tools/dev/doctor.py" "${1:-app}"
        ;;
    run)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        exec /bin/bash "$ROOT/tools/localdev/build.sh" run
        ;;
    test)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        require_python
        exec /bin/bash "$ROOT/tools/localdev/test.sh"
        ;;
    engine)
        [[ $# == 0 || ( $# == 1 && $1 == --fetch ) ]] || { usage >&2; exit 2; }
        require_python
        python3 "$ROOT/tools/dev/doctor.py" engine
        exec /bin/bash "$ROOT/tools/wireguard/build.sh" build "$@"
        ;;
    engine-flow)
        [[ $# == 0 || ( $# == 1 && $1 == --fetch ) ]] || { usage >&2; exit 2; }
        require_python
        python3 "$ROOT/tools/dev/doctor.py" engine
        exec /bin/bash "$ROOT/tools/wireguard/build.sh" build --packet-flow "$@"
        ;;
    packet-flow-test)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        require_python
        exec python3 -m unittest discover -s "$ROOT/tests/packet_flow" -v
        ;;
    engine-test)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        require_python
        exec /bin/bash "$ROOT/tools/wireguard/test.sh"
        ;;
    provider-test)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        require_python
        exec /bin/bash "$ROOT/tools/provider/test.sh"
        ;;
    provider-build)
        require_python
        exec python3 "$ROOT/tools/provider/build-runtime.py" "$@"
        ;;
    provider-runtime-test)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        require_python
        exec /bin/bash "$ROOT/tools/provider/runtime-test.sh"
        ;;
    external-run|external-build)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        require_python
        exec python3 "$ROOT/tools/external/build.py" "${MODE#external-}"
        ;;
    external-test)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        require_python
        exec /bin/bash "$ROOT/tools/external/test.sh"
        ;;
    external-executor-build)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        require_python
        exec python3 "$ROOT/tools/external/executor-build.py"
        ;;
    external-execution-test)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        require_python
        exec /bin/bash "$ROOT/tools/external/execution-test.sh"
        ;;
    external-helper-build)
        require_python
        exec python3 "$ROOT/tools/external/helper-build.py" "$@"
        ;;
    external-helper-test)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        require_python
        exec /bin/bash "$ROOT/tools/external/helper-test.sh"
        ;;
    external-flow-signing-preflight)
        [[ $# -le 2 ]] || { usage >&2; exit 2; }
        require_python
        exec python3 "$ROOT/tools/external/flow-signing-preflight.py" "$@"
        ;;
    external-flow-build)
        require_python
        exec python3 "$ROOT/tools/external/flow-build.py" "$@"
        ;;
    external-flow-test)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        require_python
        exec /bin/bash "$ROOT/tools/external/flow-test.sh"
        ;;
    openvpn-engine-build)
        [[ $# == 0 || ( $# == 1 && $1 == --fetch ) ]] || { usage >&2; exit 2; }
        require_python
        exec python3 "$ROOT/tools/openvpn/engine.py" --tests "$@"
        ;;
    openvpn-test)
        [[ $# == 0 ]] || { usage >&2; exit 2; }
        require_python
        exec python3 "$ROOT/tests/openvpn/parallel.py"
        ;;
    help|-h|--help) usage ;;
    *) usage >&2; exit 2 ;;
esac
