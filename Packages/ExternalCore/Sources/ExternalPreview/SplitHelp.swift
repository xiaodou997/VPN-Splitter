// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import SwiftUI

/// Starts from what the user sees, not from what may have caused it.
struct SplitHelp: View {
    @ObservedObject var product: SplitProduct
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SplitHeading(symbol: "questionmark.circle", title: L("帮助"))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Self.answers(product.source, product.way, account: product.connection?.openVPN?.needsAccount == true), id: \.0) { question, answer in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(question).font(.headline)
                            Text(answer).foregroundStyle(SplitStyle.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if product.position != .off {
                    Button("先关掉试试") { product.turn(.off); dismiss() }
                }
                Spacer()
                Button("知道了") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 520, height: 520)
    }

    static func answers(_ source: SplitSource, _ way: SplitWay, account: Bool = false) -> [(String, String)] {
        let names = L("example.com 只代表它自己，*.example.com 才包括 www 等子域名。浏览器用自己的加密 DNS 时，可能不按清单走。")
        var all = [(L("如何反馈版本和切换语言？"), L("点主窗口右下角的版本号，或选择「帮助 → 复制版本信息」。复制内容仅含产品名、版本和构建号。在「设置 → 通用 → 语言」中选择简体中文或 English，立即生效。")),
                   (L("没有开发者签名的应用能选吗？"), L("可以。「本地构建」和「资源异常」需要确认当前主程序，更新后需要重新确认。资源异常表示包内文件可能被改动，请先核实来源。完全无签名时，系统无法识别连接来源，只能先保存为停用规则。主程序签名损坏或标识冲突的应用无法添加。")),
                   (L("怎么开始？"), (source == .app ? L("先在原 VPN 应用里连接。这里的开关只控制分流，关闭后原 VPN 保持连接。") : L("选择配置文件，开启时连接 VPN，关闭时断开。")) +
                    L("添加规则时，选应用、域名或 IP、国家和地区中的一种，再选走法。网站只需添加一次，所有应用都可匹配。未命中时用最后一行的走法。")),
                   (L("两条规则都匹配时听哪条？"), L("只看顺序。把「*.github.com 走 VPN」放在「Chrome 直连」前，Chrome 访问 GitHub 会走 VPN。把 Chrome 移到前面，它访问 GitHub 也会直连。上下拖动规则松手后，或用行末菜单移位后，自动保存顺序。在「策略」列点「直连」或「代理」即可启用，代理表示走 VPN。点「关闭」会跳过这一条，继续匹配。双击名称可编辑。「规则测试」按输入条件列出匹配项，不访问网站。「试试优先」仅预览，确认更改后才会保存。点「更多 → 撤销规则修改」可恢复上一次调整。")),
                   (L("搜索框能输入什么？"), L("可以按名称搜索，也可以输入「让 Safari 直连」「example.com 走 VPN」预填规则，确认后保存。输入「Chrome 访问 api.github.com」可带入规则测试，应用需已在清单中且能唯一识别。")),
                   (L("什么时候用有序分流？"), L("同时设置两种走法或限定应用和目标时，按顺序判断新连接。用 VPN 应用时，若系统缺少域名，可自动核对直连网站的 DNS 地址和网页连接里的名称。加密名称和复用连接可能无法识别。用默认直连的配置文件时，代理未运行的流量可能直连。")),
                   (L("怎样一起改多条规则？"), L("点「更多 → 批量管理」，选择多行后改走法、启停或移除。遇到不兼容的规则，整批保持原样。")),
                   (L("本次匹配次数代表什么？"), L("有序代理按每个新连接的首个目标计数，交还原 VPN 的匹配也算。没有可靠的首条命中时不计入。仅按地址添加的系统路由没有此项统计。可在「设置 → 通用」关闭显示。")),
                   (L("方案怎么用？"), L("点规则列表上方的方案名称可在停止后切换、复制或新建方案。先解除所有来源对自建方案的关联，才可删除。同一方案的修改会影响使用它的其他连接。升级前的两份清单分别保留在「日常分流」和「仅指定项目走 VPN」。"))]
        if source == .app {
            all += [(L("为什么应用规则标红？"), L("点击「处理规则」查看每条异常的原因。可以定位、替换或停用。停用后会继续匹配后面的规则，可能改变连接走法。")),
                    (L("装了多个版本怎么办？"), L("签名标识和开发者相同的版本可以一起处理，首次需要确认。相同副本只算一次，签名冲突时不会自动合并。")),
                    (L("怎么给终端里的命令分流？"), L("打开「添加规则 → 应用 → 命令行工具」，选择 Claude Code、Codex CLI、curl、Git 或 ssh 等已核验的程序。仅在固定安装位置查找。根据实际发起连接的程序匹配，选择终端窗口不一定能选中它启动的工具。Git 使用 SSH 时也要检查 ssh 规则。")),
                    (L("清单里的应用打不开"), L("它可能需要 VPN 才能用。先在清单里关掉它，再重新打开应用。关掉后能用，就让它继续走 VPN。")),
                    (L("清单里的应用还在走 VPN"), L("完全退出应用再打开，因为已经建立的连接不会改变。它启动的其他工具，以及无法确认身份的程序，继续走原来的 VPN。")),
                    (L("清单里的网站还在走 VPN"), L("重新加载网页。") + names + L("也可以改为添加浏览器这个应用。"))]
        } else {
            if account { all.append((L("提示账号或密码不对"), L("点左边的 VPN 名称，选「账号和密码…」，重新输入一次。仍然不对时，请向提供方确认。"))) }
            all += [(L("连接后，走 VPN 的打不开"), L("看一下上方是不是「服务器没有回应」。如果是，请向提供方确认配置仍然有效，或换一个网络再试。")),
                    (way == .except ? L("选中的还在走 VPN") : L("选中的没有走 VPN"), L("应用要完全退出再打开，已经建立的连接不会改变。网页要重新加载。") + names),
                    (L("网站下面写着「查不到地址」"), L("先看网址有没有写错。VPN 提供 DNS 时由它来查，它可能不认识这个网站。关掉这个网站就能照常打开，或请提供方确认。"))]
        }
        all.append((L("选了地区，还是走错了路"), L("地区看的是服务器的 IP 归属地，不是网站属于哪家公司，数据也不是绝对准确。") +
                    (way == .except ? L("使用「\(SplitWay.except.name)」时，VPN 的 DNS 可能为国内网站返回国外的服务器地址，于是仍走 VPN。") : "") +
                    L("点「查网站走哪条路」能看到它的地址在哪里。需要固定走法时，把这个网站也加进清单。")))
        return all + [(L("其他网站也受影响"), L("它们和清单里的网站用着同一个 IP，系统按 IP 选路，分不开。需要分开时，改为选应用。")),
                (L("怎么确认生效了？"), L("点「查网站走哪条路」，分别看 IPv4 和 IPv6 的系统选路。也可以在走 VPN 和不走 VPN 的应用里，分别打开显示公网 IP 的网站，对比两边的地址。")),
                (L("什么都打不开"), L("先关掉。关掉后还是打不开，就和 VPN Splitter 无关，请检查网络和 VPN。")),
                (L("会影响哪些连接？"), (source == .app ? L("默认只分流 IPv4。「设置 → 高级」里可以试用应用、网站、IP 和地区的 IPv6 分流。仅本次运行，只处理新的 TCP、UDP 连接，尚未真机验证。应用规则只匹配已确认身份的组件。请勿选择原 VPN 应用。使用普通地址分流且清单里有 *. 开头的网站时，这些域名的查询先经过 VPN Splitter，再交给原来的 DNS。其他域名解析不变。选中应用或地区时，会试着连接 223.5.5.5，确认能直接上网，对方能看到你的公网 IP。")
                    : L("IPv6 也按清单处理。VPN 不支持 IPv6 时，该走 VPN 的 IPv6 连接会立刻断开，程序会改用 IPv4。")) +
                    L("VPN 意外断开时，VPN Splitter 不会拦住流量，它们可能直接连接。"))]
    }
}
#endif
