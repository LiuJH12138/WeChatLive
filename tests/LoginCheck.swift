import Foundation
import Vision

// Only booleans leave this test. No printed text, images or barcode decoding.
@main struct Check {
    static func main() throws {
        let session = LocalStream()
        session.onClose = { print("disconnected"); exit(2) }
        session.onFrame = { packet in
            guard let img = packet.image else { return }
            session.end()
            let icons = Markers.present(img)
            print("finderMarks=\(icons)")
            if CommandLine.arguments.contains("--markers") { exit(icons ? 0 : 1) }
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            do {
                let area = img.cropping(to: CGRect(x: 378, y: 145, width: 364, height: 450)) ?? img
                try VNImageRequestHandler(cgImage: area, options: [:]).perform([request])
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                    .joined().lowercased().filter { !$0.isWhitespace }
                let brand = ["微信", "wechat", "weixin"].contains { text.contains($0) }
                let login = ["扫码", "扫描", "二维码", "登录", "登陆", "login", "scan", "qrcode", "signin"].contains { text.contains($0) }
                let network = ["无网络", "网络连接", "检查网络", "连接网络", "网络不可", "无法连接", "断网", "请连接", "network", "internet", "offline", "connection"].contains { text.contains($0) }
                let refresh = ["刷新", "重试", "重新", "retry", "refresh", "reload"].contains { text.contains($0) }
                print("networkHint=\(network) refreshHint=\(refresh)")
                let error = network || ["异常", "失败", "网络错误", "出错", "重试", "过期", "expired", "failed"].contains { text.contains($0) }
                print("frame=\(img.width)x\(img.height) wechat=\(brand) loginPrompt=\(login) errorOrExpired=\(error)")
                exit(icons && login && !error ? 0 : 1)
            } catch { print("local OCR unavailable"); exit(2) }
        }
        try session.start(readOnly: true, launcher: URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("wxlive"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { session.end(); exit(3) }
        dispatchMain()
    }
}
