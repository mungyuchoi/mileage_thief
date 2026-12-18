import Flutter
import UIKit
import AVFoundation
import Photos

final class TravelVideoChannel {
  private let channel: FlutterMethodChannel
  private let queue = DispatchQueue(label: "milecatch.travel.video")
  private var writer: AVAssetWriter?
  private var input: AVAssetWriterInput?
  private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
  private var output: URL?
  private var fps: Int32 = 30

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "milecatch/travel_video", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      let args = call.arguments as? [String: Any] ?? [:]
      if call.method == "save" {
        self.save(args["path"] as? String ?? "", result: result)
        return
      }
      self.queue.async {
        do {
          switch call.method {
          case "start":
            try self.start(args)
          case "frame":
            try self.frame(args)
          case "cancel":
            self.cancel()
          case "finish":
            self.input?.markAsFinished()
            guard let writer = self.writer else { throw VideoError.message("No active export") }
            writer.finishWriting {
              let error = writer.status == .completed ? nil : FlutterError(code: "video_failed", message: writer.error?.localizedDescription, details: nil)
              self.queue.async {
                if error != nil { self.cancel() } else { self.writer = nil; self.input = nil; self.adaptor = nil; self.output = nil }
                DispatchQueue.main.async { result(error) }
              }
            }
            return
          default:
            DispatchQueue.main.async { result(FlutterMethodNotImplemented) }; return
          }
          DispatchQueue.main.async { result(nil) }
        } catch {
          self.cancel()
          DispatchQueue.main.async { result(FlutterError(code: "video_failed", message: error.localizedDescription, details: nil)) }
        }
      }
    }
  }

  private func checkedURL(_ path: String) throws -> URL {
    let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
    let roots = [URL(fileURLWithPath: NSTemporaryDirectory()),
      FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]]
      .map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
    guard roots.contains(where: { url.path.hasPrefix($0 + "/") }), url.pathExtension == "mp4" else { throw VideoError.message("Invalid output path") }
    return url
  }

  private func start(_ args: [String: Any]) throws {
    cancel()
    guard let path = args["path"] as? String, let width = args["width"] as? Int,
      let height = args["height"] as? Int, let rate = args["fps"] as? Int,
      width == 1080, height == 1920, rate == 30 else { throw VideoError.message("Invalid video format") }
    let url = try checkedURL(path); output = url; fps = Int32(rate)
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
      AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 5_000_000, AVVideoExpectedSourceFrameRateKey: rate]
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
      sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true])
    guard writer.canAdd(input) else { throw VideoError.message("Video encoder unavailable") }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? VideoError.message("Cannot start video") }
    writer.startSession(atSourceTime: .zero)
    self.writer = writer; self.input = input; self.adaptor = adaptor
  }

  private func frame(_ args: [String: Any]) throws {
    guard let bytes = args["png"] as? FlutterStandardTypedData, let index = args["index"] as? Int,
      let writer = writer, let input = input, let adaptor = adaptor,
      let pool = adaptor.pixelBufferPool else { throw VideoError.message("Invalid video frame") }
    let deadline = Date().addingTimeInterval(15)
    while !input.isReadyForMoreMediaData {
      guard writer.status == .writing, Date() < deadline else { throw writer.error ?? VideoError.message("Encoder timed out") }
      Thread.sleep(forTimeInterval: 0.003)
    }
    try autoreleasepool {
      guard let image = UIImage(data: bytes.data)?.cgImage else { throw VideoError.message("Invalid frame image") }
      var optionalBuffer: CVPixelBuffer?
      guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &optionalBuffer) == kCVReturnSuccess,
        let buffer = optionalBuffer else { throw VideoError.message("Not enough memory") }
      CVPixelBufferLockBaseAddress(buffer, [])
      defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
      guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 1080, height: 1920,
        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { throw VideoError.message("Cannot create frame buffer") }
      context.draw(image, in: CGRect(x: 0, y: 0, width: 1080, height: 1920))
      guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: fps)) else {
        throw writer.error ?? VideoError.message("Cannot encode frame")
      }
    }
  }

  private func cancel() {
    writer?.cancelWriting(); writer = nil; input = nil; adaptor = nil
    if let output = output { try? FileManager.default.removeItem(at: output) }
    output = nil
  }

  private func save(_ path: String, result: @escaping FlutterResult) {
    do {
      let url = try checkedURL(path)
      guard FileManager.default.fileExists(atPath: url.path) else { throw VideoError.message("Video not found") }
      PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
        guard status == .authorized || status == .limited else {
          DispatchQueue.main.async { result(FlutterError(code: "permission", message: "Photo library permission denied", details: nil)) }; return
        }
        PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }) { success, error in
          DispatchQueue.main.async { result(success ? nil : FlutterError(code: "save_failed", message: error?.localizedDescription, details: nil)) }
        }
      }
    } catch { result(FlutterError(code: "save_failed", message: error.localizedDescription, details: nil)) }
  }

  private enum VideoError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(text) = self { return text }; return nil }
  }
}
