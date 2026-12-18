// SPDX-License-Identifier: MIT
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ProviderConfiguration
import PolicyCore

@MainActor
final class ManagedConfigurationModel: ObservableObject {
    static let shared = ManagedConfigurationModel()
    @Published var rules = ""
    @Published var fileSelected = false
    @Published var saveConsent = false
    @Published var deliveryConsent = false
    @Published var runConsent = false
    @Published var liveStatus = "尚未连接"
    @Published var busy = false
    @Published var message = "先读取已保存的配置，再导入 WireGuard 配置并设置需要通过 VPN 访问的地址。保存后不会自动连接。"
    @Published var generation: UInt64?
    @Published var selectionLoaded = false
    var runtimeAvailable: Bool { Bundle.main.object(forInfoDictionaryKey: "VPNPacketFlowRuntime") as? Bool == true }
    private var configuration: Data?
    private var workflow: ManagedAppWorkflow?
    private var operation: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var epoch = UUID()

    private func control() throws -> ManagedAppWorkflow {
        if let workflow { return workflow }
        let created = try ManagedAppWorkflow.open()
        workflow = created
        return created
    }
    func selectConfiguration() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "conf") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let bytes = try ManagedWireGuardInput.readConfigurationFile(url)
            configuration = bytes; fileSelected = true; saveConsent = false
            message = "配置格式检查通过，尚未保存。保存时会继续检查分流规则和地址冲突，不会自动连接 VPN。"
        } catch {
            configuration = nil; fileSelected = false; saveConsent = false
            message = (error as? ManagedWireGuardInputError ?? .file).message
        }
    }
    func refresh() {
        perform { model in
            let control = try model.control(); try await control.refresh()
            model.generation = control.selectedGeneration; model.selectionLoaded = true
            return model.generation.map { "已读取保存的配置（版本 \($0)），不会自动连接。" } ?? "还没有保存的配置，请先导入 WireGuard 配置。"
        }
    }
    func save() {
        guard selectionLoaded, saveConsent, let configuration else { return }
        let rules = self.rules
        perform { model in
            let policy = try ManagedWireGuardInput.encodeIncludePolicy(rules)
            let control = try model.control()
            // Keep the explicit loaded baseline; do not adopt a new selection behind the user.
            try await control.save(configuration: configuration, policyArchive: policy)
            model.generation = control.selectedGeneration
            model.configuration = nil; model.fileSelected = false; model.saveConsent = false
            return "配置和分流规则已保存，尚未连接 VPN。"
        }
    }
    func checkDelivery() {
        guard selectionLoaded, deliveryConsent else { return }
        perform { model in
            let control = try model.control()
            let attempt = try await control.checkDelivery()
            return "连接前检查已提交（编号：\(attempt.uuidString)）。这一步不会连接 VPN。"
        }
    }
    func connect() {
        guard selectionLoaded, runConsent, runtimeAvailable else { return }
        perform { model in
            let control = try model.control()
            let attempt = try await control.connect()
            model.statusTask?.cancel()
            model.statusTask = Task { @MainActor [weak model] in
                while !Task.isCancelled {
                    guard let model else { return }
                    model.liveStatus = control.connectionStateText
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
            return "连接请求已提交（编号：\(attempt.uuidString)）。请查看下方状态；提交请求不代表连接或分流已经成功。"
        }
    }
    func cancel() {
        epoch = UUID(); operation?.cancel(); workflow?.cancel()
        configuration = nil; fileSelected = false; saveConsent = false; runConsent = false
        message = "已请求停止连接，并取消本次操作授权。请根据下方状态确认是否已停止。"
    }
    private func perform(_ body: @escaping @MainActor (ManagedConfigurationModel) async throws -> String) {
        guard !busy else { return }
        busy = true; let current = UUID(); epoch = current
        operation = Task { @MainActor in
            defer { busy = false; operation = nil }
            do {
                let result = try await body(self)
                if epoch == current { message = result }
            } catch {
                if workflow?.publicationUnconfirmed == true {
                    selectionLoaded = false
                    message = "无法确认配置是否保存成功，已暂停连接前检查。请先读取已保存的配置再核对；不要删除 Mac 钥匙串、锁文件或系统 VPN 设置。"
                } else if epoch == current, let admission = error as? ManagedWireGuardInputError {
                    message = admission.message + "（" + admission.rawValue + "）"
                } else if epoch == current {
                    let code = (error as? ManagedTransferError ?? .unavailable).rawValue
                    message = "操作未完成（错误码：\(code)）。请确认应用签名和共享权限匹配；如果存在旧的测试配置，请在“设置 → 开发者工具”中移除。应用不会自动重试或降低权限要求。"
                }
            }
        }
    }
}

@MainActor
struct ManagedConfigurationView: View {
    @ObservedObject private var model = ManagedConfigurationModel.shared
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            ConnectionHomeView(model: model) { selectedTab = 1 }
                .tabItem { Label("连接", systemImage: "power") }
                .tag(0)
            ConfigurationTabView(model: model)
                .tabItem { Label("配置", systemImage: "doc.badge.plus") }
                .tag(1)
            RulesTabView(model: model)
                .tabItem { Label("分流规则", systemImage: "arrow.triangle.branch") }
                .tag(2)
            SettingsTabView(model: model)
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(3)
        }
        .frame(minWidth: 760, minHeight: 600)
    }
}

@MainActor
private struct ConnectionHomeView: View {
    @ObservedObject var model: ManagedConfigurationModel
    let importConfiguration: () -> Void
    @State private var showRunConfirmation = false

    private var configurationSummary: String {
        if !model.selectionLoaded { return "尚未读取配置" }
        if let generation = model.generation { return "已保存配置 · 版本 \(generation)" }
        return "还没有可用的 VPN 配置"
    }

    var body: some View {
        VStack(spacing: 20) {
            HStack(spacing: 12) {
                Image("BrandMascot")
                    .resizable().scaledToFit().frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.runtimeAvailable ? "WireGuard 联调" : "VPN-Splitter").font(.title2).bold()
                    Text(model.runtimeAvailable ? "仅测试按 IPv4 地址分流" : "指定地址走 VPN，其他地址保持直连")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }

            Spacer()

            Image(systemName: "power.circle.fill")
                .font(.system(size: 72))
                .foregroundStyle(.blue)
                .accessibilityHidden(true)
            Text(model.liveStatus)
                .font(.title2).bold()
                .multilineTextAlignment(.center)
            Text(configurationSummary)
                .font(.title3)
                .foregroundStyle(.secondary)

            primaryAction

            if model.selectionLoaded {
                Button("停止连接") { model.cancel() }
                    .disabled(model.busy)
            }

            Text(model.message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: 520)

            Spacer()

            Text("开发预览：连接和分流功能仍在验证中")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(28)
        .confirmationDialog("准备开启 VPN？", isPresented: $showRunConfirmation, titleVisibility: .visible) {
            Button("了解并开启") {
                model.runConsent = true
                model.connect()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这是测试功能，仅支持 IPv4，没有完整断线保护。开启时会按已保存的分流规则更改网络路由。")
        }
    }

    @ViewBuilder
    private var primaryAction: some View {
        if !model.selectionLoaded {
            Button("读取已保存的配置") { model.refresh() }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(model.busy)
        } else if model.generation == nil {
            Button("导入配置", action: importConfiguration)
                .buttonStyle(.borderedProminent).controlSize(.large)
        } else if model.runtimeAvailable {
            Button("开启 VPN") { showRunConfirmation = true }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(model.busy)
        } else {
            Text("当前版本只能管理配置，不能连接 VPN")
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
private struct ConfigurationTabView: View {
    @ObservedObject var model: ManagedConfigurationModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("配置").font(.largeTitle).bold()
                Text("导入 VPN 服务商或管理员提供的 WireGuard 配置文件。")
                    .foregroundStyle(.secondary)

                GroupBox("当前配置") {
                    VStack(alignment: .leading, spacing: 12) {
                        if !model.selectionLoaded {
                            Label("尚未读取已保存的配置", systemImage: "doc")
                        } else if let generation = model.generation {
                            Label("已保存配置 · 版本 \(generation)", systemImage: "checkmark.circle")
                        } else {
                            Label("还没有保存的配置", systemImage: "doc")
                        }
                        Text(model.fileSelected ? "已选择新配置，保存后才会生效" : "没有选择待保存的新配置")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                HStack {
                    Button("读取已保存的配置") { model.refresh() }
                    Button("导入 WireGuard 配置") { model.selectConfiguration() }
                }
                .disabled(model.busy)

                SaveConfigurationButton(model: model)

                Text("当前仅支持单个服务器、IPv4 数字地址和不包含 DNS 设置的配置文件。导入和保存时会自动检查文件与分流规则。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text(model.message).textSelection(.enabled)
            }
            .padding(28)
        }
    }
}

@MainActor
private struct RulesTabView: View {
    @ObservedObject var model: ManagedConfigurationModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("分流规则").font(.largeTitle).bold()
            Text("选择哪些地址通过 VPN，其他地址保持直连。")
                .foregroundStyle(.secondary)
            Text("每行填写一个 IPv4 网段，请向 VPN 服务商或管理员索取。例如：10.0.0.0/8")
                .font(.callout)
            TextEditor(text: $model.rules)
                .font(.system(.body, design: .monospaced))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                .accessibilityLabel("需要通过 VPN 访问的 IPv4 网段")
                .disabled(model.busy)
            HStack {
                SaveConfigurationButton(model: model)
                Text("规则随新导入的配置一起保存；未保存的修改不会生效。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(28)
    }
}

@MainActor
private struct SettingsTabView: View {
    @ObservedObject var model: ManagedConfigurationModel

    var body: some View {
        Form {
            Section("连接前检查") {
                Toggle("我已按系统提示完成授权并断开其他 VPN", isOn: $model.deliveryConsent)
                Button("运行连接前检查（不连接 VPN）") { model.checkDelivery() }
                    .disabled(model.busy || !model.selectionLoaded || !model.deliveryConsent)
            }
            Section("状态与诊断") {
                LabeledContent("连接状态") { Text(model.liveStatus) }
                Text(model.message).textSelection(.enabled)
            }
            Section("当前版本") {
                Text("开发预览：连接和分流功能仍在验证中。仅覆盖 IPv4，没有完整断线保护；系统显示已连接不代表分流已经验证成功。")
                Text("开发者工具位于菜单栏 VPN-Splitter → 设置。")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(20)
    }
}

@MainActor
private struct SaveConfigurationButton: View {
    @ObservedObject var model: ManagedConfigurationModel
    @State private var showSaveConfirmation = false

    var body: some View {
        Button("保存配置") { showSaveConfirmation = true }
            .buttonStyle(.borderedProminent)
            .disabled(model.busy || !model.selectionLoaded || !model.fileSelected)
            .confirmationDialog("保存这份配置？", isPresented: $showSaveConfirmation, titleVisibility: .visible) {
                Button("保存") {
                    model.saveConsent = true
                    model.save()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("配置将保存到本应用专用的 Mac 钥匙串，并保存系统 VPN 设置。保存后不会自动连接。")
            }
    }
}

@MainActor
final class ManagedAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        ManagedConfigurationModel.shared.cancel()
    }
}
