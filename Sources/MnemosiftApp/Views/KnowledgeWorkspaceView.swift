import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MnemosiftCore

/// 普段の資料探し・ファイル整理・用語辞書・RAG質問回答を1つに統合した「資料検索・整理」画面
public struct KnowledgeWorkspaceView: View {
    @Bindable var workspace: AppWorkspaceController

    public enum KnowledgeCategoryTab: String, CaseIterable, Identifiable {
        case all = "すべて"
        case documents = "資料"
        case meetings = "議事録"
        case vocabulary = "用語"
        case proposals = "整理提案"
        public var id: String { rawValue }
    }

    private enum AddItem: String, Identifiable {
        case document, folder, vocabulary
        var id: Self { self }
    }

    let submittedQuery: String
    @State private var searchScope: SearchScopeMode = .projectPriority
    @State private var selectedCategory: KnowledgeCategoryTab = .all
    @State private var addItem: AddItem?
    @State private var isDropTargeted: Bool = false
    @State private var customFolderPathInput: String = ""
    @State private var includeSubdirectoriesForImport: Bool = true

    // 新規資料追加用
    @State private var newDocTitle: String = "新規設計メモ.md"
    @State private var newDocContent: String = "# 音声処理パイプライン仕様\nQwen3-ASRとSystem One判断モデルを非同期キューで接続する。"
    @State private var newDocStorageMode: DocumentStorageMode = .copiedToManagedStorage

    // 選択中ドキュメントの編集・差分更新用
    @State private var isEditingSelectedDoc: Bool = false
    @State private var editingDocContent: String = ""

    // 新規用語追加用
    @State private var newTermCanonical: String = ""
    @State private var newTermReading: String = ""
    @State private var newTermMisread: String = ""
    @State private var newTermDefinition: String = ""

    // AIチャット質問用
    @State private var ragQuestionInput: String = "標準LLMやSTTモデルについてどう決まりましたか？"

    public init(workspace: AppWorkspaceController, submittedQuery: String = "") {
        self.workspace = workspace
        self.submittedQuery = submittedQuery
    }

    public var body: some View {
        HSplitView {
            leftKnowledgeListColumn
                .frame(minWidth: 310, idealWidth: 380, maxWidth: 500, maxHeight: .infinity)

            rightDetailAndRAGChatColumn
                .frame(minWidth: 340, idealWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: submittedQuery, initial: true) { runHybridSearch() }
        .onChange(of: searchScope) { runHybridSearch() }
        .onChange(of: workspace.searchService.selectedHybridMode) { runHybridSearch() }
        .onChange(of: workspace.selectedProjectId) { runHybridSearch() }
        .onChange(of: workspace.selectedDocumentId) { isEditingSelectedDoc = false }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                addMenu
            }
        }
        .sheet(item: $addItem) { item in
            switch item {
            case .document: addDocumentSheet
            case .folder: folderBulkImportSheet
            case .vocabulary: addVocabularySheet
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
        }
    }

    private var addMenu: some View {
        Menu("資料と用語を管理", systemImage: "plus") {
            Button("資料を追加…", systemImage: "doc.badge.plus") {
                addItem = .document
            }

            Button("フォルダを読み込む…", systemImage: "folder.badge.plus") {
                addItem = .folder
            }

            Button("用語を登録…", systemImage: "character.book.closed") {
                addItem = .vocabulary
            }

            Divider()

            Button("検索インデックスを再生成", systemImage: "arrow.clockwise") {
                if let count = try? workspace.searchService.regenerateAllSearchIndexes() {
                    workspace.statusBannerMessage = "検索インデックスを再生成しました（\(count)件）"
                    runHybridSearch()
                }
            }
        }
        .help("資料・フォルダ・用語の追加と検索インデックス管理")
    }

    private var listFilters: some View {
        VStack(alignment: .leading, spacing: 8) {
            if submittedQuery.isEmpty {
                Picker("カテゴリ", selection: $selectedCategory) {
                    ForEach(KnowledgeCategoryTab.allCases) { tab in
                        if tab == .proposals {
                            let pendingCount = workspace.documentService.operationHistories.count { $0.status == .pendingApproval }
                            Text(pendingCount > 0 ? "\(tab.rawValue) (\(pendingCount))" : tab.rawValue)
                                .tag(tab)
                        } else {
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            ViewThatFits(in: .horizontal) {
                HStack {
                    searchScopePicker
                    searchMethodPicker
                }

                VStack(alignment: .leading, spacing: 6) {
                    searchScopePicker
                    searchMethodPicker
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var searchScopePicker: some View {
        Picker("範囲", selection: $searchScope) {
            ForEach(SearchScopeMode.allCases) { mode in
                Text(mode.displayName).tag(mode)
            }
        }
    }

    private var searchMethodPicker: some View {
        @Bindable var searchService = workspace.searchService
        return Picker("方式", selection: $searchService.selectedHybridMode) {
            ForEach(HybridSearchExecutionMode.allCases) { mode in
                Text(mode.displayName).tag(mode)
            }
        }
    }

    // MARK: - Left Column: Filtered List or Hybrid Search Results

    private var leftKnowledgeListColumn: some View {
        VStack(spacing: 0) {
            listFilters
            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !submittedQuery.isEmpty {
                        searchHitListSection
                    } else {
                        switch selectedCategory {
                        case .all:
                            documentsListSection
                            meetingsListSection
                            vocabularyListSection
                        case .documents:
                            documentsListSection
                        case .meetings:
                            meetingsListSection
                        case .vocabulary:
                            vocabularyListSection
                        case .proposals:
                            fileOrganizationProposalsSection
                        }
                    }
                }
                .padding(14)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var searchHitListSection: some View {
        let docHits = workspace.searchService.lastDocumentSearchResults
        let metrics = workspace.searchService.lastStorageAndSpeedMetrics
        return VStack(alignment: .leading, spacing: 8) {
            Text("検索結果 (\(docHits.count)文書)")
                .font(.headline)
                .help(String(
                    format: "検索時間 %.1fms（全文 %.1fms / ベクトル %.1fms / 統合 %.1fms）",
                    metrics.lastSearchTiming.totalSearchMs,
                    metrics.lastSearchTiming.ftsSearchMs,
                    metrics.lastSearchTiming.vectorSearchMs,
                    metrics.lastSearchTiming.rrfFusionMs
                ))

            if !docHits.isEmpty {
                ForEach(docHits) { docHit in
                    Button {
                        workspace.jumpToDocumentSearchResult(docHit)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                // §7.3 出典バッジ
                                switch docHit.sourceType {
                                case .googleDrive:
                                    Label("Google ドキュメント", systemImage: "cloud.fill")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.cyan.opacity(0.18), in: Capsule())
                                        .foregroundStyle(.blue)
                                case .external:
                                    Label("ローカルファイル", systemImage: "folder.fill")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.secondary.opacity(0.15), in: Capsule())
                                case .local:
                                    Label(docHit.documentType.displayName, systemImage: "doc.text.fill")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.blue.opacity(0.15), in: Capsule())
                                }

                                Text(docHit.title)
                                    .font(.subheadline.bold())
                                Spacer()
                                Text(String(format: "RRF: %.4f", docHit.rrfScore))
                                    .font(.caption2.bold())
                                    .foregroundStyle(.blue)
                            }

                            Text(docHit.snippet)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(3)

                            HStack(spacing: 8) {
                                Text("📍 \(docHit.locationHintText)")
                                if let fRank = docHit.ftsRank {
                                    Text("FTS #\(fRank)")
                                }
                                if let vRank = docHit.vectorRank {
                                    Text("Vec #\(vRank)")
                                }
                                if let cos = docHit.cosineSimilarity {
                                    Text(String(format: "Cos %.2f", cos))
                                }
                                Spacer()

                                // §7.4 原本への遷移ボタン
                                if docHit.sourceType == .googleDrive {
                                    Button(action: {
                                        _ = workspace.googleDriveSyncService.openGoogleDocumentInBrowser(documentId: docHit.documentId)
                                    }) {
                                        Label("ブラウザで開く", systemImage: "safari")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                } else if !docHit.matchedKeywords.isEmpty {
                                    Text("KW: \(docHit.matchedKeywords.prefix(4).joined(separator: ", "))")
                                        .lineLimit(1)
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                ForEach(workspace.searchService.lastSearchResults) { item in
                    Button {
                        selectSearchResult(item)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.chunk.sourceType.rawValue)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.blue.opacity(0.15), in: Capsule())
                                Text(item.chunk.title)
                                    .font(.subheadline.bold())
                                Spacer()
                                Text(String(format: "関連度 %.0f%%", min(99, item.breakdown.totalScore * 100)))
                                    .font(.caption2.bold())
                                    .foregroundStyle(.blue)
                            }
                            Text(item.chunk.content)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var documentsListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("📄 登録資料・ファイル (\(filteredDocuments.count))")
                .font(.caption.bold())
                .foregroundStyle(.secondary)

            ForEach(filteredDocuments) { doc in
                Button {
                    workspace.selectedDocumentId = doc.id
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(doc.fileName)
                                .font(.subheadline.bold())
                            Spacer()
                            Text(doc.category.rawValue)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.orange.opacity(0.16), in: Capsule())
                        }
                        Text(doc.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        workspace.selectedDocumentId == doc.id ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var meetingsListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("議事録 (\(filteredMeetings.count))")
                .font(.caption.bold())
                .foregroundStyle(.secondary)

            ForEach(filteredMeetings) { meeting in
                Button {
                    workspace.selectedMeetingId = meeting.id
                    workspace.selectedDocumentId = nil
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(meeting.title)
                                .font(.subheadline.bold())
                            Spacer()
                            Text("決定\(meeting.decisions.count) / TODO \(meeting.actionItems.count)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(meeting.overview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        (workspace.selectedDocumentId == nil && workspace.selectedMeetingId == meeting.id)
                            ? Color.accentColor.opacity(0.16)
                            : Color.secondary.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var vocabularyListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("用語 (\(workspace.projectService.vocabularies.count))")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("議事録から用語候補をAI抽出", systemImage: "sparkles") {
                    let allMinutes = workspace.llmService.meetings.map(\.markdownContent).joined(separator: "\n")
                    Task {
                        _ = try? await workspace.projectService.extractVocabularyCandidatesWithAI(
                            fromText: allMinutes,
                            source: .extractedFromMeeting,
                            projectId: workspace.selectedProjectId
                        )
                    }
                }
                .controlSize(.mini)
            }

            ForEach(workspace.projectService.vocabularies) { vocab in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(vocab.canonicalForm)
                                .font(.subheadline.bold())
                            if !vocab.reading.isEmpty {
                                Text("(\(vocab.reading))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(vocab.approvalStatus.rawValue)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(
                                    vocab.approvalStatus == .approved ? Color.green.opacity(0.2) : Color.orange.opacity(0.2),
                                    in: Capsule()
                                )
                        }
                        Text(vocab.definition)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if vocab.approvalStatus == .candidate {
                        Button("承認") {
                            try? workspace.projectService.approveVocabulary(id: vocab.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.mini)
                    }
                }
                .padding(10)
                .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var fileOrganizationProposalsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("✨ AIによるファイル整理提案（承認後に適用・いつでもロールバック可能）")
                .font(.caption.bold())
                .foregroundStyle(.secondary)

            ForEach(workspace.documentService.operationHistories) { history in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(history.status.rawValue)
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.orange.opacity(0.18), in: Capsule())
                        Text("『\(history.previousFileName)』→『\(history.proposedFileName)』")
                            .font(.caption.bold())
                        Spacer()
                        if history.status == .pendingApproval {
                            Button("承認して適用") {
                                try? workspace.documentService.approveAndApplyFileOperation(historyId: history.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        } else if history.status == .approvedAndApplied {
                            Button("元に戻す") {
                                try? workspace.documentService.undoFileOperation(historyId: history.id)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                    Text(history.reason)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    // MARK: - Right Column: Selected Item Preview + RAG AI Chat

    private var rightDetailAndRAGChatColumn: some View {
        VSplitView {
            upperResourceInspectorPane
                .frame(minHeight: 190, idealHeight: 360, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))

            lowerRAGChatAssistantPane
                .frame(minHeight: 165, idealHeight: 300, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var upperResourceInspectorPane: some View {
        if let docId = workspace.selectedDocumentId,
           let doc = workspace.documentService.documents.first(where: { $0.id == docId }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(doc.fileName)
                            .font(.title3.bold())
                            .lineLimit(2)
                            .help(doc.fileName)
                            .textSelection(.enabled)
                        Text("\(doc.category.rawValue) ・ \(doc.classificationStage) ・ \(doc.filePath)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .help(doc.filePath)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    documentActions(for: doc)
                }

                if let range = workspace.highlightedCharacterRange {
                    Text("📍 検索ヒット位置: 文字オフセット \(range.start)〜\(range.end)")
                        .font(.caption2.bold())
                        .foregroundStyle(.blue)
                }

                Divider()

                if isEditingSelectedDoc {
                    TextEditor(text: $editingDocContent)
                        .font(.system(.callout, design: .monospaced))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if doc.fileType == .image,
                               let nsImage = NSImage(contentsOfFile: doc.filePath) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("🖼️ 元画像プレビュー（Apple Vision OCR テキスト抽出 ＋ EmbeddingGemma 2 マルチモーダル視覚Embedding 併用）")
                                        .font(.caption.bold())
                                        .foregroundStyle(.secondary)
                                    Image(nsImage: nsImage)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxHeight: 200)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                .padding(8)
                                .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            }

                            Text(doc.extractedText)
                                .font(.system(.callout, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .padding(16)
        } else if let meetingId = workspace.selectedMeetingId,
                  let meeting = workspace.llmService.meetings.first(where: { $0.id == meetingId }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(meeting.title)
                            .font(.title3.bold())
                        Text("決定事項 \(meeting.decisions.count)件 / TODO \(meeting.actionItems.count)件")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("会議パートナー画面で開く", systemImage: "waveform.and.person.filled") {
                        workspace.jumpToTranscript(from: meeting)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Divider()

                ScrollView {
                    Text(meeting.markdownContent)
                        .font(.system(.callout, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(16)
        } else {
            ContentUnavailableView(
                "資料を選択",
                systemImage: "doc.text.magnifyingglass",
                description: Text("一覧から資料または議事録を選んでください。")
            )
        }
    }

    private func documentActions(for doc: MnemosiftCore.Document) -> some View {
        HStack(spacing: 6) {
            if isEditingSelectedDoc {
                Button("保存", systemImage: "checkmark") {
                    if let outcome = try? workspace.documentService.updateDocumentContent(
                        documentId: doc.id,
                        newContent: editingDocContent
                    ) {
                        workspace.statusBannerMessage = "差分インデックス更新完了（チャンク\(outcome.chunkCount)件 / 再利用\(outcome.reusedVectorCount)件 / 新規生成\(outcome.generatedVectorCount)件）"
                    }
                    isEditingSelectedDoc = false
                }
                .buttonStyle(.borderedProminent)
                .help("保存して差分インデックスを更新")
            } else {
                Button("編集", systemImage: "pencil") {
                    editingDocContent = doc.extractedText
                    isEditingSelectedDoc = true
                }
                .help("資料を編集")
            }

            Menu("資料のその他の操作", systemImage: "ellipsis.circle") {
                if let pending = workspace.documentService.operationHistories.first(where: { $0.documentId == doc.id && $0.status == .pendingApproval }) {
                    Button("「\(pending.proposedFileName)」への変更を承認", systemImage: "checkmark.circle") {
                        try? workspace.documentService.approveAndApplyFileOperation(historyId: pending.id)
                    }
                } else if let applied = workspace.documentService.operationHistories.first(where: { $0.documentId == doc.id && $0.status == .approvedAndApplied }) {
                    Button("以前のファイル名に戻す", systemImage: "arrow.uturn.backward") {
                        try? workspace.documentService.undoFileOperation(historyId: applied.id)
                    }
                }

                Button("削除", systemImage: "trash", role: .destructive) {
                    try? workspace.documentService.deleteDocument(documentId: doc.id)
                    workspace.selectedDocumentId = workspace.documentService.documents.first?.id
                }
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("資料のその他の操作")
        }
        .controlSize(.small)
    }

    private var lowerRAGChatAssistantPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("資料について質問", systemImage: "bubble.left")
                    .font(.headline)
                Spacer()
                if !workspace.searchService.chatMessages.isEmpty {
                    Button("チャット履歴を消去", systemImage: "trash") {
                        workspace.searchService.clearChatHistory()
                    }
                    .labelStyle(.iconOnly)
                    .help("チャット履歴を消去")
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(workspace.searchService.chatMessages) { msg in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(msg.isUser ? "あなた: \(msg.content)" : msg.content)
                                .font(.caption)
                                .fontWeight(msg.isUser ? .bold : .regular)

                            if !msg.citations.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(msg.citations) { cit in
                                        Button("📎 \(cit.title)") {
                                            if cit.sourceType == .document {
                                                workspace.selectedDocumentId = cit.sourceId
                                            } else if cit.sourceType == .meetingMinutes {
                                                workspace.selectedDocumentId = nil
                                                workspace.selectedMeetingId = cit.sourceId
                                            }
                                        }
                                        .controlSize(.mini)
                                        .buttonStyle(.bordered)
                                    }
                                }
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            msg.isUser ? Color.purple.opacity(0.10) : Color.secondary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("過去の決定事項や仕様書の内容を質問...", text: $ragQuestionInput)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit {
                        askRAG()
                    }
                Button("質問する", systemImage: "paperplane.fill") {
                    askRAG()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Add and import sheets

    private var addDocumentSheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ローカル資料・メモの登録")
                .font(.headline)
            TextField("ファイル名 (例: spec_v2.md)", text: $newDocTitle)
                .textFieldStyle(.roundedBorder)
            Picker("保存方式", selection: $newDocStorageMode) {
                ForEach(DocumentStorageMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .font(.caption)
            TextEditor(text: $newDocContent)
                .font(.caption)
                .frame(width: 360, height: 120)
                .padding(4)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))

            HStack {
                Spacer()
                Button("キャンセル") { addItem = nil }
                    .keyboardShortcut(.cancelAction)
                Button("登録してAI分類", systemImage: "checkmark.circle.fill") {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(newDocTitle)
                    try? newDocContent.write(to: url, atomically: true, encoding: .utf8)
                    let pids = workspace.selectedProjectId.map { [$0] } ?? []
                    Task {
                        if let doc = try? await workspace.documentService.registerFile(
                            url: url,
                            storageMode: newDocStorageMode,
                            explicitContent: newDocContent,
                            initialProjectIds: pids
                        ) {
                            workspace.selectedDocumentId = doc.id
                            workspace.refreshMeetingPartnerState()
                        }
                    }
                    addItem = nil
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
    }

    private var folderBulkImportSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("フォルダ指定一括読み込み・自動再読み込み監視", systemImage: "folder.badge.gearshape")
                    .font(.headline)
                Spacer()
                if workspace.documentService.isFolderSyncRunning {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            Text("対象ファイル: テキストファイル (.txt / .md / .csv / .json / コード等) および画像ファイル (.png / .jpg / .heic / .webp等 — Apple Vision OCR テキスト抽出 ＋ EmbeddingGemma 2 マルチモーダル視覚Embedding の両方併用)\n※PDF・Microsoft Office文書は今後のアップデートで順次対応予定（現在は自動スキップ）\n※優先度低（バックグラウンド処理）で実行され、ファイル更新時は自動再読み込み＆差分インデックス更新を行います。")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Toggle("サブフォルダ内のファイルも再帰的に読み込む", isOn: $includeSubdirectoriesForImport)
                .font(.caption)

            HStack(spacing: 8) {
                Button("フォルダを選択して一括読み込み...", systemImage: "folder.fill.badge.plus") {
                    selectFolderWithOpenPanel()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                TextField("またはフォルダパスを直接入力", text: $customFolderPathInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)

                Button("パス読込") {
                    let path = customFolderPathInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !path.isEmpty else { return }
                    customFolderPathInput = ""
                    Task {
                        let summary = await workspace.documentService.importFolderInBackground(
                            path: path,
                            projectId: workspace.selectedProjectId,
                            includeSubdirectories: includeSubdirectoriesForImport
                        )
                        workspace.statusBannerMessage = "📁 \(summary.statusSummaryText)"
                        workspace.refreshMeetingPartnerState()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let summary = workspace.documentService.lastFolderImportSummary {
                Text("直近の同期結果: \(summary.statusSummaryText) (\(String(format: "%.0fms", summary.elapsedMs)))")
                    .font(.caption2.bold())
                    .foregroundStyle(.blue)
            }

            if !workspace.documentService.watchedFolderRecords.isEmpty {
                Divider()
                Text("監視中フォルダ一覧（ファイル更新時に自動再読み込み）")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)

                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(workspace.documentService.watchedFolderRecords) { record in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.folderPath)
                                        .font(.caption.bold())
                                        .lineLimit(1)
                                    Text("読込済 \(record.importedDocumentCount)件 (Text \(record.textDocumentCount) / 画像OCR \(record.imageDocumentCount) / 対象外スキップ \(record.skippedUnsupportedCount)) ・ \(record.lastSyncStatusMessage)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("再スキャン", systemImage: "arrow.clockwise") {
                                    Task {
                                        let summary = await workspace.documentService.importFolderInBackground(
                                            path: record.folderPath,
                                            projectId: record.projectId ?? workspace.selectedProjectId,
                                            includeSubdirectories: record.includeSubdirectories
                                        )
                                        workspace.statusBannerMessage = "📁 \(summary.statusSummaryText)"
                                    }
                                }
                                .controlSize(.mini)
                                .buttonStyle(.bordered)

                                Button("解除", role: .destructive) {
                                    workspace.documentService.stopMonitoringFolder(path: record.folderPath)
                                }
                                .controlSize(.mini)
                                .buttonStyle(.bordered)
                            }
                            .padding(6)
                            .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .frame(maxHeight: 180)
            }

            HStack {
                Spacer()
                Button("閉じる") { addItem = nil }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 540)
    }

    private func selectFolderWithOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = "一括読み込み・自動監視するフォルダを選択（テキスト・画像OCR対象）"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let folderURL = panel.url {
            let includeSub = includeSubdirectoriesForImport
            Task {
                let summary = await workspace.documentService.importFolderInBackground(
                    path: folderURL.path,
                    projectId: workspace.selectedProjectId,
                    includeSubdirectories: includeSub
                )
                workspace.statusBannerMessage = "📁 \(summary.statusSummaryText)"
                workspace.refreshMeetingPartnerState()
            }
        }
    }

    private var addVocabularySheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("専門用語の手動登録")
                .font(.headline)
            TextField("正式表記 (例: WhisperKit)", text: $newTermCanonical)
                .textFieldStyle(.roundedBorder)
            TextField("読み方 (例: ウィスパーキット)", text: $newTermReading)
                .textFieldStyle(.roundedBorder)
            TextField("よくある誤認識 (カンマ区切り)", text: $newTermMisread)
                .textFieldStyle(.roundedBorder)
            TextField("用語の解説", text: $newTermDefinition)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("キャンセル") { addItem = nil }
                    .keyboardShortcut(.cancelAction)
                Button("辞書に追加") {
                    guard !newTermCanonical.isEmpty else { return }
                    let misreads = newTermMisread
                        .components(separatedBy: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    _ = try? workspace.projectService.addVocabularyManually(
                        projectId: workspace.selectedProjectId,
                        canonicalForm: newTermCanonical,
                        reading: newTermReading,
                        aliases: [],
                        commonMisrecognitions: misreads,
                        definition: newTermDefinition
                    )
                    newTermCanonical = ""
                    newTermReading = ""
                    newTermMisread = ""
                    newTermDefinition = ""
                    addItem = nil
                    workspace.refreshMeetingPartnerState()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    private var filteredDocuments: [MnemosiftCore.Document] {
        guard let pid = workspace.selectedProjectId, searchScope == .projectExclusive else {
            return workspace.documentService.documents
        }
        return workspace.documentService.documents.filter {
            workspace.projectService.projectIds(forDocument: $0.id, approvedOnly: false).contains(pid)
        }
    }

    private var filteredMeetings: [Meeting] {
        guard let pid = workspace.selectedProjectId, searchScope == .projectExclusive else {
            return workspace.llmService.meetings
        }
        return workspace.llmService.meetings.filter { $0.projectIds.contains(pid) }
    }

    private func runHybridSearch() {
        guard !submittedQuery.isEmpty else { return }
        _ = workspace.searchService.search(
            query: submittedQuery,
            scopeMode: searchScope,
            targetProjectId: workspace.selectedProjectId
        )
    }

    private func selectSearchResult(_ item: SearchResultItem) {
        switch item.chunk.sourceType {
        case .document:
            workspace.selectedDocumentId = item.chunk.sourceId
        case .meetingMinutes:
            workspace.selectedDocumentId = nil
            workspace.selectedMeetingId = item.chunk.sourceId
        case .transcriptSegment:
            workspace.showTranscript(item.chunk.sourceId)
        }
    }

    private func askRAG() {
        let q = ragQuestionInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        Task {
            _ = try? await workspace.searchService.askQuestion(
                question: q,
                scopeMode: searchScope,
                targetProjectId: workspace.selectedProjectId
            )
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                        let summary = await workspace.documentService.importFolderInBackground(
                            path: url.path,
                            projectId: workspace.selectedProjectId,
                            includeSubdirectories: includeSubdirectoriesForImport
                        )
                        workspace.statusBannerMessage = "📁 \(summary.statusSummaryText)"
                        workspace.refreshMeetingPartnerState()
                    } else {
                        let pids = workspace.selectedProjectId.map { [$0] } ?? []
                        if let doc = try? await workspace.documentService.registerFile(
                            url: url,
                            storageMode: .referencedInPlace,
                            initialProjectIds: pids
                        ) {
                            workspace.selectedDocumentId = doc.id
                            workspace.refreshMeetingPartnerState()
                        }
                    }
                }
            }
        }
        return true
    }
}
