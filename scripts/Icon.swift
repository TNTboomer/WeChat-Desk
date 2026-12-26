import AppKit
import ImageIO

let root = URL(fileURLWithPath:CommandLine.arguments[1])
for n in [16,32,128,256,512] {
    for scale in [1,2] {
        let side = n*scale
        let c=CGContext(data:nil,width:side,height:side,bitsPerComponent:8,bytesPerRow:side*4,
                        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        let s=CGFloat(side)/1024
        c.scaleBy(x:s,y:s)
        func tile(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ r:CGFloat) {
            c.addPath(CGPath(roundedRect:CGRect(x:x,y:y,width:w,height:h),cornerWidth:r,cornerHeight:r,transform:nil))
        }
        func fill(_ red:CGFloat,_ green:CGFloat,_ blue:CGFloat,_ alpha:CGFloat=1) {
            c.setFillColor(red:red,green:green,blue:blue,alpha:alpha)
            c.fillPath()
        }
        c.saveGState()
        c.setShadow(offset:CGSize(width:0,height:-12*s),blur:23*s,color:NSColor.black.withAlphaComponent(0.25).cgColor)
        tile(90,90,844,844,195); fill(0,0.35,0.36)
        c.restoreGState()
        tile(90,90,844,844,195); c.clip()
        let shades:[CGFloat]=[0.15,0.89,0.74,1,0.01,0.49,0.55,1,0.04,0.16,0.34,1]
        let g=CGGradient(colorSpace:CGColorSpaceCreateDeviceRGB(),colorComponents:shades,locations:[0,0.58,1],count:3)!
        c.drawLinearGradient(g,start:CGPoint(x:190,y:920),end:CGPoint(x:790,y:80),options:[.drawsAfterEndLocation,.drawsBeforeStartLocation])
        tile(220,418,493,353,83); fill(0.83,1,0.95,0.63)
        c.setShadow(offset:CGSize(width:0,height:-10*s),blur:25*s,color:NSColor.black.withAlphaComponent(0.2).cgColor)
        tile(311,299,493,353,83); fill(1,1,1)
        c.setShadow(offset:.zero,blur:0,color:nil)
        c.move(to:CGPoint(x:550,y:310)); c.addLine(to:CGPoint(x:700,y:224)); c.addLine(to:CGPoint(x:700,y:312)); fill(1,1,1)
        tile(398,496,316,43,21); fill(0,0.45,0.49)
        tile(398,404,210,43,21); fill(0.11,0.72,0.63)
        let file=root.appendingPathComponent("icon_\(n)x\(n)" + (scale==1 ? "" : "@2x") + ".png")
        let dest=CGImageDestinationCreateWithURL(file as CFURL,"public.png" as CFString,1,nil)!
        CGImageDestinationAddImage(dest,c.makeImage()!,nil)
        precondition(CGImageDestinationFinalize(dest))
    }
}
var payload=Data()
func be(_ n:Int) -> Data { var v=UInt32(n).bigEndian; return Data(bytes:&v,count:4) }
for (tag,file) in [("icp4","16x16"),("icp5","32x32"),("ic07","128x128"),("ic08","256x256"),("ic09","512x512"),("ic10","512x512@2x"),("ic11","16x16@2x"),("ic12","32x32@2x"),("ic13","128x128@2x"),("ic14","256x256@2x")] {
    let png=try Data(contentsOf:root.appendingPathComponent("icon_"+file+".png"))
    payload.append(Data(tag.utf8)+be(8+png.count)+png)
}
try (Data("icns".utf8)+be(8+payload.count)+payload).write(to:URL(fileURLWithPath:CommandLine.arguments[2]))
