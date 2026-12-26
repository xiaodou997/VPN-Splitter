// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI

/// One piece of open source inside the app, as tools/external/licenses.py writes it into the
/// bundle (ADR-DIST-LIC-01).
struct OpenSourceComponent: Decodable, Equatable, Identifiable {
    let name, version, license, copyright, source, note, text: String
    var id: String { name }
    var title: String { version.isEmpty ? name : name + " " + version }

    static let bundled = read(Bundle.main.url(forResource: "components", withExtension: "json", subdirectory: "Licenses"))
    /// Empty when a development build carries none.
    static func read(_ file: URL?) -> [Self] {
        guard let file, let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }
}

struct OpenSourceSheet: View {
    let components: [OpenSourceComponent]
    @State var shown: OpenSourceComponent?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let shown {
                HStack(spacing: 12) {
                    Button { self.shown = nil } label: { Label("返回", systemImage: "chevron.left") }
                    Text(shown.title).font(.title3.bold()).lineLimit(1)
                }
                text(shown)
            } else {
                Text("开源许可").font(.title2.bold())
                Text("VPN Splitter 使用了下面这些开源代码。点开可以看许可全文和源代码地址。").foregroundStyle(SplitStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
                list
            }
            HStack { Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(24).frame(width: 640, height: 490).background(SplitStyle.background).tint(SplitStyle.tint)
    }

    private var list: some View {
        ScrollView {
            SplitPanel {
                ForEach(components) { component in
                    if component != components.first { Divider() }
                    Button { shown = component } label: {
                        HStack(spacing: 10) {
                            Text(component.name).fontWeight(.semibold)
                            Text(component.version).foregroundStyle(SplitStyle.muted).lineLimit(1)
                            Spacer()
                            Text(component.license).foregroundStyle(SplitStyle.muted)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(SplitStyle.muted).accessibilityHidden(true)
                        }.padding(.horizontal, 14).frame(minHeight: 38).contentShape(.rect)
                    }.buttonStyle(.plain)
                }
            }
        }
    }
    private func text(_ component: OpenSourceComponent) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(component.copyright)
                if !component.note.isEmpty { Text(component.note) }
                if !component.source.isEmpty { Text("源代码：" + component.source) }
                Divider()
                Text(component.text).font(.system(size: 11, design: .monospaced))
            }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        }.background(SplitStyle.paper, in: .rect(cornerRadius: 10)).id(component.id)
    }
}
#endif
