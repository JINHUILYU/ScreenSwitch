import AppKit
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let n = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let t = AffineTransform(scale: CGFloat(n)/1024)
        (t as NSAffineTransform).concat()
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
            NSBezierPath(roundedRect: NSRect(x:x,y:y,width:w,height:h), xRadius:r,yRadius:r)
        }
        NSGradient(starting:.systemIndigo, ending:.systemBlue)!.draw(in:box(100,100,824,824,185),angle:65)
        NSColor.white.setFill()
        box(225,390,456,340,46).fill()
        NSColor.systemBlue.setFill()
        box(260,446,386,249,20).fill()
        NSColor.systemIndigo.setFill()
        box(338,262,486,370,61).fill()
        NSColor.white.setFill()
        box(353,277,456,340,46).fill()
        NSGradient(starting:.systemBlue,ending:.systemTeal)!.draw(in:box(388,333,386,249,20),angle:45)
        NSGraphicsContext.current = nil
        let suffix = scale == 2 ? "@2x" : ""
        try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/App.iconset/icon_\(size)x\(size)\(suffix).png"))
    }
}
