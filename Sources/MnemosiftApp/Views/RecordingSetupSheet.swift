import AppKit
import SwiftUI
import MnemosiftCore

struct RecordingSetupSheet: View {
    @Environment(\.dismiss) private var dismiss

    private static let audioSources: [AudioSourceType] = [.microphone, .systemAudio, .microphoneAndSystem]

    let workspace: AppWorkspaceController
    let project: Project?
    let onStarted: () -> Void

    @State private var title: String
    @State private var audioSource: AudioSourceType
    @State private var sttModelId: String
    @State private var correctionMode: RealtimeCorrectionMode
    @State private var llmModelId: String
    @State private var hasScreenCaptureAccess: Bool
    @State private var isStarting = false
    @State private var errorMessage: String?

    init(workspace: AppWorkspaceController, title: String, project: Project?, onStarted: @escaping () -> Void) {
        self.workspace = workspace
        self.project = project
        self.onStarted = onStarted

        let defaults = project?.customAISettings ?? workspace.modelManager.globalSettings
        let models = workspace.modelManager.resolveConfiguration(project: project)
        _title = State(initialValue: title)
        _audioSource = State(initialValue: Self.audioSources.contains(defaults.defaultAudioSource) ? defaults.defaultAudioSource : .microphone)
        _sttModelId = State(initialValue: models.realtimeSTTModel.id)
        _correctionMode = State(initialValue: models.correctionMode)
        _llmModelId = State(initialValue: models.llmModel.id)
        _hasScreenCaptureAccess = State(initialValue: LiveAudioStreamEngine.checkSystemAudioScreenCaptureAccess())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("録音を開始")
                    .font(.title2.bold())
                Text("選んだ設定はこの会議に適用されます。")
                    .foregroundStyle(.secondary)
            }

            Form {
                TextField("会議名", text: $title, prompt: Text("省略すると自動で設定"))

                Picker("音声入力", selection: $audioSource) {
                    ForEach(Self.audioSources) { source in
                        Text(source.displayName).tag(source)
                    }
                }

                modelPicker("STT モデル", category: .stt, selection: $sttModelId)

                Picker("AI 補正", selection: $correctionMode) {
                    ForEach(RealtimeCorrectionMode.automaticModes) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .help(correctionMode.subtitle)

                modelPicker("要約 LLM", category: .llm, selection: $llmModelId)
            }
            .formStyle(.columns)
            .disabled(isStarting)

            if needsSystemAudio && !hasScreenCaptureAccess {
                HStack {
                    Label("システム音声には画面収録の許可が必要です。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("システム設定を開く") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                .font(.callout)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            }

            Divider()

            HStack {
                if isStarting {
                    ProgressView("権限を確認中")
                        .controlSize(.small)
                }
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isStarting)
                Button("この設定で開始", action: start)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isStarting || !modelsAreReady)
            }
        }
        .padding(24)
        .frame(width: 490)
        .interactiveDismissDisabled(isStarting)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasScreenCaptureAccess = LiveAudioStreamEngine.checkSystemAudioScreenCaptureAccess()
        }
        .onChange(of: audioSource) { errorMessage = nil }
    }

    private var needsSystemAudio: Bool {
        audioSource == .systemAudio || audioSource == .microphoneAndSystem
    }

    private var modelsAreReady: Bool {
        isReady(workspace.modelManager.model(withId: sttModelId))
            && isReady(workspace.modelManager.model(withId: llmModelId))
    }

    private func isReady(_ model: AIModel?) -> Bool {
        model?.downloadState == .installed || model?.downloadState == .updateAvailable
    }

    private func modelPicker(
        _ label: LocalizedStringKey,
        category: AIModelCategory,
        selection: Binding<String>
    ) -> some View {
        LabeledContent(label) {
            HStack(spacing: 8) {
                Picker(label, selection: selection) {
                    ForEach(workspace.modelManager.models(for: category)) { model in
                        Text(isReady(model) ? model.name : "\(model.name)（\(model.downloadState.rawValue)）")
                            .tag(model.id)
                    }
                }
                .labelsHidden()

                if let model = workspace.modelManager.model(withId: selection.wrappedValue), !isReady(model) {
                    if model.downloadState == .downloading {
                        ProgressView(value: model.downloadProgress)
                            .frame(width: 52)
                            .accessibilityLabel("モデルをダウンロード中")
                    } else {
                        Button("ダウンロード", systemImage: "arrow.down.circle") {
                            workspace.modelManager.startModelDownloadTask(id: model.id)
                        }
                        .labelStyle(.iconOnly)
                        .help("\(model.name) をダウンロード")
                    }
                }
            }
        }
    }

    private func start() {
        guard !isStarting, modelsAreReady else { return }
        errorMessage = nil
        isStarting = true

        Task {
            defer { isStarting = false }

            if needsSystemAudio && !LiveAudioStreamEngine.checkSystemAudioScreenCaptureAccess() {
                LiveAudioStreamEngine.requestSystemAudioScreenCaptureAccess()
                hasScreenCaptureAccess = LiveAudioStreamEngine.checkSystemAudioScreenCaptureAccess()
                guard hasScreenCaptureAccess else { return }
            }

            let permissions = await LiveAudioStreamEngine.requestPermissions(requestMicrophone: audioSource != .systemAudio)
            guard permissions.mic else {
                errorMessage = "システム設定でマイクの利用を許可してください。"
                return
            }

            guard modelsAreReady else {
                errorMessage = "選んだモデルを利用できません。モデルを選び直してください。"
                return
            }

            var settings = project?.customAISettings ?? workspace.modelManager.globalSettings
            settings.realtimeSTTModelId = sttModelId
            settings.correctionMode = correctionMode
            settings.llmModelId = llmModelId
            let configuration = workspace.modelManager.resolveConfiguration(project: project, runtimeOverride: settings)

            do {
                try workspace.startMeetingRecording(
                    title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                    source: audioSource,
                    projectId: project?.id,
                    configuration: configuration
                )
                if !permissions.speech {
                    workspace.statusBannerMessage = "録音を開始しました。文字起こしには音声認識の許可が必要です。"
                }
                onStarted()
                dismiss()
            } catch {
                errorMessage = "録音を開始できませんでした。\(error.localizedDescription)"
            }
        }
    }
}
