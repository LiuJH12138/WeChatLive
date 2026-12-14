import AppKit

@main struct Tests {
    static func main() {
        var page = PageSelection()
        page.reset(query:"明细",count:3)
        page.toggle(1)
        assert(page.checked == IndexSet(integer:1))
        page.toggleAll()
        assert(page.checked == IndexSet(integersIn:0..<3))
        page.toggleAll()
        assert(page.checked.isEmpty)
        page.toggle(1)
        page.searchEdited("月报")
        page.toggleAll()
        assert(page.checked.isEmpty && page.needsSearch)
        page.reset(query:"明细",count:2)
        page.toggle(2)
        assert(page.checked.isEmpty)
        page.toggleAll()
        page.remove(0)
        assert(page.checked == IndexSet(integer:1))
        page.reset(query:"明细",count:1)
        assert(page.checked.isEmpty)
        print("PASS  page selection, changed query and partial retry")

        let wide = NSRect(x:0,y:0,width:920,height:368)
        let tall = NSRect(x:0,y:0,width:560,height:768)
        for box in [wide,tall] {
            let r = Mapping.area(box)
            assert(r.width == 560 && r.height == 368)
            assert(Mapping.point(NSPoint(x:r.minX,y:r.minY),box)! == (0,0))
            assert(Mapping.point(NSPoint(x:r.midX,y:r.midY),box)! == (560,368))
            assert(Mapping.point(NSPoint(x:r.maxX-0.1,y:r.maxY-0.1),box)! == (1119,735))
            assert(Mapping.point(NSPoint(x:r.maxX,y:r.maxY),box) == nil)
            assert(Mapping.point(NSPoint(x:1,y:1),box) == nil)
        }
        for s in ["", "hi\n9 Q", "a\r", "b\u{2028}", "a\u{0}", String(repeating:"测",count:161)] {
            assert(Mapping.draft(s) == nil)
        }
        assert(Mapping.draft("测试 abc") == "T 测试 abc")
        for bytes in [[UInt8](), [UInt8](repeating:0,count:20), [87,76,88,52,255,255,255,255]+[UInt8](repeating:0,count:12),
                      [87,76,88,52,1]+[UInt8](repeating:0,count:16)] {
            let pipe = Pipe()
            pipe.fileHandleForWriting.write(Data(bytes))
            pipe.fileHandleForWriting.closeFile()
            assert(Packet.read(from:pipe.fileHandleForReading) == nil)
        }
        let ctx = CGContext(data:nil,width:240,height:240,bitsPerComponent:8,bytesPerRow:240,
                            space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0)!
        ctx.setFillColor(gray:1,alpha:1)
        ctx.fill(CGRect(x:0,y:0,width:240,height:240))
        for i in 0..<3 {
            let x = i==1 ? 186 : 30
            let y = i==2 ? 186 : 30
            for j in 0...2 {
                ctx.setFillColor(gray:j==1 ? 1:0,alpha:1)
                ctx.fill(CGRect(x:x+j*3,y:y+j*3,width:21-6*j,height:21-6*j))
            }
            assert(Markers.present(ctx.makeImage()!) == (i==2))
        }
        print("PASS  finder marks")
        print("PASS  viewport, draft boundaries, malformed and truncated frames")
    }
}
