// SPDX-License-Identifier: BSD-3-Clause
// Run "swift BuildClockDiagrams.swift" here to refresh both desktop resources.
// Functional diagrams based on Microchip DS50002938B, appendix A, and
// Spectratime mRO-50 User Manual, sections 2.2 and 2.3. All traces are schematic.
import AppKit

typealias Ink = NSColor
func ink(_ hex: Int) -> Ink {
    Ink(srgbRed: CGFloat(hex >> 16)/255, green: CGFloat(hex >> 8 & 255)/255,
        blue: CGFloat(hex & 255)/255, alpha: 1)
}
let light = ink(0xeff7ff), muted = ink(0xa1b9d4), cyan = ink(0x4adaff)
let amber = ink(0xffb754), mint = ink(0x5be6bb), violet = ink(0xc7a3ff)
let width = 960, height = 310, scale = 3
func line(_ points: [CGPoint], _ color: Ink, _ weight: CGFloat = 1.6) {
    let p = NSBezierPath()
    p.move(to: points[0])
    for point in points.dropFirst() { p.line(to: point) }
    p.lineWidth = weight
    p.lineJoinStyle = .round
    p.lineCapStyle = .round
    color.setStroke()
    p.stroke()
}
func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x:x,y:y) }
func wire(_ points:[CGPoint], _ color: Ink) {
    let a = points[points.count-2], b = points.last!
    let t = atan2(b.y-a.y, b.x-a.x)
    line(points,color.withAlphaComponent(0.08),7)
    line(points,color)
    func arm(_ a:CGFloat) -> CGPoint { point(b.x-7*cos(a), b.y-7*sin(a)) }
    line([arm(t-0.52),b,arm(t+0.52)],color,2.2)
}
func box(_ x:CGFloat, _ y:CGFloat, _ w:CGFloat, _ h:CGFloat, _ r:CGFloat, _ fill:Ink, _ border:Ink?=nil) {
    let p = NSBezierPath(roundedRect: NSRect(x:x,y:y,width:w,height:h),xRadius:r,yRadius:r)
    fill.setFill()
    p.fill()
    if let border { border.setStroke(); p.lineWidth = 1; p.stroke() }
}
func dot(_ x:CGFloat, _ y:CGFloat, _ radius:CGFloat, _ color:Ink) {
    color.setFill()
    NSBezierPath(ovalIn:NSRect(x:x-radius,y:y-radius,width:2*radius,height:2*radius)).fill()
}
func label(_ s:String, _ x:CGFloat, _ y:CGFloat, _ size:CGFloat, _ color:Ink,
           _ weight:NSFont.Weight = .medium, centered:Bool = true) {
    let style:[NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize:size,weight:weight),.foregroundColor:color]
    let str = s as NSString
    let extent = str.size(withAttributes:style)
    str.draw(at:point(x-(centered ? extent.width/2 : 0), y-extent.height/2),withAttributes:style)
}
func trace(_ x:CGFloat, _ y:CGFloat, _ color:Ink, _ cycles:CGFloat) {
    line((0...92).map { i in
        let t = CGFloat(i)/92
        return point(x-46+92*t,y-10*sin(2*CGFloat.pi*t*cycles))
    },color,2)
}
func draw(art: Bool) {
    let field = ink(0x0b1729)
    box(0,0,960,310,0,field)
    for x in stride(from:8, to:960, by:16) {
        for y in stride(from:56, to:310, by:16) { dot(CGFloat(x),CGFloat(y),0.7,ink(0x20334b)) }
    }
    label(art ? "mRO-50" : "MAC-SA53",24,26,19,light,.bold,centered:false)
    label(art ? "Rubidium absorption lock" : "Coherent population trapping",art ? 116:136,26,14,muted,centered:false)
    for (x,title,color) in [(470,"Light",amber),(558,"Feedback",cyan),(678,"Steering",violet),(794,"Clock output",mint)] {
        let a = CGFloat(x)
        line([point(a,26),point(a+17,26)],color,2.5)
        label(title,a+25,26,13,muted,centered:false)
    }
    line([point(24,48),point(936,48)],ink(0x253852),1)
    func node(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ text:String,_ c:Ink) {
        let b=NSBezierPath(roundedRect:NSRect(x:x-w/2,y:y,width:w,height:84),xRadius:12,yRadius:12)
        NSGradient(starting:c.withAlphaComponent(0.12),ending:c.withAlphaComponent(0.035))!.draw(in:b,angle:90)
        c.withAlphaComponent(0.42).setStroke()
        b.stroke()
        label(text,x,y+63,15,light,.semibold)
    }
    node(106,66,164,art ? "795 nm VCSEL" : "Laser + TEC",amber)
    node(330,66,190,art ? "Rb cell + cavity" : "Rb vapor cell",amber)
    node(554,66,164,"Photodiode",amber)
    node(828,66,216,art ? "ART FPGA bridge" : "1 PPS discipline",violet)
    node(106,187,164,art ? "Microwave PLL" : "RF synthesizer",cyan)
    node(330,187,190,"Crystal oscillator",cyan)
    node(554,187,164,art ? "Synchronous servo" : "CPU + FPGA servo",cyan)
    node(828,187,216,art ? "10 MHz" : "10 MHz + 1 PPS",mint)
    // Optical bench. Both implementations detect transmitted laser light.
    for (h,a) in [(14,0.05),(8,0.12),(4,0.29),(1.4,1.0)] {
        line([point(109,96),point(540,96)],amber.withAlphaComponent(a),h)
    }
    for x:CGFloat in [211,448] { wire([point(x-8,96),point(x+5,96)],amber) }
    box(62,84,45,24,5,ink(0x47342c),amber)
    box(101,87,10,18,3,amber)
    for i in 0..<4 { let x=CGFloat(70+7*i); line([point(x,89),point(x,103)],amber,2) }
    box(269,80,122,32,15,amber.withAlphaComponent(0.10),amber)
    for i in 0..<24 {
        dot(CGFloat(278+(i*37)%104),CGFloat(86+(i*13)%21),i%4==0 ? 1.9:1.2,light)
    }
    if art {
        for i in 0..<5 {
            let x = CGFloat(288+i*21)
            line([point(x,78),point(x+7,114)],cyan.withAlphaComponent(0.8),2.1)
        }
    }
    box(538,81,9,30,3,amber)
    line([point(547,96),point(565,96),point(570,87),point(578,105),point(583,96),point(600,96)],amber,2)
    // Frequency feedback. The mRO couples microwaves into the cavity. The
    // MAC modulates the light source instead.
    wire([point(554,150),point(554,184)],cyan)
    wire([point(472,229),point(428,229)],cyan)
    wire([point(235,229),point(191,229)],cyan)
    if art { wire([point(106,187),point(106,168),point(330,168),point(330,153)],cyan) }
    else { wire([point(106,187),point(106,153)],cyan) }
    wire([point(752,150),point(752,168),point(663,168),point(663,229),point(639,229)],violet)
    wire([point(330,271),point(330,291),point(828,291),point(828,274)],mint)
    trace(106,217,cyan,6)
    trace(330,217,cyan,2)
    for x:CGFloat in [532,576] {
        for i:CGFloat in [-8,0,8] { line([point(x,217+i),point(x+(x<554 ? -5:5),217+i)],cyan) }
    }
    box(533,205,42,24,4,ink(0x12405a),cyan)
    line([point(540,217),point(548,217),point(552,210),point(557,224),point(561,217),point(568,217)],cyan)
    if art {
        for i in 0..<2 {
            let y=CGFloat(90+12*i)
            line([point(784,y),point(872,y)],violet)
            dot(CGFloat(803+i*47),y,4.5,violet)
        }
    } else {
        line([point(780,105),point(799,105),point(799,85),point(811,85),point(811,105),point(844,105),point(844,85),point(856,85),point(856,105),point(875,105)],violet,2)
    }
    trace(art ? 828:791,217,mint,3)
    if !art { line([point(852,226),point(867,226),point(867,208),point(881,208),point(881,226),point(907,226)],mint,2) }
}
for art in [false,true] {
    let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width*scale,pixelsHigh:height*scale,
        bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    let context=NSGraphicsContext(bitmapImageRep:bitmap)!
    context.cgContext.translateBy(x:0,y:CGFloat(height*scale))
    context.cgContext.scaleBy(x:CGFloat(scale),y:CGFloat(-scale))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(cgContext:context.cgContext,flipped:true)
    draw(art:art)
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:art ? "Mro50Loop.png":"Sa53Loop.png"))
}
