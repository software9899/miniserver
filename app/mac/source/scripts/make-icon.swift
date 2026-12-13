// Renders the MiniServe app icon (1024×1024 PNG). Run via scripts/make-icon.sh.
// Design: deep-green macOS squircle, three server bars with status lights,
// and a mint "update" arrow badge (install once, updates arrive via patch/).
import AppKit

let size:CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(size),pixelsHigh:Int(size),bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:rep)
let ctx = NSGraphicsContext.current!.cgContext

func color(_ hex:UInt32,_ a:CGFloat = 1) -> NSColor {
    NSColor(srgbRed:CGFloat((hex>>16)&0xff)/255,green:CGFloat((hex>>8)&0xff)/255,blue:CGFloat(hex&0xff)/255,alpha:a)
}

// Squircle body on Apple's icon grid (824pt body inside 1024 canvas) with soft shadow.
let body = NSRect(x:100,y:100,width:824,height:824)
let squircle = NSBezierPath(roundedRect:body,xRadius:185,yRadius:185)
ctx.saveGState()
ctx.setShadow(offset:CGSize(width:0,height:-14),blur:28,color:color(0x000000,0.35).cgColor)
color(0x0f4a3a).setFill(); squircle.fill()
ctx.restoreGState()
ctx.saveGState()
squircle.addClip()
NSGradient(colors:[color(0x2a8c6a),color(0x17634d),color(0x0b3a2d)],atLocations:[0,0.5,1],colorSpace:.sRGB)!.draw(in:body,angle:-90)
// Soft top highlight.
NSGradient(colors:[color(0xffffff,0.18),color(0xffffff,0)])!.draw(in:NSRect(x:100,y:560,width:824,height:364),angle:-90)
ctx.restoreGState()

// Server stack.
let barW:CGFloat = 500, barH:CGFloat = 132, gap:CGFloat = 34
let left = (size - barW)/2 - 30
let firstY:CGFloat = 250
for i in 0..<3 {
    let y = firstY + CGFloat(i)*(barH+gap)
    let bar = NSBezierPath(roundedRect:NSRect(x:left,y:y,width:barW,height:barH),xRadius:34,yRadius:34)
    ctx.saveGState()
    ctx.setShadow(offset:CGSize(width:0,height:-8),blur:18,color:color(0x00140e,0.35).cgColor)
    color(0xf4fbf7).setFill(); bar.fill()
    ctx.restoreGState()
    // Vent lines.
    color(0x17634d,0.28).setFill()
    for v in 0..<3 { NSBezierPath(roundedRect:NSRect(x:left+170+CGFloat(v)*62,y:y+barH/2-9,width:40,height:18),xRadius:9,yRadius:9).fill() }
    // Status light.
    let light = NSRect(x:left+56,y:y+barH/2-24,width:48,height:48)
    color(i == 2 ? 0x34c77b : 0x7fd8a6).setFill(); NSBezierPath(ovalIn:light).fill()
    color(0xffffff,0.55).setFill(); NSBezierPath(ovalIn:light.insetBy(dx:15,dy:15).offsetBy(dx:-5,dy:6)).fill()
}

// Update badge: mint circle with a circular arrow, bottom-right.
let badge = NSRect(x:610,y:170,width:250,height:250)
ctx.saveGState()
ctx.setShadow(offset:CGSize(width:0,height:-10),blur:22,color:color(0x00140e,0.45).cgColor)
color(0xb5e1c4).setFill(); NSBezierPath(ovalIn:badge).fill()
ctx.restoreGState()
color(0x0f4a3a).setStroke()
let c = CGPoint(x:badge.midX,y:badge.midY), r:CGFloat = 70
let arc = NSBezierPath(); arc.lineWidth = 30; arc.lineCapStyle = .round
arc.appendArc(withCenter:c,radius:r,startAngle:200,endAngle:470,clockwise:false)
arc.stroke()
// Arrow head at the end of the arc (angle 110°).
let end = CGPoint(x:c.x + r*cos(110 * .pi/180),y:c.y + r*sin(110 * .pi/180))
let head = NSBezierPath()
head.move(to:CGPoint(x:end.x-44,y:end.y+8)); head.line(to:CGPoint(x:end.x+16,y:end.y+44)); head.line(to:CGPoint(x:end.x+18,y:end.y-30)); head.close()
color(0x0f4a3a).setFill(); head.fill()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:out))
print("wrote",out)
