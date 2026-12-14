import CoreGraphics

// Detect three square finder marks only. Never sample a payload grid or decode a barcode.
enum Markers {
    static func present(_ input:CGImage) -> Bool {
        let w=input.width, h=input.height
        guard w>100, h>100, w<=1120, h<=736 else { return false }
        var buf = [UInt8](repeating:255,count:w*h)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data:raw.baseAddress,width:w,height:h,bitsPerComponent:8,
                                      bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else { return false }
            ctx.draw(input,in:CGRect(x:0,y:0,width:w,height:h))
            return true
        }
        guard ok else { return false }
        func dark(_ x:Int,_ y:Int)->Bool { buf[y*w+x]<128 }
        var centers = [(Int,Int,Double)]()
        for y in 22..<(h-22) {
            var starts=[0]
            for x in 1..<w {
                if dark(x,y)==dark(x-1,y) { continue }
                starts.append(x)
                let n=starts.count
                if dark(x,y) || n<6 { continue }
                let a=starts[n-6], span=x-a
                if span<12 || span>40 || a<5 || x>w-5 {continue}
                let u=Double(span)/7
                let cx=a+span/2
                var fits=true
                for i in -3...3 {
                    let t=Int((Double(i)*u).rounded())
                    let expected = abs(i) != 2
                    if dark(cx+t,y) != expected || dark(cx,y+t) != expected ||
                        dark(cx+t,y+t) != expected || dark(cx-t,y+t) != expected {
                        fits=false;break
                    }
                }
                if fits && !centers.contains(where:{abs($0.0-cx)<6 && abs($0.1-y)<6}) {centers.append((cx,y,u))}
                if centers.count>100 {return false}
            }
        }
        for (x,y,u) in centers {
            for (r,t,v) in centers where r-x>65 && r-x<280 && abs(y-t)<5 && abs(u-v)<1 {
                if centers.contains(where:{ abs($0.0-x)<5 && abs(abs($0.1-y)-(r-x))<6 && abs($0.2-u)<1 }) {return true}
            }
        }
        return false
    }
}
