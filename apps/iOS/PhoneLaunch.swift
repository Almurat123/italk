#if ITALK_SOLO
import Foundation

// IT-1222-EMBED (PhoneControl.swift). No launch ticket or shared keychain.
enum PhoneLaunch {
    // IT-1222-SOLO (PhoneControl.swift). Geometry is local to the phone.
    // Callers can select a fresh row, never supply screen coordinates.
    struct Control: Codable, Equatable {
        let kind, label, id: String
        let x, y, w, h: Double
        let blank, enabled, focused, selected: Bool
        var key: String { String((id.isEmpty ? (label.isEmpty ? kind : label) : id).prefix(120)) }
        func move(_ action:String,text:String?,size:CGSize) -> (Double,Double,Double,Double)? {
            guard enabled, size.width>0,size.height>size.width,w>=5,h>=5 else {return nil}
            let cx=(x+w/2)/size.width, cy=(y+h/2)/size.height
            guard (0.01...0.99).contains(cx), (0.055...0.955).contains(cy) else {return nil}
            if action=="type" {
                guard focused,blank,["searchField","textField","textView"].contains(kind),
                      let text,(1...200).contains(text.utf8.count),text.utf8.allSatisfy({(32...126).contains($0)}) else {return nil}
                return (cx,cy,cx,cy)
            }
            guard text == nil || text == "" else {return nil}
            if action=="tap" {
                guard ["button","switch","link","cell","searchField","textField","textView"].contains(kind),
                      !id.isEmpty || !label.isEmpty else {return nil}
                return (cx,cy,cx,cy)
            }
            guard kind=="scrollView" else {return nil}
            let dx=min(0.22,w/size.width*0.3),dy=min(0.22,h/size.height*0.3)
            switch action {
            case "swipeDown": return (cx,cy-dy,cx,cy+dy)
            case "swipeUp": return (cx,cy+dy,cx,cy-dy)
            case "swipeLeft": return (cx+dx,cy,cx-dx,cy)
            case "swipeRight": return (cx-dx,cy,cx+dx,cy)
            default:return nil
            }
        }
    }
    static func validControls(_ rows:[Control],size:CGSize) -> [Control]? {
        let denied=["密码","验证码","口令","支付","转账","付款","授权","删除","提交","发送","下单","登录","同意",
                    "passcode","password","verificationcode","securitycode","creditcard","signin","login","onetimecode",
                    "payment","send","purchase","checkout","transfer","confirm","delete","subscribe","authorize","allow","submit"]
        guard !rows.isEmpty,rows.count<=420,rows.allSatisfy({ row in
            let name=(row.label+" "+row.id).lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
            return !denied.contains(where:name.contains)
        }) else {return nil}
        let filtered=rows.filter { $0.w>0 && $0.h>0 && $0.x>=0 && $0.y>=0 &&
            $0.x+$0.w <= size.width+1 && $0.y+$0.h <= size.height+1 }
        return filtered.isEmpty ? nil : Array(filtered.prefix(80))
    }
    static let idle: Duration = .seconds(90)
    static let maximum: Duration = .seconds(600)
    static func deadline(now: ContinuousClock.Instant, limit: ContinuousClock.Instant) -> ContinuousClock.Instant {
        min(limit, now + idle)
    }
    static let systemApps = ["com.apple.calculator", "com.apple.weather", "com.apple.Maps",
                             "com.apple.Translate", "com.apple.mobiletimer", "com.apple.Music"]
    static func accepts(_ targets: [String]) -> Bool {
        (1...16).contains(targets.count) && Set(targets).count == targets.count && targets.allSatisfy { id in
            let lower = id.lowercased()
            return systemApps.contains(id) ||
                (id.count <= 180 && id.range(of: #"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil &&
                 !lower.hasPrefix("com.apple.") && !lower.hasPrefix("com.italk.") &&
                 !["password","authenticator","wallet","bank","payment","alipay","paylite","keychain"].contains(where: lower.contains))
        }
    }
}
#endif
