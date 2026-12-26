import SwiftUI

/// 给一台设备设置要探测的 TCP 端口（探测由飞牛发起，设备详情里显示通/不通）
struct PortsEditor: View {
    let device: TSDevice
    @Environment(DeviceStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    private static let presets: [(Int, String)] = [(22, "SSH"), (80, "HTTP"), (443, "HTTPS"), (3389, "RDP"), (8080, "8080")]

    private var parsed: [Int] {
        var seen = Set<Int>()
        return text.split(whereSeparator: { ", ，、\n".contains($0) })
            .compactMap { Int($0) }
            .filter { (1...65535).contains($0) && seen.insert($0).inserted }
            .prefix(8).map { $0 }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("22, 80, 5666", text: $text)
                        .font(.system(size: 15).monospaced())
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                    HStack {
                        ForEach(Self.presets, id: \.0) { port, name in
                            Button(name) { add(port) }
                                .buttonStyle(.glass).controlSize(.small) // 1.27：预设小片换系统玻璃按钮，与详情动作行同一套
                        }
                    }
                } header: {
                    Text("\(device.displayName) · TCP 端口")
                } footer: {
                    Text("最多 8 个，逗号分隔。ICMP 通不代表服务能用——这里测的是真正连上端口。由飞牛发起探测，飞牛不可达时不显示。")
                }
                if !(store.ports[device.id] ?? []).isEmpty {
                    // 只是清空输入、保存才生效，不用破坏性红色误导（审查 Lens 5）
                    Section { Button("清除所有端口") { text = "" } }
                }
            }
            .navigationTitle("探测端口")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.setPorts(device.id, parsed)
                        let d = device
                        Task { await store.loadProbes(for: d) }
                        dismiss()
                    }
                }
            }
            .onAppear { text = (store.ports[device.id] ?? []).map(String.init).joined(separator: ", ") }
        }
        .presentationDetents([.medium])
    }

    private func add(_ port: Int) {
        var list = parsed
        if !list.contains(port) { list.append(port) }
        text = list.prefix(8).map(String.init).joined(separator: ", ")
    }
}
