import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var key: String = KeychainStore.apiKey ?? ""
    @State private var saved = false
    @AppStorage(FeiniuPing.endpointKey) private var pingEndpoint: String = FeiniuPing.defaultEndpoint
    @AppStorage("tailscope.keyValidityDays") private var keyValidityDays: Int = 90
    @State private var testResult: String?
    @State private var testing = false
    @State private var confirmDeleteKey = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("tskey-api-…", text: $key)
                        .font(.system(size: 15).monospaced())
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("Tailscale API Key")
                } footer: {
                    Text("在 Tailscale 管理台 Settings → Keys 生成，权限只需 devices:core:read（或旧版 Read）。只存本机 Keychain，不上传。Key 最长 90 天，过期在 App 里会报 401。")
                }
                Section {
                    Picker("Key 有效期", selection: $keyValidityDays) {
                        Text("7 天").tag(7); Text("30 天").tag(30); Text("60 天").tag(60); Text("90 天").tag(90)
                    }
                } footer: {
                    Text("填你生成 Key 时选的有效期。保存后会在到期前几天发一条本地提醒，免得清单突然报 401。")
                }
                Section {
                    Link(destination: URL(string: "https://login.tailscale.com/admin/settings/keys")!) {
                        HStack { Text("去生成 API Key"); Spacer(); Image(systemName: "arrow.up.forward.app").foregroundStyle(.secondary) }
                    }
                }
                Section {
                    TextField(FeiniuPing.defaultEndpoint, text: $pingEndpoint)
                        .font(.system(size: 15).monospaced())
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("测速点（飞牛）")
                } footer: {
                    Text("Ping、丢包抖动、连接路径、24h 走势、端口探测都由飞牛上的 tailscope-ping v2 提供。连不上时自动回退本机 Ping，设备详情里会标注测速点。上下线推送在飞牛服务里配置（NTFY_URL / BARK_URL）。改完下次刷新生效。")
                }
                Section {
                    Button {
                        testing = true; testResult = nil
                        Task {
                            let r = await FeiniuPing.notifyTest()
                            testResult = r == nil ? "飞牛不可达" : (r == true ? "已发出，看看手机有没有收到" : "飞牛没配置推送（NTFY_URL / BARK_URL）")
                            testing = false
                        }
                    } label: {
                        HStack { Text("发送测试推送"); Spacer(); if testing { ProgressView() } }
                    }
                    .disabled(testing)
                } footer: {
                    if let testResult { Text(testResult) }
                }
                if KeychainStore.apiKey != nil {
                    Section {
                        // 破坏性动作先确认（审查 Lens 4）：删 Key 要去管理台重建，不该一点就没
                        Button("删除已存 Key", role: .destructive) { confirmDeleteKey = true }
                    }
                }
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        KeychainStore.apiKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                        Reminders.requestAuth()
                        Reminders.scheduleAPIKeyReminder(validityDays: keyValidityDays)
                        saved = true; dismiss()
                    }.disabled(key.isEmpty)
                }
            }
            .sensoryFeedback(.success, trigger: saved)
            .confirmationDialog("删除已存的 API Key？", isPresented: $confirmDeleteKey, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    KeychainStore.apiKey = nil; key = ""; Reminders.cancelAPIKeyReminder()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后要重新生成并填入才能继续用，设备清单会停在最后一次数据。")
            }
        }
        .presentationDetents([.medium, .large])
    }
}
