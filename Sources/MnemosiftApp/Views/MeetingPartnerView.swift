import SwiftUI
import AppKit
import MnemosiftCore

/// 「会議のAIパートナー」メイン画面（2カラム集中型レイアウト）
/// - 左カラム: 録音コントロール ＋ リアルタイム文字起こし（⇄ 完成議事録エディタ切替）
/// - 右カラム上段: リアルタイム議論要約（現在の論点・決定事項・TODO・要点）
/// - 右カラム下段: 会話に連動した関連資料・過去議事録・用語の自動提案 ＆ その場インラインプレビュー
public struct MeetingPartnerView: View {
    @Bindable var workspace: AppWorkspaceController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public enum LeftColumnTab: String, CaseIterable, Identifiable {
        case liveTranscript = "文字起こし"
        case finalizedMinutes = "議事録"
        public var id: String { rawValue }
    }

    @State private var leftTab: LeftColumnTab = .liveTranscript
    @State private var sessionTitleInput: String = ""
    @State private var isShowingRecordingSetup = false
    @State private var showRawDiffInline: Bool = false
    @State private var speakerInput: String = "佐藤"
    @State private var simulatedUtteranceInput: String = "ネモシフトの検索にはエフティーエスファイブとエンベディングジェマ2を組み合わせる方針で決定します。"
    @State private var selectedTemplateId: String = "template-standard"
    @State private var editableMinutesMarkdown: String = ""
    @State private var editingSegmentId: UUID?
    @State private var editingSegmentText: String = ""

    public init(workspace: AppWorkspaceController) {
        self.workspace = workspace
    }

    public var body: some View {
        Group {
            if let id = workspace.openedStandaloneMeetingId, let meeting = currentMeeting, meeting.id == id {
                standaloneMinutes(meeting)
            } else {
                HSplitView {
                    leftTranscriptionAndMinutesColumn
                        .frame(minWidth: 320, idealWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .textBackgroundColor))

                    rightPartnerCopilotColumn
                        .frame(minWidth: 300, idealWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: $isShowingRecordingSetup) {
            RecordingSetupSheet(
                workspace: workspace,
                title: sessionTitleInput,
                project: workspace.projectService.project(for: workspace.selectedProjectId)
            ) {
                sessionTitleInput = ""
                leftTab = .liveTranscript
            }
        }
        .onChange(of: currentTranscript?.id, initial: true) { syncSession() }
        .onChange(of: workspace.openedStandaloneMeetingId) { syncSession() }
    }

    // MARK: - Left Column: Recording Bar + Live Transcription / Minutes

    private var leftTranscriptionAndMinutesColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            recordingCompactHeaderBar

            ViewThatFits(in: .horizontal) {
                HStack {
                    leftModeSegmentedPicker
                        .frame(minWidth: 240, maxWidth: 320)

                    Spacer(minLength: 8)

                    leftTabActionButtons
                }

                VStack(alignment: .leading, spacing: 8) {
                    leftModeSegmentedPicker
                        .frame(maxWidth: .infinity)

                    HStack {
                        Spacer()
                        leftTabActionButtons
                    }
                }
            }

            if leftTab == .liveTranscript {
                liveTranscriptStreamView
                if currentTranscript != nil {
                    quickUtteranceSimulatorFooter
                }
            } else {
                inlineMinutesEditorView
            }
        }
        .padding(16)
    }

    private func standaloneMinutes(_ meeting: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(meeting.title)
                .font(.title2.bold())
            Text(meeting.createdAt.formatted(date: .long, time: .shortened))
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                minuteSaveButtonView
                minuteSharingButtons(meeting)
            }

            minutesTextEditor
        }
        .padding(20)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var leftModeSegmentedPicker: some View {
        Picker("表示モード", selection: $leftTab) {
            ForEach(LeftColumnTab.allCases) { tab in
                Text(tab.rawValue).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    @ViewBuilder
    private var leftTabActionButtons: some View {
        if leftTab == .liveTranscript {
            Toggle("STT原文との比較を表示", isOn: $showRawDiffInline)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.caption)
        } else if let meeting = currentMeeting {
            minuteSharingButtons(meeting)
        }
    }

    private func minuteSharingButtons(_ meeting: Meeting) -> some View {
        HStack {
            Button("コピー", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(editableMinutesMarkdown, forType: .string)
                workspace.statusBannerMessage = "議事録Markdownをコピーしました"
            }

            Button("Markdown保存", systemImage: "square.and.arrow.up") {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(meeting.title).md")
                try? workspace.llmService.exportMeetingToMarkdownFile(meeting: meeting, destinationURL: url)
                workspace.statusBannerMessage = "書き出し完了: \(url.path)"
            }
        }
        .controlSize(.small)
    }

    private var recordingCompactHeaderBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                recordingTitle
                Spacer(minLength: 4)
                recordingActions
            }

            VStack(alignment: .leading, spacing: 8) {
                recordingTitle
                recordingActions
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var recordingTitle: some View {
        if let transcript = currentTranscript {
            HStack(spacing: 8) {
                Text(transcript.title)
                    .font(.headline)
                    .lineLimit(1)
                    .help(transcript.title)

                if workspace.recordingService.state == .recording {
                    waveformIndicatorView
                }
            }
        } else {
            TextField("会議タイトル", text: $sessionTitleInput)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 100, maxWidth: 220)
        }
    }

    private var recordingActions: some View {
        let state = workspace.recordingService.state

        return HStack(spacing: 8) {
            if state == .idle || state == .completed {
                Button("録音開始…", systemImage: "record.circle") {
                    isShowingRecordingSetup = true
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)

                Button("音声を読み込む", systemImage: "waveform.badge.plus", action: importAudioAndTranscribe)
            } else {
                Label(state.rawValue, systemImage: state == .recording ? "record.circle" : "pause.circle")
                    .foregroundStyle(state == .recording ? .red : .secondary)
                Text(LocalLLMAdapter.formatTimestamp(workspace.recordingService.elapsedSeconds))
                    .monospacedDigit()

                if state == .recording {
                    Button("一時停止", systemImage: "pause.fill") {
                        workspace.recordingService.pauseRecording()
                    }
                } else {
                    Button("再開", systemImage: "play.fill") {
                        workspace.recordingService.resumeRecording()
                    }
                }

                Button("停止", systemImage: "stop.fill", action: stopRecordingAndRefresh)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
        }
        .controlSize(.small)
    }

    private var waveformIndicatorView: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(workspace.recordingService.waveformSamples.suffix(16).enumerated()), id: \.offset) { _, level in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(workspace.recordingService.state == .recording ? .red : .secondary.opacity(0.3))
                    .frame(width: 3, height: max(4, CGFloat(level) * 18))
            }
        }
        .frame(height: 20)
        .accessibilityHidden(true)
    }

    private var liveTranscriptStreamView: some View {
        let segments = currentTranscript.map { workspace.sttService.segments(for: $0.id) } ?? []
        let provisional = workspace.sttService.currentProvisionalSegment.flatMap {
            $0.transcriptId == currentTranscript?.id ? $0 : nil
        }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if segments.isEmpty && provisional == nil {
                        ContentUnavailableView(
                            "発話がまだありません",
                            systemImage: "waveform.and.mic",
                            description: Text("録音を開始するか、音声ファイルを読み込んでください。")
                        )

                    } else {
                        ForEach(segments) { segment in
                            transcriptUtteranceBubble(segment)
                                .id(segment.id)
                        }

                        if let provisional {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("[\(provisional.speakerLabel)] \(provisional.rawText)")
                                    .font(.callout.italic())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                            .id("provisional-stream-bottom")
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .onChange(of: segments.count) {
                scrollToStreamBottom(proxy: proxy, segments: segments, provisional: provisional)
            }
            .onChange(of: workspace.sttService.currentProvisionalSegment?.rawText) {
                scrollToStreamBottom(proxy: proxy, segments: segments, provisional: provisional)
            }
        }
    }

    private func scrollToStreamBottom(proxy: ScrollViewProxy, segments: [TranscriptSegment], provisional: TranscriptSegment?) {
        withAnimation(reduceMotion ? nil : .default) {
            if provisional != nil {
                proxy.scrollTo("provisional-stream-bottom", anchor: .bottom)
            } else if let lastSegment = segments.last {
                proxy.scrollTo(lastSegment.id, anchor: .bottom)
            }
        }
    }

    private func transcriptUtteranceBubble(_ segment: TranscriptSegment) -> some View {
        let isHighlighted = workspace.highlightedSegmentId == segment.id
        let isEditing = editingSegmentId == segment.id
        let revisions = workspace.correctionService.revisions(for: segment.id)
        let isManualCorrected = revisions.first?.correctionMethod == .manual

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(segment.speakerLabel)
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.blue.opacity(0.15), in: Capsule())

                Text(LocalLLMAdapter.formatTimestamp(segment.startTimeSeconds))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)

                if isManualCorrected {
                    Label("手動訂正済", systemImage: "pencil.line")
                        .font(.caption2.bold())
                        .foregroundStyle(.orange)
                } else if segment.hasCorrection {
                    Label("用語・文脈補正済", systemImage: "sparkles")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }

                Spacer()

                if let tr = currentTranscript {
                    if !isEditing {
                        Button("手動訂正", systemImage: "pencil") {
                            editingSegmentId = segment.id
                            editingSegmentText = segment.correctedText
                        }
                        .labelStyle(.iconOnly)
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .help("文字起こしを手動訂正")
                    }

                    if segment.hasCorrection {
                        Button("原文に戻す", systemImage: "arrow.uturn.backward") {
                            workspace.revertTranscriptSegmentCorrection(transcriptId: tr.id, segmentId: segment.id)
                        }
                        .labelStyle(.iconOnly)
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .help("文字起こしを原文に戻す")
                    }
                }
            }

            if isEditing, let tr = currentTranscript {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("文字起こし結果を手動訂正", text: $editingSegmentText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            workspace.updateTranscriptSegmentText(transcriptId: tr.id, segmentId: segment.id, newText: editingSegmentText)
                            editingSegmentId = nil
                        }

                    HStack(spacing: 8) {
                        Button("保存", systemImage: "checkmark") {
                            workspace.updateTranscriptSegmentText(transcriptId: tr.id, segmentId: segment.id, newText: editingSegmentText)
                            editingSegmentId = nil
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("キャンセル", systemImage: "xmark") {
                            editingSegmentId = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Text("Returnキーで保存")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            } else {
                Text(segment.correctedText)
                    .font(.body)
                    .textSelection(.enabled)
            }

            if showRawDiffInline && segment.hasCorrection {
                Text("STT原文: \(segment.rawText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(12)
        .background(
            isHighlighted ? Color.yellow.opacity(0.18) : Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 10)
        )
    }

    private var quickUtteranceSimulatorFooter: some View {
        HStack(spacing: 8) {
            TextField("話者", text: $speakerInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 52)
                .controlSize(.small)

            TextField("発話をシミュレート入力...", text: $simulatedUtteranceInput)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .frame(minWidth: 80)
                .onSubmit {
                    appendRealtimeUtterance()
                }

            Button("発話を追加", systemImage: "plus.bubble.fill") {
                appendRealtimeUtterance()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(8)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
    }

    private var inlineMinutesEditorView: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    minuteTemplatePickerView
                        .frame(minWidth: 140, maxWidth: 220)

                    Button("このテンプレートで再生成", systemImage: "sparkles") {
                        generateOrUpdateFullMinutes()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Spacer(minLength: 4)

                    minuteSaveButtonView
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        minuteTemplatePickerView
                            .frame(maxWidth: .infinity)

                        Button("再生成", systemImage: "sparkles") {
                            generateOrUpdateFullMinutes()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    HStack {
                        Spacer()
                        minuteSaveButtonView
                    }
                }
            }

            minutesTextEditor
        }
    }

    private var minutesTextEditor: some View {
        TextEditor(text: $editableMinutesMarkdown)
            .font(.system(.body, design: .monospaced))
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var minuteTemplatePickerView: some View {
        Picker("議事録テンプレート", selection: $selectedTemplateId) {
            ForEach(workspace.llmService.templates) { tmpl in
                Text(tmpl.name).tag(tmpl.id)
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder
    private var minuteSaveButtonView: some View {
        if let meeting = currentMeeting {
            Button("編集を保存", systemImage: "checkmark.circle") {
                try? workspace.llmService.updateMeetingMarkdown(meetingId: meeting.id, markdown: editableMinutesMarkdown)
                workspace.statusBannerMessage = "議事録を保存しました"
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
    }

    // MARK: - Right Column: Upper = Live Discussion Summary / Lower = Related Docs Auto-Suggest & In-Place Preview

    private var rightPartnerCopilotColumn: some View {
        VSplitView {
            upperLiveSummaryPane
                .frame(minHeight: 205, idealHeight: 330, maxHeight: .infinity)

            lowerRelatedDocumentsPane
                .frame(minHeight: 175, idealHeight: 370, maxHeight: .infinity)
        }
    }

    private var upperLiveSummaryPane: some View {
        let digest = workspace.meetingPartnerService.liveDigest

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("リアルタイム要約", systemImage: "text.alignleft")
                    .font(.headline)

                if workspace.meetingPartnerService.isSummarizingWithLLM {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("要約を作成中")
                }

                Spacer(minLength: 4)

                Button("議事録を作成", systemImage: "doc.badge.checkmark") {
                    generateOrUpdateFullMinutes()
                    leftTab = .finalizedMinutes
                }
                .controlSize(.small)
            }

            // 現在の論点バナー
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "target")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("現在の論点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(digest.currentTopic)
                        .font(.subheadline.bold())
                    Text(digest.summaryEngineName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !digest.decisions.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("決定事項 (\(digest.decisions.count))", systemImage: "checkmark.circle")
                                .font(.caption.bold())
                            ForEach(Array(digest.decisions.enumerated()), id: \.offset) { _, dec in
                                Text("・\(dec)")
                                    .font(.caption)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if !digest.actionItems.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("アクション項目 (\(digest.actionItems.count))", systemImage: "checklist")
                                .font(.caption.bold())
                            ForEach(digest.actionItems) { item in
                                Text("・\(item.title) （担当: \(item.assignee ?? "未定") / 期限: \(item.dueDateText ?? "未定")）")
                                    .font(.caption)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if !digest.keyPoints.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("議論のポイント", systemImage: "list.bullet")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            ForEach(Array(digest.keyPoints.enumerated()), id: \.offset) { _, pt in
                                Text("・\(pt)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var lowerRelatedDocumentsPane: some View {
        let suggestions = workspace.meetingPartnerService.relatedSuggestions

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("関連資料", systemImage: "doc.on.doc")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                if workspace.meetingPartnerService.previewingSuggestion != nil {
                    Button("提案一覧に戻る", systemImage: "chevron.left") {
                        workspace.meetingPartnerService.previewingSuggestion = nil
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                } else {
                    Text("\(suggestions.count)件ヒット")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            // クリック時は画面遷移せずその場でインラインプレビューを表示！
            if let preview = workspace.meetingPartnerService.previewingSuggestion {
                inlineResourcePreviewCard(preview)
            } else if suggestions.isEmpty {
                ContentUnavailableView(
                    "関連資料はまだありません",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("発言に関連する資料や議事録がここに表示されます。")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(suggestions) { item in
                            Button {
                                workspace.meetingPartnerService.previewingSuggestion = item
                            } label: {
                                suggestedResourceRow(item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(16)
    }

    private func suggestedResourceRow(_ item: RelatedResourceSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: item.kind.systemImage)
                    .foregroundStyle(.blue)
                Text(item.kind.rawValue)
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.blue.opacity(0.15), in: Capsule())
                Text(item.title)
                    .font(.subheadline.bold())
                    .lineLimit(1)
                    .help(item.title)
                Spacer()
                Label("すぐ見る", systemImage: "eye.fill")
                    .font(.caption2.bold())
                    .foregroundStyle(.blue)
            }

            Text(item.matchedReason)
                .font(.caption2)
                .foregroundStyle(.blue)

            Text(item.snippet)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func inlineResourcePreviewCard(_ item: RelatedResourceSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.kind.rawValue)
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.blue.opacity(0.18), in: Capsule())
                        Text(item.title)
                            .font(.subheadline.bold())
                    }
                    Text(item.matchedReason)
                        .font(.caption2)
                        .foregroundStyle(.blue)
                }
                Spacer()
                if item.kind == .document {
                    Button("資料管理で開く", systemImage: "arrow.up.right.square") {
                        workspace.selectedDocumentId = item.sourceId
                        workspace.activeMode = .knowledgeHub
                    }
                    .controlSize(.mini)
                }
            }

            Divider()

            ScrollView {
                Text(item.fullPreviewText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Helpers & Actions

    private var currentTranscript: Transcript? {
        workspace.activeTranscriptId.flatMap { id in workspace.sttService.transcripts.first { $0.id == id } }
    }

    private var currentMeeting: Meeting? {
        if let id = currentTranscript?.id {
            return workspace.llmService.meetings.first { $0.transcriptId == id }
        }
        return workspace.openedStandaloneMeetingId.flatMap { id in
            workspace.llmService.meetings.first { $0.id == id }
        }
    }

    private func syncSession() {
        editingSegmentId = nil
        editableMinutesMarkdown = currentMeeting?.markdownContent ?? ""
        selectedTemplateId = currentMeeting?.templateId ?? "template-standard"
        leftTab = currentMeeting == nil || workspace.recordingService.activeRecording != nil ? .liveTranscript : .finalizedMinutes
    }

    private func stopRecordingAndRefresh() {
        _ = try? workspace.recordingService.stopRecording()
        if let tr = currentTranscript {
            let segs = workspace.sttService.segments(for: tr.id)
            try? workspace.embeddingService.indexTranscript(tr, segments: segs)
            workspace.refreshMeetingPartnerState()
        }
    }

    private func appendRealtimeUtterance() {
        guard let targetTranscript = currentTranscript else { return }

        let config = workspace.transcriptConfiguration(for: targetTranscript)
        let vocabs = workspace.projectService.activeVocabularies(forProjectIds: targetTranscript.projectIds)
        let existingSegs = workspace.sttService.segments(for: targetTranscript.id)
        let lastEnd = existingSegs.last?.endTimeSeconds ?? 0.0

        Task {
            _ = try? await workspace.sttService.processRealtimeUtteranceChunk(
                transcriptId: targetTranscript.id,
                rawUtteranceText: simulatedUtteranceInput,
                speakerLabel: speakerInput,
                startTimeSeconds: lastEnd,
                endTimeSeconds: lastEnd + 5.0,
                sttModel: config.realtimeSTTModel,
                correctionMode: config.correctionMode,
                vocabularies: vocabs,
                judgeModel: config.judgeModel,
                llmModel: config.llmModel,
                confidenceThreshold: config.judgeConfidenceThreshold
            )
            let updatedSegs = workspace.sttService.segments(for: targetTranscript.id)
            try? workspace.embeddingService.indexTranscript(targetTranscript, segments: updatedSegs)
            workspace.refreshMeetingPartnerState()
        }
    }

    private func importAudioAndTranscribe() {
        let pids = workspace.selectedProjectId.map { [$0] } ?? []
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("定例ミーティング録音.wav")
        try? RecordingService.writeMinimalWAVFile(to: tempURL, durationSeconds: 18.0)

        guard let rec = try? workspace.recordingService.importAudioFile(
            from: tempURL,
            title: sessionTitleInput.isEmpty ? "取り込み会議：製品ロードマップ確認" : sessionTitleInput,
            projectIds: pids
        ) else { return }

        let activeProject = workspace.projectService.project(for: workspace.selectedProjectId)
        let config = workspace.modelManager.resolveConfiguration(project: activeProject)
        let vocabs = workspace.projectService.activeVocabularies(forProjectIds: pids)

        Task {
            if let tr = try? await workspace.sttService.transcribeImportedRecording(
                rec,
                config: config,
                vocabularies: vocabs
            ) {
                workspace.showTranscript(tr.id)
                let segs = workspace.sttService.segments(for: tr.id)
                try? workspace.embeddingService.indexTranscript(tr, segments: segs)
                workspace.refreshMeetingPartnerState()
            }
        }
    }

    private func generateOrUpdateFullMinutes() {
        guard let tr = currentTranscript else { return }
        let segments = workspace.sttService.segments(for: tr.id)
        let activeProject = workspace.projectService.project(for: tr.projectIds.first ?? workspace.selectedProjectId)
        let vocabs = workspace.projectService.activeVocabularies(forProjectIds: tr.projectIds)
        let summaryModel = tr.summaryLLMModelId.map { _ in workspace.transcriptConfiguration(for: tr).llmModel }

        Task {
            if let meeting = try? await workspace.llmService.generateMeetingMinutes(
                from: tr,
                segments: segments,
                templateId: selectedTemplateId,
                project: activeProject,
                vocabularies: vocabs,
                relatedDocuments: workspace.documentService.documents,
                llmModelOverride: summaryModel
            ) {
                workspace.selectedMeetingId = meeting.id
                if currentTranscript?.id == tr.id {
                    editableMinutesMarkdown = meeting.markdownContent
                }
                workspace.refreshMeetingPartnerState()
            }
        }
    }
}
