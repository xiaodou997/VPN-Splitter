// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import PolicyCore
import SwiftUI

struct DNSChooser: View {
    @ObservedObject var product: SplitProduct
    let list: SplitList
    private let choices: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var error: String?
    @State private var selected: Set<String>

    init(product: SplitProduct, list: SplitList) {
        self.product = product
        self.list = list
        let saved = product.split.savedDNS(for: list)
        choices = saved.sorted() + SelectedDNS.choices(list).subtracting(saved).sorted()
        _selected = State(initialValue: saved)
    }

    var body: some View {
        let registered = SelectedDNS.registration(list, adding: selected)
        let visible = choices.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
        VStack(alignment: .leading, spacing: 13) {
            SplitHeading(symbol: "network", title: L("直连 DNS"))
            Text("保存后，此方案每次开启分流时，所选域名和子域的 IPv4 查询都可能在 VPN 外明文发送。本地网络和解析服务能看到查询的域名。")
                .fixedSize(horizontal: false, vertical: true)
            Text("只有能按规则确定直连时才尝试。前面的应用、地区或 IP 代理规则可能使查询沿用原解析。此选项不保证加速。")
                .foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            if choices.isEmpty {
                Text("请先添加直连的网站分类或通配符，并使用有序分流。单个精确域名不能单独选择。")
                    .foregroundStyle(SplitStyle.amber).fixedSize(horizontal: false, vertical: true)
            } else {
                TextField("搜索域名，例如 bilivideo.com", text: $query).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(visible, id: \.self) { name in
                            Toggle("*." + name, isOn: Binding(get: { selected.contains(name) }, set: { on in
                                if on { selected.insert(name) } else { selected.remove(name) }
                            })).toggleStyle(.checkbox).font(.body.monospaced())
                                .disabled(registered.count >= Wildcard.maximum && !registered.contains(name))
                        }
                    }.padding(12)
                }.frame(height: 185).background(SplitStyle.background, in: .rect(cornerRadius: 10))
                HStack {
                    Text(L("已选 \(selected.count) 个，含已有通配符共用 \(registered.count) / 16 个名额。"))
                        .font(.callout).foregroundStyle(SplitStyle.muted)
                    Spacer()
                }
            }
            if let error { Text(error).foregroundStyle(SplitStyle.amber) }
            HStack(spacing: 10) {
                Button("清空选择") { selected = [] }.disabled(selected.isEmpty)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        try product.split.chooseDNS(selected, for: list)
                        dismiss()
                    } catch { self.error = RuleListEditor.message(error) }
                }.buttonStyle(DialogActionStyle(primary: true))
                    .disabled(!product.canChangeNetworkOptions || !product.webRecognition || product.lists.busy ||
                              product.source != .app || product.lists.currentList(.except, source: .app) != list ||
                              (!selected.isEmpty && registered.count > Wildcard.maximum))
            }.buttonStyle(DialogActionStyle())
        }.padding(22).frame(width: 500).background(SplitStyle.paper)
    }
}
#endif
