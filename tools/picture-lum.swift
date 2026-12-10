import AppKit
// For each PNG given (2x screenshots of the two self-check windows, 300x380 pt): the brightness of
// a 4x4 grid over the top video and over the bottom one, 16 numbers each (see picture-gap.py).
func cells(_ p: UnsafeMutablePointer<UInt8>, _ w: Int, _ y0: Int, _ y1: Int) -> [Double] {
  var out = [Double]()
  let x0 = 60, x1 = 540
  for gy in 0..<4 {
    for gx in 0..<4 {
      let ya = y0 + (y1 - y0) * gy / 4, yb = y0 + (y1 - y0) * (gy + 1) / 4
      let xa = x0 + (x1 - x0) * gx / 4, xb = x0 + (x1 - x0) * (gx + 1) / 4
      var s = 0.0, n = 0.0
      for y in stride(from: ya, to: yb, by: 2) {
        for x in stride(from: xa, to: xb, by: 2) {
          let i = (y * w + x) * 4
          s += 0.3 * Double(p[i]) + 0.59 * Double(p[i + 1]) + 0.11 * Double(p[i + 2]); n += 1
        }
      }
      out.append(s / n)
    }
  }
  return out
}
for f in CommandLine.arguments.dropFirst() {
  guard let im = NSImage(contentsOfFile: f), let c = im.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
  let w = c.width, h = c.height
  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.draw(c, in: CGRect(x: 0, y: 0, width: w, height: h))
  let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
  let a = cells(p, w, 130, 330), b = cells(p, w, 490, 690)
  print(f, (a + b).map { String(format: "%.1f", $0) }.joined(separator: " "))
}
