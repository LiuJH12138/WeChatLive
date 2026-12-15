import AppKit
import CryptoKit


enum Pairing {
    static let deviceIP = "10.213.46.2"
    static let portRange = 49152...65535

    static func privateIP(_ s:String) -> Bool {
        let parts=s.split(separator:".").compactMap {UInt8($0)}
        guard parts.count==4,parts.map(String.init).joined(separator:".")==s else {return false}
        return parts[0]==10 || (parts[0]==172 && (16...31).contains(parts[1])) || (parts[0]==192 && parts[1]==168)
    }

    static func profile(secret:Data, peer:String, target:String, host:String, port:Int) -> Data? {
        guard secret.count==32, let key=Data(base64Encoded:peer),key.count==32,
              peer==key.base64EncodedString(),key.contains(where:{$0 != 0}),
              privateIP(target), privateIP(host), Set([target,host,deviceIP]).count==3,
              portRange.contains(port) else {return nil}
        var raw=secret
        raw[0] &= 248; raw[31] &= 127; raw[31] |= 64
        return Data("""
        [Interface]
        PrivateKey = \(raw.base64EncodedString())
        Address = \(deviceIP)/32
        MTU = 1280

        [Peer]
        PublicKey = \(peer)
        Endpoint = \(host):\(port)
        AllowedIPs = \(target)/32
        PersistentKeepalive = 15

        """.utf8)
    }

    static func matchedContainer(inspectOutput:String, image:String, session:String) -> String? {
        guard !image.isEmpty, !session.isEmpty else {return nil}
        let parts=inspectOutput.trimmingCharacters(in:.whitespacesAndNewlines).split(separator:" ").map(String.init)
        guard parts.count==4, parts[0]==image, parts[1]=="1", parts[2]==session else {return nil}
        let cid=parts[3]
        guard cid.count==64, cid.unicodeScalars.allSatisfy({($0.value>=48 && $0.value<=57) || ($0.value>=97 && $0.value<=102)}) else {return nil}
        return cid
    }

    static func qr(_ profile:Data) -> NSImage? {
        let tool=Process(), source=Pipe(), result=Pipe()
        tool.executableURL=URL(fileURLWithPath:"/usr/local/bin/qrencode")
        tool.arguments=["-o","-","-t","PNG","-l","M","-s","5","-m","5"]
        tool.standardInput=source
        tool.standardOutput=result
        tool.standardError=FileHandle.nullDevice
        do {
            try tool.run()
            try source.fileHandleForWriting.write(contentsOf:profile)
            try source.fileHandleForWriting.close()
            let png=result.fileHandleForReading.readDataToEndOfFile()
            tool.waitUntilExit()
            guard tool.terminationStatus==0,let bitmap=NSBitmapImageRep(data:png),
                  let cg=bitmap.cgImage, cg.width<=424, cg.height==cg.width else {return nil}
            return NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height))
        } catch {return nil}
    }
}

@main final class PairWindow:NSObject,NSApplicationDelegate,NSWindowDelegate {
    private let appTitle="微信记录迁移"
    private var window:NSWindow!
    private let state=NSTextField(labelWithString:"正在准备本机配对…")
    private let guide=NSTextField(wrappingLabelWithString:"")
    private let counters=NSTextField(labelWithString:"")
    private let code=NSImageView()
    private let stop=NSButton(title:"停止并退出",target:nil,action:nil)
    private let proc=Process()
    private let input=Pipe(),output=Pipe()
    private var secret:Data?
    private var host="",target="",imageID=""
    private let sessionID=UUID().uuidString.lowercased()
    private var launched=false,cleaned=false
    private let cleanupLock=NSLock()
    private let port=Int.random(in:Pairing.portRange)
    private var paired=false,closing=false,ended=false
    private var timer:Timer?
    private let deadline=Date().addingTimeInterval(3600)
    private var lastTick=Date()
    private var ready=false
    private var offline=false
    private var ticks=0
    private func report(_ event:String){
        if offline {FileHandle.standardError.write(Data((event+"\n").utf8))}
    }

    static func main(){
        if CommandLine.arguments.contains("--check") {selfCheck();return}
        signal(SIGPIPE,SIG_IGN)
        let app=NSApplication.shared
        let ctrl=PairWindow()
        app.setActivationPolicy(.regular)
        app.delegate=ctrl
        withExtendedLifetime(ctrl){ app.run() }
    }

    static func selfCheck(){
        let a=Curve25519.KeyAgreement.PrivateKey()
        let b=Curve25519.KeyAgreement.PrivateKey()
        let peer=b.publicKey.rawRepresentation.base64EncodedString()
        guard let config=Pairing.profile(secret:a.rawRepresentation,peer:peer,target:"172.17.123.45",host:"192.168.1.30",port:51821),
              let s=String(data:config,encoding:.utf8),s.contains("AllowedIPs = 172.17.123.45/32\n"),
              !s.contains("0.0.0.0/0"),!s.contains("DNS ="),let image=Pairing.qr(config),
              image.size.width>250, image.size.width<=424 else {exit(1)}
        for t in ["1.1.1.1","127.0.0.1","172.17.123.45/24",Pairing.deviceIP,"192.168.1.30","::1"] {
            if Pairing.profile(secret:a.rawRepresentation,peer:peer,target:t,host:"192.168.1.30",port:51821) != nil {exit(2)}
        }
        let lines=s.split(separator:"\n")
        guard let keyLine=lines.first(where:{$0.hasPrefix("PrivateKey = ")}),
            let key=Data(base64Encoded:String(keyLine.dropFirst("PrivateKey = ".count))),
            let restored=try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation:key),
            restored.publicKey.rawRepresentation==a.publicKey.rawRepresentation else {exit(3)}
        let img="sha256:"+String(repeating:"a",count:64)
        let cid=String(repeating:"b",count:64)
        let sid="11111111-2222-3333-4444-555555555555"
        guard Pairing.matchedContainer(inspectOutput:"\(img) 1 \(sid) \(cid)\n",image:img,session:sid)==cid,
              Pairing.matchedContainer(inspectOutput:"\(img) 1 other-session \(cid)\n",image:img,session:sid)==nil,
              Pairing.matchedContainer(inspectOutput:"sha256:\(String(repeating:"c",count:64)) 1 \(sid) \(cid)\n",image:img,session:sid)==nil,
              Pairing.matchedContainer(inspectOutput:"\(img) 1 \(sid) short\n",image:img,session:sid)==nil else {exit(4)}
        print("PASS Android configuration, QR rendering, single host route, key pairing, invalid addresses")
    }

    func applicationDidFinishLaunching(_ note:Notification){
        let argv=CommandLine.arguments
        offline=argv.count==5 && argv[1]=="--offline"
        guard argv.count==5,(offline || argv[1]=="--pair"),Pairing.privateIP(argv[2]),Pairing.privateIP(argv[3]),
              argv[2] != argv[3],argv[4].range(of:"^sha256:[a-f0-9]{64}$",options:.regularExpression) != nil else {
            NSApp.terminate(nil);return
        }
        host=argv[2];target=argv[3]
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:498,height:652),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.title=appTitle
        window.isReleasedWhenClosed=false
        window.isRestorable=false
        window.sharingType = .none
        window.delegate=self
        state.font = .systemFont(ofSize:19,weight:.semibold)
        guide.font = .systemFont(ofSize:14)
        guide.alignment = .center
        guide.maximumNumberOfLines=3
        guide.preferredMaxLayoutWidth=449
        counters.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
        counters.textColor = .secondaryLabelColor
        code.imageScaling = .scaleNone
        code.wantsLayer=true
        code.layer?.backgroundColor=NSColor.white.cgColor
        code.layer?.cornerRadius=13
        code.setAccessibilityLabel("临时配对码，仅限本人手机")
        stop.bezelStyle = .rounded
        stop.target=self;stop.action = #selector(closeSession)
        let stack=NSStackView(views:[state,guide,code,counters,stop])
        stack.alignment = .centerX;stack.orientation = .vertical;stack.spacing=14
        stack.translatesAutoresizingMaskIntoConstraints=false
        let content=window.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo:content.centerXAnchor),stack.centerYAnchor.constraint(equalTo:content.centerYAnchor),
            guide.widthAnchor.constraint(equalToConstant:450),guide.heightAnchor.constraint(equalToConstant:50),
            code.widthAnchor.constraint(equalToConstant:424),code.heightAnchor.constraint(equalToConstant:424)])
        window.center()
        if !offline {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps:true)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(closeSession),name:NSWorkspace.willSleepNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(closeSession),name:NSWorkspace.sessionDidResignActiveNotification,object:nil)
        start(argv[4])
    }

    private func start(_ image:String){
        imageID=image
        let mobile=Curve25519.KeyAgreement.PrivateKey()
        secret=mobile.rawRepresentation
        proc.executableURL=URL(fileURLWithPath:"/usr/local/bin/docker")
        proc.arguments=["--context","desktop-linux","run","--rm","--pull=never","-i","--init",
            "--name","wxwindowkit-transfer-temp","--label","local.wxwindowkit.transfer=1",
            "--label","local.wxwindowkit.transfer.session=\(sessionID)",
            "--network","bridge","--publish","\(host):\(port):51820/udp","--log-driver=none",
            "--cap-drop=ALL","--security-opt","no-new-privileges","--read-only","--memory=256m","--cpus=2",
            "--pids-limit=96","--env","GOMAXPROCS=2",image,target]
        if offline {
            proc.arguments=["--context","desktop-linux","run","--rm","--pull=never","-i","--init",
                "--name","wxwindowkit-transfer-offline-test","--network=none","--log-driver=none",
                "--cap-drop=ALL","--security-opt","no-new-privileges","--read-only","--memory=256m",
                "--cpus=2","--pids-limit=96","--env","GOMAXPROCS=2",image,"172.17.123.45"]
        }
        proc.standardInput=input;proc.standardOutput=output;proc.standardError=FileHandle.nullDevice
        do {
            try proc.run()
            launched=true
            lastTick=Date()
            report("started")
            try input.fileHandleForWriting.write(contentsOf:Data((mobile.publicKey.rawRepresentation.base64EncodedString()+"\n").utf8))
        } catch {finish("启动失败，请检查 Docker");return}
        timer=Timer.scheduledTimer(withTimeInterval:1,repeats:true){[weak self] _ in
            guard let self=self else {return}
            if Date()>self.deadline || Date().timeIntervalSince(self.lastTick)>45 {self.report("timeout");self.closeSession()}
        }
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            var pending=Data()
            let fd=output.fileHandleForReading.fileDescriptor
            var buffer=[UInt8](repeating:0,count:1024)
            while true {
                let count=Darwin.read(fd,&buffer,1024)
                if count<0 && errno==EINTR {continue}
                if count<=0 {break}
                pending.append(contentsOf:buffer.prefix(count))
                if pending.count>4096 { break }
                while let i=pending.firstIndex(of:10) {
                    let line=String(decoding:pending.prefix(upTo:i),as:UTF8.self)
                    pending.removeSubrange(...i)
                    DispatchQueue.main.async {self.consume(line)}
                }
            }
            DispatchQueue.main.async {self.finish(self.ready ? "临时连接已结束" : "未能建立本机入口")}
        }
    }

    private func consume(_ line:String) {
        if closing || ended {return}
        let a=line.split(separator:" ").map(String.init)
        if a.count==2,a[0]=="READY",let key=secret,
           let data=Pairing.profile(secret:key,peer:a[1],target:target,host:host,port:port),let qr=Pairing.qr(data) {
            report("QR render ok")
            ready=true;lastTick=Date()
            secret=nil;code.image=qr
            state.stringValue="请用手机配对"
            guide.stringValue="在 WireGuard 中点 ＋ → 扫描二维码，保存并开启。\n此码含临时密钥，请勿截图或分享。"
            return
        }
        guard ready,a.count==6,a[0]=="COUNTS",let opened=Int(a[1]),let active=Int(a[2]),let failed=Int(a[3]),let bytes=Int64(a[4]) else {report("bad message or render"); closeSession();return}
        ticks+=1
        if offline && (ticks==1 || ticks==24) {report("heartbeat \(ticks)")}
        if offline && ticks>=24 {closeSession();return}
        lastTick=Date()
        if a[5]=="true" && !paired {
            paired=true;code.image=nil;code.isHidden=true
            window.setContentSize(NSSize(width:498,height:222))
            window.center()
        }
        if paired {
            state.stringValue = active>0 ? "微信通道已接通" : (opened>0 ? "数据连接已结束，请核对微信" : "手机已配对，等待微信")
            guide.stringValue = failed>0 && opened==0 ? "尚未连上微信接收端，请核对微信是否已进入导入流程。" :
                "手机微信 → 设置 → 聊天记录管理 → 导入与导出 → 导出到电脑。先试文件传输助手，完成后关闭手机隧道。"
        }
        let left=max(0,Int(deadline.timeIntervalSinceNow))
        counters.stringValue=String(format:"剩余 %02d:%02d   ·   连接 %d   ·   双向 %.2f MiB   ·   未接通 %d",left/60,left%60,opened,Double(bytes)/1048576,failed)
    }

    private func releasePipe(){
        secret=nil;code.image=nil
        timer?.invalidate()
        try? input.fileHandleForWriting.close()
    }
    private func finish(_ reason:String){
        guard !ended else {return}
        ended=true
        report("exited after \(ticks) updates")
        releasePipe()
        if offline {
            // A failed docker run can close stdout before READY; never turn
            // this into a green test just because NSApplication terminated.
            guard ready && ticks>=24 && closing else { exit(1) }
            proc.waitUntilExit()
            exit(proc.terminationStatus==0 ? 0 : 1)
        }
        code.isHidden=true
        state.stringValue=reason
        guide.stringValue="请关闭并删除手机的临时 WireGuard 配置。原微信容器保持运行。"
        counters.stringValue=""
        stop.title="关闭"
        window.setContentSize(NSSize(width:498,height:222))
        if closing {NSApp.terminate(nil)}
    }
    private func runBounded(_ path:String, _ args:[String], timeout:TimeInterval, capture:Bool=false) -> (Int32, Data)? {
        final class OutputBox {
            private let lock=NSLock()
            private var data=Data()
            func set(_ value:Data) { lock.lock(); data=value; lock.unlock() }
            func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
        }
        let cmd=Process()
        let out=capture ? Pipe() : nil
        let done=DispatchSemaphore(value:0)
        cmd.executableURL=URL(fileURLWithPath:path)
        cmd.arguments=args
        cmd.standardInput=FileHandle.nullDevice
        cmd.standardOutput=out ?? FileHandle.nullDevice
        cmd.standardError=FileHandle.nullDevice
        let box=OutputBox()
        let readGroup=DispatchGroup()
        cmd.terminationHandler={ _ in done.signal() }
        guard (try? cmd.run()) != nil else {
            if let pipe=out {
                try? pipe.fileHandleForWriting.close()
                try? pipe.fileHandleForReading.close()
            }
            return nil
        }
        if let pipe=out {
            try? pipe.fileHandleForWriting.close()
            readGroup.enter()
            DispatchQueue.global(qos:.utility).async {
                let bytes=(try? pipe.fileHandleForReading.readToEnd()) ?? Data()
                box.set(bytes)
                try? pipe.fileHandleForReading.close()
                readGroup.leave()
            }
        }
        if done.wait(timeout:.now()+timeout) == .timedOut {
            if cmd.isRunning { cmd.terminate() }
            if let pipe=out { try? pipe.fileHandleForReading.close() }
            _ = done.wait(timeout:.now()+1)
            if out != nil { _ = readGroup.wait(timeout:.now()+1) }
            return nil
        }
        if let pipe=out {
            if readGroup.wait(timeout:.now()+1) == .timedOut {
                try? pipe.fileHandleForReading.close()
                _ = readGroup.wait(timeout:.now()+0.5)
                return nil
            }
        }
        return (cmd.terminationStatus, box.get())
    }
    private func stopRelayContainer(){
        guard !offline, launched, !imageID.isEmpty else {return}
        cleanupLock.lock()
        if cleaned { cleanupLock.unlock(); return }
        cleaned=true
        cleanupLock.unlock()
        guard let (status, data) = runBounded("/usr/local/bin/docker",
            ["--context","desktop-linux","container","inspect","wxwindowkit-transfer-temp",
             "--format","{{.Image}} {{index .Config.Labels \"local.wxwindowkit.transfer\"}} {{index .Config.Labels \"local.wxwindowkit.transfer.session\"}} {{.Id}}"],
            timeout:2.5, capture:true), status==0 else {return}
        let text=String(decoding:data,as:UTF8.self)
        guard let cid=Pairing.matchedContainer(inspectOutput:text,image:imageID,session:sessionID) else {return}
        _ = runBounded("/usr/local/bin/docker",["--context","desktop-linux","stop","--time","2",cid],timeout:4.5)
    }
    @objc private func closeSession(){
        guard !closing else {return}
        if ended {
            if !offline && launched {
                DispatchQueue.global(qos:.userInitiated).async {
                    self.stopRelayContainer()
                    DispatchQueue.main.async { NSApp.terminate(nil) }
                }
                return
            }
            NSApp.terminate(nil);return
        }
        closing=true
        state.stringValue="正在关闭临时连接…"
        releasePipe()
        DispatchQueue.main.asyncAfter(deadline:.now()+4){[self] in
            if offline {
                if proc.isRunning {proc.terminate()}
                exit(1)
            }
            DispatchQueue.global(qos:.userInitiated).async {
                self.stopRelayContainer()
                if self.proc.isRunning {self.proc.terminate()}
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        }
    }
    func windowShouldClose(_ sender:NSWindow)->Bool {closeSession();return false}
    func applicationWillTerminate(_ note:Notification){
        releasePipe()
        stopRelayContainer()
    }
}
