
// Appended to the icon drawing code by render.sh
let iconURL = URL(fileURLWithPath:"apps/iOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
let rawIcon = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(iconURL as CFURL,nil)!,0,nil)!
context.saveGState()
context.addRect(CGRect(x:0,y:0,width:1024,height:1024))
context.addRect(CGRect(x:532,y:362,width:198,height:82))
context.clip(using:.evenOdd)
context.translateBy(x:0,y:1024)
context.scaleBy(x:1,y:-1)
context.draw(rawIcon,in:CGRect(x:0,y:0,width:1024,height:1024))
context.restoreGState()
let sky = context.makeImage()!
let tall = CommandLine.arguments[1] == "portrait"
let W: Double = tall ? 1080 : 1920, H: Double = tall ? 1920 : 1080
let pitch: Double = tall ? 32 : 42
let step: Double = tall ? 66 : 94
let blue = color(0.13, 0.466, 0.976), ice = color(0.714,0.86,1), white = color(1,1,1)
let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
let c = CGContext(data:nil,width:Int(W),height:Int(H),bitsPerComponent:8,bytesPerRow:Int(W)*4,space:colorSpace,bitmapInfo:bitmap)!
c.translateBy(x:W/2,y:H/2)
c.scaleBy(x:1,y:-1)
let pi = Double.pi
func sat(_ x:Double)->Double { min(1,max(0,x)) }
func smooth(_ a:Double,_ b:Double,_ x:Double)->Double {
    let p = sat((x-a)/(b-a))
    return p*p*(3-2*p)
}
func out(_ a:Double,_ b:Double,_ x:Double)->Double {
    let p = 1-sat((x-a)/(b-a))
    return 1-p*p*p
}
func bell(_ x:Double,_ pos:Double,_ width:Double)->Double {
    let u = (x-pos)/width
    return exp(-u*u)
}
func rect(_ x:Double,_ y:Double,_ w:Double,_ h:Double)->CGRect {
    CGRect(x:x-w/2,y:y-h/2,width:w,height:h)
}
func tile(_ x:Double,_ y:Double,_ s:Double,_ r:Double,_ col:CGColor) {
    if s<0.35 {return}
    c.setFillColor(col)
    if r<0.3 { c.fill(rect(x,y,s,s)); return }
    c.addPath(CGPath(roundedRect:rect(x,y,s,s),cornerWidth:r,cornerHeight:r,transform:nil))
    c.fillPath()
}
func disk(_ x:Double,_ y:Double,_ r:Double,_ col:CGColor) {
    c.setFillColor(col); c.fillEllipse(in:rect(x,y,2*r,2*r))
}
func ping(_ x:Double,_ y:Double,_ rad:Double,_ p:Double) {
    if p<=0 || p>=1 {return}
    let s = rad*(1.1+3.2*(1-pow(1-p,2)))
    c.setStrokeColor(blue); c.setAlpha(0.47*(1-p)*(1-p))
    c.setLineWidth(rad*0.18*(1-p)+1)
    c.strokeEllipse(in:rect(x,y,s*2,s*2)); c.setAlpha(1)
}
let shade = gradient([color(0.15,0.48,0.96,0.17),color(0.23,0.55,1,0.08),color(0.31,0.62,1,0)], [0,0.49,1])
let times = [0.96,1.39,1.80,2.14,2.46]
let xx:[Double] = [-5,-1,-1,2,5], yy:[Double] = [3,3,-2,-2,-2]
func path(_ t:Double)->(Double,Double,Double,Double) {
    var x = xx[0], y = yy[0], hop=0.0, lean=0.0
    for i in 0..<4 {
        let p = sat((t-times[i])/(times[i+1]-times[i]-0.03))
        let v = smooth(0,1,p)
        x += (xx[i+1]-xx[i])*v
        y += (yy[i+1]-yy[i])*v
        hop += [1.32,0.51,1.02,0.83][i]*4*p*(1-p)
        lean += sin(pi*p)*(i == 1 ? -0.16 : 0.15)
    }
    return (x,y,hop,lean)
}

func character(_ t:Double,_ x:Double,_ y:Double,_ d:Double,_ hop:Double,_ lean:Double) {
    let end = smooth(2.54,2.94,t)
    if end>=1 {return}
    var squash = 0.085*bell(t,0.19,0.064)-0.045*bell(t,0.34,0.09)
    for time in times {
        squash += 0.115*bell(t,time-0.012,0.045) - 0.07*bell(t,time+0.074,0.062)
    }
    squash += 0.11*bell(t,2.47,0.05)
    let tilt = lean-0.09*bell(t,0.30,0.13)-0.14*bell(t,0.85,0.19)+0.1*bell(t,2.48,0.10)
    let lift = sin(t*5.4)*d*0.019*(1-smooth(0.65,0.93,t))
    let stretch = 1+0.18*bell(t,2.58,0.11)
    c.saveGState()
    c.translateBy(x:x,y:y+d*0.55)
    c.scaleBy(x:d*0.5,y:d*0.057)
    c.setAlpha((1-smooth(2.32,2.59,t))*(0.88-0.44*hop))
    c.drawRadialGradient(shade,startCenter:.zero,startRadius:0,endCenter:.zero,endRadius:1,options:[])
    c.restoreGState()
    c.saveGState()
    c.translateBy(x:x,y:y-hop*step+lift+squash*d*0.45-d*0.135*bell(t,2.63,0.13))
    c.rotate(by:tilt)
    let scale = stretch*d*(1-end*end)/1024
    c.scaleBy(x:scale*(1+squash),y:scale/(1+squash))
    c.addEllipse(in:rect(0,0,1024,1024)); c.clip()
    c.saveGState()
    c.scaleBy(x:1,y:-1)
    c.interpolationQuality = .high
    c.draw(sky,in:rect(0,0,1024,1024))
    c.restoreGState()
    let look = smooth(0.36,0.63,t)-smooth(2.31,2.59,t)
    let gazeX = 119 + 49*look - 87*bell(t,1.46,0.16) - 105*smooth(2.33,2.59,t)
    let gazeY = -109 - 47*look + 69*smooth(1.57,1.88,t) - 15*bell(t,2.53,0.1)
    let blink = bell(t,0.215,0.044)+bell(t,1.37,0.028)+bell(t,2.408,0.035)
    let joy = smooth(2.415,2.53,t)
    let focus = smooth(0.4,0.84,t)
    c.setFillColor(white); c.setStrokeColor(white)
    for side in [-1.0,1.0] {
        let ex = gazeX + side*(60+10*focus+19*joy)
        let w = 72+13*focus
        let h = (76+18*focus+18*bell(t,0.72,0.12))*(1-0.84*blink)*(1-0.96*joy)
        let r = min(h/2,21+6*focus)
        if joy<1 {
            c.addPath(CGPath(roundedRect:rect(ex,gazeY,w,h),cornerWidth:r,cornerHeight:r,transform:nil)); c.fillPath()
        }
        if joy>0 {
            c.setLineWidth(43*joy); c.setLineCap(.round)
            c.move(to:CGPoint(x:ex-44,y:gazeY+24*joy))
            c.addQuadCurve(to:CGPoint(x:ex+44,y:gazeY+24*joy),control:CGPoint(x:ex,y:gazeY-68*joy))
            c.strokePath()
        }
    }
    c.restoreGState()
}

// Render the same wordmark at progressively smaller pixel sizes.
let typeface = NSFont.systemFont(ofSize:320,weight:.bold)
let face = NSFont(descriptor:typeface.fontDescriptor.withDesign(.rounded)!,size:320)!
let line = CTLineCreateWithAttributedString(NSAttributedString(string:"iTalk",attributes:[.font:face,.kern:-6.0,.foregroundColor:NSColor.white]))
let ink = CTLineGetBoundsWithOptions(line,[.useGlyphPathBounds])
let width = pitch * 22.55
let mag = width/ink.width
let shift = -0.5*pitch
let mask = CGContext(data:nil,width:Int(W),height:Int(H),bitsPerComponent:8,bytesPerRow:Int(W),space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0)!
mask.translateBy(x:W/2,y:H/2-shift); mask.scaleBy(x:mag,y:mag)
mask.textPosition = CGPoint(x:-ink.midX,y:-ink.midY)
CTLineDraw(line,mask)
let values = mask.data!.assumingMemoryBound(to:UInt8.self)
func isInk(_ x:Double,_ y:Double)->Bool {
    let px = Int(W/2+x), py = Int(H/2+y)
    return px>=0 && px<Int(W) && py>=0 && py<Int(H) && values[py*Int(W)+px]>125
}
func mark() {
    c.saveGState()
    c.translateBy(x:0,y:shift); c.scaleBy(x:mag,y:-mag)
    c.setAlpha(1)
    let blueType = CTLineCreateWithAttributedString(NSAttributedString(string:"iTalk",attributes:[.font:face,.kern:-6.0,.foregroundColor:NSColor(cgColor:blue)!]))
    c.textPosition = CGPoint(x:-ink.midX,y:-ink.midY)
    CTLineDraw(blueType,c)
    c.restoreGState()
}
func noise(_ i:Int,_ j:Int)->Double {
    let a = sin(Double(i*131 + j*173)*71.628) * 5371.42
    return a-floor(a)
}
// Hand-hinted small sizes keep the counters and the dot of the i separate.
let pixelType = [
    "1101111111000000011000000",
    "1101111111000000011000000",
    "0000011000000000011011000",
    "1100011000111100011011011",
    "1100011001000110011011110",
    "1100011000111110011011100",
    "1100011001100110011011110",
    "1100011001100110011011011",
    "1100011000111110011011001"
]
func field(_ t:Double,_ ox:Double,_ oy:Double) {
    if t<2.49 { return }
    if t>=4.36 {
        let level = Int((t-4.36)/0.068)+1
        if level>4 {mark(); return}
        let grid = pitch/pow(2,Double(level))
        let n = Int(width/grid/2)+3
        c.setFillColor(blue)
        for j in -n/2...n/2 {
            for i in -n...n {
                let x = Double(i)*grid, y = Double(j)*grid
                if isInk(x,y) { c.fill(rect(x,y,grid+0.68,grid+0.68)) }
            }
        }
        return
    }
    let nx = Int((W/2+abs(ox))/pitch)+2, ny = Int((H/2+abs(oy))/pitch)+2
    let radius = (t-2.49)*1.34*hypot(W/2,H/2)/pitch
    let phase = (t-2.49)*4.95
    for j in -ny...ny {
        for i in -nx...nx {
            let u = Double(i), v = Double(j)
            let x = ox+u*pitch, y = oy+v*pitch
            let r = hypot(u,v)
            let rnd = noise(i,j)
            let dist = r+1.4*(rnd-0.5)+sin(atan2(v,u)*5.0+t*8)*min(1,r/9)
            let front = radius-dist
            if front < -0.1 {continue}
            let grow = smooth(0,3.3,front)
            let ripple = cos(dist*0.53-phase*1.84)+0.26*cos(u*0.8+v*0.3+phase)+0.43*(rnd-0.5)
            let core = 7.0+0.65*cos(phase*2.4)
            var col = ripple>0.24 ? blue : (ripple > -0.75 ? ice : white)
            if front<3.8 {col = rnd>0.52 ? blue : ice}
            if dist<core {col = blue}
            // A pair of pixel eyes carries the avatar through the full-screen transition.
            let eye = abs(i)==2 || abs(i)==3
            if eye && (j == -1 || (j==0 && abs(t-3.27)>0.052)) {col=white}
            let letter = (-5...3).contains(j) && (-12...12).contains(i) && Array(pixelType[j+5].utf8)[i+12] == 49
            let begin = 3.48 + 0.47*r/(hypot(W/2,H/2)/pitch) + 0.102*rnd + 0.065*sin(u*0.32)
            let erase = smooth(begin,begin+0.25,t)
            let reveal = smooth(begin+0.086,begin+0.25,t)
            if erase<1 {
                let s = (pitch+1.02)*grow*(1-erase)
                let corner = s*0.45*max(1-grow,erase)
                tile(x.rounded(),y.rounded(),s,corner,col)
            }
            if letter && reveal>0 {
                let s = (pitch+0.76)*reveal
                tile(x,y,s,0.41*s*(1-reveal),blue)
            }
        }
    }
}
func draw(_ t:Double) {
    c.setFillColor(white); c.fill(rect(0,0,W,H))
    let open = smooth(0.38,0.925,t)
    let center = smooth(2.43,2.96,t)
    let ox = 5*step*(1-center), oy = -2*step*(1-center)
    let (a,b,h,l) = path(t)
    let x = a*step*open-5*step*center, y = b*step*open+2*step*center
    let diameter = (tall ? 372.0:355.0)*(1-open)+(tall ? 202:216)*open
    field(t,ox,oy)
    if t>0.6 && t<2.39 {
        let dotRadius = (tall ? 24.0:28.0)*out(0.6,0.788,t)*(1+0.16*bell(t,0.74,0.05)+0.09*sin((t-0.74)*12))*(1-smooth(2.286,2.39,t))
        disk(ox,oy,dotRadius,blue)
        for pulse in [0.685,1.38,2.035] {ping(ox,oy,tall ? 24:28,(t-pulse)/0.54)}
    }
    if t>0.96 && t<2.76 {
        for i in 0..<4 {
            let count = Int(abs(xx[i+1]-xx[i])+abs(yy[i+1]-yy[i]))
            for k in 0..<count {
                let f = Double(k)/Double(count)
                let born = times[i]+(times[i+1]-times[i])*f+0.085
                let age = t-born
                let s = pitch*1.04*smooth(0,0.082,age)*(1-smooth(0.21,0.48,age))*(1-smooth(2.44,2.62,t))
                if s<1 {continue}
                let px = (xx[i]+f*(xx[i+1]-xx[i]))*step-5*step*center
                let py = (yy[i]+f*(yy[i+1]-yy[i]))*step+2*step*center
                tile(px,py,s,s*0.28,ice)
            }
        }
    }
    character(t,x,y,diameter,h,l)
}
let stdoutFile = FileHandle.standardOutput
let frames = CommandLine.arguments.count>2 ? CommandLine.arguments.dropFirst(2).compactMap{Int($0)} : Array(0..<330)
for frame in frames {
    autoreleasepool {
        draw(Double(frame)/60)
        stdoutFile.write(Data(bytesNoCopy:c.data!,count:Int(W*H)*4,deallocator:.none))
    }
}
