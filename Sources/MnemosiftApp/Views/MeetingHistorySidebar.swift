import SwiftUI
import MnemosiftCore

struct MeetingHistorySidebar: View {
    let workspace: AppWorkspaceController

    @State private var collapsedProjects: Set<UUID> = []

    private struct Session: Identifiable {
        enum Source: Hashable {
            case transcript(UUID)
            case minutes(UUID)
        }

        let id: Source
        let title: String
        let date: Date
        let projectIds: Set<UUID>
        var recordingId: UUID? = nil
    }

    private struct Selection: Hashable {
        let session: Session.Source
        let projectId: UUID?
    }

    var body: some View {
        let projects = workspace.projectService.projects
        let projectIds = Set(projects.map(\.id))
        let allSessions = sessions
        let groups = Dictionary(grouping: allSessions.flatMap { session in
            let memberships = session.projectIds.intersection(projectIds)
            let ids: [UUID?] = memberships.isEmpty ? [nil] : memberships.map { $0 }
            return ids.map { (projectId: $0, session: session) }
        }, by: \.projectId)
        let activeRecording = workspace.recordingService.activeRecording

        List(selection: selection(in: allSessions)) {
            if groups.isEmpty {
                Text("会議はまだありません")
                    .foregroundStyle(.secondary)
            } else {
                if groups.keys.contains(where: { $0 != nil }) {
                    Section("会議履歴") {
                        ForEach(projects) { project in
                            if let entries = groups[project.id] {
                                DisclosureGroup(isExpanded: expansion(for: project.id)) {
                                    sessionRows(entries.map(\.session), projectId: project.id, activeRecording: activeRecording)
                                } label: {
                                    Label(project.name, systemImage: "folder")
                                        .lineLimit(1)
                                        .help(project.name)
                                }
                            }
                        }
                    }
                }

                if let entries = groups[nil] {
                    Section("プロジェクトなし") {
                        sessionRows(entries.map(\.session), projectId: nil, activeRecording: activeRecording)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .accessibilityLabel("会議履歴")
        .safeAreaInset(edge: .top, spacing: 0) {
            Button("新規会議", systemImage: "square.and.pencil") {
                workspace.prepareNewMeeting()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .disabled(activeRecording != nil)
        }
    }

    private var sessions: [Session] {
        let transcripts = workspace.sttService.transcripts
        let transcriptIds = Set(transcripts.map(\.id))
        let minutes = workspace.llmService.meetings
        let linkedMinutes = Dictionary(grouping: minutes.compactMap { meeting in
            meeting.transcriptId.map { (transcriptId: $0, meeting: meeting) }
        }, by: \.transcriptId)

        let transcriptSessions = transcripts.map { transcript in
            let additionalProjects = (linkedMinutes[transcript.id] ?? []).flatMap { $0.meeting.projectIds }
            return Session(
                id: .transcript(transcript.id),
                title: transcript.title,
                date: transcript.createdAt,
                projectIds: Set(transcript.projectIds + additionalProjects),
                recordingId: transcript.recordingId
            )
        }
        let standaloneSessions = minutes
            .filter { meeting in
                guard let id = meeting.transcriptId else { return true }
                return !transcriptIds.contains(id)
            }
            .map { meeting in
                Session(id: .minutes(meeting.id), title: meeting.title, date: meeting.createdAt, projectIds: Set(meeting.projectIds))
            }

        return (transcriptSessions + standaloneSessions).sorted { $0.date > $1.date }
    }

    private func selection(in sessions: [Session]) -> Binding<Selection?> {
        Binding {
            guard workspace.activeMode == .meetingPartner else { return nil }

            let source: Session.Source
            if let id = workspace.activeTranscriptId {
                source = .transcript(id)
            } else if let id = workspace.openedStandaloneMeetingId {
                source = .minutes(id)
            } else {
                return nil
            }

            let memberships = sessions.first(where: { $0.id == source })?.projectIds ?? []
            let projectId = workspace.projectService.project(for: workspace.selectedProjectId)?.id
            let preferredProjectId = projectId.flatMap { memberships.contains($0) ? $0 : nil }
                ?? workspace.projectService.projects.first(where: { memberships.contains($0.id) })?.id
            return Selection(session: source, projectId: preferredProjectId)
        } set: { selection in
            guard let selection else { return }

            let didOpen: Bool
            switch selection.session {
            case .transcript(let id):
                didOpen = workspace.showTranscript(id)
            case .minutes(let id):
                didOpen = workspace.showStandaloneMeeting(id)
            }

            if didOpen, workspace.recordingService.activeRecording == nil {
                workspace.selectedProjectId = selection.projectId
            }
        }
    }

    private func expansion(for projectId: UUID) -> Binding<Bool> {
        Binding {
            !collapsedProjects.contains(projectId)
        } set: { isExpanded in
            if isExpanded {
                collapsedProjects.remove(projectId)
            } else {
                collapsedProjects.insert(projectId)
            }
        }
    }

    private func sessionRows(_ sessions: [Session], projectId: UUID?, activeRecording: Recording?) -> some View {
        ForEach(sessions) { session in
            let isLive = activeRecording.map { $0.id == session.recordingId } ?? false
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title)
                        .lineLimit(2)

                    if isLive {
                        Text(workspace.recordingService.state.rawValue)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(session.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: isLive ? "record.circle" : "doc.text")
            }
            .tag(Selection(session: session.id, projectId: projectId))
            .disabled(activeRecording != nil && !isLive)
            .help(session.title)
        }
    }
}
