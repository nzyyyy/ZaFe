import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import Testing
@testable import ZaFeKit

@MainActor
enum CaptureTestSupport {
    static func image(width: Int, height: Int) throws -> CGImage {
        let graphics = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        graphics.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        graphics.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(graphics.makeImage())
    }

    static func averageRGB(_ image: CGImage) throws -> [UInt8] {
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let data = try #require(context.data)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 3))
    }

    static func makeVideo(at url: URL) async throws {
        let writer = try ScreenRecordingWriter(url: url, width: 64, height: 48, systemAudio: true, microphone: true) {
            Issue.record("Recording writer failed: \($0)")
        }
        for frame in 0..<30 {
            var buffer: CVPixelBuffer?
            try #require(CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
            let image = try #require(buffer)
            CVPixelBufferLockBaseAddress(image, [])
            let count = CVPixelBufferGetBytesPerRow(image) * CVPixelBufferGetHeight(image)
            if let base = CVPixelBufferGetBaseAddress(image) {
                memset(base, Int32(frame * 8), count)
            }
            CVPixelBufferUnlockBaseAddress(image, [])
            var format: CMVideoFormatDescription?
            try #require(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image,
                                                                       formatDescriptionOut: &format) == noErr)
            let description = try #require(format)
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                            presentationTimeStamp: CMTime(value: Int64(300 + frame), timescale: 30),
                                            decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            try #require(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image,
                         formatDescription: description, sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
            let frameSample = try #require(sample)
            let stereo = try Self.audioSample(channels: 2, time: timing.presentationTimeStamp)
            let mono = try Self.audioSample(channels: 1, time: timing.presentationTimeStamp)
            writer.queue.sync {
                writer.append(frameSample, of: .screen)
                writer.append(stereo, of: .audio)
                writer.append(mono, of: .microphone)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await writer.finish(minimumDuration: 1)
    }

    static func audioSample(channels: UInt32, time: CMTime) throws -> CMSampleBuffer {
        let bytesPerFrame = channels * 2
        let sampleCount = 1600
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame, mFramesPerPacket: 1, mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels, mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        try #require(CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
                    magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format) == noErr)
        let formatDescription = try #require(format)
        let length = Int(bytesPerFrame) * sampleCount
        var block: CMBlockBuffer?
        try #require(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length,
                    blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: length,
                    flags: 0, blockBufferOut: &block) == noErr)
        let bytes = try #require(block)
        try #require(CMBlockBufferFillDataBytes(with: 0, blockBuffer: bytes, offsetIntoDestination: 0, dataLength: length) == noErr)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                        presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var size = Int(bytesPerFrame)
        var sample: CMSampleBuffer?
        try #require(CMSampleBufferCreateReady(allocator: nil, dataBuffer: bytes, formatDescription: formatDescription,
                    sampleCount: sampleCount, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                    sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }
}
