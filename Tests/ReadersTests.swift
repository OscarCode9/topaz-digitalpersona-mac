import CoreVideo
import Foundation

@main
struct ReaderTests {
  static func main() {
    func point(_ packet: [UInt8]) -> CGPoint? {
      packet.withUnsafeBufferPointer(Tablet.point)
    }
    precondition(point([5, 0xe4, 5, 6, 7, 8, 0, 0]) == nil)
    precondition(point([5, 0xe5, 1]) == nil)
    precondition(point([5, 1, 5, 6, 7, 8, 0, 0]) == nil)
    precondition(point([5, 0xe5, 128, 6, 7, 8, 0, 0]) == nil)
    precondition(point([5, 0xe5, 127, 1, 7, 2, 0, 0]) == CGPoint(x: 255, y: 263))
    precondition(point([5, 0xe5, 0, 2, 7, 2, 0, 0]) == CGPoint(x: 256, y: 263))

    // A busy or unreachable reader must never be overwritten.
    var controls: [Int32: Int32] = [0xf002: 1, 0x13: 129]
    var writes = 0
    var failOn: Int32?
    let lamp = ReaderLight(
      read: { controls[$0] ?? -1 },
      set: { reg, value in
        writes += 1
        controls[reg] = value
        // Simulate an accepted transfer whose acknowledgement was lost.
        if failOn == reg {
          failOn = nil
          return false
        }
        return true
      })
    precondition(!lamp.activate() && lamp.restore() && writes == 0)
    controls[0xf002] = 0
    for reg: Int32 in [0x13, 0xf002] {
      failOn = reg
      precondition(!lamp.activate())
      precondition(controls == [0xf002: 0, 0x13: 129])
    }
    for _ in 0..<2 {
      precondition(lamp.activate() && !lamp.activate())
      precondition(controls == [0xf002: 1, 0x13: 128])
      failOn = 0xf002
      precondition(lamp.restore() && lamp.restore())
      precondition(controls == [0xf002: 0, 0x13: 129])
    }
    controls.removeValue(forKey: 0x13)
    let countBefore = writes
    precondition(!lamp.activate() && writes == countBefore)

    var value: CVPixelBuffer?
    let format = kCVPixelFormatType_422YpCbCr8_yuvs
    let options = [kCVPixelBufferBytesPerRowAlignmentKey as String: 128] as CFDictionary
    precondition(CVPixelBufferCreate(nil, 1360, 540, format, options, &value) == kCVReturnSuccess)
    guard let buffer = value else { fatalError("Sin memoria para cuadro sintético") }
    for texture in [false, true] {
      CVPixelBufferLockBaseAddress(buffer, [])
      let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
      let stride = CVPixelBufferGetBytesPerRow(buffer)
      precondition(stride > 2720)
      for row in 0..<540 {
        for col in 0..<2720 {
          let x = (row * 2720 + col) % 1344
          bytes[row * stride + col] = texture && x % 20 < 10 ? 45 : 210
        }
      }
      CVPixelBufferUnlockBaseAddress(buffer, [])
      let frame = SensorFrame.decode(buffer)
      precondition(frame?.image.width == 672 && frame?.image.height == 500)
      precondition(frame?.usable == texture)
    }
    print("Topaz HID y DigitalPersona UVC: validaciones sintéticas correctas.")
  }
}
