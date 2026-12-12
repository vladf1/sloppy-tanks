// movframes.swift <movie> <startEpoch> <fps> <outDir> [x y w h]: writes the movie's frames
// at <fps> (0 for every decoded frame) as JPEGs (cropped to the pixel rectangle, top-left origin, if given) with a
// frames.txt of "<epoch> <file>" lines, epoch = startEpoch + the frame's time.
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let a = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: a[1]))
let start = Double(a[2])!
let fps = Double(a[3])!
let out = a[4]
let crop: CGRect? =
  a.count >= 9 ? CGRect(x: Int(a[5])!, y: Int(a[6])!, width: Int(a[7])!, height: Int(a[8])!) : nil
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
let reader = try! AVAssetReader(asset: asset)
let track = asset.tracks(withMediaType: .video)[0]
let output = AVAssetReaderTrackOutput(
  track: track,
  outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
reader.add(output)
reader.startReading()
var lines: [String] = []
var next = 0.0
var n = 0
let context = CIContextShim()
while let sample = output.copyNextSampleBuffer() {
  let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
  if fps > 0 {
    if t + 1e-6 < next { continue }
    next = t + 1 / fps
  }
  guard let buffer = CMSampleBufferGetImageBuffer(sample), var image = context.image(buffer) else {
    continue
  }
  if let crop, let part = image.cropping(to: crop) { image = part }
  let name = String(format: "f%05d.jpg", n)
  n += 1
  let url = URL(fileURLWithPath: "\(out)/\(name)")
  let destination = CGImageDestinationCreateWithURL(
    url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(
    destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
  CGImageDestinationFinalize(destination)
  lines.append(String(format: "%.4f %@", start + t, name))
}
try! (lines.joined(separator: "\n") + "\n").write(
  toFile: "\(out)/frames.txt", atomically: true, encoding: .utf8)
print("frames \(n) size \(track.naturalSize)")

// A CGImage from a BGRA pixel buffer, without Core Image.
struct CIContextShim {
  func image(_ buffer: CVPixelBuffer) -> CGImage? {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
    guard
      let context = CGContext(
        data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    return context.makeImage()
  }
}
