import Foundation
import AVFoundation

final class AudioFileInputSource {
    enum SourceError: Error, LocalizedError {
        case noAudioTrack
        case trackDescriptionUnavailable
        case cannotCreateReader
        case cannotAddOutput
        case cannotStartReading
        case cannotOpenAudioFile
        case readerAndFallbackUnavailable

        var errorDescription: String? {
            switch self {
            case .noAudioTrack:
                return "文件里没有可读取的音轨"
            case .trackDescriptionUnavailable:
                return "无法读取音频轨道格式信息"
            case .cannotCreateReader:
                return "AVAssetReader 无法打开该音频文件"
            case .cannotAddOutput:
                return "AVAssetReader 无法添加 PCM 输出"
            case .cannotStartReading:
                return "AVAssetReader 无法开始读取"
            case .cannotOpenAudioFile:
                return "AVAudioFile 无法解码该音频文件"
            case .readerAndFallbackUnavailable:
                return "Reader 和 AVAudioFile 都无法读取该文件"
            }
        }
    }

    struct PlaybackState {
        var isPlaying: Bool = false
        var positionSeconds: Double = 0
        var durationSeconds: Double = 0
        var finished: Bool = false
    }

    enum InputMode: String {
        case assetReader = "Reader"
        case avAudioFile = "AVAudioFile"
    }

    let url: URL
    let asset: AVURLAsset
    let reader: AVAssetReader?
    let trackOutput: AVAssetReaderTrackOutput?
    let outputSampleRate: Double
    let totalDurationSeconds: Double
    let sourceSampleRate: Double
    let sourceChannelCount: Int
    let inputMode: InputMode

    private let usesAVAudioFileFallback: Bool
    private var audioFile: AVAudioFile?
    private var fallbackFramePosition: AVAudioFramePosition = 0

    private(set) var playbackState = PlaybackState()
    private(set) var startedReading = false
    private var pendingOutputSamples: [Float] = []
    private var resampleCursor: Double = 0

    init(url: URL, outputSampleRate: Double) throws {
        let asset = AVURLAsset(url: url)
        self.url = url
        self.asset = asset
        self.outputSampleRate = max(outputSampleRate, 8_000)

        let semaphore = DispatchSemaphore(value: 0)
        var loadedDurationSeconds: Double = 0
        var loadedTrack: AVAssetTrack?
        var loadedFormatDescriptions: [CMFormatDescription] = []

        Task {
            defer { semaphore.signal() }
            do {
                let duration = try await asset.load(.duration)
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                let seconds = CMTimeGetSeconds(duration)
                loadedDurationSeconds = seconds.isFinite ? seconds : 0
                loadedTrack = tracks.first
                if let track = loadedTrack {
                    loadedFormatDescriptions = try await track.load(.formatDescriptions)
                }
            } catch {
                loadedTrack = nil
                loadedFormatDescriptions = []
            }
        }
        semaphore.wait()

        var fallbackAudioFile: AVAudioFile?
        do {
            fallbackAudioFile = try AVAudioFile(forReading: url)
        } catch {
            fallbackAudioFile = nil
        }

        let readerTrack = loadedTrack
        let formatDesc = loadedFormatDescriptions.first
        let asbdPointer = formatDesc.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0) }
        let fallbackFormat = fallbackAudioFile?.processingFormat
        let detectedSampleRate = fallbackFormat?.sampleRate ?? asbdPointer?.pointee.mSampleRate ?? self.outputSampleRate
        let detectedChannels = Int(fallbackFormat?.channelCount ?? asbdPointer?.pointee.mChannelsPerFrame ?? 1)
        self.sourceSampleRate = max(detectedSampleRate, 8_000)
        self.sourceChannelCount = max(detectedChannels, 1)
        self.totalDurationSeconds = loadedDurationSeconds > 0 ? loadedDurationSeconds : {
            guard let fallbackAudioFile else { return 0 }
            let sr = max(fallbackAudioFile.processingFormat.sampleRate, 1)
            return Double(fallbackAudioFile.length) / sr
        }()

        if let fallbackAudioFile {
            self.reader = nil
            self.trackOutput = nil
            self.usesAVAudioFileFallback = true
            self.audioFile = fallbackAudioFile
            self.inputMode = .avAudioFile
            return
        }

        guard let track = readerTrack else {
            throw SourceError.noAudioTrack
        }
        guard formatDesc != nil else {
            throw SourceError.trackDescriptionUnavailable
        }

        do {
            let reader = try AVAssetReader(asset: asset)
            let outputSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: self.outputSampleRate,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false
            ]
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw SourceError.cannotAddOutput }
            reader.add(output)
            self.reader = reader
            self.trackOutput = output
            self.usesAVAudioFileFallback = false
            self.audioFile = nil
            self.inputMode = .assetReader
        } catch let error as SourceError {
            throw error
        } catch {
            throw SourceError.readerAndFallbackUnavailable
        }
    }

    func start() throws {
        if usesAVAudioFileFallback {
            fallbackFramePosition = 0
            audioFile?.framePosition = 0
            startedReading = true
            playbackState.isPlaying = true
            playbackState.finished = false
            playbackState.durationSeconds = totalDurationSeconds
            return
        }

        guard let reader else { throw SourceError.cannotCreateReader }
        guard reader.startReading() else { throw SourceError.cannotStartReading }
        startedReading = true
        playbackState.isPlaying = true
        playbackState.finished = false
        playbackState.durationSeconds = totalDurationSeconds
    }

    func stop() {
        reader?.cancelReading()
        playbackState.isPlaying = false
        playbackState.finished = true
    }

    func pullMonoSamples(maxFrames: Int) -> [Float]? {
        guard startedReading, playbackState.isPlaying else { return nil }
        guard maxFrames > 0 else { return [] }

        if usesAVAudioFileFallback {
            return pullMonoSamplesFromAudioFile(maxFrames: maxFrames)
        }

        if pendingOutputSamples.count >= maxFrames {
            let out = Array(pendingOutputSamples.prefix(maxFrames))
            pendingOutputSamples.removeFirst(maxFrames)
            return out
        }

        while pendingOutputSamples.count < maxFrames {
            guard let sampleBuffer = trackOutput?.copyNextSampleBuffer() else {
                playbackState.isPlaying = false
                playbackState.finished = true
                break
            }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if pts.isValid, pts.isNumeric {
                playbackState.positionSeconds = max(0, pts.seconds)
            }

            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }

            var lengthAtOffset = 0
            var totalLength = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: &lengthAtOffset,
                totalLengthOut: &totalLength,
                dataPointerOut: &dataPointer
            )
            guard status == kCMBlockBufferNoErr, let dataPointer else { continue }

            let totalFloatCount = totalLength / MemoryLayout<Float>.size
            guard totalFloatCount > 0 else { continue }

            let floatPointer = dataPointer.withMemoryRebound(to: Float.self, capacity: totalFloatCount) { $0 }
            let interleaved = Array(UnsafeBufferPointer(start: floatPointer, count: totalFloatCount))
            let mono = downmixToMono(interleavedSamples: interleaved, channels: sourceChannelCount)
            let resampled = resampleIfNeeded(mono)
            if !resampled.isEmpty {
                pendingOutputSamples.append(contentsOf: resampled)
            }
        }

        guard !pendingOutputSamples.isEmpty else { return nil }
        let count = min(maxFrames, pendingOutputSamples.count)
        let out = Array(pendingOutputSamples.prefix(count))
        pendingOutputSamples.removeFirst(count)
        return out
    }

    private func pullMonoSamplesFromAudioFile(maxFrames: Int) -> [Float]? {
        guard let audioFile else { return nil }
        let sourceFormat = audioFile.processingFormat
        let frameCapacity = AVAudioFrameCount(maxFrames)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCapacity) else {
            playbackState.isPlaying = false
            playbackState.finished = true
            return nil
        }

        do {
            try audioFile.read(into: buffer, frameCount: frameCapacity)
        } catch {
            playbackState.isPlaying = false
            playbackState.finished = true
            return nil
        }

        let framesRead = Int(buffer.frameLength)
        guard framesRead > 0 else {
            playbackState.isPlaying = false
            playbackState.finished = true
            return nil
        }

        let channels = Int(sourceFormat.channelCount)
        var mono = [Float](repeating: 0, count: framesRead)

        if let floatData = buffer.floatChannelData {
            if channels <= 1 {
                let channel = floatData[0]
                mono = Array(UnsafeBufferPointer(start: channel, count: framesRead))
            } else {
                for frame in 0..<framesRead {
                    var sum: Float = 0
                    for channel in 0..<channels {
                        sum += floatData[channel][frame]
                    }
                    mono[frame] = sum / Float(channels)
                }
            }
        } else {
            return []
        }

        fallbackFramePosition += AVAudioFramePosition(framesRead)
        let sr = max(sourceFormat.sampleRate, 1)
        playbackState.positionSeconds = Double(fallbackFramePosition) / sr

        let resampled = resampleIfNeeded(mono)
        return resampled.isEmpty ? [] : Array(resampled.prefix(maxFrames))
    }

    private func downmixToMono(interleavedSamples: [Float], channels: Int) -> [Float] {
        let ch = max(channels, 1)
        guard ch > 1 else { return interleavedSamples }
        let frameCount = interleavedSamples.count / ch
        guard frameCount > 0 else { return [] }
        var mono = [Float](repeating: 0, count: frameCount)
        for frame in 0..<frameCount {
            var sum: Float = 0
            let base = frame * ch
            for channel in 0..<ch {
                sum += interleavedSamples[base + channel]
            }
            mono[frame] = sum / Float(ch)
        }
        return mono
    }

    private func resampleIfNeeded(_ monoSamples: [Float]) -> [Float] {
        guard !monoSamples.isEmpty else { return [] }
        let inRate = max(sourceSampleRate, 8_000)
        let outRate = max(outputSampleRate, 8_000)
        if abs(inRate - outRate) < 1 {
            return monoSamples
        }

        let step = inRate / outRate
        var out: [Float] = []
        out.reserveCapacity(Int(Double(monoSamples.count) * outRate / inRate) + 2)

        var position = resampleCursor
        let lastIndex = monoSamples.count - 1
        while position < Double(lastIndex) {
            let i0 = Int(position)
            let i1 = min(i0 + 1, lastIndex)
            let frac = Float(position - Double(i0))
            let s0 = monoSamples[i0]
            let s1 = monoSamples[i1]
            out.append(s0 + (s1 - s0) * frac)
            position += step
        }

        resampleCursor = max(0, position - Double(monoSamples.count))
        return out
    }
}

typealias VideoAudioInputSource = AudioFileInputSource
