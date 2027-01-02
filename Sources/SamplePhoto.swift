import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Drawn for the tests: a person on a beach, sharp or not.
enum SamplePhoto {
    static func data(_ id: String) -> Data {
        #if canImport(UIKit)
        let size = id.hasPrefix("s1") ? CGSize(width: 900, height: 600) : CGSize(width: 600, height: 900)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let soft = id.hasSuffix("p2") || id.hasSuffix("p3")
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { c in
            let w = size.width, h = size.height
            UIColor(red: 0.55, green: 0.75, blue: 0.9, alpha: 1).setFill()
            c.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.2, green: 0.45, blue: 0.6, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: h * 0.5, width: w, height: h * 0.5))
            UIColor(red: 0.9, green: 0.8, blue: 0.6, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: h * 0.75, width: w, height: h * 0.25))
            // A few shifted copies look like a shaken camera.
            for i in 0..<(soft ? 6 : 1) {
                let d = CGFloat(i) * 5, a: CGFloat = soft ? 0.3 : 1
                UIColor(red: 0.75, green: 0.25, blue: 0.3, alpha: a).setFill()
                UIBezierPath(roundedRect: CGRect(x: w * 0.38 + d, y: h * 0.48, width: w * 0.24, height: h * 0.4), cornerRadius: 30).fill()
                UIColor(red: 0.85, green: 0.65, blue: 0.5, alpha: a).setFill()
                UIBezierPath(ovalIn: CGRect(x: w * 0.42 + d, y: h * 0.28, width: w * 0.16, height: h * 0.2)).fill()
                UIColor(white: 0.1, alpha: a).setFill()
                for x in [0.465, 0.52] { UIBezierPath(ovalIn: CGRect(x: w * x + d, y: h * 0.36, width: w * 0.018, height: w * 0.018)).fill() }
            }
        }
        #else
        return Data([0xFF, 0xD8, 0xFF, 0xD9])
        #endif
    }
}
