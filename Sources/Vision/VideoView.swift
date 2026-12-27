import AVFoundation
import SwiftUI

enum StreamStatus: Equatable {
    case connecting
    case playing
    case failed(StreamError)
}

/// Turns pictures into sample buffers and hands them to the hardware decoder.
/// Used from one stream task at a time.
final class SampleSink: @unchecked Sendable {
    private let renderer: AVSampleBufferVideoRenderer
    private var format: CMVideoFormatDescription?
    private var parameterSets: [[UInt8]] = []
    private var needsKeyframe = false

    init(renderer: AVSampleBufferVideoRenderer) {
        self.renderer = renderer
    }

    /// Returns the picture size when it was accepted.
    func show(_ codec: VideoCodec, _ unit: AccessUnit) -> CMVideoDimensions? {
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            needsKeyframe = true
        }
        if needsKeyframe, !unit.isKeyframe { return nil }
        if format == nil || unit.parameterSets != parameterSets {
            format = Self.makeFormat(codec, unit.parameterSets)
            parameterSets = unit.parameterSets
        }
        guard let format, let sample = Self.makeSample(unit.nals, format: format) else { return nil }
        needsKeyframe = false
        renderer.enqueue(sample)
        return CMVideoFormatDescriptionGetDimensions(format)
    }

    static func makeFormat(_ codec: VideoCodec, _ sets: [[UInt8]]) -> CMVideoFormatDescription? {
        let data = sets.map { NSData(bytes: $0, length: $0.count) }
        let pointers = data.map { $0.bytes.assumingMemoryBound(to: UInt8.self) }
        let sizes = sets.map(\.count)
        var format: CMVideoFormatDescription?
        withExtendedLifetime(data) {
            switch codec {
            case .h264:
                _ = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            case .h265:
                _ = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
            }
        }
        return format
    }

    static func makeSample(_ nals: [[UInt8]], format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(nals.reduce(0) { $0 + $1.count + 4 })
        for nal in nals {
            withUnsafeBytes(of: UInt32(nal.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: nal)
        }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: bytes.count, flags: 0,
            blockBufferOut: &block) == noErr, let block,
            CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: bytes.count) == noErr
        else { return nil }

        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var size = bytes.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return nil }

        // Live view: show each picture as soon as it is decoded instead of buffering.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}

/// Plays a stream while its window can be seen, and disconnects when it can't:
/// closed menu bar panel, minimized or covered window, display asleep.
final class StreamView: NSView {
    var onStatus: ((StreamStatus) -> Void)?
    /// Called when the picture appears on screen or leaves it.
    var onVisible: ((Bool) -> Void)?

    private let display = AVSampleBufferDisplayLayer()
    private var source: StreamSource?
    /// Nil while disconnected.
    private(set) var status: StreamStatus?
    private var task: Task<Void, Never>?
    private var pendingStop: Task<Void, Never>?
    private var run = 0
    private var isVisible = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        display.videoGravity = .resizeAspect
        layer = display
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func play(_ source: StreamSource) {
        guard source != self.source else { return }
        self.source = source
        stop()
        visibilityChanged()
    }

    func close() {
        source = nil
        onStatus = nil
        report(visible: false)
        stop()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window {
            center.addObserver(self, selector: #selector(visibilityChanged),
                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        visibilityChanged()
    }

    @objc private func visibilityChanged() {
        let isVisible = source != nil && window?.occlusionState.contains(.visible) == true
        report(visible: isVisible)
        if isVisible {
            pendingStop?.cancel()
            pendingStop = nil
            start()
        } else if task != nil, pendingStop == nil {
            // A short grace period: a window covered for a moment keeps its picture.
            pendingStop = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { self?.stop() }
            }
        }
    }

    private func report(visible: Bool) {
        guard visible != isVisible, let onVisible else { return }
        isVisible = visible
        // Next run loop turn: this can be reached while SwiftUI is updating views.
        DispatchQueue.main.async { onVisible(visible) }
    }

    private func stop() {
        run += 1
        task?.cancel()
        task = nil
        status = nil
        pendingStop?.cancel()
        pendingStop = nil
        display.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    private func start() {
        guard task == nil, let source else { return }
        let run = run
        let sink = SampleSink(renderer: display.sampleBufferRenderer)
        onStatusLater(.connecting, run)
        task = Task.detached { [weak self] in
            var delay = 1.0
            while !Task.isCancelled {
                var playing = false
                var check: LoginGate.Check?
                do {
                    check = try await LoginGate.pass(source)
                    try await RTSPClient(source).play { codec, unit in
                        guard !Task.isCancelled, let size = sink.show(codec, unit), !playing else { return }
                        playing = true
                        delay = 1
                        Task { @MainActor in self?.started(size, run) }
                    }
                } catch let error as StreamError {
                    if Task.isCancelled { return }
                    await self?.onStatusLater(.failed(error), run)
                    // Retrying a refused login could lock the account.
                    if error == .badLogin, check == nil { return }
                    if let check { await LoginGate.expire(check, for: source) }
                } catch {
                    return
                }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 15)
            }
        }
    }

    private func started(_ size: CMVideoDimensions, _ run: Int) {
        guard run == self.run else { return }
        // Recorders squeeze widescreen pictures into these low resolution sizes: stretch them back.
        let squeezed = [352, 704, 720].contains(size.width) && [240, 288, 480, 576].contains(size.height)
        display.videoGravity = squeezed ? .resize : .resizeAspect
        onStatusLater(.playing, run)
    }

    private func onStatusLater(_ status: StreamStatus, _ run: Int) {
        // Next run loop turn: this can be reached while SwiftUI is updating views.
        DispatchQueue.main.async { [weak self] in
            guard let self, run == self.run else { return }
            self.status = status
            onStatus?(status)
        }
    }
}

struct VideoView: NSViewRepresentable {
    let source: StreamSource
    @Binding var status: StreamStatus
    let onVisible: (Bool) -> Void

    func makeNSView(context: Context) -> StreamView { StreamView() }

    func updateNSView(_ view: StreamView, context: Context) {
        view.onStatus = { status = $0 }
        view.onVisible = onVisible
        view.play(source)
    }

    static func dismantleNSView(_ view: StreamView, coordinator: ()) { view.close() }
}
