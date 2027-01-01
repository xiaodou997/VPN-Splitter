// SPDX-License-Identifier: MIT
// Selected V2Fly domain-list-community data. See third-party/geosite/LICENSE.reference.
import Foundation

/// IDs are immutable across app upgrades. Never broaden an existing saved group.
public struct GeoSite: Identifiable, Sendable {
    public let id: String
    private let title: String
    public let suffixes: Set<String>
    public let exact: Set<String>
    public var name: String { SplitLanguage.current.text(title) }
    public var patterns: [String] { suffixes.sorted().map { "*." + $0 } + exact.sorted() }

    func coversSuffix(_ name: String) -> Bool {
        suffixes.contains { name == $0 || name.hasSuffix("." + $0) }
    }

    private init(_ id: String, _ title: String, _ suffixes: Set<String>, exact: Set<String> = []) {
        self.id = id
        self.title = title
        self.suffixes = suffixes
        self.exact = exact
    }

    private static let domestic: [GeoSite] = [
        .init("bilibili-v1", "哔哩哔哩", [
            "bilibili.com", "bilibili.cn", "b23.tv", "biliapi.com", "biliapi.net", "acgvideo.com",
            "biliimg.com", "bilivideo.cn", "bilivideo.com", "bilivideo.net", "hdslb.com", "hdslb.org",
            "bilicdn1.com", "bilicdn2.com", "bilicdn3.com", "bilicdn4.com", "bilicdn5.com"
        ], exact: ["upos-hz-mirrorakam.akamaized.net"]),
        .init("douyin-v1", "抖音", ["douyin.com", "douyincdn.com", "douyinpic.com", "douyinvod.com", "douyinfe.com", "amemv.com"]),
        .init("xiaohongshu-v1", "小红书", ["xiaohongshu.com", "xhscdn.com", "xhscdn.net", "xhslink.com", "xhsrcdn.com"]),
        .init("iqiyi-v1", "爱奇艺", ["iqiyi.com", "iqiyipic.com", "qiyi.com", "qiyipic.com"]),
        .init("youku-v1", "优酷", ["youku.com", "ykimg.com", "soku.com", "tudou.com"], exact: ["ykimg.alicdn.com"]),
        .init("kuaishou-v1", "快手", ["kuaishou.com", "kuaishou.cn", "gifshow.com", "kwimgs.com", "kwaicdn.com"]),
        .init("tencent-v1", "腾讯常用服务", ["qq.com", "wechat.com", "weixin.com", "gtimg.com", "gtimg.cn", "qpic.cn", "qlogo.cn", "qqmusic.com"]),
        .init("shopping-v1", "淘宝和天猫", ["taobao.com", "taobao.net", "tmall.com", "tbcdn.cn"]),
        .init("jd-v1", "京东", ["jd.com", "jd.cn", "jd.com.cn", "360buyimg.com", "360buy.com"]),
        .init("zhihu-v1", "知乎", ["zhihu.com", "zhimg.com", "vzuu.com"]),
        .init("douban-v1", "豆瓣", ["douban.com", "doubanio.com"]),
        .init("weibo-v1", "微博", ["weibo.com", "weibo.cn", "sinaimg.cn", "sinaimg.com"]),
        .init("baidu-v1", "百度", ["baidu.com", "baidu.cn", "baidustatic.com", "baidupcs.com"]),
        .init("music-v1", "网易云音乐", ["music.163.com", "music.126.net"])
    ]

    public static let all: [GeoSite] = [
        .init("cn-selected-v1", "中国大陆常用网站（精选）", Set(domestic.flatMap(\.suffixes)), exact: Set(domestic.flatMap(\.exact)))
    ] + domestic + [
        .init("openai-v1", "OpenAI", ["openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com", "sora.com"]),
        .init("google-v1", "Google", ["google.com", "googleapis.com", "googleusercontent.com", "gstatic.com"])
    ]
    /// Exclude the multi-service collection. Ambiguous names cannot associate two sites.
    public static func service(for host: String) -> GeoSite? {
        let matches = all.filter { $0.id != "cn-selected-v1" && ($0.exact.contains(host) || $0.coversSuffix(host)) }
        return matches.count == 1 ? matches.first : nil
    }

    public static func find(_ id: String) -> GeoSite? { all.first { $0.id == id } }
}
