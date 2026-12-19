import SwiftUI

enum UserAgentSettings {
    static let key = "customUserAgent"
    static let applicationName = "WeReadMac/1.0"
}

struct SettingsView: View {
    @AppStorage(UserAgentSettings.key) private var customUserAgent = ""
    @State private var editingUA: String = ""
    @State private var showingResetAlert = false

    private var trimmedUA: String {
        editingUA.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func applyUserAgent(_ value: String) {
        editingUA = value
        customUserAgent = value
        NotificationCenter.default.post(name: .userAgentChanged, object: nil)
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text("自定义 User-Agent")
                        .font(.headline)

                    Text("留空则使用默认值。保存或恢复默认后，所有微信读书窗口都会自动刷新页面。")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    TextEditor(text: $editingUA)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 80)
                        .border(Color.secondary.opacity(0.3))

                    HStack {
                        Button("恢复默认") {
                            showingResetAlert = true
                        }
                        .disabled(customUserAgent.isEmpty && trimmedUA.isEmpty)
                        .alert("确认恢复默认 User-Agent？", isPresented: $showingResetAlert) {
                            Button("取消", role: .cancel) {}
                            Button("恢复") {
                                applyUserAgent("")
                            }
                        }

                        Spacer()

                        Button("保存") {
                            applyUserAgent(trimmedUA)
                        }
                        .disabled(trimmedUA == customUserAgent)
                        .keyboardShortcut(.return, modifiers: .command)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("默认 User-Agent")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text("系统 WebKit 默认 UA + \(UserAgentSettings.applicationName)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding()
            }
        }
        .frame(width: 520, height: 320)
        .onAppear {
            editingUA = customUserAgent
        }
    }
}

extension Notification.Name {
    static let userAgentChanged = Notification.Name("userAgentChanged")
}
