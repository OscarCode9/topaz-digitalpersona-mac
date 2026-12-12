import AVFoundation
import AppKit

let arguments = Array(CommandLine.arguments.dropFirst())
let mode = arguments.first ?? "probe"
let testing = arguments.count <= 1
let captureMode = mode == "signature" || mode == "fingerprint"
let validOptions =
  arguments.count <= 1 || (captureMode && Array(arguments.dropFirst()) == ["--png"])
guard validOptions, captureMode || mode == "probe" || mode == "check" else {
  FileHandle.standardError.write(
    Data("Uso: USBCapture [probe | check | signature [--png] | fingerprint [--png]]\n".utf8))
  exit(1)
}
if !testing && isatty(STDOUT_FILENO) != 0 {
  FileHandle.standardError.write(
    Data("Con --png, dirige la salida a un archivo privado o a una tubería.\n".utf8))
  exit(1)
}
let tablet = Tablet()
let reader = FingerprintReader()

if mode == "probe" {
  let result = [
    "topaz": tablet.open(), "digitalPersona": FingerprintReader.device() != nil,
    "cameraDenied": [.denied, .restricted].contains(
      AVCaptureDevice.authorizationStatus(for: .video)),
  ]
  FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result))
  print()
  tablet.close()
  exit(0)
}

// Close the USB session on gateway abort, terminal interrupt or app quit.
var terminationSources = [DispatchSourceSignal]()
if mode == "check" || mode == "fingerprint" {
  for sig in [SIGTERM, SIGINT, SIGHUP, SIGPIPE] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler { exit(reader.stop() ? 2 : 7) }
    source.resume()
    terminationSources.append(source)
  }
  NotificationCenter.default.addObserver(
    forName: NSApplication.willTerminateNotification,
    object: nil, queue: .main
  ) { _ in _ = reader.stop() }
}

if mode == "check" {
  // Only report aggregate readiness. Never print a frame or a pen coordinate.
  guard tablet.open() else { exit(3) }
  var frames = 0
  var detailed = 0
  var pen = 0
  tablet.receive = { if $0 != nil { pen += 1 } }
  tablet.listen()
  reader.failed = { code in
    DispatchQueue.main.async {
      _ = reader.stop()
      exit(code)
    }
  }
  reader.receive = { frame in
    frames += 1
    if frame.usable { detailed += 1 }
  }
  reader.start()
  RunLoop.main.run(until: Date(timeIntervalSinceNow: 5))
  guard reader.stop() else { exit(7) }
  tablet.close()
  print(
    "Topaz: \(pen) puntos de contacto. DigitalPersona: \(frames) cuadros con luz verificada por USB, \(detailed) con detalle."
  )
  exit(frames == 0 ? 5 : 0)
}

final class Capture: NSObject, NSWindowDelegate {
  let signing = mode == "signature"
  let panel = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 740, height: 570),
    styleMask: [.titled, .closable], backing: .buffered, defer: false)
  let preview = NSImageView()
  let message = NSTextField(wrappingLabelWithString: "")
  let use = NSButton(title: "Exportar PNG", target: nil, action: #selector(confirm))
  let repeatButton = NSButton(title: "Repetir", target: nil, action: #selector(reset))
  var strokes = [[CGPoint]]()
  var lastContact: TimeInterval = 0
  var pointCount = 0
  var lastFrame = ProcessInfo.processInfo.systemUptime
  var frozen = false
  var goodFrames = 0
  var pendingRedraw = false

  func present() {
    let title = signing ? "Firma en la tableta Topaz" : "Huella DigitalPersona"
    panel.title = (testing ? "Prueba sin guardar · " : "USBCapture · ") + title
    if testing { use.title = "Validar prueba" }
    panel.delegate = self
    panel.sharingType = .none
    panel.isReleasedWhenClosed = false
    let cancel = NSButton(title: "Cancelar", target: self, action: #selector(cancelCapture))
    cancel.keyEquivalent = "\u{1b}"
    use.target = self
    repeatButton.target = self
    let buttons = NSStackView(views: [cancel, repeatButton, use])
    buttons.spacing = 12
    buttons.frame = NSRect(x: 320, y: 18, width: 400, height: 36)
    preview.frame = NSRect(x: 20, y: 70, width: 700, height: 430)
    preview.imageScaling = .scaleProportionallyUpOrDown
    preview.wantsLayer = true
    preview.layer?.backgroundColor = NSColor.white.cgColor
    message.frame = NSRect(x: 22, y: 505, width: 696, height: 48)
    message.font = .systemFont(ofSize: 15, weight: .medium)
    for view in [message, preview, buttons] { panel.contentView?.addSubview(view) }
    reset()
    panel.center()
    panel.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    _ = Timer.scheduledTimer(withTimeInterval: 90, repeats: false) { _ in self.finish(6) }
    if signing {
      guard tablet.open() else { finish(3) }
      tablet.removed = { self.finish(3) }
      tablet.receive = { self.contact($0) }
      tablet.listen()
    } else {
      reader.receive = { self.display($0) }
      reader.failed = { code in DispatchQueue.main.async { self.finish(code) } }
      reader.start()
      _ = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
        if self.frozen || AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
          self.lastFrame = ProcessInfo.processInfo.systemUptime
        } else if ProcessInfo.processInfo.systemUptime - self.lastFrame > 6 {
          self.finish(5)
        }
      }
    }
  }

  @objc func reset() {
    if frozen && !signing {
      lastFrame = ProcessInfo.processInfo.systemUptime
      reader.resume()
    }
    strokes.removeAll()
    lastContact = 0
    pointCount = 0
    frozen = false
    goodFrames = 0
    preview.image = nil
    use.isEnabled = false
    repeatButton.isEnabled = false
    message.stringValue =
      signing
      ? "Firma con el lápiz sobre la Topaz. Revisa el trazo antes de usarlo."
      : "Cuando se encienda la luz azul, coloca el dedo en el centro y mantenlo quieto."
  }

  func contact(_ point: CGPoint?) {
    guard let point else {
      lastContact = 0
      return
    }
    if pointCount >= 20000 { finish(6) }
    let now = ProcessInfo.processInfo.systemUptime
    if strokes.isEmpty || now - lastContact > 0.12 { strokes.append([]) }
    strokes[strokes.count - 1].append(point)
    lastContact = now
    pointCount += 1
    repeatButton.isEnabled = true
    guard !pendingRedraw else { return }
    pendingRedraw = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.033) {
      self.pendingRedraw = false
      self.redraw()
    }
  }

  func redraw() {
    guard let first = strokes.first?.first else { return }
    var box = CGRect(origin: first, size: .zero)
    for stroke in strokes {
      for point in stroke { box = box.union(CGRect(origin: point, size: .zero)) }
    }
    let scale = min(1140 / max(1, box.width), 340 / max(1, box.height))
    let canvas = NSSize(width: 1200, height: 400)
    let paths = strokes
    preview.image = NSImage(size: canvas, flipped: false) { rect in
      NSColor.white.setFill()
      rect.fill()
      NSColor.black.setStroke()
      let path = NSBezierPath()
      path.lineWidth = 3
      path.lineCapStyle = .round
      path.lineJoinStyle = .round
      for stroke in paths {
        for (i, p) in stroke.enumerated() {
          let ink = CGPoint(
            x: rect.midX + (p.x - box.midX) * scale,
            y: rect.midY - (p.y - box.midY) * scale)
          if i == 0 { path.move(to: ink) } else { path.line(to: ink) }
        }
      }
      path.stroke()
      return true
    }
    use.isEnabled = pointCount >= 25 && box.width > 10 && box.height > 4
  }

  func display(_ frame: SensorFrame) {
    lastFrame = ProcessInfo.processInfo.systemUptime
    guard !frozen else { return }
    preview.image = NSImage(cgImage: frame.image, size: .zero)
    goodFrames = frame.usable ? goodFrames + 1 : 0
    if goodFrames >= 4 {
      frozen = true
      reader.pause()
      use.isEnabled = true
      repeatButton.isEnabled = true
      message.stringValue =
        "Retira el dedo. Comprueba que se vean las crestas de la huella antes de confirmar."
    }
  }

  @objc func confirm() {
    if signing { redraw() }
    guard use.isEnabled, let image = preview.image,
      let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]),
      png.count <= 2_000_000
    else { finish(5) }
    if testing {
      print(signing ? "Trazo validado y descartado." : "Imagen de prueba confirmada y descartada.")
      finish(0)
    }
    FileHandle.standardOutput.write(png)
    finish(0)
  }

  @objc func cancelCapture() { finish(2) }
  func windowWillClose(_ notification: Notification) { finish(2) }
  func finish(_ code: Int32) -> Never {
    if signing { tablet.close() } else if !reader.stop() { exit(7) }
    exit(code)
  }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let capture = Capture()
capture.present()
app.run()
