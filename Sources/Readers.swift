import AVFoundation
import AppKit
import IOKit.hid

final class Tablet {
  let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
  var receive: ((CGPoint?) -> Void)?
  var removed: (() -> Void)?

  init() {
    let filter = ["VendorID": 0x06a8, "ProductID": 0x0043, "PrimaryUsagePage": 0xffa0]
    IOHIDManagerSetDeviceMatching(manager, filter as CFDictionary)
  }

  func open() -> Bool {
    guard IOHIDManagerOpen(manager, 0) == kIOReturnSuccess,
      let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>,
      devices.count == 1, let pad = devices.first,
      IOHIDDeviceGetProperty(pad, "MaxInputReportSize" as CFString) as? Int == 8
    else { return false }
    return true
  }

  // Packet layout documented at https://github.com/jmarino-it/topaz-sign-mac
  // Topaz HSB 06a8:0043. The sync bit starts a five-byte packet.
  // Each axis spans two 7-bit fields. Hover alone must never leave ink.
  static func point(_ packet: UnsafeBufferPointer<UInt8>) -> CGPoint? {
    guard packet.count == 8, packet[0] == 5, packet[1] & 0x81 == 0x81,
      packet[2...5].allSatisfy({ $0 < 128 })
    else { return nil }
    let x = Int(packet[2]) + (Int(packet[3]) << 7)
    let y = Int(packet[4]) + (Int(packet[5]) << 7)
    return CGPoint(x: x, y: y)
  }

  func listen() {
    let context = Unmanaged.passUnretained(self).toOpaque()
    IOHIDManagerRegisterInputReportCallback(
      manager,
      { context, result, _, _, _, bytes, size in
        guard let context, result == kIOReturnSuccess else { return }
        let tablet = Unmanaged<Tablet>.fromOpaque(context).takeUnretainedValue()
        tablet.receive?(Tablet.point(UnsafeBufferPointer(start: bytes, count: size)))
      }, context)
    IOHIDManagerRegisterDeviceRemovalCallback(
      manager,
      { context, _, _, _ in
        guard let context else { return }
        Unmanaged<Tablet>.fromOpaque(context).takeUnretainedValue().removed?()
      }, context)
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
  }

  func close() {
    IOHIDManagerUnscheduleFromRunLoop(
      manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    IOHIDManagerClose(manager, 0)
  }
}

struct SensorFrame {
  let image: CGImage
  let usable: Bool

  // The 05ba:000e transports a packed monochrome stream in a YUY2
  // container. AVFoundation pads each transport line to its own stride.
  static func decode(_ buffer: CVPixelBuffer) -> SensorFrame? {
    guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_422YpCbCr8_yuvs,
      CVPixelBufferGetWidth(buffer) == 1360, CVPixelBufferGetHeight(buffer) == 540,
      CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
    else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self)
    else { return nil }
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    guard stride >= 2720 else { return nil }

    // Combine adjacent samples from both rows, excluding the dark footer.
    let width = 672
    let height = 500
    var pixels = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height {
      for x in 0..<width {
        let first = y * 2688 + 2 * x
        let second = first + 1344
        let p = first / 2720 * stride + first % 2720
        let q = second / 2720 * stride + second % 2720
        let total = Int(bytes[p]) + Int(bytes[p + 1]) + Int(bytes[q]) + Int(bytes[q + 1])
        pixels[y * width + x] = UInt8(total / 4)
      }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
        bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: [], provider: provider, decode: nil,
        shouldInterpolate: true, intent: .defaultIntent)
    else { return nil }
    return SensorFrame(image: image, usable: hasTexture(pixels, width: width, height: height))
  }

  // Reject a blank, saturated or unfocused sensor. This is a capture
  // guard only; it never asserts identity or a biometric quality score.
  static func hasTexture(_ pixels: [UInt8], width: Int, height: Int) -> Bool {
    var detailed = 0
    for y in stride(from: 60, to: height - 48, by: 36) {
      for x in stride(from: 80, to: width - 80, by: 36) {
        var detail = 0
        var exposed = 0
        for row in stride(from: y, to: y + 30, by: 3) {
          for col in stride(from: x, to: x + 30, by: 3) {
            let i = row * width + col
            let p = Int(pixels[i])
            if p > 10 && p < 245 { exposed += 1 }
            detail += abs(p - Int(pixels[i + 5])) + abs(p - Int(pixels[i + 5 * width]))
          }
        }
        if exposed >= 45 && detail > 2400 { detailed += 1 }
      }
    }
    return detailed >= 12
  }
}

final class FingerprintReader: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
  let session = AVCaptureSession()
  private let queue = DispatchQueue(label: "com.github.OscarCode9.USBCapture.reader")
  private var lastFrame = 0.0
  var receive: ((SensorFrame) -> Void)?
  var failed: ((Int32) -> Void)?

  static func device() -> AVCaptureDevice? {
    let matches = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.external], mediaType: .video,
      position: .unspecified
    ).devices.filter {
      $0.modelID == "UVC Camera VendorID_1466 ProductID_14"
    }
    return matches.count == 1 ? matches.first : nil
  }

  func start() {
    guard let device = Self.device() else {
      failed?(3)
      return
    }
    AVCaptureDevice.requestAccess(for: .video) { granted in
      guard granted else {
        self.failed?(4)
        return
      }
      self.queue.async {
        guard let input = try? AVCaptureDeviceInput(device: device),
          self.session.canAddInput(input)
        else {
          self.failed?(5)
          return
        }
        self.session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: self.queue)
        guard self.session.canAddOutput(output) else {
          self.failed?(5)
          return
        }
        self.session.addOutput(output)
        guard output.availableVideoPixelFormatTypes.contains(kCVPixelFormatType_422YpCbCr8_yuvs)
        else {
          self.failed?(5)
          return
        }
        output.videoSettings = [
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_422YpCbCr8_yuvs
        ]
        self.session.startRunning()
      }
    }
  }

  func captureOutput(
    _ output: AVCaptureOutput, didOutput sample: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    let now = ProcessInfo.processInfo.systemUptime
    guard now - lastFrame >= 0.1 else { return }
    lastFrame = now
    guard let buffer = CMSampleBufferGetImageBuffer(sample),
      let frame = SensorFrame.decode(buffer)
    else {
      failed?(5)
      return
    }
    DispatchQueue.main.async { self.receive?(frame) }
  }
}
