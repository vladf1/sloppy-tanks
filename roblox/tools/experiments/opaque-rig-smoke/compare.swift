// swift artifacts/performance/opaque84-proof/compare.swift artifacts/performance/opaque84-proof/run-...
import Foundation
import CoreGraphics
import ImageIO

func read(_ url: URL) -> (Int, Int, [UInt8]) {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        fatalError("Cannot read \(url.path)")
    }
    let (w,h) = (image.width, image.height)
    var pixels = [UInt8](repeating: 0, count: w*h*4)
    pixels.withUnsafeMutableBytes { p in
        let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return (w, h, pixels)
}

func difference(_ label:String, _ a:[UInt8], _ b:[UInt8], _ w:Int, _ h:Int) -> Int {
    // Ignore borders and Studio's top bar. Max-channel count thresholds are descriptive only.
    var sum = 0, large = 0, changed = 0, n = 0, peak = 0
    for y in (h/12)..<(h-h/12) {
        for x in (w/20)..<(w-w/20) {
            let i = (y*w+x)*4
            let r = abs(Int(a[i])-Int(b[i]))
            let g = abs(Int(a[i+1])-Int(b[i+1]))
            let b = abs(Int(a[i+2])-Int(b[i+2]))
            let d = max(r,g,b)
            sum += r+g+b
            n += 1
            if d > 0 { changed += 1 }
            if d > 12 { large += 1 }
            peak = max(peak,d)
        }
    }
    print(label,String(format:"RGB MAE %.5f, peak %d, nonzero %d, above 12/255 %d of %d (%.4f%%)",
                       Double(sum)/Double(n*3),peak,changed,large,n,Double(large)*100/Double(n)))
    return large
}

let args = CommandLine.arguments
guard args.count == 2 else { fatalError("Expected a capture directory") }
let dir = URL(fileURLWithPath: args[1], isDirectory: true)
let frames = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    .filter { ["png", "jpg"].contains($0.pathExtension) }
let lookup = Dictionary(uniqueKeysWithValues: frames.map { ($0.deletingPathExtension().lastPathComponent, $0) })
let levels = ["Village", "StressTest", "Superstress"]
for level in levels {
    print(level)
    let views = ["original-rest", "cooked-rest", "original-pose", "cooked-pose"].map {
        read(lookup[level + "-" + $0]!)
    }
    let (width, height, _) = views[0]
    precondition(width >= 300 && height >= 240 && views.allSatisfy { $0.0 == width && $0.1 == height })
    func pair(_ label: String, _ first: Int, _ second: Int) -> Int {
        return difference(label, views[first].2, views[second].2, width, height)
    }
    let rest = pair("Rest URI and opaque", 0, 1)
    let pose = pair("Posed URI and opaque", 2, 3)
    let originalMotion = pair("Original articulation", 0, 2)
    let cookedMotion = pair("Cooked articulation", 1, 3)
    precondition(min(originalMotion, cookedMotion) > 0, "No visible movement")
    if max(rest, pose) > 0 {
        print("Review visible differences independently of the image comparison.")
    }
}
