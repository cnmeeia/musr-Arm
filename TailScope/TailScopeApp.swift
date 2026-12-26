import SwiftUI

@main
struct TailScopeApp: App {
    @State private var store = DeviceStore()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
                // 全局圆体（1.21）：SF Rounded 在根视图统一挂 fontDesign，数字/标题/正文全走圆体；
                // sheet（设置/端口）从 ContentView 弹出、继承这套环境，不逐个 Text 改
                .fontDesign(.rounded)
        }
    }
}
