import SwiftUI
import MnemosiftCore

public struct MainWorkspaceView: View {
    @Bindable var workspace: AppWorkspaceController
    @State private var searchQuery = ""
    @State private var submittedQuery = ""
    @State private var isShowingNewProject = false
    @State private var newProjectName = ""
    @State private var newProjectDescription = ""
    @State private var projectCreationError: String?

    public init(workspace: AppWorkspaceController) {
        self.workspace = workspace
    }

    public var body: some View {
        NavigationSplitView {
            MeetingHistorySidebar(workspace: workspace)
                .navigationSplitViewColumnWidth(min: 182, ideal: 218, max: 300)
        } detail: {
            VStack(spacing: 0) {
                if workspace.activeMode == .knowledgeHub &&
                    (workspace.recordingService.state == .recording || workspace.recordingService.state == .paused) {
                    RecordingStatusBar(workspace: workspace)
                    Divider()
                }

                if case let .updateAvailable(release) = AppUpdateService.shared.status {
                    HStack {
                        Label("バージョン \(release.tagName) が利用可能です", systemImage: "arrow.down.circle")
                        Spacer()
                        Button("詳細を表示") {
                            AppUpdateService.shared.isShowingUpdateSheet = true
                        }
                    }
                    .controlSize(.small)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    Divider()
                }

                if let banner = workspace.statusBannerMessage {
                    HStack {
                        Label(banner, systemImage: "info.circle")
                        Spacer()
                        Button("通知を閉じる", systemImage: "xmark") {
                            workspace.statusBannerMessage = nil
                        }
                        .labelStyle(.iconOnly)
                        .help("通知を閉じる")
                    }
                    .controlSize(.small)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    Divider()
                }

                switch workspace.activeMode {
                case .meetingPartner:
                    MeetingPartnerView(workspace: workspace)
                case .knowledgeHub:
                    KnowledgeWorkspaceView(workspace: workspace, submittedQuery: submittedQuery)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(workspace.activeMode == .knowledgeHub ? "資料ライブラリ" : "会議")
            .navigationSubtitle(activeProjectName)
            .searchable(text: $searchQuery, placement: .toolbar, prompt: "資料や議事録を検索")
            .onSubmit(of: .search) {
                submittedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                workspace.activeMode = .knowledgeHub
            }
            .onChange(of: searchQuery) { _, query in
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    submittedQuery = ""
                }
            }
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    projectMenu
                        .disabled(workspace.recordingService.activeRecording != nil)
                }
                ToolbarItem(placement: .automatic) {
                    if workspace.activeMode == .meetingPartner {
                        Button("資料ライブラリ", systemImage: "books.vertical") {
                            workspace.activeMode = .knowledgeHub
                        }
                        .help("資料や議事録の一覧を開く")
                    } else {
                        Button("会議に戻る", systemImage: "waveform") {
                            workspace.activeMode = .meetingPartner
                        }
                        .help("表示していた会議に戻る")
                    }
                }
                ToolbarItem(placement: .automatic) {
                    SettingsLink {
                        Label("設定", systemImage: "gearshape")
                    }
                    .help("設定を開く")
                }
            }
        }
        .onChange(of: workspace.selectedProjectId) {
            workspace.refreshMeetingPartnerState()
        }
        .sheet(isPresented: $isShowingNewProject) {
            newProjectSheet
        }
    }

    private var activeProjectName: String {
        workspace.projectService.project(for: workspace.selectedProjectId)?.name ?? "Mnemosift"
    }

    private var projectMenu: some View {
        Menu {
            Picker("プロジェクト", selection: $workspace.selectedProjectId) {
                Text("すべてのプロジェクト").tag(UUID?.none)
                ForEach(workspace.projectService.projects) { project in
                    Text(project.name).tag(UUID?.some(project.id))
                }
            }
            .pickerStyle(.inline)

            Divider()

            Button("新規プロジェクト…", systemImage: "folder.badge.plus") {
                projectCreationError = nil
                isShowingNewProject = true
            }
        } label: {
            Label(workspace.projectService.project(for: workspace.selectedProjectId)?.name ?? "プロジェクト", systemImage: "folder")
                .lineLimit(1)
        }
        .help("プロジェクトを選択")
    }

    private var newProjectSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("新規プロジェクト")
                .font(.headline)

            Form {
                TextField("プロジェクト名", text: $newProjectName)
                TextField("説明", text: $newProjectDescription)
            }
            .formStyle(.columns)

            if let projectCreationError {
                Label(projectCreationError, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("キャンセル") { isShowingNewProject = false }
                    .keyboardShortcut(.cancelAction)
                Button("作成", action: createProject)
                    .keyboardShortcut(.defaultAction)
                    .disabled(newProjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 390)
    }

    private func createProject() {
        let name = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let project = try workspace.projectService.createProject(name: name, description: newProjectDescription)
            workspace.selectedProjectId = project.id
            newProjectName = ""
            newProjectDescription = ""
            isShowingNewProject = false
        } catch {
            projectCreationError = error.localizedDescription
        }
    }
}
