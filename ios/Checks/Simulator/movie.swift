import AVFoundation

// Silent, solid-color media generated locally. A short preview exercises automatic handoff.
func movie(_ name: String, seconds: Int, color: UInt32) throws {
    let writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: name), fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: 320, AVVideoHeightKey: 180
    ])
    let source = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    precondition(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    var buffer: CVPixelBuffer?
    precondition(CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &buffer) == 0)
    let frame = buffer!
    CVPixelBufferLockBaseAddress(frame, [])
    CVPixelBufferGetBaseAddress(frame)!.initializeMemory(
        as: UInt32.self, repeating: color, count: CVPixelBufferGetDataSize(frame) / 4
    )
    CVPixelBufferUnlockBaseAddress(frame, [])
    for tick in 0..<(seconds * 4) {
        while !input.isReadyForMoreMediaData {
            precondition(writer.status == .writing)
            Thread.sleep(forTimeInterval: 0.01)
        }
        precondition(source.append(frame, withPresentationTime: CMTime(value: Int64(tick), timescale: 4)))
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    precondition(done.wait(timeout: .now() + 20) == .success && writer.status == .completed)
}

try movie("clip.mp4", seconds: 60, color: 0xff555555)
try movie("orange.mp4", seconds: 60, color: 0xffff6f20)
try movie("short.mp4", seconds: 6, color: 0xff1580dd)
