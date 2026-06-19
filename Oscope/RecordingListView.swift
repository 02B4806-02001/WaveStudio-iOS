import SwiftUI
import AVFoundation

struct RecordingListView: View {
    @ObservedObject var audio: AudioEngineManager

    @State private var shareURLs: [URL] = []

    @State private var renameTarget: AudioEngineManager.RecordingItem?
    @State private var renameText: String = ""
    @State private var showRenamePrompt: Bool = false

    @State private var permanentDeleteTarget: AudioEngineManager.RecordingItem?
    @State private var showPermanentDeleteConfirm: Bool = false

    @State private var showRecentlyDeleted: Bool = false

    // Selection
    @State private var isSelecting: Bool = false
    @State private var selectedIDs: Set<UUID> = []

    // Recently Deleted bulk permanent delete confirm
    @State private var bulkPermanentDeleteItems: [AudioEngineManager.RecordingItem] = []
    @State private var showBulkPermanentDeleteConfirm: Bool = false

    // Playback state (Voice Memos-style: the tapped row expands into a player row)
    @State private var expandedPlayerURL: URL?
    @State private var expandedPlayerRawURL: URL?
    @State private var playerExpanded: Bool = false
    /// When true, the player + share use the raw (pre-filter) version; false = filtered.
    @State private var playRawVersion: Bool = false

    // Rename prefix feature
    @AppStorage("renamePrefixEnabled") private var renamePrefixEnabled: Bool = true

    private static let createdFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy/M/d HH:mm"
        return df
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar

            if showRecentlyDeleted {
                recentlyDeletedList
            } else {
                mainRecordingList
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // System default animations for common state changes.
        .animation(.default, value: isSelecting)
        .animation(.default, value: showRecentlyDeleted)
        .animation(.default, value: expandedPlayerURL)
        // Use system/default animations.
        .sheet(isPresented: .init(
            get: { !shareURLs.isEmpty },
            set: { c in if !c { shareURLs = [] } }
        )) {
            ShareSheet(urls: shareURLs)
        }
        .alert("重命名录音", isPresented: $showRenamePrompt) {
            TextField("新名称", text: $renameText)
            Button("取消", role: .cancel) { }
            Button("好") {
                if let t = renameTarget {
                    try? self.audio.renameRecording(t, to: renameText)
                }
            }
        }
        .confirmationDialog("永久删除", isPresented: $showPermanentDeleteConfirm) {
            Button("永久删除", role: .destructive) {
                if let t = permanentDeleteTarget {
                    self.audio.permanentlyDeleteRecording(t)
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("此操作不可恢复")
        }
        .confirmationDialog("永久删除所选录音", isPresented: $showBulkPermanentDeleteConfirm) {
            Button("永久删除", role: .destructive) {
                let items = bulkPermanentDeleteItems
                bulkPermanentDeleteItems = []
                self.audio.permanentlyDeleteRecordings(items)
                isSelecting = false
            }
            Button("取消", role: .cancel) {
                bulkPermanentDeleteItems = []
            }
        } message: {
            Text("此操作不可恢复")
        }
        .onChange(of: isSelecting) { _, selecting in
            if !selecting { selectedIDs.removeAll() }
        }
        .onAppear {
            audio.reloadRecordingsFromDisk()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Button(isSelecting ? "完成" : "选择") {
                withAnimation(.default) {
                    isSelecting.toggle()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(showRecentlyDeleted ? audio.recentlyDeleted.isEmpty : audio.recordings.isEmpty)

            if !isSelecting {
                HStack(spacing: 6) {
                    Toggle("", isOn: $renamePrefixEnabled)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.mini)
                        .help("重命名新录音时自动添加车号/终点前缀")
                    
                    Text("启用前缀")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            if isSelecting {
                // Selection mode: show Select All / bulk actions
                // Compute total available items in the current view.
                let totalCount = showRecentlyDeleted ? audio.recentlyDeleted.count : audio.recordings.count

                HStack(spacing: 10) {
                    Button(selectedIDs.count == totalCount && totalCount > 0 ? "取消全选" : "全选") {
                        if totalCount == 0 { return }
                        if selectedIDs.count == totalCount {
                            selectedIDs.removeAll()
                        } else {
                            if showRecentlyDeleted {
                                selectedIDs = Set(audio.recentlyDeleted.map { $0.id })
                            } else {
                                selectedIDs = Set(audio.recordings.map { $0.id })
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(totalCount == 0)

                    // When something is selected, show bulk action buttons
                    if !selectedIDs.isEmpty {
                        HStack(spacing: 10) {
                            if showRecentlyDeleted {
                                Button {
                                    let toRestore = audio.recentlyDeleted.filter { selectedIDs.contains($0.id) }
                                    audio.restoreRecordings(toRestore)
                                    isSelecting = false
                                } label: {
                                    Image(systemName: "arrow.uturn.backward")
                                }

                                Button(role: .destructive) {
                                    let toDelete = audio.recentlyDeleted.filter { selectedIDs.contains($0.id) }
                                    bulkPermanentDeleteItems = toDelete
                                    showBulkPermanentDeleteConfirm = true
                                } label: {
                                    Image(systemName: "trash")
                                }
                            } else {
                                Button(role: .destructive) {
                                    // Move to Recently Deleted
                                    let toDel = audio.recordings.filter { selectedIDs.contains($0.id) }
                                    audio.deleteRecordings(toDel)
                                    isSelecting = false
                                } label: {
                                    Image(systemName: "trash")
                                }

                                Button {
                                    let toShare = audio.recordings.filter { selectedIDs.contains($0.id) }.map { item in
                                        playRawVersion ? (item.rawURL ?? item.url) : item.url
                                    }
                                    shareURLs = toShare
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                }
                            }
                        }
                    }
                }
            } else {
                // Normal mode: show navigation between all recordings and Recently Deleted.
                if !showRecentlyDeleted {
                    Button {
                        withAnimation(.default) {
                            showRecentlyDeleted = true
                            isSelecting = false
                            expandedPlayerURL = nil
                        }
                    } label: {
                        Text("最近删除")
                            .font(.callout)
                    }
                    .disabled(audio.recentlyDeleted.isEmpty)
                } else {
                    Button("返回所有录音") {
                        withAnimation(.default) {
                            showRecentlyDeleted = false
                            isSelecting = false
                        }
                    }
                }
            }
        }
        .padding(.bottom, 4)
    }

    // MARK: - Main List
    private var mainRecordingList: some View {
        ScrollView {
            if audio.recordings.isEmpty {
                Text("暂无录音")
                    .foregroundColor(.secondary)
                    .padding(.top, 20)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(audio.recordings) { item in
                        RecordingRow(
                            item: item,
                            isSelecting: isSelecting,
                            isSelected: selectedIDs.contains(item.id),
                            isExpanded: (expandedPlayerURL == item.url),
                            playRawVersion: $playRawVersion,
                            onSelectToggle: {
                                if selectedIDs.contains(item.id) { selectedIDs.remove(item.id) }
                                else { selectedIDs.insert(item.id) }
                            },
                            onTapBody: {
                                if isSelecting {
                                    if selectedIDs.contains(item.id) { selectedIDs.remove(item.id) }
                                    else { selectedIDs.insert(item.id) }
                                } else {
                                    // Short tap: rename
                                    renameTarget = item
                                    renameText = defaultRenameText(for: item)
                                    showRenamePrompt = true
                                }
                            },
                            onLongPress: {
                                // Long press: play (toggle inline player)
                                if !isSelecting {
                                    togglePlayer(for: item)
                                }
                            },
                            onShare: {
                                let url = playRawVersion ? (item.rawURL ?? item.url) : item.url
                                shareURLs = [url]
                            },
                            onDelete: { audio.deleteRecording(item) },
                            onRename: {
                                renameTarget = item
                                renameText = defaultRenameText(for: item)
                                showRenamePrompt = true
                            }
                        )
                        Divider()
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Recently Deleted List
    private var recentlyDeletedList: some View {
        ScrollView {
            if audio.recentlyDeleted.isEmpty {
                Text("无最近删除项目")
                    .foregroundColor(.secondary)
                    .padding(.top, 20)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(audio.recentlyDeleted) { item in
                        if isSelecting {
                            SelectableDeletedRow(
                                item: item,
                                isSelected: selectedIDs.contains(item.id),
                                onToggle: {
                                    if selectedIDs.contains(item.id) { selectedIDs.remove(item.id) }
                                    else { selectedIDs.insert(item.id) }
                                }
                            )
                        } else {
                            DeletedRow(
                                item: item,
                                onRecover: { audio.restoreRecording(item) },
                                onDeleteForever: {
                                    permanentDeleteTarget = item
                                    showPermanentDeleteConfirm = true
                                }
                            )
                        }
                        Divider()
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func togglePlayer(for item: AudioEngineManager.RecordingItem) {
        withAnimation(.default) {
            if expandedPlayerURL == item.url {
                expandedPlayerURL = nil
                expandedPlayerRawURL = nil
                playerExpanded = false
                playRawVersion = false
            } else {
                expandedPlayerURL = item.url
                expandedPlayerRawURL = item.rawURL
                playerExpanded = true
                playRawVersion = false
            }
        }
    }

    // MARK: - Prefix inference
    private func baseName(for item: AudioEngineManager.RecordingItem) -> String {
        item.url.deletingPathExtension().lastPathComponent
    }

    private func defaultRenameText(for item: AudioEngineManager.RecordingItem) -> String {
        let name = baseName(for: item)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)

        // Only apply this feature to new recordings such as “录音 81/录音 2026-...”
        guard renamePrefixEnabled, isNewRecordingName(trimmed) else {
            return trimmed
        }

        guard let prefix = inferRenamePrefixFromExistingRecordings(excluding: item) else {
            return trimmed
        }

        // New recordings: we want to start from the prefix itself (user will type the rest).
        return prefix
    }

    private func isNewRecordingName(_ name: String) -> Bool {
        // Treat names like “录音 2026-...” as new recordings.
        // (We keep this intentionally simple and locale-specific.)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("录音")
    }

    private func inferRenamePrefixFromExistingRecordings(excluding item: AudioEngineManager.RecordingItem?) -> String? {
        // Find the first name like “05063 大屯路东-惠北”, “113 大屯路东-惠北”, or “FS021 大屯路东-惠北”
        // and infer "{车号} {终点}-".
        let candidates = audio.recordings
            .filter { $0.id != item?.id }
            .map { baseName(for: $0) }

        for name in candidates {
            if let p = Self.makePrefix(fromExistingName: name) {
                return p
            }
        }
        return nil
    }

    static func makePrefix(fromExistingName name: String) -> String? {
        // Regex: ^(\S(?:.*?\S)?)\s+([^-\s]+?)[-－](.+)$
        // Matches strings like "xxxxx aaa-bbb", "05063 大屯路东-惠北", "FS021 朱辛庄-生命科学园", or even "Train 123 A-B"
        // But not "录音 81", "113朱辛庄-生命科学园", "05038 立水桥"
        // It requires:
        // 1. the identifier group (\S(?:.*?\S)?)
        // 2. at least one space \s+
        // 3. origin group ([^-\s]+?)
        // 4. dash [-－]
        // 5. destination group (.+)
        let pattern = "^(\\S(?:.*?\\S)?)\\s+([^-\\s]+?)[-－](.+)$"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = name as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let m = re.firstMatch(in: name, range: range) else { return nil }
        guard m.numberOfRanges == 4 else { return nil }
        let trainNo = ns.substring(with: m.range(at: 1))
        let destinationRaw = ns.substring(with: m.range(at: 3))
        let destination = destinationRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trainNo.isEmpty, !destination.isEmpty else { return nil }

        // Only keep prefixes that look like stable train identifiers:
        // - pure digits with at least three digits (e.g. 113, 05063)
        // - alpha-prefixed identifiers with at least three digits total (e.g. FS021)
        // This avoids overmatching short ad-hoc strings such as `FS21`.
        let digitCount = trainNo.unicodeScalars.reduce(into: 0) { partialResult, scalar in
            if CharacterSet.decimalDigits.contains(scalar) { partialResult += 1 }
        }
        guard digitCount >= 3 else { return nil }
        
        // Exclude system default generated names like "录音 x" from matching
        if trainNo == "录音" { return nil }
        
        return "\(trainNo) \(destination)-"
    }
}

// MARK: - Subviews

fileprivate struct RecordingRow: View {
    let item: AudioEngineManager.RecordingItem
    let isSelecting: Bool
    let isSelected: Bool
    let isExpanded: Bool

    @Binding var playRawVersion: Bool

    let onSelectToggle: () -> Void
    let onTapBody: () -> Void
    let onLongPress: () -> Void
    let onShare: () -> Void
    let onDelete: () -> Void
    let onRename: () -> Void

    /// The URL currently selected for playback / sharing.
    private var activeURL: URL {
        if playRawVersion, let raw = item.rawURL { return raw }
        return item.url
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundColor(isSelected ? .blue : .gray)
                        .onTapGesture {
                            onSelectToggle()
                        }
                }

                // Make the row gestures apply ONLY to this content area, not the trailing buttons.
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.url.lastPathComponent.replacingOccurrences(of: ".m4a", with: ""))
                            .font(.body)
                            .foregroundColor(.primary)

                        HStack {
                            Text(Self.fmtDate(item.createdAt))
                            Text(item.durationText)
                        }
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }

                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onTapBody)
                .onLongPressGesture(minimumDuration: 0.45, perform: onLongPress)

                if !isSelecting {
                    HStack(spacing: 10) {
                        Button(action: onShare) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 18, weight: .semibold))
                                .frame(width: 40, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)

                        Button(role: .destructive, action: onDelete) {
                            Image(systemName: "trash")
                                .font(.system(size: 18, weight: .semibold))
                                .frame(width: 40, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                    }
                    .foregroundColor(.secondary)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)

            if isExpanded {
                VStack(spacing: 6) {
                    // Toggle: 滤波前 / 滤波后
                    HStack(spacing: 8) {
                        Text("滤波后")
                            .font(.caption)
                            .foregroundColor(playRawVersion ? .secondary : .primary)
                        Toggle("", isOn: $playRawVersion)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .disabled(item.rawURL == nil)
                        Text("滤波前")
                            .font(.caption)
                            .foregroundColor(playRawVersion ? .primary : .secondary)
                        if item.rawURL == nil {
                            Text("（新录音可用）")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 8)

                    LocalPlayerView(url: activeURL, key: activeURL)
                        .id(activeURL)
                }
                .padding(.bottom, 8)
            }
        }
    }

    static func fmtDate(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy/M/d HH:mm"
        return df.string(from: date)
    }
}

fileprivate struct DeletedRow: View {
    let item: AudioEngineManager.RecordingItem
    let onRecover: () -> Void
    let onDeleteForever: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.url.lastPathComponent)
                    .font(.body)
                    .strikethrough()

                HStack {
                    Text(RecordingRow.fmtDate(item.createdAt))
                    Text(item.durationText)
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
            Spacer()
            // Button("Recover") { onRecover() }
            Button("恢复") { onRecover() }
                .font(.caption)
                .buttonStyle(.bordered)

            Button {
                onDeleteForever()
            } label: {
                Image(systemName: "trash")
                    .foregroundColor(.red)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
    }
}

fileprivate struct SelectableDeletedRow: View {
    let item: AudioEngineManager.RecordingItem
    let isSelected: Bool

    let onToggle: () -> Void

    var body: some View {
        HStack {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 20))
                .foregroundColor(isSelected ? .blue : .gray)
                .onTapGesture(perform: onToggle)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.url.lastPathComponent)
                    .font(.body)
                    .strikethrough()

                HStack {
                    Text(RecordingRow.fmtDate(item.createdAt))
                    Text(item.durationText)
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }

            Spacer()
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
    }
}

// MARK: - Mini Player

fileprivate struct LocalPlayerView: View {
    let url: URL
    let key: URL  // forces rebuild when switching pre/post
    @State private var player: AVAudioPlayer?
    @State private var isPlaying: Bool = false
    @State private var currentTime: TimeInterval = 0
    @State private var duration: TimeInterval = 0
    @State private var timer: Timer?
    @State private var isScrubbing: Bool = false

    var body: some View {
        VStack(spacing: 8) {
            // Slider line + Play button in one row
            HStack(spacing: 12) {
                Button {
                    togglePlay()
                } label: {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .resizable()
                        .frame(width: 32, height: 32)
                        .foregroundColor(.blue)
                }

                VStack(spacing: 2) {
                    Slider(value: Binding(get: { currentTime }, set: { val in
                        currentTime = val
                        isScrubbing = true
                        player?.currentTime = val
                    }), in: 0...max(duration, 0.1), onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing {
                            player?.currentTime = currentTime
                            if isPlaying { player?.play() }
                        } else {
                            player?.pause()
                        }
                    })

                    HStack {
                        Text(formatTime(currentTime))
                        Spacer()
                        Text(formatTime(duration))
                    }
                    .font(.caption2)
                    .foregroundColor(.secondary)
                }
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.1))
        .cornerRadius(8)
        .onAppear {
            setupPlayer()
        }
        .onDisappear {
            stopAndClose()
        }
    }

    private func setupPlayer() {
        do {
            // Keep the app's existing audio session settings (recording/monitoring uses .playAndRecord).
            // We only try to activate the session, without changing category/mode.
            try? AVAudioSession.sharedInstance().setActive(true)

            player = try AVAudioPlayer(contentsOf: url)
            player?.prepareToPlay()
            duration = player?.duration ?? 0
            startTimer()
        } catch {
            print("Layout player error: \(error)")
        }
    }

    private func togglePlay() {
        guard let p = player else { return }
        if p.isPlaying {
            p.pause()
            isPlaying = false
        } else {
            try? AVAudioSession.sharedInstance().setActive(true)
            p.play()
            isPlaying = true
        }
    }

    private func stopAndClose() {
        player?.stop()
        isPlaying = false
        stopTimer()
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            guard let p = player else { return }
            if !isScrubbing {
                currentTime = p.currentTime
                isPlaying = p.isPlaying
            }
            if !p.isPlaying && abs(p.currentTime - p.duration) < 0.1 && p.duration > 0 {
                isPlaying = false
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func formatTime(_ t: Double) -> String {
        let total = max(0, Int(t.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
