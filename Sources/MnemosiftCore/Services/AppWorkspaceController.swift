import Foundation
import Observation

/// アプリ全体のサービス・ナビゲーション状態・プロジェクト選択文脈を統合管理するコントローラー
@Observable
@MainActor
public final class AppWorkspaceController {
    public let database: LocalDatabase
    public let modelManager: ModelManager
    public let jobManager: JobManager
    public let recordingService: RecordingService
    public let correctionService: CorrectionService
    public let sttService: STTService
    public let projectService: ProjectService
    public let embeddingService: EmbeddingService
    public let llmService: LLMService
    public let documentService: DocumentService
    public let searchService: SearchService
    public let googleDriveSyncService: GoogleDriveSyncService
    public let meetingPartnerService: MeetingPartnerService
    public let benchmarkRunner: BenchmarkRunner

    public var activeMode: WorkspaceMode = .meetingPartner

    // ナビゲーション状態（録音中も自由に画面遷移可能）
    public var selectedSection: NavigationSection = .home
    public var selectedProjectId: UUID?
    public var activeTranscriptId: UUID?
    public private(set) var openedStandaloneMeetingId: UUID?
    public var selectedMeetingId: UUID?
    public var selectedDocumentId: UUID?
    public var highlightedSegmentId: UUID?
    public var highlightedCharacterRange: (start: Int, end: Int)?
    public var statusBannerMessage: String?
    private var lastRecordingTranscriptId: UUID?
    private var lastRealtimeFinalizedKey: String = ""

    public init(
        databasePath: String? = nil,
        seedDemoDataIfEmpty: Bool = true,
        googleOAuthTokenStore: (any GoogleOAuthTokenStore)? = nil
    ) throws {
        let db = try LocalDatabase(databasePath: databasePath)
        self.database = db

        let modelMgr = ModelManager(database: db)
        self.modelManager = modelMgr

        let jobMgr = JobManager(database: db, modelManager: modelMgr)
        self.jobManager = jobMgr

        let recSvc = RecordingService(database: db)
        self.recordingService = recSvc

        let corrSvc = CorrectionService(database: db, modelManager: modelMgr)
        self.correctionService = corrSvc

        let sttSvc = STTService(
            database: db,
            modelManager: modelMgr,
            jobManager: jobMgr,
            correctionService: corrSvc
        )
        self.sttService = sttSvc

        let projSvc = ProjectService(database: db, modelManager: modelMgr, jobManager: jobMgr)
        self.projectService = projSvc

        let embSvc = EmbeddingService(database: db, modelManager: modelMgr, jobManager: jobMgr)
        self.embeddingService = embSvc

        let llmSvc = LLMService(
            database: db,
            modelManager: modelMgr,
            jobManager: jobMgr,
            embeddingService: embSvc
        )
        self.llmService = llmSvc

        let docSvc = DocumentService(
            database: db,
            modelManager: modelMgr,
            jobManager: jobMgr,
            projectService: projSvc,
            embeddingService: embSvc
        )
        self.documentService = docSvc

        let searchSvc = SearchService(
            database: db,
            modelManager: modelMgr,
            jobManager: jobMgr,
            embeddingService: embSvc,
            projectService: projSvc
        )
        self.searchService = searchSvc

        let gdSyncSvc = try GoogleDriveSyncService(
            database: db,
            documentRepository: embSvc.documentRepository,
            indexManager: embSvc.indexManager,
            tokenStore: googleOAuthTokenStore ?? MacOSKeychainTokenStore(),
            jobManager: jobMgr,
            embeddingAdapterProvider: { [weak modelMgr] in
                if let modelMgr,
                   let model = modelMgr.model(withId: modelMgr.globalSettings.embeddingModelId) ?? modelMgr.models(for: .embedding).first {
                    return LocalEmbeddingAdapter(model: model)
                }
                let fallback = AIModel(
                    id: "embeddinggemma-2",
                    name: "EmbeddingGemma 2",
                    category: .embedding,
                    version: "2.0",
                    downloadState: .installed,
                    runtime: .appleNaturalLanguage,
                    requiredMemoryMB: 600,
                    diskSizeMB: 600
                )
                return LocalEmbeddingAdapter(model: fallback)
            }
        )
        self.googleDriveSyncService = gdSyncSvc

        let partnerSvc = MeetingPartnerService(
            searchService: searchSvc,
            documentService: docSvc,
            llmService: llmSvc,
            projectService: projSvc
        )
        self.meetingPartnerService = partnerSvc

        let bench = BenchmarkRunner(
            database: db,
            modelManager: modelMgr,
            jobManager: jobMgr,
            sttService: sttSvc,
            correctionService: corrSvc,
            projectService: projSvc
        )
        self.benchmarkRunner = bench

        // リアルタイム音声キャプチャ＆オンデバイス音声認識のコールバック配線
        recSvc.onProvisionalText = { [weak self] text in
            guard let self, let transcript = self.transcriptForRecordingEvent() else { return }
            self.sttService.setProvisionalText(transcriptId: transcript.id, text: text)
        }

        recSvc.onFinalizedUtterance = { [weak self] text, startSec, endSec in
            guard let self, let transcript = self.transcriptForRecordingEvent() else { return }
            let trId = transcript.id
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let dedupKey = "\(trId.uuidString)::\(trimmed)"
            guard dedupKey != self.lastRealtimeFinalizedKey else { return }
            self.lastRealtimeFinalizedKey = dedupKey

            Task { @MainActor in
                let activeProject = self.projectService.project(for: transcript.projectIds.first)
                let config = self.transcriptConfiguration(for: transcript)
                let vocabs = self.projectService.activeVocabularies(forProjectIds: transcript.projectIds)
                let projectSnippets = activeProject.map { [$0.description] } ?? []

                _ = try? await self.sttService.processRealtimeUtteranceChunk(
                    transcriptId: trId,
                    rawUtteranceText: trimmed,
                    speakerLabel: "話者",
                    startTimeSeconds: startSec,
                    endTimeSeconds: endSec,
                    sttModel: config.realtimeSTTModel,
                    correctionMode: config.correctionMode,
                    vocabularies: vocabs,
                    projectContextSnippets: projectSnippets,
                    judgeModel: config.judgeModel,
                    llmModel: config.llmModel,
                    confidenceThreshold: config.judgeConfidenceThreshold
                )

                if let tr = self.sttService.transcripts.first(where: { $0.id == trId }) {
                    let segs = self.sttService.segments(for: trId)
                    try? self.embeddingService.indexTranscript(tr, segments: segs)
                    self.refreshMeetingPartnerState()
                }
            }
        }

        recSvc.onEngineError = { [weak self] errorMsg in
            Task { @MainActor in
                self?.statusBannerMessage = "⚠️ \(errorMsg)"
            }
        }

        if seedDemoDataIfEmpty && sttSvc.transcripts.isEmpty && docSvc.documents.isEmpty {
            Task { @MainActor in
                try? await self.seedInitialWorkspaceSample()
            }
        } else {
            // 既存DB上のアプリ登録ドキュメント・議事録が2階層インデックスに未登録であれば自動同期
            for doc in docSvc.documents {
                if (try? embSvc.documentRepository.fetchDocument(id: doc.id.uuidString)) == nil {
                    let pids = projSvc.projectIds(forDocument: doc.id)
                    _ = try? embSvc.indexDocument(doc, projectIds: pids)
                }
            }
            for meeting in llmSvc.meetings {
                if (try? embSvc.documentRepository.fetchDocument(id: meeting.id.uuidString)) == nil {
                    try? embSvc.indexMeeting(meeting)
                }
            }
            searchSvc.refreshStorageAndSpeedMetrics()

            self.activeTranscriptId = sttSvc.transcripts.first?.id
            self.selectedMeetingId = llmSvc.meetings.first?.id
            self.selectedDocumentId = docSvc.documents.first?.id
            self.refreshMeetingPartnerState()
        }
    }

    private func transcriptForRecordingEvent() -> Transcript? {
        if let recording = recordingService.activeRecording {
            let transcript = sttService.transcripts.first { $0.recordingId == recording.id }
            lastRecordingTranscriptId = transcript?.id
            return transcript
        }

        // 停止時に確定した最後の発話も元の録音に保存する。
        return lastRecordingTranscriptId.flatMap { id in sttService.transcripts.first { $0.id == id } }
    }

    public func transcriptConfiguration(for transcript: Transcript) -> ResolvedAIConfiguration {
        let project = projectService.project(for: transcript.projectIds.first)
        var settings = project?.customAISettings ?? modelManager.globalSettings
        if modelManager.model(withId: transcript.sttModelId)?.category == .stt {
            settings.realtimeSTTModelId = transcript.sttModelId
        }
        if let llmId = transcript.summaryLLMModelId, modelManager.model(withId: llmId)?.category == .llm {
            settings.llmModelId = llmId
        }
        settings.correctionMode = transcript.correctionMode
        return modelManager.resolveConfiguration(project: project, runtimeOverride: settings)
    }

    public func refreshMeetingPartnerState() {
        let transcript = activeTranscriptId.flatMap { id in sttService.transcripts.first { $0.id == id } }
        let segments = transcript.map { sttService.segments(for: $0.id) } ?? []
        let project = projectService.project(for: selectedProjectId)
        let summaryModel = transcript.flatMap { transcript in
            transcript.summaryLLMModelId.map { _ in transcriptConfiguration(for: transcript).llmModel }
        } ?? modelManager.resolveConfiguration(project: project).llmModel
        meetingPartnerService.refreshCopilotContext(
            transcript: transcript,
            segments: segments,
            activeProjectId: selectedProjectId,
            llmModel: summaryModel
        )
    }

    public func startMeetingRecording(
        title: String,
        source: AudioSourceType,
        projectId: UUID?,
        configuration: ResolvedAIConfiguration
    ) throws {
        guard recordingService.activeRecording == nil else {
            throw NSError(domain: "Mnemosift.Recording", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "進行中の録音を停止してから、新しい録音を開始してください。"
            ])
        }

        let projectIds = projectId.map { [$0] } ?? []
        let hotwords = projectService.activeVocabularies(forProjectIds: projectIds)
            .filter { $0.approvalStatus == .approved }
            .map(\.canonicalForm)

        do {
            let recording = try recordingService.startRecording(
                title: title,
                source: source,
                projectIds: projectIds,
                hotwords: hotwords,
                sttModel: configuration.realtimeSTTModel
            )
            let transcript = try sttService.createTranscriptSession(
                for: recording,
                sttModelId: configuration.realtimeSTTModel.id,
                correctionMode: configuration.correctionMode,
                summaryLLMModelId: configuration.llmModel.id
            )
            showTranscript(transcript.id)
        } catch {
            _ = try? recordingService.stopRecording()
            throw error
        }
    }

    /// 仕様書 §5.6: リアルタイム文字起こし結果の手動訂正を適用する
    /// - STT原文 (`rawText`) を保護したまま補正後テキスト (`correctedText`) とリビジョンを更新
    /// - 検索インデックスおよび会議パートナーのコンテキストも即座に再同期する
    public func updateTranscriptSegmentText(transcriptId: UUID, segmentId: UUID, newText: String) {
        do {
            if let _ = try sttService.updateSegmentManualCorrection(
                transcriptId: transcriptId,
                segmentId: segmentId,
                correctedText: newText
            ) {
                if let tr = sttService.transcripts.first(where: { $0.id == transcriptId }) {
                    let segs = sttService.segments(for: transcriptId)
                    try? embeddingService.indexTranscript(tr, segments: segs)
                }
                refreshMeetingPartnerState()
            }
        } catch {
            statusBannerMessage = "文字起こしの手動訂正に失敗しました: \(error.localizedDescription)"
        }
    }

    /// 誤補正または手動訂正を取り消してSTT原文にロールバックする
    public func revertTranscriptSegmentCorrection(transcriptId: UUID, segmentId: UUID) {
        do {
            try sttService.revertCorrection(transcriptId: transcriptId, segmentId: segmentId)
            if let tr = sttService.transcripts.first(where: { $0.id == transcriptId }) {
                let segs = sttService.segments(for: transcriptId)
                try? embeddingService.indexTranscript(tr, segments: segs)
            }
            refreshMeetingPartnerState()
        } catch {
            statusBannerMessage = "原文へのロールバックに失敗しました: \(error.localizedDescription)"
        }
    }

    /// 仕様書 §9.6: プロジェクト詳細画面から操作を開始した際に対象プロジェクトを初期選択して画面遷移する
    public func navigateFromProject(_ projectId: UUID, to section: NavigationSection) {
        self.selectedProjectId = projectId
        self.selectedSection = section
        self.activeMode = section == .recording || section == .meetings ? .meetingPartner : .knowledgeHub
        self.refreshMeetingPartnerState()
    }

    public func prepareNewMeeting() {
        guard recordingService.activeRecording == nil else { return }
        activeTranscriptId = nil
        openedStandaloneMeetingId = nil
        highlightedSegmentId = nil
        selectedSection = .recording
        activeMode = .meetingPartner
        refreshMeetingPartnerState()
    }

    @discardableResult
    public func showTranscript(_ id: UUID, highlightSegmentId: UUID? = nil) -> Bool {
        guard let transcript = sttService.transcripts.first(where: { $0.id == id }) else { return false }
        if let recording = recordingService.activeRecording {
            guard recording.id == transcript.recordingId else {
                statusBannerMessage = "録音を停止してから、過去の会議を開いてください。"
                return false
            }
            lastRecordingTranscriptId = id
        }
        openedStandaloneMeetingId = nil
        activeTranscriptId = id
        highlightedSegmentId = highlightSegmentId
        selectedSection = .recording
        activeMode = .meetingPartner
        refreshMeetingPartnerState()
        return true
    }

    @discardableResult
    public func showStandaloneMeeting(_ id: UUID) -> Bool {
        guard llmService.meetings.contains(where: { $0.id == id }) else { return false }
        guard recordingService.activeRecording == nil else {
            statusBannerMessage = "録音を停止してから、過去の会議を開いてください。"
            return false
        }
        activeTranscriptId = nil
        openedStandaloneMeetingId = id
        highlightedSegmentId = nil
        selectedSection = .meetings
        activeMode = .meetingPartner
        refreshMeetingPartnerState()
        return true
    }

    /// 仕様書 §8.4 & §6.4: AIチャットの参照元や議事録から該当ファイル・議事録・文字起こし箇所へ直接移動する
    public func jumpToSource(citation: ChatCitation) {
        switch citation.sourceType {
        case .document:
            selectedDocumentId = citation.sourceId
            selectedSection = .files
            activeMode = .knowledgeHub
        case .meetingMinutes:
            selectedMeetingId = citation.sourceId
            selectedSection = .meetings
            activeMode = .knowledgeHub
        case .transcriptSegment:
            guard showTranscript(citation.sourceId) else { return }
        }
        statusBannerMessage = "参照元『\(citation.title)』(\(citation.locationHint)) を表示しています"
    }

    /// ローカルAIドキュメント検索機能 実装仕様書 v1.0 (§10) & Google Drive仕様書 (§7.4): ドキュメント単位の検索結果から元文書・該当チャンク位置（文字オフセット/発言時刻）またはGoogleドキュメント原本へジャンプする
    public func jumpToDocumentSearchResult(_ result: DocumentSearchResult) {
        if result.sourceType == .googleDrive {
            if googleDriveSyncService.openGoogleDocumentInBrowser(documentId: result.documentId) != nil {
                statusBannerMessage = "Googleドキュメント『\(result.title)』をブラウザで開きました"
                return
            }
        }

        if let start = result.startOffset, let end = result.endOffset {
            highlightedCharacterRange = (start, end)
        } else {
            highlightedCharacterRange = nil
        }

        if let uuid = UUID(uuidString: result.documentId) {
            if documentService.documents.contains(where: { $0.id == uuid }) {
                selectedDocumentId = uuid
                selectedSection = .files
                activeMode = .knowledgeHub
            } else if llmService.meetings.contains(where: { $0.id == uuid }) {
                selectedDocumentId = nil
                selectedMeetingId = uuid
                selectedSection = .meetings
                activeMode = .knowledgeHub
            } else if sttService.transcripts.contains(where: { $0.id == uuid }) {
                guard showTranscript(uuid) else { return }
            }
        }
        statusBannerMessage = "参照元『\(result.title)』(\(result.locationHintText)) を開きました"
    }

    public func jumpToTranscript(from meeting: Meeting, highlightSegmentId: UUID? = nil) {
        if let id = meeting.transcriptId, sttService.transcripts.contains(where: { $0.id == id }) {
            showTranscript(id, highlightSegmentId: highlightSegmentId)
        } else {
            showStandaloneMeeting(meeting.id)
        }
    }

    /// 初回起動時にすぐ動作確認できるようサンプル録音・文字起こし・議事録・仕様書データを投入する
    public func seedInitialWorkspaceSample() async throws {
        let defaultProject = projectService.projects.first
        let projectIds = defaultProject.map { [$0.id] } ?? []
        let config = modelManager.resolveConfiguration(project: defaultProject)
        let vocabs = projectService.activeVocabularies(forProjectIds: projectIds)

        // 1. サンプル仕様書ドキュメント登録
        let sampleSpecText = """
        # Mnemosift ローカルAIワークスペース アーキテクチャ仕様書
        本アプリは macOS Apple Silicon (M1以降) 上ですべてのAI推論とデータ保存をローカル完結させる。
        STTモデルには Qwen3-ASR 0.6B / 1.7B、WhisperKit (Whisper Large v3 Turbo)、Apple SpeechAnalyzer をサポートする。
        判断モデル (System One) には Japanese ModernBERT Classifier を用い、リアルタイム文字起こし中の専門用語補正を低遅延で行う。
        議事録生成には Gemma 4 を標準採用し、EmbeddingGemma 2 による意味検索と SQLite FTS5 全文検索を組み合わせたハイブリッドRAGを提供する。
        """
        let tempDir = FileManager.default.temporaryDirectory
        let specURL = tempDir.appendingPathComponent("Mnemosift_Architecture_Spec.md")
        try? sampleSpecText.write(to: specURL, atomically: true, encoding: .utf8)

        let doc = try await documentService.registerFile(
            url: specURL,
            storageMode: .copiedToManagedStorage,
            explicitContent: sampleSpecText,
            initialProjectIds: projectIds
        )
        self.selectedDocumentId = doc.id

        // 2. サンプル録音と文字起こしセッション（誤認識→AI補正の履歴を含む）
        let rec = try recordingService.startRecording(
            title: "アーキテクチャ設計・モデル選定キックオフ会議",
            source: .microphoneAndSystem,
            projectIds: projectIds
        )
        _ = try recordingService.stopRecording()

        let transcript = try sttService.createTranscriptSession(
            for: rec,
            sttModelId: config.realtimeSTTModel.id,
            correctionMode: .fastAI
        )

        let sampleUtterances: [(speaker: String, text: String, start: Double, end: Double)] = [
            ("佐藤", "本日の議題として、ネモシフトのローカルSTTと議事録生成アーキテクチャを確認します。", 0.0, 5.2),
            ("鈴木", "リアルタイム文字起こしにはキュウエン・エーエスアールとウィスパーキットを切り替え可能にする方針で合意しました。", 5.2, 11.5),
            ("佐藤", "決定事項として、議事録生成の標準LLMにはジェマフォーを採用し、音声や文書は外部APIへ一切送信しないこととします。", 11.5, 18.0),
            ("高橋", "アクションアイテムとして、来週金曜日までに鈴木さんがスクリーンキャプチャーキットによるシステム音声録音の長時間テストを実施します。", 18.0, 25.0),
            ("佐藤", "未解決事項として、8GBメモリ環境での大型モデル同時実行時の待機閾値チューニングは引き続き検討中とします。", 25.0, 31.0)
        ]

        for item in sampleUtterances {
            _ = try await sttService.processRealtimeUtteranceChunk(
                transcriptId: transcript.id,
                rawUtteranceText: item.text,
                speakerLabel: item.speaker,
                startTimeSeconds: item.start,
                endTimeSeconds: item.end,
                sttModel: config.realtimeSTTModel,
                correctionMode: .fastAI,
                vocabularies: vocabs,
                projectContextSnippets: [sampleSpecText],
                judgeModel: config.judgeModel,
                llmModel: config.llmModel,
                confidenceThreshold: config.judgeConfidenceThreshold
            )
        }

        let segments = sttService.segments(for: transcript.id)
        try embeddingService.indexTranscript(transcript, segments: segments)

        // 3. サンプル議事録生成
        let meeting = try await llmService.generateMeetingMinutes(
            from: transcript,
            segments: segments,
            templateId: "template-technical",
            project: defaultProject,
            vocabularies: vocabs,
            relatedDocuments: [doc]
        )

        if self.selectedSection == .home, self.activeMode == .meetingPartner, self.activeTranscriptId == nil {
            self.showTranscript(transcript.id)
        }
        self.selectedMeetingId = meeting.id
    }
}
