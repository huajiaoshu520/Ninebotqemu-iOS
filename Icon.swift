import AppKit
import CoreGraphics
import ImageIO
let path = "Catalog.xcassets/AppIcon.appiconset"
try FileManager.default.createDirectory(atPath:path,withIntermediateDirectories:true)
let info:[String:Any] = ["author":"xcode","version":1]
try JSONSerialization.data(withJSONObject:["info":info]).write(to:URL(fileURLWithPath:"Catalog.xcassets/Contents.json"))
try JSONSerialization.data(withJSONObject:["info":info,"images":[["filename":"meter.png","idiom":"universal","platform":"ios","size":"1024x1024"]]]).write(to:URL(fileURLWithPath:path+"/Contents.json"))
let cs = CGColorSpaceCreateDeviceRGB()
let c = CGContext(data:nil,width:1024,height:1024,bitsPerComponent:8,bytesPerRow:0,space:cs,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
let bg = CGGradient(colorsSpace:cs,colors:[CGColor(red:0.16,green:0.165,blue:0.19,alpha:1),CGColor(red:0.04,green:0.045,blue:0.06,alpha:1)] as CFArray,locations:[0,1])!
c.drawLinearGradient(bg,start:CGPoint(x:380,y:1024),end:CGPoint(x:630,y:0),options:[])
func p(_ a:Double,_ r:Double) -> CGPoint {CGPoint(x:512+cos(a)*r,y:455+sin(a)*r)}
func tone(_ r:Double,_ g:Double,_ b:Double)->CGColor{CGColor(red:r,green:g,blue:b,alpha:1)}
for i in 0..<15 {
    let t = Double(i)/14, angle=Double.pi*(1.14-1.28*t)
    c.setLineWidth(70)
    c.setLineCap(.butt)
    c.setStrokeColor(i<=10 ? tone(1,0.51-t*0.44,0.14) : tone(0.31,0.315,0.345))
    c.addArc(center:CGPoint(x:512,y:455),radius:326,startAngle:angle-0.115,endAngle:angle+0.115,clockwise:false)
    c.strokePath()
}
let orange=tone(1,0.34,0.12)
let offwhite=tone(1,0.98,0.94)
let angle=0.72
c.setFillColor(offwhite)
c.move(to:p(angle,277));c.addLine(to:p(angle+1.57,59));c.addLine(to:p(angle+3.14,116));c.addLine(to:p(angle-1.57,59));c.fillPath()
c.fillEllipse(in:CGRect(x:443,y:386,width:138,height:138))
c.setFillColor(orange);c.fillEllipse(in:CGRect(x:477,y:420,width:70,height:70))
c.setLineWidth(30);c.setStrokeColor(offwhite);c.setLineCap(.round)
c.move(to:CGPoint(x:362,y:255));c.addLine(to:CGPoint(x:662,y:255));c.strokePath()
let file=CGImageDestinationCreateWithURL(URL(fileURLWithPath:path+"/meter.png") as CFURL,"public.png" as CFString,1,nil)!
CGImageDestinationAddImage(file,c.makeImage()!,nil);precondition(CGImageDestinationFinalize(file))
