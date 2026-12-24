import Foundation

public struct Website: Sendable, Equatable {
    public let name: String
    public let address: String
    /// Everything before the search words; nil when the site has no usable search address.
    let searchPrefix: String?

    public func searchAddress(for words: String) -> String? {
        guard let searchPrefix else { return nil }
        // `&`, `+`, `/` and `#` would change the meaning of the address.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return words.addingPercentEncoding(withAllowedCharacters: allowed).map { searchPrefix + $0 }
    }
}

/// Well-known sites by the names people use. Many of them are thought of as apps that are usually
/// not installed on a Mac.
public enum WebsiteCatalog {
    /// Reachable with and without a proxy, which not every search engine is.
    static let defaultSearch = Website(name: "必应", address: "https://www.bing.com", searchPrefix: "https://www.bing.com/search?q=")

    private static let sites: [String: Website] = {
        let table: [(names: [String], address: String, search: String?)] = [
            (["哔哩哔哩", "B站", "bilibili", "哔站", "小破站"], "https://www.bilibili.com", "https://search.bilibili.com/all?keyword="),
            (["抖音", "douyin"], "https://www.douyin.com", "https://www.douyin.com/search/"),
            (["小红书", "xiaohongshu"], "https://www.xiaohongshu.com", "https://www.xiaohongshu.com/search_result?keyword="),
            (["微博", "新浪微博", "weibo"], "https://weibo.com", "https://s.weibo.com/weibo?q="),
            (["知乎", "zhihu"], "https://www.zhihu.com", "https://www.zhihu.com/search?type=content&q="),
            (["豆瓣", "douban"], "https://www.douban.com", "https://www.douban.com/search?q="),
            (["快手"], "https://www.kuaishou.com", nil),
            (["贴吧", "百度贴吧"], "https://tieba.baidu.com", nil),
            (["爱奇艺"], "https://www.iqiyi.com", nil),
            (["腾讯视频"], "https://v.qq.com", nil),
            (["优酷", "优酷视频"], "https://www.youku.com", nil),
            (["芒果TV"], "https://www.mgtv.com", nil),
            (["斗鱼", "斗鱼直播"], "https://www.douyu.com", nil),
            (["虎牙", "虎牙直播"], "https://www.huya.com", nil),
            (["网易云音乐", "网易云"], "https://music.163.com", nil),
            (["QQ音乐"], "https://y.qq.com", nil),
            (["淘宝", "taobao"], "https://www.taobao.com", "https://s.taobao.com/search?q="),
            (["天猫", "tmall"], "https://www.tmall.com", nil),
            (["京东", "jd"], "https://www.jd.com", "https://search.jd.com/Search?keyword="),
            (["拼多多"], "https://www.pinduoduo.com", nil),
            (["美团"], "https://www.meituan.com", nil),
            (["大众点评"], "https://www.dianping.com", nil),
            (["携程"], "https://www.ctrip.com", nil),
            (["12306", "铁路12306"], "https://www.12306.cn", nil),
            (["闲鱼"], "https://www.goofish.com", "https://www.goofish.com/search?q="),
            (["百度", "baidu"], "https://www.baidu.com", "https://www.baidu.com/s?wd="),
            (["谷歌", "谷歌搜索", "google"], "https://www.google.com", "https://www.google.com/search?q="),
            (["必应", "bing"], "https://www.bing.com", "https://www.bing.com/search?q="),
            (["维基百科", "wikipedia"], "https://zh.wikipedia.org", "https://zh.wikipedia.org/w/index.php?search="),
            (["百度地图"], "https://map.baidu.com", nil),
            (["高德地图", "高德"], "https://www.amap.com", nil),
            (["百度网盘"], "https://pan.baidu.com", nil),
            (["阿里云盘"], "https://www.alipan.com", nil),
            (["QQ邮箱"], "https://mail.qq.com", nil),
            (["163邮箱", "网易邮箱"], "https://mail.163.com", nil),
            (["Gmail", "谷歌邮箱"], "https://mail.google.com", nil),
            (["飞书"], "https://www.feishu.cn", nil),
            (["语雀"], "https://www.yuque.com", nil),
            (["CSDN"], "https://www.csdn.net", nil),
            (["掘金"], "https://juejin.cn", nil),
            (["GitHub"], "https://github.com", "https://github.com/search?q="),
            (["Stack Overflow"], "https://stackoverflow.com", "https://stackoverflow.com/search?q="),
            (["YouTube", "油管"], "https://www.youtube.com", "https://www.youtube.com/results?search_query="),
            (["推特", "Twitter"], "https://x.com", "https://x.com/search?q="),
            (["Instagram"], "https://www.instagram.com", nil),
            (["Facebook", "脸书"], "https://www.facebook.com", nil),
            (["Reddit"], "https://www.reddit.com", "https://www.reddit.com/search/?q="),
            (["Netflix", "奈飞", "网飞"], "https://www.netflix.com", nil),
            (["Spotify"], "https://open.spotify.com", nil),
            (["亚马逊", "Amazon"], "https://www.amazon.com", "https://www.amazon.com/s?k="),
            (["ChatGPT"], "https://chatgpt.com", nil),
            (["Claude"], "https://claude.ai", nil),
            (["Gemini"], "https://gemini.google.com", nil),
            (["豆包"], "https://www.doubao.com", nil),
            (["DeepSeek", "深度求索"], "https://chat.deepseek.com", nil),
            (["Kimi"], "https://www.kimi.com", nil),
            (["通义千问", "千问"], "https://www.tongyi.com", nil),
            (["Notion"], "https://www.notion.so", nil),
            (["Figma"], "https://www.figma.com", nil)
        ]
        var result: [String: Website] = [:]
        for row in table {
            let site = Website(name: row.names[0], address: row.address, searchPrefix: row.search)
            for name in row.names { result[AppCatalog.normalize(name)] = site }
        }
        return result
    }()

    public static func find(_ name: String) -> Website? {
        sites[AppCatalog.normalize(name)]
    }
}
