import AppKit

let path = CommandLine.arguments[1]
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let n = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let ctx = NSGraphicsContext(bitmapImageRep:bitmap)!
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x:CGFloat(n)/1024,y:CGFloat(n)/1024)
        let base = NSBezierPath(roundedRect:NSRect(x:78,y:78,width:868,height:868),xRadius:206,yRadius:206)
        NSGradient(starting:NSColor(srgbRed:0.23,green:0.60,blue:1,alpha:1),ending:NSColor(srgbRed:0.13,green:0.24,blue:0.86,alpha:1))!.draw(in:base,angle:-60)
        for (y,w,alpha) in [(242,320,0.55),(351,474,0.8)] {
            NSColor.white.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect:NSRect(x:512-w/2,y:y,width:w,height:65),xRadius:32,yRadius:32).fill()
        }
        NSColor.white.setFill()
        NSBezierPath(roundedRect:NSRect(x:211,y:468,width:602,height:307),xRadius:80,yRadius:80).fill()
        NSColor(srgbRed:0.18,green:0.38,blue:0.93,alpha:1).setStroke()
        let mark = NSBezierPath()
        mark.move(to:NSPoint(x:339,y:689)); mark.line(to:NSPoint(x:417,y:622)); mark.line(to:NSPoint(x:339,y:555))
        mark.move(to:NSPoint(x:511,y:555)); mark.line(to:NSPoint(x:678,y:555))
        mark.lineWidth = 48; mark.lineCapStyle = .round; mark.lineJoinStyle = .round; mark.stroke()
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:path + "/" + name))
    }
}
