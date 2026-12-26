import Foundation

/// Discovery only. These entries are not installed skills, are never exposed
/// to a model as tools and must not collect credentials until an adapter exists.
public enum DomesticServiceDirectory {
    public struct Entry: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let symbol: String
        public let summary: String
        public let requirements: String
        public let portal: URL
        public var directoryCategory: SkillDirectoryCategory {
            switch id {
            case "wechat": .communication
            case "alipay", "jd", "pinduoduo": .shopping
            case "meituan", "dianping", "eleme": .localLife
            case "didi", "ctrip", "rail": .mapsTravel
            case "sf": .logistics
            case "xiaohongshu", "bilibili", "weibo": .socialContent
            case "qqmusic", "neteasemusic": .music
            default: .other
            }
        }
        /// Existing AppLinks executor capabilities; not a new independent skill.
        public var existingAccess: String? {
            switch id {
            case "wechat", "alipay": "无需配置第三方 API；启用内置「其他 App 与链接」并安装对应 App 后，可以打开 App 或扫一扫，由你在 App 内完成操作。"
            case "xiaohongshu", "bilibili": "无需配置第三方 API；启用内置「其他 App 与链接」并安装对应 App 后，可以打开 App 或进入站内搜索；iTalk 不读取搜索结果。"
            case "jd", "pinduoduo", "meituan", "dianping", "eleme", "didi", "ctrip", "weibo", "qqmusic", "neteasemusic": "无需配置第三方 API；启用内置「其他 App 与链接」并安装对应 App 后，可以让 iTalk 打开该 App；不能读取其业务数据或代替你操作。"
            case "sf": "目前可配置同一分类下的快递100技能，查询其支持的顺丰运单；无需等待顺丰直连接口。"
            case "rail": "可以打开官方站点查看车次，但 iTalk 目前没有铁路余票查询或订票接口。"
            default: nil
            }
        }
        fileprivate init(_ id: String, _ name: String, _ symbol: String, _ summary: String, _ requirements: String, _ portal: String) {
            self.id = id; self.name = name; self.symbol = symbol; self.summary = summary
            self.requirements = requirements; self.portal = URL(string: portal)!
        }
    }
    public static let pending: [Entry] = [
        .init("wechat", "微信", "message", "开放平台登录、分享", "需开放平台应用审核与对应能力授权，不提供个人聊天记录 API。", "https://open.weixin.qq.com/"),
        .init("alipay", "支付宝", "creditcard", "授权及商户支付能力", "需申请相应应用和商户资质；不会代替用户付款。", "https://open.alipay.com/"),
        .init("meituan", "美团", "storefront", "商户与本地生活合作接口", "需按业务申请开放平台或合作伙伴权限。", "https://open.meituan.com/"),
        .init("dianping", "大众点评", "fork.knife", "商户与点评合作能力", "需核对可授权的数据范围，不能保证开放公众点评数据。", "https://open.meituan.com/"),
        .init("eleme", "饿了么", "takeoutbag.and.cup.and.straw", "餐饮商家与配送接口", "需平台合作、应用审核及业务授权。", "https://open.ele.me/"),
        .init("didi", "滴滴出行", "car", "出行合作能力", "需官方合作与账号授权；不承诺个人打车接口。", "https://www.didiglobal.com/"),
        .init("jd", "京东", "bag", "京东联盟商品查询", "需联盟账户、应用权限与现行签名协议适配。", "https://union.jd.com/"),
        .init("pinduoduo", "拼多多", "cart", "多多进宝商品查询", "需开放平台应用与对应商品权限、签名适配。", "https://open.pinduoduo.com/"),
        .init("sf", "顺丰直连", "shippingbox", "独立物流服务", "需顺丰开放平台授权；现已可通过快递100查询受支持的顺丰运单。", "https://open.sf-express.com/"),
        .init("ctrip", "携程", "airplane", "旅行与酒店合作接口", "需合作资质和对应接口合同。", "https://www.ctrip.com/"),
        .init("rail", "铁路12306", "train.side.front.car", "铁路出行", "未确认面向普通个人开发者的正式余票或订票接口，仅提供官方站点。", "https://www.12306.cn/"),
        .init("xiaohongshu", "小红书", "book", "内容及电商开放能力", "需官方应用审核与权限，不承诺全站搜索。", "https://open.xiaohongshu.com/"),
        .init("bilibili", "哔哩哔哩", "play.rectangle", "授权账号内容能力", "需开放平台应用与用户授权，不使用非官方私有接口。", "https://openhome.bilibili.com/"),
        .init("qqmusic", "QQ音乐", "music.note", "音乐合作能力", "需官方合作与版权授权；现有 App 跳转不等于曲库 API。", "https://y.qq.com/"),
        .init("neteasemusic", "网易云音乐", "music.note", "音乐合作能力", "需官方合作与版权授权；不使用非官方私有 API。", "https://music.163.com/"),
        .init("weibo", "微博", "text.bubble", "授权账号与公开内容能力", "需应用审核及对应授权权限。", "https://open.weibo.com/")
    ]
}
