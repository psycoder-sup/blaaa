import AppKit
import SwiftUI
import XCTest

@testable import OptionTalk

final class DeterministicPreviewTests: XCTestCase {
  @MainActor func testProductionGlyphFadeAndReducedMotionAtControlledTimes() throws {
    for mode in ["fixed", "reduced"] {
      for _ in 0..<3 {
        var preview = OverlayPreview()
        let receipt = Date()
        _ = preview.update("안녕하세요", maximumWidth: 300, now: receipt)
        var frames = [[Int]]()
        for i in 0..<32 {
          let elapsed = Double(i + 1) * 0.012
          let date: Date? = mode == "reduced" ? nil : receipt.addingTimeInterval(elapsed)
          let view = RollingPreviewInk(preview: preview, date: date).environment(
            \.colorScheme, .light
          ).background(Color.white)
          let renderer = ImageRenderer(content: view)
          renderer.scale = 2
          var counts = [Int](repeating: 0, count: 5)
          renderer.render { size, draw in
            let cg = CGContext(
              data: nil, width: Int(size.width * 2), height: Int(size.height * 2),
              bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            cg.scaleBy(x: 2, y: 2)
            draw(cg)
            let bitmap = NSBitmapImageRep(cgImage: cg.makeImage()!)
            let advance = ("안" as NSString).size(withAttributes: [.font: RollingPreview.font]).width
            for n in 0..<5 {
              for x in Int(CGFloat(n) * advance * 2)..<Int(CGFloat(n + 1) * advance * 2) {
                for y in 0..<36 {
                  guard x < bitmap.pixelsWide, y < bitmap.pixelsHigh,
                    let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                    c.alphaComponent > 0.7,
                    max(c.redComponent, c.greenComponent, c.blueComponent) < 0.63,
                    abs(c.redComponent - c.blueComponent) < 0.05
                  else { continue }
                  counts[n] += 1
                }
              }
            }
          }
          frames.append(counts)
        }
        let s = frames.last!
        let intermediate = Set(frames.map { $0[0] }.filter { $0 > s[0] / 8 && $0 < s[0] * 7 / 8 })
        let during = frames.firstIndex { $0[0] > s[0] * 2 / 3 && $0[4] < s[4] / 2 }
        if mode == "fixed" {
          XCTAssertTrue(zip(frames[0], s).allSatisfy { Double($0) < 0.55 * Double($1) })
          XCTAssertGreaterThanOrEqual(intermediate.count, 2)
          XCTAssertNotNil(during)
        } else {
          XCTAssertEqual(frames[0], s)
        }
        XCTAssertTrue(s.allSatisfy { $0 > 25 })
      }
    }
  }
  @MainActor func testControlledCorrectionUnchangedTextAndSessionReset() throws {
    func ink(_ preview: OverlayPreview, _ date: Date?) -> [Int] {
      let view = RollingPreviewInk(preview: preview, date: date).environment(
        \.colorScheme, .light
      ).background(Color.white)
      let renderer = ImageRenderer(content: view)
      renderer.scale = 2
      var counts = [Int](repeating: 0, count: 5)
      renderer.render { size, draw in
        let cg = CGContext(
          data: nil, width: Int(size.width * 2), height: Int(size.height * 2),
          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        cg.scaleBy(x: 2, y: 2)
        draw(cg)
        let bitmap = NSBitmapImageRep(cgImage: cg.makeImage()!)
        let advance = ("안" as NSString).size(withAttributes: [.font: RollingPreview.font]).width
        for n in 0..<5 {
          for x in Int(CGFloat(n) * advance * 2)..<Int(CGFloat(n + 1) * advance * 2) {
            for y in 0..<36 {
              guard x < bitmap.pixelsWide, y < bitmap.pixelsHigh,
                let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                c.alphaComponent > 0.7,
                max(c.redComponent, c.greenComponent, c.blueComponent) < 0.63,
                abs(c.redComponent - c.blueComponent) < 0.05
              else { continue }
              counts[n] += 1
            }
          }
        }
      }

      return counts
    }
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var preview = OverlayPreview()
    _ = preview.update("안녕하세요", maximumWidth: 300, now: start)
    let settled = ink(preview, start.addingTimeInterval(1))
    XCTAssertTrue(settled.allSatisfy { $0 > 25 })
    let correctionTime = start.addingTimeInterval(2)
    _ = preview.update("안녕하세유", maximumWidth: 300, now: correctionTime)
    let first = ink(preview, correctionTime)
    let corrected = ink(preview, correctionTime.addingTimeInterval(1))
    XCTAssertTrue(zip(first.prefix(4), corrected.prefix(4)).allSatisfy { abs($0 - $1) <= 3 })
    XCTAssertLessThan(Double(first[4]), 0.30 * Double(corrected[4]))
    XCTAssertGreaterThan(corrected[4], 25)
    _ = preview.update("안녕하세유", maximumWidth: 300, now: start.addingTimeInterval(4))
    for tick in 0..<32 {
      XCTAssertEqual(ink(preview, start.addingTimeInterval(4 + Double(tick) * 0.012)), corrected)
    }
    preview = OverlayPreview()
    _ = preview.update("안녕하세유", maximumWidth: 300, now: start.addingTimeInterval(6))
    let reset = ink(preview, start.addingTimeInterval(6))
    XCTAssertTrue(zip(reset, corrected).allSatisfy { Double($0) < 0.30 * Double($1) })
    XCTAssertEqual(ink(preview, start.addingTimeInterval(7)), corrected)
    print("OFFSCREEN_INK correction", first, corrected, "reset", reset)
  }

}
