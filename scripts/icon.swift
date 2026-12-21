import AppKit
for size in [16,32,128,256,512] {
    for scale in 1...2 {
        let n = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:rep)!
        let t = NSAffineTransform()
        t.scale(by:CGFloat(n)/1024); t.concat()
        let path = NSBezierPath(roundedRect:NSRect(x:60,y:60,width:904,height:904),xRadius:213,yRadius:213)
        NSGradient(starting:NSColor(srgbRed:0.08,green:0.16,blue:0.44,alpha:1),ending:NSColor(srgbRed:0.03,green:0.65,blue:0.98,alpha:1))!.draw(in:path,angle:65)
        for x in [239,526] { for y in [239,526] {
            NSColor.white.withAlphaComponent(y == 239 && x == 239 ? 0.68 : 0.96).setFill()
            NSBezierPath(roundedRect:NSRect(x:x,y:y,width:259,height:259),xRadius:16,yRadius:16).fill()
        }}
        NSGraphicsContext.restoreGraphicsState()
        try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/App.iconset/icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
    }
}
func sizeBytes(_ value:Int) -> Data {
    withUnsafeBytes(of:UInt32(value).bigEndian) { Data($0) }
}
var body = Data()
for (type,size) in [("icp4","16"),("ic11","16@2x"),("icp5","32"),("ic12","32@2x"),("ic07","128"),("ic13","128@2x"),("ic08","256"),("ic14","256@2x"),("ic09","512"),("ic10","512@2x")] {
    let n = size.split(separator:"@")[0]
    let data = try Data(contentsOf:URL(fileURLWithPath:".build/App.iconset/icon_\(n)x\(size).png"))
    body += Data(type.utf8) + sizeBytes(data.count+8) + data
}
try (Data("icns".utf8) + sizeBytes(body.count+8) + body).write(to:URL(fileURLWithPath:CommandLine.arguments[1]+"/Contents/Resources/App.icns"))
