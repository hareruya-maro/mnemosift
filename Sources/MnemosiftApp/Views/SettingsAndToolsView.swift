import SwiftUI
import AppKit
import MnemosiftCore

struct SettingsAndToolsView: View {
    let workspace: AppWorkspaceController
    @State private var copiedMCPConfiguration = false
    @State private var copiedCLICommand = false

    var body: some View {
        TabView {
            SettingsView(workspace: workspace)
                .tabItem { Label("AI・保存", systemImage: "cpu") }

            GoogleDriveSyncSettingsView(workspace: workspace)
                .tabItem { Label("Google Drive", systemImage: "cloud") }

            externalToolBridgeTabView
                .tabItem { Label("外部連携", systemImage: "terminal") }

            ProcessingHistoryView(workspace: workspace)
                .tabItem { Label("処理履歴", systemImage: "clock.arrow.circlepath") }

            UpdateSheetView(isPresentedAsSheet: false)
                .tabItem { Label("アップデート", systemImage: "arrow.triangle.2.circlepath") }
        }
        .frame(width: 760, height: 570)
    }

    private var externalToolBridgeTabView: some View {
        let executablePath = ProcessInfo.processInfo.arguments.first ?? "Mnemosift"
        let mcpConfig = ExternalToolBridge.sampleMCPClientConfigJSON(executablePath: executablePath)
        let cliHelp = ExternalToolBridge.helpText()

        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("MCP サーバー連携", systemImage: "network")
                            .font(.headline)
                        Spacer()
                        Button(copiedMCPConfiguration ? "コピー済み" : "MCP 設定をコピー", systemImage: copiedMCPConfiguration ? "checkmark" : "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(mcpConfig, forType: .string)
                            copiedMCPConfiguration = true
                            copiedCLICommand = false
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    Text("Claude Desktop や Cursor 等の設定ファイルに以下の JSON を追加すると、外部LLMが `mnemosift_search` や `mnemosift_list_meetings` ツールを自動呼び出しできるようになります。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text(mcpConfig)
                        .font(.system(.caption, design: .monospaced))
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                        .textSelection(.enabled)
                }
                .padding(16)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("CLI コマンド連携", systemImage: "terminal")
                            .font(.headline)
                        Spacer()
                        Button(copiedCLICommand ? "コピー済み" : "CLI コマンドをコピー", systemImage: copiedCLICommand ? "checkmark" : "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("\(executablePath) search \"決定事項\" --json", forType: .string)
                            copiedCLICommand = true
                            copiedMCPConfiguration = false
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Text("ターミナルやエージェントツールの Bash から直接ローカルナレッジを検索・取得できます。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text(cliHelp)
                        .font(.system(.caption, design: .monospaced))
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                        .textSelection(.enabled)
                }
                .padding(16)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
            .padding(20)
        }
    }
}
