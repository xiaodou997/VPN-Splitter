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
            SplitHeading(symbol: "questionmark.circle", title: "帮助")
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
        let names = "example.com 只代表它自己，*.example.com 才包括 www 等子域名。浏览器用自己的加密 DNS 时，可能不按清单走。"
        var all = [("怎么开始？", (source == .app ? "先在原 VPN 应用里连接。这里的开关只控制分流，关闭后原 VPN 保持连接。" : "选择配置文件，开启时连接 VPN，关闭时断开。") +
                    "添加规则时，选应用、域名或 IP、国家和地区中的一种，再选走法。网站只需添加一次，所有应用都可匹配。未命中时用最后一行的走法。"),
                   ("两条规则都匹配时听哪条？", "只看顺序。把「*.github.com 走 VPN」放在「Chrome 直连」前，Chrome 访问 GitHub 会走 VPN。把 Chrome 移到前面，它访问 GitHub 也会直连。拖动或点行末菜单可调整顺序。「试算」列出所有匹配项，不访问网站。点「优先」会改变方案顺序，点「撤销」可恢复上一次调整。"),
                   ("什么时候用有序分流？", "指定应用访问特定目标，或同时设置两种走法时，试用有序分流。只处理能接管的新 TCP 和 UDP 连接。网站匹配取决于系统有没有提供域名，无法判断时不会主动改为直连。使用默认直连的配置文件时，代理没有运行的流量可能直连。"),
                   ("怎样一起改多条规则？", "点搜索旁的批量管理，选择多行后改走法、启停或移除。遇到不兼容的规则，整批保持原样。"),
                   ("本次匹配次数代表什么？", "有序代理按每个新连接的首个目标计数，交还原 VPN 的匹配也算。没有可靠的首条命中时不计入。仅按地址添加的系统路由没有此项统计。可在「设置 → 通用」关闭显示。"),
                   ("方案怎么用？", "点「管理方案」可在停止后切换、复制或新建方案。先解除所有来源对自建方案的关联，才可删除。同一方案的修改会影响使用它的其他连接。升级前的两份清单分别保留在「日常分流」和「仅指定项目走 VPN」。")]
        if source == .app {
            all += [("为什么应用规则标红？", "点击「处理规则」查看每条异常的原因。可以定位、替换或停用。停用后会继续匹配后面的规则，可能改变连接走法。"),
                    ("装了多个版本怎么办？", "签名标识和开发者相同的版本可以一起处理，首次需要确认。相同副本只算一次，签名冲突时不会自动合并。"),
                    ("怎么给终端里的命令分流？", "打开「添加规则 → 应用 → 命令行工具」，选择 Claude Code、Codex CLI、curl、Git 或 ssh 等已核验的程序。仅在固定安装位置查找。根据实际发起连接的程序匹配，选择终端窗口不一定能选中它启动的工具。Git 使用 SSH 时也要检查 ssh 规则。"),
                    ("清单里的应用打不开", "它可能需要 VPN 才能用。先在清单里关掉它，再重新打开应用。关掉后能用，就让它继续走 VPN。"),
                    ("清单里的应用还在走 VPN", "完全退出应用再打开，因为已经建立的连接不会改变。它启动的其他工具，以及无法确认身份的程序，继续走原来的 VPN。"),
                    ("清单里的网站还在走 VPN", "重新加载网页。" + names + "也可以改为添加浏览器这个应用。")]
        } else {
            if account { all.append(("提示账号或密码不对", "点左边的 VPN 名称，选「账号和密码…」，重新输入一次。仍然不对时，请向提供方确认。")) }
            all += [("连接后，走 VPN 的打不开", "看一下上方是不是「服务器没有回应」。如果是，请向提供方确认配置仍然有效，或换一个网络再试。"),
                    (way == .except ? "选中的还在走 VPN" : "选中的没有走 VPN", "应用要完全退出再打开，已经建立的连接不会改变。网页要重新加载。" + names),
                    ("网站下面写着「查不到地址」", "先看网址有没有写错。VPN 提供 DNS 时由它来查，它可能不认识这个网站。关掉这个网站就能照常打开，或请提供方确认。")]
        }
        all.append(("选了地区，还是走错了路", "地区看的是服务器的 IP 归属地，不是网站属于哪家公司，数据也不是绝对准确。" +
                    (way == .except ? "使用「\(SplitWay.except.name)」时，VPN 的 DNS 可能为国内网站返回国外的服务器地址，于是仍走 VPN。" : "") +
                    "点「查网站走哪条路」能看到它的地址在哪里。需要固定走法时，把这个网站也加进清单。"))
        return all + [("其他网站也受影响", "它们和清单里的网站用着同一个 IP，系统按 IP 选路，分不开。需要分开时，改为选应用。"),
                ("怎么确认生效了？", "点「查网站走哪条路」，分别看 IPv4 和 IPv6 的系统选路。也可以在走 VPN 和不走 VPN 的应用里，分别打开显示公网 IP 的网站，对比两边的地址。"),
                ("什么都打不开", "先关掉。关掉后还是打不开，就和 VPN Splitter 无关，请检查网络和 VPN。"),
                ("会影响哪些连接？", (source == .app ? "默认只分流 IPv4。「设置 → 高级」里可以试用应用、网站、IP 和地区的 IPv6 分流。仅本次运行，只处理新的 TCP、UDP 连接，尚未真机验证。应用规则只匹配已确认身份的组件。请勿选择原 VPN 应用。使用普通地址分流且清单里有 *. 开头的网站时，这些域名的查询先经过 VPN Splitter，再交给原来的 DNS。其他域名解析不变。选中应用或地区时，会试着连接 223.5.5.5，确认能直接上网，对方能看到你的公网 IP。"
                    : "IPv6 也按清单处理。VPN 不支持 IPv6 时，该走 VPN 的 IPv6 连接会立刻断开，程序会改用 IPv4。") +
                    "VPN 意外断开时，VPN Splitter 不会拦住流量，它们可能直接连接。")]
    }
}
#endif
