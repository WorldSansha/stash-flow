import AVFoundation

// Generate one silent, solid-color test file on the runner. No library files or network assets.
let writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: "clip.mp4"), fileType: .mp4)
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
memset(CVPixelBufferGetBaseAddress(frame)!, 85, CVPixelBufferGetDataSize(frame))
CVPixelBufferUnlockBaseAddress(frame, [])
for tick in 0..<240 {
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
