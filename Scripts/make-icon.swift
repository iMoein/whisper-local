import AppKit
let out=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
let sizes=[16,32,128,256,512]
for size in sizes {
    for scale in [1,2] {
        let n=size*scale
        let image=NSImage(size:NSSize(width:n,height:n),flipped:false){ r in
            let k=r.width/1024
            func rect(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat)->NSRect{NSRect(x:x*k,y:y*k,width:w*k,height:h*k)}
            let shape=NSBezierPath(roundedRect:rect(70,70,884,884),xRadius:205*k,yRadius:205*k)
            NSGradient(starting:NSColor(srgbRed:0.11,green:0.20,blue:0.40,alpha:1),ending:NSColor(srgbRed:0.05,green:0.49,blue:0.52,alpha:1))!.draw(in:shape,angle: -55)
            NSColor.white.withAlphaComponent(0.13).setStroke();shape.lineWidth=8*k;shape.stroke()
            let heights:[CGFloat]=[125,250,460,310,560,360,190]
            for (i,h) in heights.enumerated(){
                let x=223+CGFloat(i)*82
                let color = i==4 ? NSColor(srgbRed:0.55,green:1,blue:0.85,alpha:1) : NSColor.white
                color.setFill()
                NSBezierPath(roundedRect:rect(x,512-h/2,52,h),xRadius:26*k,yRadius:26*k).fill()
            }
            return true
        }
        let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:bitmap)
        image.draw(in:NSRect(x:0,y:0,width:n,height:n))
        NSGraphicsContext.restoreGraphicsState()
        let suffix=scale==2 ? "@2x" : ""
        try bitmap.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
