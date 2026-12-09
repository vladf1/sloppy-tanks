// compose.swift <out.mp4> <webDir> <webSync> <robloxDir> <robloxSync> <before> <after>
// Side by side at 30 fps: each panel shows its latest frame at or before sync + t, for t
// from -before to +after seconds. Frames come from <dir>/frames.txt ("<epoch> <file>",
// as web-record.mjs and studio-record.ts write them); a sync is the epoch of the first
// hit in that clip. Both panels are cropped to the web canvas's 1000:680 aspect about
// their centres. <out.mp4> must not exist (AVAssetWriter will not overwrite it).
// Compile it once, it is slow interpreted: swiftc -O compose.swift -o /tmp/compose
import AppKit
import AVFoundation
import CoreGraphics
import Foundation

let args = CommandLine.arguments
let outURL = URL(fileURLWithPath: args[1])
let webDir = args[2], webSync = Double(args[3])!
let robloxDir = args[4], robloxSync = Double(args[5])!
let before = Double(args[6])!, after = Double(args[7])!

struct Track {
  let dir: String
  let frames: [(Double, String)]
  var cache: [String: CGImage] = [:]
  init(_ dir: String) {
    self.dir = dir
    let text = try! String(contentsOfFile: dir + "/frames.txt", encoding: .utf8)
    frames = text.split(separator: "\n").compactMap { line in
      let parts = line.split(separator: " ")
      guard parts.count == 2, let t = Double(parts[0]) else { return nil }
      return (t, String(parts[1]))
    }.sorted { $0.0 < $1.0 }
  }
  mutating func image(at t: Double) -> CGImage? {
    var pick = frames.first?.1
    for (ft, name) in frames where ft <= t { pick = name }
    guard let name = pick else { return nil }
    if let hit = cache[name] { return hit }
    let url = URL(fileURLWithPath: dir + "/" + name)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    cache = [name: image]
    return image
  }
}

let panelW = 960, panelH = 652, label = 44
let width = panelW * 2 + 8, height = panelH + label
let fps = 30.0

let writer = try! AVAssetWriter(outputURL: outURL, fileType: .mp4)
let input = AVAssetWriterInput(
  mediaType: .video,
  outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000],
  ])
let adaptor = AVAssetWriterInputPixelBufferAdaptor(
  assetWriterInput: input,
  sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
  ])
writer.add(input)
writer.startWriting()
writer.startSession(atSourceTime: .zero)

func draw(_ image: CGImage, in context: CGContext, x: Int) {
  let aspect = 1000.0 / 680.0
  let iw = Double(image.width), ih = Double(image.height)
  var cw = iw, ch = ih
  if iw / ih > aspect { cw = ih * aspect } else { ch = iw / aspect }
  let crop = CGRect(x: (iw - cw) / 2, y: (ih - ch) / 2, width: cw, height: ch).integral
  if let part = image.cropping(to: crop) {
    context.interpolationQuality = .high
    context.draw(part, in: CGRect(x: x, y: 0, width: panelW, height: panelH))
  }
}

func caption(_ text: String, x: Int, in context: CGContext) {
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
  let attributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.boldSystemFont(ofSize: 24), .foregroundColor: NSColor.white,
  ]
  let string = NSAttributedString(string: text, attributes: attributes)
  let size = string.size()
  string.draw(at: NSPoint(x: Double(x) + (Double(panelW) - size.width) / 2, y: Double(panelH) + 9))
  NSGraphicsContext.restoreGraphicsState()
}

var web = Track(webDir)
var roblox = Track(robloxDir)
let count = Int((before + after) * fps)
for i in 0..<count {
  let t = -before + Double(i) / fps
  while !input.isReadyForMoreMediaData { usleep(2000) }
  var buffer: CVPixelBuffer?
  CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
  let pixels = buffer!
  CVPixelBufferLockBaseAddress(pixels, [])
  let context = CGContext(
    data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8,
    bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
  context.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  if let image = web.image(at: webSync + t) { draw(image, in: context, x: 0) }
  if let image = roblox.image(at: robloxSync + t) { draw(image, in: context, x: panelW + 8) }
  caption("Web", x: 0, in: context)
  caption("Roblox", x: panelW + 8, in: context)
  CVPixelBufferUnlockBaseAddress(pixels, [])
  adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
done.wait()
print("wrote \(outURL.path) \(count) frames, status \(writer.status.rawValue) \(writer.error?.localizedDescription ?? "")")
