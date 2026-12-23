import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let dir=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
let rgb=CGColorSpaceCreateDeviceRGB()
func color(_ code:Int, alpha:CGFloat=1)->CGColor {
    CGColor(red:CGFloat((code>>16)&255)/255,green:CGFloat((code>>8)&255)/255,blue:CGFloat(code&255)/255,alpha:alpha)
}
for scale in [1,2] {
    for base in [16,32,128,256,512] {
        let n=base*scale
        let c=CGContext(data:nil,width:n,height:n,bitsPerComponent:8,bytesPerRow:0,space:rgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.translateBy(x:0,y:CGFloat(n))
        c.scaleBy(x:CGFloat(n)/1024,y:-CGFloat(n)/1024)
        let tile=CGPath(roundedRect:CGRect(x:100,y:100,width:824,height:824),cornerWidth:185,cornerHeight:185,transform:nil)
        func fill(_ path:CGPath,_ values:[Int],_ start:CGPoint,_ end:CGPoint) {
            c.saveGState()
            c.addPath(path);c.clip()
            let gradient=CGGradient(colorsSpace:rgb,colors:values.map{color($0)} as CFArray,locations:nil)!
            c.drawLinearGradient(gradient,start:start,end:end,options:[.drawsAfterEndLocation,.drawsBeforeStartLocation])
            c.restoreGState()
        }
        c.saveGState()
        c.setShadow(offset:CGSize(width:0,height:-13),blur:26,color:color(0x010109,alpha:0.42))
        c.addPath(tile)
        c.setFillColor(color(0x232331));c.fillPath()
        c.restoreGState()
        fill(tile,[0x484157,0x262334,0x14131c],CGPoint(x:305,y:88),CGPoint(x:605,y:914))
        c.addPath(tile);c.setLineWidth(7);c.setStrokeColor(color(0xbda6ff,alpha:0.25));c.strokePath()
        c.translateBy(x:182,y:214)
        c.scaleBy(x:16.5,y:16.5)
        let a=CGMutablePath()
        a.move(to:CGPoint(x:1.6,y:9.4))
        a.addQuadCurve(to:CGPoint(x:4.8,y:5),control:CGPoint(x:0.4,y:5))
        a.addLine(to:CGPoint(x:9.2,y:5))
        a.addQuadCurve(to:CGPoint(x:12.6,y:8.1),control:CGPoint(x:11.9,y:5))
        a.addLine(to:CGPoint(x:16.7,y:24.1))
        a.addLine(to:CGPoint(x:11.8,y:30.1))
        a.addQuadCurve(to:CGPoint(x:7,y:28.7),control:CGPoint(x:8.4,y:33.3));a.closeSubpath()
        let b=CGMutablePath()
        b.move(to:CGPoint(x:11.7,y:30.1));b.addLine(to:CGPoint(x:17.7,y:8.1))
        b.addQuadCurve(to:CGPoint(x:21.6,y:5),control:CGPoint(x:18.4,y:5))
        b.addLine(to:CGPoint(x:27.5,y:5));b.addLine(to:CGPoint(x:21.2,y:27.8))
        b.addQuadCurve(to:CGPoint(x:17.4,y:31),control:CGPoint(x:20.5,y:31));b.addLine(to:CGPoint(x:9.8,y:31))
        b.addQuadCurve(to:CGPoint(x:11.7,y:30.1),control:CGPoint(x:11.1,y:31))
        let d=CGMutablePath()
        d.move(to:CGPoint(x:30.6,y:6.6));d.addCurve(to:CGPoint(x:33.2,y:6),control1:CGPoint(x:31,y:5.2),control2:CGPoint(x:32.4,y:4.8))
        d.addLine(to:CGPoint(x:39.2,y:15.3));d.addQuadCurve(to:CGPoint(x:38.3,y:19.7),control:CGPoint(x:41,y:18))
        d.addLine(to:CGPoint(x:25.7,y:30.3));d.addQuadCurve(to:CGPoint(x:23.6,y:29),control:CGPoint(x:22.9,y:32));d.closeSubpath()
        fill(a,[0xe7d4ff,0xb39afa,0x6259c8],CGPoint(x:2,y:5),CGPoint(x:15,y:31))
        fill(b,[0xe8daff,0xbfa0ff,0x9387ff],CGPoint(x:25,y:5),CGPoint(x:15,y:32))
        fill(d,[0xffdeb0,0xff9c7b,0xff775f],CGPoint(x:31,y:5),CGPoint(x:27,y:31))
        let dest=dir.appendingPathComponent("icon_\(base)x\(base)"+(scale==2 ? "@2x":"")+".png")
        let png=CGImageDestinationCreateWithURL(dest as CFURL,UTType.png.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(png,c.makeImage()!,nil)
        precondition(CGImageDestinationFinalize(png))
    }
}
