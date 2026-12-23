import Foundation
import AVFoundation
import CoreText
import UniformTypeIdentifiers
import ImageIO

enum Shot {
    static func jpeg(_ image: CGImage, quality: Double) throws -> Data {
        let buffer = NSMutableData()
        guard let out=CGImageDestinationCreateWithData(buffer,UTType.jpeg.identifier as CFString,1,nil) else { throw Issue("JPEG 编码失败") }
        CGImageDestinationAddImage(out,image,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw Issue("JPEG 保存失败") }
        return buffer as Data
    }
    static func thumbnail(_ path: URL, maxSize:Int) throws -> Data {
        let opts: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceThumbnailMaxPixelSize:maxSize,kCGImageSourceCreateThumbnailWithTransform:true]
        guard let source=CGImageSourceCreateWithURL(path as CFURL,nil),
              let img=CGImageSourceCreateThumbnailAtIndex(source,0,opts as CFDictionary) else { throw Issue("截图不可用") }
        return try jpeg(img,quality:0.76)
    }
    static func render(_ n:Note, movie:URL, generator:AVAssetImageGenerator?) throws -> Data {
        let t=CMTime(seconds:n.seconds,preferredTimescale:60000)
        let image:CGImage
        if let generator,let native=try? generator.copyCGImage(at:t,actualTime:nil) {
            image=native
        } else {
            image=try MediaReader.still(movie,seconds:n.seconds,maximum:1280)
        }
        let w=CGFloat(image.width), h=CGFloat(image.height)
        guard let c=CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:0,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Issue("无法绘制截图") }
        c.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        c.translateBy(x:0,y:h)
        c.scaleBy(x:1,y:-1)
        let scale=max(0.75,w/900)
        c.setLineWidth(3*scale)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        func point(_ x:Double,_ y:Double) -> CGPoint { CGPoint(x:max(0,min(1,x))*w,y:max(0,min(1,y))*h) }
        var badge:CGPoint?
        for shape in n.shapes ?? [] {
            let hex = Int(shape.color.dropFirst(),radix:16) ?? 0xff4d4f
            let color=CGColor(red:CGFloat((hex>>16)&255)/255,green:CGFloat((hex>>8)&255)/255,blue:CGFloat(hex&255)/255,alpha:1)
            c.setStrokeColor(color)
            c.setFillColor(color.copy(alpha:0.12)!)
            if shape.type == "pen", let pts=shape.points, let start=pts.first {
                let p=point(start.x,start.y)
                if badge==nil { badge=p }
                c.move(to:p)
                for pt in pts.dropFirst() { c.addLine(to:point(pt.x,pt.y)) }
                c.strokePath()
                continue
            }
            guard let x=shape.x1,let y=shape.y1,let x2=shape.x2,let y2=shape.y2 else { continue }
            let a=point(x,y),b=point(x2,y2)
            let box=CGRect(x:a.x,y:a.y,width:b.x-a.x,height:b.y-a.y).standardized
            if badge==nil { badge=shape.type=="arrow" ? a : box.origin }
            switch shape.type {
            case "rect": c.fill(box); c.stroke(box)
            case "circle": c.fillEllipse(in:box); c.strokeEllipse(in:box)
            case "arrow":
                c.move(to:a); c.addLine(to:b); c.strokePath()
                let ang=atan2(b.y-a.y,b.x-a.x)
                c.setFillColor(color)
                c.move(to:b)
                for offset in [-0.45,0.45] {
                    c.addLine(to:CGPoint(x:b.x-15*scale*cos(ang+offset),y:b.y-15*scale*sin(ang+offset)))
                }
                c.closePath(); c.fillPath()
            default: break
            }
        }
        if let p=badge {
            let radius=15*scale
            let center=CGPoint(x:min(w-radius-2,max(radius+2,p.x)),y:min(h-radius-2,max(radius+2,p.y)))
            let rect=CGRect(x:center.x-radius,y:center.y-radius,width:radius*2,height:radius*2)
            c.setFillColor(CGColor(red:1,green:0.3,blue:0.31,alpha:1))
            c.setStrokeColor(CGColor(gray:1,alpha:1))
            c.setLineWidth(2*scale); c.fillEllipse(in:rect); c.strokeEllipse(in:rect)
            c.translateBy(x:center.x,y:center.y)
            c.scaleBy(x:1,y:-1)
            let label=String(n.id)
            let attrs: [NSAttributedString.Key:Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String):CTFontCreateWithName("Helvetica-Bold" as CFString,min(14,36/CGFloat(label.count))*scale,nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String):CGColor(gray:1,alpha:1)]
            let line=CTLineCreateWithAttributedString(NSAttributedString(string:label,attributes:attrs))
            let r=CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
            c.textPosition=CGPoint(x:-r.midX,y:-r.midY)
            CTLineDraw(line,c)
        }
        guard let finalImage=c.makeImage() else { throw Issue("无法生成标注图") }
        return try jpeg(finalImage,quality:0.84)
    }
}
