import Foundation
import CoreGraphics

/// A bounded, process-local visual summary. It is never a screenshot, action
/// handle, or exported image. A pixel change is evidence of appearance only.
struct DesktopVisualDelta {
    private static let side = 64
    private let pixels: [UInt8]

    init?(_ image: CGImage) {
        let n=Self.side
        var bytes=[UInt8](repeating:0,count:n*n*4)
        let drawn=bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context=CGContext(data:buffer.baseAddress,width:n,height:n,bitsPerComponent:8,bytesPerRow:n*4,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else{return false}
            context.interpolationQuality = .medium
            context.draw(image,in:CGRect(x:0,y:0,width:n,height:n))
            return true
        }
        guard drawn else{return nil}
        pixels=bytes
    }

    func compare(to old: Self) -> [String: Any] {
        var changed=0
        for i in stride(from:0,to:pixels.count,by:4) {
            if (0..<3).contains(where:{abs(Int(pixels[i+$0])-Int(old.pixels[i+$0]))>=12}){changed+=1}
        }
        let fraction=Double(changed)/Double(Self.side*Self.side)
        return ["status":changed==0 ? "no_sampled_pixel_change":"sampled_pixels_changed",
                "changedTileFraction":fraction,"gridSize":Self.side,
                "note":"Approximate appearance change only. Animations can change pixels; subtle controls may be missed. Not proof of hover, input, or task completion."]
    }
}
