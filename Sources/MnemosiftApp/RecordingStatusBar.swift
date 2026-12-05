import SwiftUI
import MnemosiftCore

public struct RecordingStatusBar: View {
    @Bindable var workspace: AppWorkspaceController

    public init(workspace: AppWorkspaceController) {
        self.workspace = workspace
    }

    public var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 8) {
                Label(
                    workspace.recordingService.state.rawValue,
                    systemImage: workspace.recordingService.state == .recording ? "record.circle" : "pause.circle"
                )
                .font(.callout.bold())
                .foregroundStyle(workspace.recordingService.state == .recording ? .red : .secondary)
                if let rec = workspace.recordingService.activeRecording {
                    Text("『\(rec.title)』(\(rec.audioSource.displayName))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(rec.title)
                }
            }

            Text(LocalLLMAdapter.formatTimestamp(workspace.recordingService.elapsedSeconds))
                .font(.system(.subheadline, design: .monospaced).bold())

            HStack(spacing: 4) {
                Text("入力レベル:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ProgressView(value: workspace.recordingService.inputLevel, total: 1.0)
                    .accessibilityLabel("入力レベル")
                    .frame(width: 64)
            }

            Spacer()

            if workspace.recordingService.state == .recording {
                Button("一時停止", systemImage: "pause.fill") {
                    workspace.recordingService.pauseRecording()
                }
                .controlSize(.small)
            } else if workspace.recordingService.state == .paused {
                Button("再開", systemImage: "play.fill") {
                    workspace.recordingService.resumeRecording()
                }
                .controlSize(.small)
            }

            Button("停止", systemImage: "stop.fill") {
                _ = try? workspace.recordingService.stopRecording()
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.small)

            Button("会議パートナーへ戻る", systemImage: "arrow.up.right.square") {
                workspace.activeMode = .meetingPartner
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
