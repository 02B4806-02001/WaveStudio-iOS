import SwiftUI
import AVFoundation

struct RecordingListView: View {
    @ObservedObject var audio: AudioEngineManager

    // Local model (AudioEngineManager.swift currently doesn't have RecordingItem/recording APIs)
    struct RecordingItem: Identifiable, Equatable {
        let id: UUID
        let url: URL
        let createdAt: Date
        let durationSeconds: Double

        var durationText: String {
            let total = max(0, Int(durationSeconds.rounded()))
            return String(format: "%d:%02d", total / 60, total % 60)
        }
    }

    @State private var recordings: [RecordingItem] = []
    @State private var recentlyDeleted: [RecordingItem] = []

    @State private var shareURLs: [URL] = []

    @State private var renameTarget: RecordingItem?
    @State private var renameText: String = ""
    @State private var showRenamePrompt: Bool = false

    @State private var permanentDeleteTarget: RecordingItem?
    @State private var showPermanentDeleteConfirm: Bool = false

    @State private var showRecentlyDeleted: Bool = false

    // Selection
    @State private var isSelecting: Bool = false
    @State private var selectedIDs: Set<UUID> = []

    // Playback state (Voice Memos-style: the tapped row expands into a player row)
    @State private var expandedPlayerURL: URL?
    @State private var playerExpanded: Bool = false

    private static let createdFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy/M/d HH:mm"
        return df
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox("录音") {
                VStack(alignment: .leading, spacing: 10) {
                    headerBar

                    if recordings.isEmpty {
                        Text("暂无录音")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        recordingSection(items: recordings)
                    }
                }
            }

            GroupBox {
                DisclosureGroup(isExpanded: $showRecentlyDeleted) {
                    if recentlyDeleted.isEmpty {
                        Text("暂无")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                    } else {
                        recentlyDeletedSection(items: recentlyDeleted)
                            .padding(.top, 6)
                    }
                } label: {
                    HStack {
                        Text("最近删除")
                        Spacer()
                        Text("\(recentlyDeleted.count) 条")
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { !shareURLs.isEmpty }, set: { if !$0 { shareURLs = [] } })) {
            ShareSheet(urls: shareURLs)
        }
        .alert("重命名", isPresented: $showRenamePrompt) {
            TextField("新名称（不含扩展名）", text: $renameText)
            Button("取消", role: .cancel) {
                renameTarget = nil
                renameText = ""
            }
            Button("确定") {
                guard let item = renameTarget else { return }
                do {
                    try renameRecording(item, to: renameText)
                } catch {
                    // ignore
                }
                renameTarget = nil
                renameText = ""
                reloadRecordingsFromDisk()
            }
        } message: {
            Text("输入新的文件名")
        }
        .confirmationDialog("彻底删除录音？", isPresented: $showPermanentDeleteConfirm, titleVisibility: .visible) {
            Button("彻底删除", role: .destructive) {
                if let item = permanentDeleteTarget {
                    permanentlyDeleteRecording(item)
                }
                permanentDeleteTarget = nil
                reloadRecordingsFromDisk()
            }
            Button("取消", role: .cancel) {
                permanentDeleteTarget = nil
            }
        } message: {
            Text("此操作不可恢复")
        }
        .onChange(of: isSelecting) { _, selecting in
            if !selecting { selectedIDs.removeAll() }
        }
        .onAppear {
            reloadRecordingsFromDisk()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Button(isSelecting ? "完成" : "选择") {
                isSelecting.toggle()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(recordings.isEmpty)

            if isSelecting {
                Button(allSelected ? "取消" : "全选") {
                    if allSelected {
                        selectedIDs.removeAll()
                    } else {
                        selectedIDs = Set(recordings.map { $0.id })
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Text("已选 \(selectedIDs.count)")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)

                Button("分享") {
                    shareURLs = selectedItems.map { $0.url }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(selectedIDs.isEmpty)

                Button("删除") {
                    deleteRecordings(selectedItems)
                    selectedIDs.removeAll()
                    isSelecting = false
                    reloadRecordingsFromDisk()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(selectedIDs.isEmpty)
            } else {
                Spacer()

                Button("刷新") {
                    reloadRecordingsFromDisk()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var allSelected: Bool {
        !recordings.isEmpty && selectedIDs.count == recordings.count
    }

    private var selectedItems: [RecordingItem] {
        recordings.filter { selectedIDs.contains($0.id) }
    }

    private func subtitle(for item: RecordingItem) -> String {
        "\(Self.createdFormatter.string(from: item.createdAt))  \(item.durationText)"
    }

    @ViewBuilder
    private func recordingSection(items: [RecordingItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                VStack(spacing: 0) {
                    if expandedPlayerURL == item.url, playerExpanded {
                        RecordingRowPlayer(
                            url: item.url,
                            onClose: {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    playerExpanded = false
                                    expandedPlayerURL = nil
                                }
                            }
                        )
                        .padding(.vertical, 6)
                    } else {
                        HStack(spacing: 10) {
                            if isSelecting {
                                Button {
                                    toggleSelection(for: item)
                                } label: {
                                    Image(systemName: selectedIDs.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 20))
                                }
                                .buttonStyle(.plain)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.url.deletingPathExtension().lastPathComponent)
                                    .font(.system(.body, design: .monospaced))
                                    .lineLimit(1)
                                Text(subtitle(for: item))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            // share + delete icons
                            HStack(spacing: 6) {
                                Button {
                                    shareURLs = [item.url]
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                        .font(.system(size: 16, weight: .semibold))
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                                .disabled(isSelecting)

                                Button(role: .destructive) {
                                    deleteRecording(item)
                                    reloadRecordingsFromDisk()
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 16, weight: .semibold))
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                                .disabled(isSelecting)
                            }
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onLongPressGesture(minimumDuration: 1.0) {
                            guard !isSelecting else { return }
                            renameTarget = item
                            renameText = item.url.deletingPathExtension().lastPathComponent
                            showRenamePrompt = true
                        }
                        .onTapGesture {
                            if isSelecting {
                                toggleSelection(for: item)
                            } else {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    expandedPlayerURL = item.url
                                    playerExpanded = true
                                }
                            }
                        }
                    }

                    if item.id != items.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private func toggleSelection(for item: RecordingItem) {
        if selectedIDs.contains(item.id) {
            selectedIDs.remove(item.id)
        } else {
            selectedIDs.insert(item.id)
        }
    }

    @ViewBuilder
    private func recentlyDeletedSection(items: [RecordingItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.url.deletingPathExtension().lastPathComponent)
                            .font(.system(.body, design: .monospaced))
                            .lineLimit(1)
                        Text(subtitle(for: item))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    // Replace ellipsis menu with restore + permanent delete icon buttons
                    HStack(spacing: 6) {
                        Button {
                            restoreRecording(item)
                            reloadRecordingsFromDisk()
                        } label: {
                            Image(systemName: "arrow.uturn.left")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)

                        Button(role: .destructive) {
                            permanentDeleteTarget = item
                            showPermanentDeleteConfirm = true
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 6)

                if item.id != items.last?.id {
                    Divider()
                }
            }
        }
    }

    // MARK: - Disk IO

    private func recordingsDirectory() -> URL {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("Recordings", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func recentlyDeletedDirectory() -> URL {
        let fm = FileManager.default
        let dir = recordingsDirectory().appendingPathComponent("RecentlyDeleted", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func reloadRecordingsFromDisk() {
        let fm = FileManager.default
        let recDir = recordingsDirectory()
        let delDir = recentlyDeletedDirectory()

        let recURLs = (try? fm.contentsOfDirectory(at: recDir, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []
        let delURLs = (try? fm.contentsOfDirectory(at: delDir, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []

        func makeItem(url: URL) -> RecordingItem? {
            guard url.pathExtension.lowercased() == "m4a" else { return nil }
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            let asset = AVURLAsset(url: url)
            let seconds = CMTimeGetSeconds(asset.duration)
            let dur = seconds.isFinite ? seconds : 0
            return RecordingItem(id: UUID(), url: url, createdAt: created, durationSeconds: dur)
        }

        recordings = recURLs.compactMap(makeItem).sorted { $0.createdAt > $1.createdAt }
        recentlyDeleted = delURLs.compactMap(makeItem).sorted { $0.createdAt > $1.createdAt }

        // Keep selection valid
        if !selectedIDs.isEmpty {
            let valid = Set(recordings.map { $0.id })
            selectedIDs = selectedIDs.intersection(valid)
        }
    }

    private func deleteRecording(_ item: RecordingItem) {
        try? move(item, to: recentlyDeletedDirectory())
    }

    private func deleteRecordings(_ items: [RecordingItem]) {
        guard !items.isEmpty else { return }
        for item in items { try? move(item, to: recentlyDeletedDirectory()) }
    }

    private func restoreRecording(_ item: RecordingItem) {
        try? move(item, to: recordingsDirectory())
    }

    private func permanentlyDeleteRecording(_ item: RecordingItem) {
        try? FileManager.default.removeItem(at: item.url)
    }

    private func renameRecording(_ item: RecordingItem, to newName: String) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let dst = item.url.deletingLastPathComponent().appendingPathComponent(trimmed).appendingPathExtension("m4a")
        try FileManager.default.moveItem(at: item.url, to: dst)
    }

    private func move(_ item: RecordingItem, to dir: URL) throws {
        let fm = FileManager.default
        let dst = dir.appendingPathComponent(item.url.lastPathComponent)
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
        try fm.moveItem(at: item.url, to: dst)
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct RecordingRowPlayer: View {
    let url: URL
    let onClose: () -> Void

    @State private var player: AVAudioPlayer?
    @State private var isPlaying: Bool = false
    @State private var duration: Double = 0
    @State private var currentTime: Double = 0
    @State private var timer: Timer?
    @State private var isScrubbing: Bool = false

    var body: some View {
        let title = url.deletingPathExtension().lastPathComponent

        VStack(alignment: .leading, spacing: 8) {
            // Title + close
            HStack(spacing: 10) {
                Text(title)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)

                Spacer()

                Button {
                    stopAndClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }

            // Play + scrubber in one row
            HStack(spacing: 10) {
                Button {
                    togglePlay()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background {
                            Circle()
                                .fill(Color(uiColor: .tertiarySystemFill))
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? "暂停" : "播放")

                Slider(
                    value: Binding(
                        get: { currentTime },
                        set: { newValue in
                            currentTime = newValue
                            player?.currentTime = newValue
                        }
                    ),
                    in: 0...max(duration, 0.01),
                    onEditingChanged: { editing in
                        isScrubbing = editing
                    }
                )
            }

            // Time row
            HStack {
                Text(formatTime(currentTime))
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(formatTime(duration))
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        }
        .onAppear {
            preparePlayer()
            startTimer()
        }
        .onDisappear {
            stopTimer()
            player?.stop()
            player = nil
        }
    }

    private func preparePlayer() {
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.prepareToPlay()
            player = p
            duration = p.duration
            currentTime = p.currentTime
            isPlaying = p.isPlaying
        } catch {
            player = nil
            duration = 0
            currentTime = 0
            isPlaying = false
        }
    }

    private func togglePlay() {
        guard let p = player else { return }
        if p.isPlaying {
            p.pause()
            isPlaying = false
        } else {
            p.play()
            isPlaying = true
        }
    }

    private func stopAndClose() {
        player?.stop()
        isPlaying = false
        onClose()
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            guard let p = player else { return }
            if !isScrubbing {
                currentTime = p.currentTime
            }
            isPlaying = p.isPlaying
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