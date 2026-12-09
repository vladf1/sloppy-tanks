// frames.swift <video> <outPrefix> <seconds...>: saves the video's frame at each time as
// PNG (<outPrefix>-<seconds>.png), to look at a composed clip frame by frame.
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: args[1])))
generator.requestedTimeToleranceBefore = .zero
generator.requestedTimeToleranceAfter = .zero
for value in args.dropFirst(3) {
  let time = CMTime(seconds: Double(value)!, preferredTimescale: 600)
  let image = try! generator.copyCGImage(at: time, actualTime: nil)
  let url = URL(fileURLWithPath: "\(args[2])-\(value).png")
  let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(destination, image, nil)
  CGImageDestinationFinalize(destination)
  print(url.path)
}
