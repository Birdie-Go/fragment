import AVFoundation
import Speech
import SwiftUI

enum VoiceTarget: String, Identifiable {
    case attachment, body, caption, privateNote
    var id: Self { self }
    var title: String {
        switch self {
        case .attachment: "录一段语音"
        case .body: "正文口述"
        case .caption: "照片说明口述"
        case .privateNote: "私人备注口述"
        }
    }
}

private enum VoiceError: LocalizedError {
    case permission, recording, language, noTranscript
    var errorDescription: String? {
        switch self {
        case .permission: "请在系统设置中允许《碎片》使用麦克风。"
        case .recording: "没有录到可用的语音，请重试。"
        case .language: "这台设备未提供所选语言的本机转写模型。"
        case .noTranscript: "没有识别到文字。可以试听后重试。"
        }
    }
}

private enum Dictation {
    static func transcribe(file: URL, locale: Locale) async throws -> String {
        guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
            throw VoiceError.language
        }
        let module = DictationTranscriber(locale: supported, preset: .longDictation)
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await installation.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        let collector = Task {
            var text = ""
            for try await result in module.results {
                if result.isFinal { text += String(result.text.characters) }
            }
            return text.trimmed
        }
        do {
            let audio = try AVAudioFile(forReading: file)
            guard let end = try await analyzer.analyzeSequence(from: audio) else { throw VoiceError.recording }
            try await analyzer.finalizeAndFinish(through: end)
            let text = try await collector.value
            guard !text.isEmpty else { throw VoiceError.noTranscript }
            return text
        } catch {
            collector.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}

struct VoiceCaptureSheet: View {
    @Environment(JournalStore.self) private var store
    let target: VoiceTarget
    let media: MediaFiles
    var onAttachment: ((JournalAudio) -> Void)?
    var onText: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var recorder: AVAudioRecorder?
    @State private var audio = JournalAudio(duration: 0)
    @State private var startedAt: Date?
    @State private var accumulated = 0.0
    @State private var ready = false
    @State private var kept = false
    @State private var starting = false
    @State private var transcript = ""
    @State private var transcriptRequest: AIRequest?
    @State private var transcriptSent = ""
    @State private var localeID = "zh_CN"
    @State private var locales = [Locale(identifier: "zh_CN")]
    @State private var recognition: Task<Void, Never>?
    @State private var failure: String?

    private var url: URL { media.audioURL(audio.id) }

    var body: some View {
        NavigationStack {
            Form {
                if target != .attachment {
                    Picker("口述语言", selection: $localeID) {
                        ForEach(locales, id: \.identifier) { locale in
                            Text(locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier)
                                .tag(locale.identifier)
                        }
                    }.disabled(recognition != nil)
                }
                if ready {
                    AudioRow(audio: audio, media: media)
                    if target == .attachment {
                        Button("添加到碎片") { kept = true; onAttachment?(audio); dismiss() }
                    } else if recognition != nil {
                        ProgressView("正在准备语言模型或转写")
                        Button("取消转写", role: .cancel) { recognition?.cancel(); recognition = nil }
                    } else {
                        Button(transcript.isEmpty ? "在本机转写" : "重新转写", action: transcribe)
                        if !transcript.isEmpty {
                            TextEditor(text: $transcript).frame(minHeight: 140).accessibilityLabel("转写预览")
                            if target != .privateNote {
                                let repairs = store.library.enabledFeatures(.transcriptRepair)
                                if !repairs.isEmpty {
                                    Menu("AI 转写修复", systemImage: "sparkles") {
                                        ForEach(repairs) { feature in
                                            Button(feature.title) { prepareRepair(feature) }
                                        }
                                    }.disabled(transcript.trimmed.isEmpty)
                                }
                            }
                            Button("插入文字") { onText?(transcript); dismiss() }.disabled(transcript.trimmed.isEmpty)
                        }
                    }
                } else if let recorder {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = accumulated + (startedAt.map { context.date.timeIntervalSince($0) } ?? 0)
                        Text(voiceTime(seconds)).font(.largeTitle.monospacedDigit())
                    }
                    Button(startedAt == nil ? "继续录音" : "暂停录音") {
                        if let start = startedAt {
                            accumulated += Date.now.timeIntervalSince(start)
                            recorder.pause()
                            startedAt = nil
                        } else if recorder.record() { startedAt = .now }
                    }
                    Button("结束录音", action: finish)
                } else {
                    Button("开始录音") { Task { await start() } }.disabled(starting)
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle(target.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(starting) } }
            .interactiveDismissDisabled(starting || recorder != nil || recognition != nil)
            .sheet(item: $transcriptRequest) { request in
                AIReviewSheet(request: request, applyTitle: "应用修复") { corrected in
                    if transcript == transcriptSent { transcript = corrected }
                }
            }
            .task {
                guard target != .attachment else { return }
                let available = await DictationTranscriber.supportedLocales
                if available.contains(where: { $0.identifier == localeID }) { locales = available }
                else if !available.isEmpty { locales += available }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background, recorder != nil { finish() }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
                if event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue,
                   recorder != nil { finish() }
            }
            .onDisappear {
                recorder?.stop()
                recognition?.cancel()
                if !kept { try? FileManager.default.removeItem(at: url) }
            }
        }
    }

    private func prepareRepair(_ feature: PromptFeature) {
        guard target != .privateNote, !transcript.trimmed.isEmpty else { return }
        do {
            transcriptRequest = try AIRequest(action: .polish, profile: store.library.profiles[.text] ?? AIProfile(),
                                              prompt: store.library.promptSelection(for: feature).text,
                                              input: ["语音转写": transcript], feature: feature)
            transcriptSent = transcript
        } catch { failure = error.localizedDescription }
    }

    private func start() async {
        starting = true
        defer { starting = false }
        failure = nil
        guard await AVAudioApplication.requestRecordPermission() else { failure = VoiceError.permission.localizedDescription; return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: .defaultToSpeaker)
            try session.setActive(true)
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]
            let next = try AVAudioRecorder(url: url, settings: settings)
            guard next.prepareToRecord(), next.record() else { throw VoiceError.recording }
            recorder = next
            startedAt = .now
            accumulated = 0
        } catch { failure = error.localizedDescription }
    }

    private func finish() {
        guard let recorder else { return }
        let duration = max(recorder.currentTime, accumulated + (startedAt.map { Date.now.timeIntervalSince($0) } ?? 0))
        recorder.stop()
        self.recorder = nil
        startedAt = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        do {
            guard duration > 0.25, FileManager.default.fileExists(atPath: url.path) else { throw VoiceError.recording }
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            audio.duration = duration
            ready = true
        } catch { failure = error.localizedDescription }
    }

    private func transcribe() {
        failure = nil
        recognition = Task {
            do {
                let text = try await Dictation.transcribe(file: url, locale: Locale(identifier: localeID))
                if !Task.isCancelled { transcript = text }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
            if !Task.isCancelled { recognition = nil }
        }
    }
}

struct AudioRow: View {
    let audio: JournalAudio
    let media: MediaFiles
    @State private var player: AVAudioPlayer?
    @State private var failed = false

    var body: some View {
        HStack {
            Label("录音 \(voiceTime(audio.duration))", systemImage: "waveform")
            Spacer()
            Button("播放") {
                do {
                    player?.stop()
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playback)
                    try session.setActive(true)
                    let next = try AVAudioPlayer(contentsOf: media.audioURL(audio.id))
                    failed = !next.play()
                    player = next
                } catch { failed = true }
            }.buttonStyle(.borderless)
            if failed { Image(systemName: "exclamationmark.circle").accessibilityLabel("播放失败") }
        }.onDisappear { player?.stop() }
    }
}

private func voiceTime(_ duration: TimeInterval) -> String {
    let seconds = Int(max(0, duration))
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
}
