import SwiftUI
import Vision
import UIKit
import UserNotifications
import Photos
import Speech
import AVFoundation
import ImageIO
#if canImport(AppIntents)
import AppIntents
#endif

// MARK: - Model
struct Entry: Codable, Identifiable {
    var id = UUID()
    var amount: Double
    var note: String
    var source: String
    var category: String
    var date: Date
    var hash: String
    var isIncome: Bool = false
    var repayDay: Int? = nil
    var isRepay: Bool { category == "还款" }
}

func stableHash(_ s: String) -> String {
    var h: UInt64 = 5381
    for b in s.utf8 { h = (h &* 33) &+ UInt64(b) }
    return String(h)
}

// MARK: - Parser（App 内 Vision OCR 文本 / URL 文本共用）
struct Parser {
    static func parse(_ text: String, source: String) -> Entry? {
        let t = text.replacingOccurrences(of: ",", with: "")
        // 还款平台：前20借贷/月付 + 各银行信用卡，按平台分开提醒
        let platforms = ["抖音月付", "微信分付", "花呗", "借呗", "京东白条", "京东金条",
                         "美团月付", "美团借钱", "微粒贷", "度小满", "360借条", "安逸花",
                         "马上消费金融", "招联好期贷", "平安普惠", "拍拍贷", "宜人贷",
                         "好分期", "任性付", "携程借去花",
                         "招商银行", "工商银行", "建设银行", "农业银行", "中国银行",
                         "交通银行", "平安银行", "浦发银行", "兴业银行", "民生银行",
                         "光大银行", "中信银行", "华夏银行", "广发银行", "邮储银行",
                         "招行", "工行", "建行", "农行", "中行", "交行"]
        let platform = platforms.first { t.contains($0) }
        var repayDay: Int?
        let dayPatterns = ["(?:还款日|最后还款|每月|账单日)[^0-9]{0,8}([0-9]{1,2})\\s*[日号]",
                           "[0-9]{1,2}月([0-9]{1,2})[日号][^\\n]{0,8}(?:还款|应还|待还)",
                           "(?:还款|应还|待还)[^0-9]{0,8}[0-9]{1,2}月([0-9]{1,2})[日号]"]
        for dp in dayPatterns {
            if let r = try? NSRegularExpression(pattern: dp),
               let m = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), m.numberOfRanges > 1,
               let rr = Range(m.range(at: 1), in: t), let d = Int(t[rr]), (1...31).contains(d) {
                repayDay = d; break
            }
        }
        let isRepay = t.contains("还款") || t.contains("账单日") || t.contains("应还")
            || t.contains("待还") || repayDay != nil
            || (platform != nil && (t.contains("账单") || t.contains("额度") || t.contains("分期")))
        let patterns = [
            // 优先交易金额（页顶可能是当日总额，如微信支付页 ¥164 总额 vs ¥12 本笔）
            "(?:使用[^\\n]{0,8}支付|支付金额|付款金额|实付金额|实付款|交易金额)[^0-9¥￥]{0,6}(?:¥|￥)?\\s*([0-9]+(?:\\.[0-9]{1,2})?)",
            "(?:¥|￥|CNY|人民币)\\s*([0-9]+(?:\\.[0-9]{1,2})?)",
            // 微信账单详情页大金额是独立一行「-6.00」，无 ¥ 无「元」（OCR 负号可能是 −/–/—）
            "(?:^|[\\n\\s])[-−–—+]\\s*([0-9]{1,6}\\.[0-9]{2})(?![0-9])",
            // 独立一行的两位小数金额
            "(?:^|\\n)\\s*([0-9]{1,6}\\.[0-9]{2})\\s*(?:\\n|$)",
            // 关键词后金额；排除日期时间（支付时间 2026年… 不能抓年份）
            "(?:支付|付款|消费|支出|扣款|金额|应还|还款|收款|到账)[^0-9\\n]{0,12}([0-9]+(?:\\.[0-9]{1,2})?)\\s*元?(?![0-9]*\\s*[年月日号:：])",
            "([0-9]+\\.[0-9]{2})\\s*元",
            // 语音记账：「午饭花了32」「打车花了25块5」「工资到账8000」
            "(?:花了|花|用了|付了|买了|支出|消费了|收入|赚了|收到|挣了)[^0-9]{0,6}([0-9]+(?:\\.[0-9]{1,2})?)\\s*(?:块钱|块|元)?",
            "([0-9]+(?:\\.[0-9]{1,2})?)\\s*(?:块钱|块|元)"
        ]
        var amt: Double?
        for p in patterns {
            if let r = try? NSRegularExpression(pattern: p),
               let m = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), m.numberOfRanges > 1,
               let rr = Range(m.range(at: 1), in: t) { amt = Double(t[rr]); break }
        }
        if amt == nil && isRepay { amt = 0 } // 还款金额不重要，只记还款日
        guard let a = amt, a >= 0, a < 1000000 else { return nil }
        let src = (isRepay ? platform : nil) ?? (t.contains("微信") ? "微信支付"
            : t.contains("支付宝") ? "支付宝"
            : (t.contains("信用卡") || t.contains("银行")) ? "信用卡/银行" : source)
        // 收支判断：明确付款语境优先支出（「对方已收款」是对方收到钱，不是我收入）
        let expenseWords = ["支付成功", "使用零钱支付", "付款成功", "对方已收款", "已付款",
                            "支付完成", "付款完成", "扣款成功", "消费成功",
                            "扫二维码付款", "二维码付款", "付款-给", "付款给"]
        let incomeWords = ["收款成功", "已收款到账", "收款到账", "到账", "工资", "红包到账",
                           "入账", "转入成功", "收到转账", "收入到账", "你已收款",
                           "资金已存入", "已存入零钱", "退款成功", "已退回", "提现到账", "赚了", "挣了", "收入"]
        let income = !isRepay
            && !expenseWords.contains { t.contains($0) }
            && incomeWords.contains { t.contains($0) }
        // 18 类：顺序越靠前越优先（具体场景先于泛词）
        let catMap: [(String, [String])] = [
            ("工资", ["工资", "薪资", "薪酬", "奖金", "绩效"]),
            ("转账", ["转账", "转给", "汇款", "转入", "转出"]),
            ("理财", ["理财", "基金", "股票", "证券", "余额宝", "零钱通", "定期", "收益", "申购", "赎回"]),
            ("人情", ["红包", "礼金", "份子", "随礼", "礼物", "孝敬", "请客", "份子钱", "随份子", "给爸妈", "给孩子"]),
            ("医疗", ["医院", "药店", "药房", "诊所", "挂号", "医保", "体检", "牙科", "眼科", "买药", "看病", "打针", "输液", "中药"]),
            ("教育", ["学费", "培训", "课程", "书店", "教材", "考试", "报名费", "幼儿园", "学校", "补习", "文具"]),
            ("宠物", ["宠物", "猫粮", "狗粮", "猫砂", "兽医", "宠物医院", "寄养"]),
            ("旅行", ["机票", "酒店", "民宿", "景点", "门票", "旅游", "旅行", "高铁票", "火车票", "携程", "飞猪", "去哪儿"]),
            ("美容", ["美容", "美发", "理发", "美甲", "化妆品", "护肤", "口红", "香水", "面膜", "spa", "SPA", "按摩", "足疗", "采耳", "洗头", "染发", "烫发", "美容院"]),
            ("服饰", ["服装", "衣服", "鞋", "包包", "优衣库", "zara", "ZARA", "耐克", "阿迪达斯", "李宁", "安踏", "帽子", "围巾"]),
            ("娱乐", ["电影", "游戏", "充值", "会员", "视频会员", "音乐", "ktv", "KTV", "剧本杀", "演唱会", "直播", "打赏", "网吧", "健身", "游泳", "按摩店", "洗浴", "桑拿", "台球", "棋牌", "麻将", "钓鱼", "彩票"]),
            ("住房", ["房租", "租金", "物业", "水费", "电费", "燃气", "暖气", "房贷", "装修", "家具", "家电", "保洁", "搬家", "水电", "煤气", "天然气", "取暖", "空调费"]),
            ("通讯", ["话费", "流量", "宽带", "手机费", "中国移动", "中国联通", "中国电信", "充值话费", "网费", "手机充值"]),
            ("餐饮", ["餐", "饭", "外卖", "咖啡", "奶茶", "美团", "饿了么", "肯德基", "麦当劳", "星巴克", "瑞幸", "火锅", "烧烤", "小吃", "面包", "水果", "买菜", "菜市场", "食堂", "酒吧", "早餐", "午饭", "晚饭", "夜宵", "零食", "饮料", "买水", "买烟", "买酒"]),
            ("交通", ["打车", "地铁", "公交", "加油", "停车", "滴滴", "高德", "共享单车", "高速", "过路费", "洗车", "保养", "车险", "火车", "高铁", "修车", "轮胎", "充电", "代驾", "出租车", "油费", "年检", "违章", "罚款"]),
            ("购物", ["淘宝", "京东", "拼多多", "超市", "商场", "天猫", "唯品会", "小红书", "抖音商城", "便利店", "日用品", "纸巾", "洗发水", "烟酒", "商贸", "商店", "百货", "批发", "零售", "快递", "寄快递", "取快递", "买衣服", "买鞋"])
        ]
        let matched = catMap.first { $0.1.contains { t.contains($0) } }?.0
        let cat = isRepay ? "还款"
            : (income && (matched == "工资" || t.contains("工资"))) ? "工资"
            : (matched ?? "其他")
        let firstLine: String? = t.split(separator: "\n").map(String.init)
            .first { $0.count > 1 && $0.count < 40 && Double($0) == nil && !$0.contains("¥") && !$0.contains("￥") }
        let line: String = (isRepay ? platform : nil) ?? firstLine ?? src
        return Entry(amount: a, note: line, source: src, category: cat, date: Date(),
                     hash: stableHash(t + String(a)), isIncome: income, repayDay: repayDay)
    }
}


extension Parser {
    // 快捷指令侧提取文本正则抓的数字候选（# 分隔）兜底：
    // App 内 OCR 没抓到金额时，用候选里第一个两位小数金额 + OCR 文本判分类/收支
    static func parseWithPrices(_ text: String, prices: String?, source: String) -> Entry? {
        var cands: [Double] = []
        var decimals: [Double] = []
        if let prices = prices, !prices.isEmpty {
            for part in prices.split(separator: "#") {
                let clean = String(part).replacingOccurrences(of: ",", with: "")
                if let v = Double(clean), v > 0, v < 100000 {
                    cands.append(v)
                    // 带小数点才是金额样（11.00 小数部分为零也不能排除）；
                    // 状态栏 5G/电量90/网速是整数串，天然不在 decimals 里
                    if clean.contains(".") { decimals.append(v) }
                }
            }
        }
        if var e = parse(text, source: source) {
            // App OCR 把 ¥11.00 读成 ¥56.00 时，56 不在指令候选里而 11.00 在：
            // OCR 金额不在候选中且有小数候选，改用候选（优先与 OCR 金额同为 .00 的最大字金额候选取最后一个小数）
            if !decimals.isEmpty && !decimals.contains(where: { abs($0 - e.amount) < 0.005 }) && e.category != "还款" {
                if let fix = decimals.last {
                    e.amount = fix
                    e.hash = stableHash(text + String(fix))
                }
            }
            return e
        }
        guard let amt = decimals.last ?? cands.first else { return nil }
        return parse(text + "\n¥" + String(format: "%.2f", amt), source: source)
    }
}

// 识别失败时把 OCR 文本前段带回通知，方便定位是 OCR 空还是 Parser 没抓到
func ocrFailMessage(_ text: String) -> String {
    let flat = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }.joined(separator: " ")
    if flat.isEmpty { return "没识别到金额（识别文本为空），换个支付成功页再敲一次" }
    return "没识别到金额。识别到：\(String(flat.prefix(80)))"
}

// MARK: - 后台记账引擎（AppIntent / URL / App 内共用，文件为唯一数据源）
enum RecordEngine {
    static var file: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("entries.json")
    }
    static func load() -> [Entry] {
        if let d = try? Data(contentsOf: file),
           let v = try? JSONDecoder().decode([Entry].self, from: d) { return v }
        return []
    }
    static func save(_ items: [Entry]) {
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: file, options: .atomic) }
    }
    static func money(_ v: Double) -> String { "¥" + String(format: "%.2f", v) }
    // kind: 消费/收入/还款；category: 18 类之一。nil 时用 Parser 判断。
    // 返回给快捷指令弹窗/通知看的结果文本。
    static func record(text raw: String, source: String = "轻敲背面",
                       kind: String? = nil, category: String? = nil, prices: String? = nil) -> String {
        var text = raw.replacingOccurrences(of: "+", with: " ")
        for _ in 0..<2 { // 容忍双重 URL 编码
            if let d = text.removingPercentEncoding, d != text { text = d } else { break }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var e = Parser.parseWithPrices(text, prices: prices, source: source) else {
            return ocrFailMessage(text)
        }
        if let kind = kind {
            if kind == "还款" { e.category = "还款"; e.isIncome = false }
            else {
                e.isIncome = (kind == "收入")
                if e.category == "还款" { e.category = category ?? "其他"; e.repayDay = nil }
            }
        }
        if let category = category, e.category != "还款" { e.category = category }
        var items = load()
        // 去重只拦 5 分钟内的同一笔（防连敲两下）；隔久了同金额同商户是新的一笔，照记。
        // 旧版按文本哈希永久去重，她复测同一页会被拦下且无提示，这是不录入的主因。
        if items.contains(where: { $0.hash == e.hash && abs($0.date.timeIntervalSinceNow) < 300 }) {
            return "这笔刚记过，已跳过 \(money(e.amount)) · \(e.category)"
        }
        items.insert(e, at: 0); save(items)
        if let d = e.repayDay { scheduleRepay(day: d, note: e.note) }
        if e.isRepay {
            return "记账成功 还款日\(e.repayDay.map { String($0) } ?? "?")号 · \(e.note)（不计入消费）"
        }
        return "记账成功 \(e.isIncome ? "+" : "-")\(money(e.amount)) · \(e.category)"
    }
    static func scheduleRepay(day: Int, note: String) {
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        var dc = DateComponents(); dc.day = max(1, day - 1); dc.hour = 9
        let content = UNMutableNotificationContent()
        content.title = "明天还款日"
        content.body = "\(note) 明天\(day)号还款，记得处理"
        content.sound = .default
        c.add(UNNotificationRequest(identifier: "repay-\(day)-\(note)", content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: dc, repeats: true)))
    }
}

#if canImport(AppIntents)
// MARK: - AppIntent：不进 App 后台记账，弹窗选消费/收入 + 分类（iOS 16+）
@available(iOS 16.0, *)
enum RecognizeKindV2: String, AppEnum {
    case expense = "消费"
    case income = "收入"
    case repay = "还款"
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "类型"
    static var caseDisplayRepresentations: [RecognizeKindV2: DisplayRepresentation] = [
        .expense: "消费", .income: "收入", .repay: "还款"
    ]
}

@available(iOS 16.0, *)
enum RecognizeCategoryV2: String, AppEnum {
    case food = "餐饮", traffic = "交通", shopping = "购物", housing = "住房"
    case comm = "通讯", medical = "医疗", education = "教育", fun = "娱乐"
    case clothes = "服饰", beauty = "美容", travel = "旅行", pet = "宠物"
    case gift = "人情", transfer = "转账", finance = "理财", salary = "工资"
    case other = "其他"
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "分类"
    static var caseDisplayRepresentations: [RecognizeCategoryV2: DisplayRepresentation] = [
        .food: "餐饮", .traffic: "交通", .shopping: "购物", .housing: "住房",
        .comm: "通讯", .medical: "医疗", .education: "教育", .fun: "娱乐",
        .clothes: "服饰", .beauty: "美容", .travel: "旅行", .pet: "宠物",
        .gift: "人情", .transfer: "转账", .finance: "理财", .salary: "工资",
        .other: "其他"
    ]
}

// App 内 Vision OCR：图片直传，不依赖快捷指令「提取图像中的文本」
@available(iOS 16.0, *)
func ocrOnce(cg: CGImage, orientation: CGImagePropertyOrientation,
             level: VNRequestTextRecognitionLevel, correction: Bool) async -> String {
    await withCheckedContinuation { cont in
        var resumed = false
        let lock = NSLock()
        func done(_ t: String) {
            lock.lock(); defer { lock.unlock() }
            if !resumed { resumed = true; cont.resume(returning: t) }
        }
        let req = VNRecognizeTextRequest { req, _ in
            // Vision 坐标原点左下：maxY>0.93 是状态栏（5G/电量/网速），整行丢弃
            let obs = (req.results as? [VNRecognizedTextObservation] ?? [])
                .filter { $0.boundingBox.maxY < 0.93 }
            var lines = obs.compactMap { $0.topCandidates(1).first?.string }
            // 框高最大的金额行 = 页面大金额，提到最前让 Parser 先抓它
            var best: (h: CGFloat, amt: String)? = nil
            for o in obs {
                guard let str = o.topCandidates(1).first?.string else { continue }
                if let r = try? NSRegularExpression(pattern: "(?:¥|￥)?\\s*([0-9]{1,6}\\.[0-9]{2})"),
                   let m = r.firstMatch(in: str, range: NSRange(str.startIndex..., in: str)),
                   let rr = Range(m.range(at: 1), in: str) {
                    let h = o.boundingBox.height
                    if best == nil || h > best!.h { best = (h, String(str[rr])) }
                }
            }
            if let b = best { lines.insert("¥" + b.amt, at: 0) }
            done(lines.joined(separator: "\n"))
        }
        req.recognitionLevel = level
        req.usesLanguageCorrection = correction
        req.minimumTextHeight = 0.008
        req.customWords = ["支付成功", "扫二维码付款", "便利店", "零钱", "付款成功"]
        let supported = (try? req.supportedRecognitionLanguages()) ?? []
        let want = ["zh-Hans", "en-US"].filter { supported.contains($0) }
        if !want.isEmpty { req.recognitionLanguages = want }
        DispatchQueue.global(qos: .userInitiated).async {
            do { try VNImageRequestHandler(cgImage: cg, orientation: orientation).perform([req]) }
            catch { done("") }
        }
    }
}

@available(iOS 16.0, *)
func ocrText(_ data: Data) async -> String {
    var cg: CGImage?
    var orientation: CGImagePropertyOrientation = .up
    if let img = UIImage(data: data) {
        cg = img.cgImage
        switch img.imageOrientation {
        case .up: orientation = .up
        case .down: orientation = .down
        case .left: orientation = .left
        case .right: orientation = .right
        case .upMirrored: orientation = .upMirrored
        case .downMirrored: orientation = .downMirrored
        case .leftMirrored: orientation = .leftMirrored
        case .rightMirrored: orientation = .rightMirrored
        @unknown default: orientation = .up
        }
    }
    if cg == nil, let src = CGImageSourceCreateWithData(data as CFData, nil) {
        cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
    guard let cgImage = cg else { return "" }
    let first = await ocrOnce(cg: cgImage, orientation: orientation,
                              level: .accurate, correction: true)
    if Parser.parse(first, source: "轻敲背面") != nil { return first }
    // 兜底再跑一遍：关语言纠正（大金额 -6.00 有时被纠正掉），取能解析的那份
    let second = await ocrOnce(cg: cgImage, orientation: orientation,
                               level: .accurate, correction: false)
    if Parser.parse(second, source: "轻敲背面") != nil { return second }
    return first.isEmpty ? second : first
}

@available(iOS 16.0, *)
struct RecognizeEntryIntentV2: AppIntent {
    static var title: LocalizedStringResource = "探索记账识别"
    static var description = IntentDescription("截屏图片直传，App 内识别金额后台记账，不打开 App")
    static var openAppWhenRun: Bool = false
    // 图片参数由快捷指令截屏动作预填；绝不弹窗让用户输金额。
    // kind/category 为可选隐藏参数（不进 parameterSummary，快捷指令里只显示 image），
    // iOS 16 执行时靠 needsValueError 弹窗选；requestChoice 要 iOS 26，她的 16.0.3 用不了。
    @Parameter(title: "支付截屏") var image: IntentFile
    @Parameter(title: "金额候选") var prices: String?
    @Parameter(title: "类型") var kind: RecognizeKindV2?
    @Parameter(title: "分类") var category: RecognizeCategoryV2?
    static var parameterSummary: some ParameterSummary {
        Summary("识别 \(\.$image)")
    }
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = await ocrText(image.data)
        guard let parsed = Parser.parseWithPrices(text, prices: prices, source: "轻敲背面") else {
            let r = ocrFailMessage(text)
            return .result(value: r, dialog: IntentDialog(stringLiteral: r))
        }
        // 弹窗确认：先报识别金额，再选消费/收入、选分类（还款跳过分类）
        if kind == nil {
            throw $kind.needsValueError(IntentDialog(stringLiteral:
                "识别到 \(RecordEngine.money(parsed.amount))（\(parsed.note)），这是消费还是收入？"))
        }
        if kind != .repay && category == nil {
            throw $category.needsValueError(IntentDialog(stringLiteral:
                "\(RecordEngine.money(parsed.amount)) 记到哪个分类？（自动识别是\(parsed.category)）"))
        }
        let r = RecordEngine.record(text: text, kind: kind?.rawValue,
                                    category: category?.rawValue, prices: prices)
        return .result(value: r, dialog: IntentDialog(stringLiteral: r))
    }
}


@available(iOS 16.0, *)
struct VoiceEntryIntentV1: AppIntent {
    static var title: LocalizedStringResource = "探索记账语音"
    static var description = IntentDescription("听写文本传进来解析记账，不打开 App")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "语音文本") var text: String
    static var parameterSummary: some ParameterSummary { Summary("语音记账 \(\.$text)") }
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let r = RecordEngine.record(text: text, source: "语音记账")
        return .result(value: r, dialog: IntentDialog(stringLiteral: r))
    }
}

@available(iOS 16.0, *)
struct JiZhangShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RecognizeEntryIntentV2(),
                    phrases: ["用 \(.applicationName) 记一笔"],
                    shortTitle: "探索记账识别",
                    systemImageName: "book.fill")
    }
}
#endif

struct FixedItem: Codable, Identifiable {
    var id = UUID().uuidString
    var note: String; var amount: Double; var category: String; var day: Int
}
// MARK: - Store（全离线，数据只存手机）
final class Store: ObservableObject {
    @Published var items: [Entry] = []
    @Published var msg = ""
    let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("entries.json")
    init() { items = RecordEngine.load(); applyFixed() }
    // 固定支出：每月自动记一笔（房租/话费等），存 UserDefaults
    func applyFixed() {
        let d = UserDefaults.standard
        guard let data = d.data(forKey: "fixedItems"),
              let list = try? JSONDecoder().decode([FixedItem].self, from: data) else { return }
        let cal = Calendar.current
        let ym = "\(cal.component(.year, from: Date()))-\(cal.component(.month, from: Date()))"
        var changed = false
        for f in list where cal.component(.day, from: Date()) >= f.day {
            let key = "fixed-\(f.id)-\(ym)"
            if !items.contains(where: { $0.hash == key }) {
                items.insert(Entry(amount: f.amount, note: f.note, source: "固定支出",
                                   category: f.category, date: Date(), hash: key), at: 0)
                changed = true
            }
        }
        if changed { items.sort { $0.date > $1.date }; save() }
    }
    func reload() { items = RecordEngine.load() }
    func save() { if let d = try? JSONEncoder().encode(items) { try? d.write(to: file) } }
    func add(_ e: Entry) {
        reload()
        if items.contains(where: { $0.hash == e.hash && abs($0.date.timeIntervalSinceNow) < 300 }) { msg = "这笔刚记过，已跳过"; return }
        items.insert(e, at: 0); save()
        msg = e.isRepay
            ? "已记还款日\(e.repayDay.map { String($0) } ?? "?")号（不计入消费）"
            : "已记 ¥\(String(format: "%.2f", e.amount)) · \(e.category)"
        if let d = e.repayDay { scheduleRepay(day: d, note: e.note) }
    }
    func update(_ e: Entry) {
        if let i = items.firstIndex(where: { $0.id == e.id }) { items[i] = e }
        items.sort { $0.date > $1.date }
        save(); msg = "已保存修改"
        if let d = e.repayDay, e.isRepay { scheduleRepay(day: d, note: e.note) }
    }
    func delete(_ e: Entry) {
        items.removeAll { $0.id == e.id }
        save(); msg = "已删除这笔账单"
    }
    func addText(_ text: String, source: String) {
        msg = RecordEngine.record(text: text, source: source)
        reload()
    }
    func scheduleRepay(day: Int, note: String) { RecordEngine.scheduleRepay(day: day, note: note) }
    func scanNotifications() {
        let roots = ["/var/mobile/Library/BulletinBoard",
                     "/var/mobile/Library/UserNotifications",
                     "/private/var/mobile/Library/BulletinBoard"]
        var found = 0
        for root in roots {
            guard let en = FileManager.default.enumerator(atPath: root) else { continue }
            for case let f as String in en {
                let path = root + "/" + f
                guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)), d.count < 20_000_000 else { continue }
                let s = String(decoding: d, as: UTF8.self)
                if (s.contains("微信") || s.contains("支付宝") || s.contains("信用卡") || s.contains("消费")),
                   let e = Parser.parse(s, source: "通知"),
                   !items.contains(where: { $0.hash == e.hash }) {
                    items.insert(e, at: 0); found += 1
                    if let rd = e.repayDay { scheduleRepay(day: rd, note: e.note) }
                }
            }
        }
        save()
        msg = found > 0 ? "通知扫描新增 \(found) 笔" : "通知里没扫到新支付（微信没通知时用轻敲背面）"
    }
}

// MARK: - App 入口：jizhang://add?text=URL编码文本（兼容旧 amount/note）
@main struct AppMain: App {
    @StateObject var s = Store()
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(s).onOpenURL { url in
                guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
                let q = c.queryItems ?? []
                if let raw = q.first(where: { $0.name == "text" })?.value, !raw.isEmpty {
                    // URLComponents 已解一层；文本变量带换行/双重编码时 RecordEngine 再容错解
                    s.addText(raw, source: "轻敲背面")
                } else if let a = q.first(where: { $0.name == "amount" })?.value, let v = Double(a) {
                    s.add(Entry(amount: v,
                                note: q.first(where: { $0.name == "note" })?.value ?? "快捷指令",
                                source: "快捷指令", category: "其他", date: Date(),
                                hash: UUID().uuidString))
                }
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var s: Store
    @Environment(\.scenePhase) var scenePhase
    @State var splash = true
    var body: some View {
        ZStack {
            ContentView()
            if splash { SplashView().onTapGesture { splash = false } }
        }
        .onAppear {
            s.reload()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { splash = false }
        }
        // AppIntent 后台写入后切回 App，必须重新读文件，否则首页还是旧的 ¥0
        .onChange(of: scenePhase) { phase in
            if phase == .active { s.reload() }
        }
    }
}

struct SplashView: View {
    var body: some View {
        ZStack {
            Color(red: 0.03, green: 0.07, blue: 0.15).ignoresSafeArea()
            if let p = Bundle.main.path(forResource: "splash", ofType: "png"),
               let ui = UIImage(contentsOfFile: p) {
                Image(uiImage: ui).resizable().scaledToFill().ignoresSafeArea()
            }
        }
    }
}

// MARK: - 主题（第一版：深蓝 + 橙）
let kBlue = Color(red: 0.04, green: 0.43, blue: 0.94)
let kDeep = Color(red: 0.04, green: 0.16, blue: 0.36)
let kOrange = Color(red: 1.0, green: 0.58, blue: 0.0)
let kGreen = Color(red: 0.0, green: 0.72, blue: 0.45)
// 跟随系统深色/浅色动态色
let kBG = Color(UIColor { $0.userInterfaceStyle == .dark
    ? UIColor(red: 0.05, green: 0.07, blue: 0.11, alpha: 1)
    : UIColor(red: 0.965, green: 0.973, blue: 0.988, alpha: 1) })
let kCard = Color(UIColor { $0.userInterfaceStyle == .dark
    ? UIColor(red: 0.11, green: 0.14, blue: 0.20, alpha: 1)
    : UIColor.white })
let kGlass = Color(UIColor { $0.userInterfaceStyle == .dark
    ? UIColor(white: 0.25, alpha: 0.55)
    : UIColor(white: 1.0, alpha: 0.78) })

func money(_ v: Double) -> String { "¥" + String(format: "%.2f", v) }
func money0(_ v: Double) -> String { "¥" + String(format: "%.0f", v) }
// 老系统缺失的 SF Symbol 自动换通用符号，避免空白图标
func safeSymbol(_ name: String) -> String {
    UIImage(systemName: name) != nil ? name : "square.grid.2x2.fill"
}

struct ContentView: View {
    @EnvironmentObject var s: Store
    @State var tab = 0
    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch tab {
                case 1: BillsView()
                case 2: StatsView()
                case 3: MineView()
                default: HomeView(tab: $tab)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            GlassTabBar(tab: $tab)
                .padding(.horizontal, 22)
                .padding(.bottom, 10)
        }
        .accentColor(kBlue)
        .onAppear { s.reload() }
        .onChange(of: tab) { _ in s.reload() }
    }
}

// iOS 27 悬浮液态玻璃胶囊底栏；iOS 16 用 ultraThinMaterial 仿玻璃
struct GlassTabBar: View {
    @Binding var tab: Int
    @State var dragX: CGFloat = 0
    @State var dragging = false
    let items: [(String, String)] = [
        ("首页", "house.fill"),
        ("账单", "creditcard.fill"),
        ("统计", "chart.bar.fill"),
        ("设置", "gearshape.fill")
    ]
    var body: some View {
        GeometryReader { g in
            let itemW = g.size.width / CGFloat(items.count)
            // 水滴玻璃泡：跟随手指流动，拉伸+回弹
            let bubbleX = min(max(CGFloat(tab) * itemW + dragX, 0), g.size.width - itemW)
            let stretch = 1 + min(abs(dragX) / itemW, 1) * 0.45
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.78))
                    .overlay(Capsule().stroke(Color.white.opacity(0.95), lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.10), radius: 8, y: 3)
                    .frame(width: itemW - 8, height: 58)
                    .scaleEffect(x: stretch, y: dragging ? 0.92 : 1, anchor: .center)
                    .offset(x: bubbleX + 4)
                HStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                        Button {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.62)) { tab = i }
                        } label: {
                            VStack(spacing: 3) {
                                Image(systemName: safeSymbol(item.1))
                                    .font(.system(size: 21, weight: .semibold))
                                    .scaleEffect(tab == i ? 1.12 : 1)
                                Text(item.0).font(.system(size: 11, weight: .medium))
                            }
                            .foregroundColor(tab == i ? kBlue : Color.secondary)
                            .frame(width: itemW, height: 62)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
            }
            .frame(height: 66)
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { v in
                        dragging = true
                        let idx = Int(min(max(v.location.x / itemW, 0), CGFloat(items.count - 1)))
                        // 泡跟手指走，选中项实时切换
                        dragX = v.location.x - (CGFloat(idx) * itemW + itemW / 2)
                        if idx != tab {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.62)) { tab = idx }
                        }
                    }
                    .onEnded { _ in
                        dragging = false
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.58)) { dragX = 0 }
                    }
            )
        }
        .frame(height: 66)
        .padding(6)
        .modifier(GlassCapsule())
        .shadow(color: Color.black.opacity(0.14), radius: 18, y: 6)
    }
}

struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }
    @ViewBuilder
    func fallback(_ content: Content) -> some View {
        if #available(iOS 15.0, *) {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.65), lineWidth: 1))
        } else {
            // iOS 14 仿玻璃：半透明白 + 高光描边 + 阴影
            content
                .background(Capsule().fill(kGlass))
                .overlay(Capsule().stroke(Color.white.opacity(0.9), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.10), radius: 10, y: 4)
        }
    }
}

// 分类图标：18 类 SF Symbols 线性图标 + 浅色圆底
func categoryIconByName(_ name: String) -> (String, Color) {
    switch name {
    case "餐饮": return ("cup.and.saucer.fill", kOrange)
    case "交通": return ("car.fill", kBlue)
    case "购物": return ("bag.fill", .purple)
    case "住房": return ("house.fill", Color(red: 0.62, green: 0.42, blue: 0.25))
    case "通讯": return ("phone.fill", Color(red: 0.0, green: 0.65, blue: 0.65))
    case "医疗": return ("plus.circle.fill", .red)
    case "教育": return ("book.fill", Color(red: 0.35, green: 0.34, blue: 0.84))
    case "娱乐": return ("gamecontroller.fill", Color(red: 1.0, green: 0.2, blue: 0.6))
    case "服饰": return ("tag.fill", Color(red: 0.85, green: 0.45, blue: 0.65))
    case "美容": return ("scissors", Color(red: 0.95, green: 0.45, blue: 0.75))
    case "旅行": return ("airplane", Color(red: 0.0, green: 0.65, blue: 0.75))
    case "宠物": return ("heart.fill", Color(red: 0.55, green: 0.38, blue: 0.22))
    case "人情": return ("gift.fill", Color(red: 0.9, green: 0.3, blue: 0.3))
    case "转账": return ("arrow.right.circle.fill", kBlue)
    case "理财": return ("chart.bar.fill", Color(red: 0.1, green: 0.6, blue: 0.35))
    case "工资", "收入": return ("banknote.fill", kGreen)
    case "还款": return ("creditcard.fill", .gray)
    case "缴费": return ("bolt.fill", Color(red: 0.0, green: 0.65, blue: 0.65)) // 旧数据兼容
    default: return ("square.grid.2x2.fill", .gray) // 其他
    }
}
func categoryIcon(_ e: Entry) -> (String, Color) {
    if e.isIncome && (e.category == "其他" || e.note.contains("工资")) {
        return ("banknote.fill", kGreen)
    }
    return categoryIconByName(e.category)
}

// 还款平台徽章：品牌色圆底+首字，不用真实商标图，单色渲染防闪退
func platformBadge(_ name: String) -> (String, Color) {
    let map: [(String, String, Color)] = [
        ("花呗", "花", Color(red: 0.09, green: 0.47, blue: 0.95)),
        ("借呗", "借", Color(red: 0.09, green: 0.47, blue: 0.95)),
        ("京东", "京", Color(red: 0.90, green: 0.10, blue: 0.16)),
        ("美团", "美", Color(red: 0.98, green: 0.75, blue: 0.05)),
        ("抖音", "抖", Color(red: 0.10, green: 0.10, blue: 0.12)),
        ("微信", "微", Color(red: 0.02, green: 0.73, blue: 0.35)),
        ("微粒贷", "微", Color(red: 0.02, green: 0.73, blue: 0.35)),
        ("度小满", "度", Color(red: 0.85, green: 0.10, blue: 0.20)),
        ("360", "3", Color(red: 0.20, green: 0.65, blue: 0.25)),
        ("安逸花", "安", Color(red: 0.95, green: 0.45, blue: 0.10)),
        ("马上", "马", Color(red: 0.90, green: 0.35, blue: 0.10)),
        ("招联", "招", Color(red: 0.75, green: 0.10, blue: 0.15)),
        ("平安", "平", Color(red: 0.95, green: 0.45, blue: 0.05)),
        ("拍拍贷", "拍", Color(red: 0.10, green: 0.45, blue: 0.85)),
        ("宜人贷", "宜", Color(red: 0.10, green: 0.60, blue: 0.55)),
        ("好分期", "好", Color(red: 0.55, green: 0.30, blue: 0.85)),
        ("任性付", "任", Color(red: 0.05, green: 0.55, blue: 0.80)),
        ("携程", "携", Color(red: 0.05, green: 0.45, blue: 0.85)),
        ("招商", "招", Color(red: 0.75, green: 0.10, blue: 0.15)),
        ("工商", "工", Color(red: 0.80, green: 0.10, blue: 0.15)),
        ("建设", "建", Color(red: 0.05, green: 0.30, blue: 0.65)),
        ("农业", "农", Color(red: 0.05, green: 0.55, blue: 0.40)),
        ("中国银行", "中", Color(red: 0.75, green: 0.10, blue: 0.15)),
        ("交通", "交", Color(red: 0.05, green: 0.35, blue: 0.70)),
        ("浦发", "浦", Color(red: 0.10, green: 0.35, blue: 0.75)),
        ("兴业", "兴", Color(red: 0.10, green: 0.40, blue: 0.75)),
        ("民生", "民", Color(red: 0.05, green: 0.55, blue: 0.50)),
        ("光大", "光", Color(red: 0.45, green: 0.25, blue: 0.70)),
        ("中信", "信", Color(red: 0.80, green: 0.10, blue: 0.20)),
        ("华夏", "华", Color(red: 0.85, green: 0.15, blue: 0.15)),
        ("广发", "广", Color(red: 0.85, green: 0.20, blue: 0.15)),
        ("邮储", "邮", Color(red: 0.05, green: 0.55, blue: 0.35))
    ]
    if let m = map.first(where: { name.contains($0.0) }) { return (m.1, m.2) }
    return (String(name.prefix(1)), .gray)
}

// 期间汇总
struct Sums {
    let expense: Double, income: Double
    var balance: Double { income - expense }
}
func sums(_ items: [Entry], period: Int) -> Sums {
    let cal = Calendar.current
    let f = items.filter {
        period == 0 ? cal.isDateInToday($0.date)
        : period == 1 ? cal.isDate($0.date, equalTo: Date(), toGranularity: .month)
        : cal.isDate($0.date, equalTo: Date(), toGranularity: .year)
    }
    return Sums(expense: f.filter { !$0.isIncome && !$0.isRepay }.reduce(0) { $0 + $1.amount },
                income: f.filter { $0.isIncome }.reduce(0) { $0 + $1.amount })
}

func daysLeft(_ day: Int) -> Int {
    let cal = Calendar.current
    let today = cal.component(.day, from: Date())
    if day >= today { return day - today }
    let range = cal.range(of: .day, in: .month, for: Date())?.count ?? 30
    return range - today + day
}

struct EntryRow: View {
    let e: Entry
    var body: some View {
        let icon = categoryIcon(e)
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(icon.1.opacity(0.15)).frame(width: 46, height: 46)
                Image(systemName: safeSymbol(icon.0)).font(.system(size: 20, weight: .semibold))
                    .foregroundColor(icon.1)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(e.isIncome ? (e.category == "其他" ? "收入" : e.category) : e.category)
                    .font(.body.weight(.medium))
                Text("\(e.source) · \(e.note)\(e.isRepay ? " · 不计入消费" : "")")
                    .font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer()
            Text("\(e.isIncome ? "+" : "-")\(money(e.amount))")
                .font(.body.weight(.semibold))
                .foregroundColor(e.isRepay ? .gray : e.isIncome ? kGreen : .primary)
        }
        .padding(14)
        .background(kCard).cornerRadius(18)
    }
}


// MARK: - 账单编辑/删除
let kCategories = ["餐饮","交通","购物","住房","通讯","医疗","教育","娱乐","服饰","美容","旅行","宠物","人情","转账","理财","工资","其他"]
struct EditEntryView: View {
    @EnvironmentObject var s: Store
    @Environment(\.presentationMode) var pm
    let entry: Entry
    var isNew = false
    @State var amountText: String
    @State var kind: Int // 0消费 1收入 2还款
    @State var category: String
    @State var note: String
    @State var date: Date
    @State var repayDay: Int
    @State var confirmDelete = false
    init(entry: Entry, isNew: Bool = false) {
        self.entry = entry
        self.isNew = isNew
        _amountText = State(initialValue: String(format: "%.2f", entry.amount))
        _kind = State(initialValue: entry.isRepay ? 2 : (entry.isIncome ? 1 : 0))
        _category = State(initialValue: kCategories.contains(entry.category) ? entry.category : "其他")
        _note = State(initialValue: entry.note)
        _date = State(initialValue: entry.date)
        _repayDay = State(initialValue: entry.repayDay ?? Calendar.current.component(.day, from: entry.date))
    }
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        ForEach(Array(["消费","收入","还款"].enumerated()), id: \.offset) { i, t in
                            Button { kind = i } label: {
                                Text(t).font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                                    .background(kind == i ? kBlue : kCard)
                                    .foregroundColor(kind == i ? .white : .primary)
                                    .cornerRadius(14)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("金额").font(.subheadline).foregroundColor(.secondary)
                        HStack {
                            Text("¥").font(.title2.bold())
                            TextField("0.00", text: $amountText)
                                .keyboardType(.decimalPad)
                                .font(.title2.bold())
                        }.padding(14).background(kCard).cornerRadius(16)
                    }
                    if kind != 2 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("分类").font(.subheadline).foregroundColor(.secondary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 10)], spacing: 10) {
                                ForEach(kCategories, id: \.self) { c in
                                    Button { category = c } label: {
                                        VStack(spacing: 5) {
                                            Image(systemName: safeSymbol(categoryIconByName(c).0))
                                                .foregroundColor(category == c ? .white : categoryIconByName(c).1)
                                            Text(c).font(.caption.weight(.medium))
                                                .foregroundColor(category == c ? .white : .primary)
                                        }.frame(maxWidth: .infinity).padding(.vertical, 10)
                                        .background(category == c ? kBlue : kCard).cornerRadius(14)
                                    }
                                }
                            }
                        }
                    } else {
                        HStack {
                            Text("每月还款日").font(.subheadline)
                            Spacer()
                            Button { repayDay = max(1, repayDay - 1) } label: { Image(systemName: "minus.circle.fill").font(.title3) }
                            Text("\(repayDay) 号").font(.body.weight(.semibold)).frame(width: 64)
                            Button { repayDay = min(31, repayDay + 1) } label: { Image(systemName: "plus.circle.fill").font(.title3) }
                        }.padding(14).background(kCard).cornerRadius(16)
                        Text("还款不计入消费统计，提前一天提醒。").font(.footnote).foregroundColor(.secondary)
                        Text("平台 / 银行（点选改名，备注里可加尾号）").font(.subheadline).foregroundColor(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                            ForEach(kPlatforms, id: \.self) { name in
                                Button { note = name } label: {
                                    Text(name).font(.caption.weight(.medium)).lineLimit(1)
                                        .foregroundColor(note == name ? .white : .primary)
                                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                                        .background(note == name ? kBlue : kCard).cornerRadius(14)
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("备注").font(.subheadline).foregroundColor(.secondary)
                        TextField("备注", text: $note).padding(14).background(kCard).cornerRadius(16)
                    }
                    HStack {
                        Text("日期").font(.subheadline)
                        Spacer()
                        DatePicker("", selection: $date, displayedComponents: [.date, .hourAndMinute]).labelsHidden()
                    }.padding(14).background(kCard).cornerRadius(16)
                    Button {
                        var e = entry
                        e.amount = Double(amountText) ?? entry.amount
                        e.isIncome = kind == 1
                        e.category = kind == 2 ? "还款" : category
                        e.repayDay = kind == 2 ? repayDay : nil
                        e.note = note
                        e.date = date
                        if isNew { s.items.insert(e, at: 0); s.items.sort { $0.date > $1.date }; s.save(); s.msg = "已记 \(money(e.amount)) · \(e.category)"; if let d = e.repayDay, e.isRepay { s.scheduleRepay(day: d, note: e.note) } } else { s.update(e) }
                        pm.wrappedValue.dismiss()
                    } label: {
                        Text("保存").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(kOrange).foregroundColor(.white).cornerRadius(16)
                    }
                    if !isNew {
                    Button { confirmDelete = true } label: {
                        Text("删除这笔账单").font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(Color.red.opacity(0.12)).foregroundColor(.red).cornerRadius(16)
                    }
                    }
                }.padding(18)
            }
            .background(kBG.ignoresSafeArea())
            .navigationBarTitle(isNew ? "记一笔" : "编辑账单", displayMode: .inline)
            .navigationBarItems(leading: Button("取消") { pm.wrappedValue.dismiss() })
            .alert(isPresented: $confirmDelete) {
                Alert(title: Text("删除这笔账单？"), message: Text("删了就找不回来了。"),
                      primaryButton: .destructive(Text("删除")) { s.delete(entry); pm.wrappedValue.dismiss() },
                      secondaryButton: .cancel(Text("取消")))
            }
        }
    }
}


// MARK: - 手动添加还款提醒
let kPlatforms = ["花呗","借呗","京东白条","京东金条","美团月付","美团借钱","抖音月付","微信分付","微粒贷","度小满","360借条","安逸花","马上消费金融","招联好期贷","平安普惠","拍拍贷","宜人贷","好分期","任性付","携程借去花","招商银行信用卡","工商银行信用卡","建设银行信用卡","农业银行信用卡","中国银行信用卡","交通银行信用卡","平安银行信用卡","浦发银行信用卡","兴业银行信用卡","民生银行信用卡","光大银行信用卡","中信银行信用卡","华夏银行信用卡","广发银行信用卡","邮储银行信用卡","其他信用卡"]
struct AddRepayView: View {
    @EnvironmentObject var s: Store
    @Environment(\.presentationMode) var pm
    @State var platform = "花呗"
    @State var custom = ""
    @State var remark = ""
    @State var day = 9
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("选平台 / 银行").font(.subheadline).foregroundColor(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                        ForEach(kPlatforms, id: \.self) { name in
                            Button { platform = name } label: {
                                HStack(spacing: 6) {
                                    let b = platformBadge(name)
                                    ZStack { Circle().fill(b.1).frame(width: 24, height: 24)
                                        Text(b.0).font(.caption.bold()).foregroundColor(.white) }
                                    Text(name).font(.caption.weight(.medium)).lineLimit(1)
                                        .foregroundColor(platform == name ? .white : .primary)
                                }.frame(maxWidth: .infinity).padding(.vertical, 9)
                                .background(platform == name ? kBlue : kCard).cornerRadius(14)
                            }
                        }
                    }
                    if platform == "其他信用卡" {
                        TextField("填银行或平台名字", text: $custom)
                            .padding(14).background(kCard).cornerRadius(16)
                    }
                    TextField("备注（选填，如尾号1234）", text: $remark)
                        .padding(14).background(kCard).cornerRadius(16)
                    HStack {
                        Text("每月还款日").font(.subheadline)
                        Spacer()
                        Button { day = max(1, day - 1) } label: { Image(systemName: "minus.circle.fill").font(.title3) }
                        Text("\(day) 号").font(.body.weight(.semibold)).frame(width: 64)
                        Button { day = min(31, day + 1) } label: { Image(systemName: "plus.circle.fill").font(.title3) }
                    }.padding(14).background(kCard).cornerRadius(16)
                    Text("提前 1 天提醒，还款金额不用填，不计入消费统计。")
                        .font(.footnote).foregroundColor(.secondary)
                    Button {
                        var name = platform == "其他信用卡" && !custom.isEmpty ? custom : platform
                        if !remark.isEmpty { name += " " + remark }
                        s.add(Entry(amount: 0, note: name, source: "手动添加", category: "还款",
                                    date: Date(), hash: UUID().uuidString, repayDay: day))
                        pm.wrappedValue.dismiss()
                    } label: {
                        Text("添加提醒").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(kOrange).foregroundColor(.white).cornerRadius(16)
                    }
                }.padding(18)
            }
            .background(kBG.ignoresSafeArea())
            .navigationBarTitle("添加还款提醒", displayMode: .inline)
            .navigationBarItems(leading: Button("取消") { pm.wrappedValue.dismiss() })
        }
    }
}


// MARK: - 语音记账（系统语音识别 zh-CN，离线优先）
final class VoiceRecognizer: ObservableObject {
    @Published var text = ""
    @Published var listening = false
    @Published var err = ""
    private let engine = AVAudioEngine()
    private var task: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    func start() {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                guard status == .authorized else { self?.err = "没给语音识别权限，去设置里打开。"; return }
                AVAudioSession.sharedInstance().requestRecordPermission { ok in
                    DispatchQueue.main.async {
                        if ok { self?.begin() } else { self?.err = "没给麦克风权限，去设置里打开。" }
                    }
                }
            }
        }
    }
    private func begin() {
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), rec.isAvailable else {
            err = "语音识别暂时不可用。"; return
        }
        text = ""; err = ""
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true } // 离线优先
        request = req
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buf, _ in
            req.append(buf)
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.record, mode: .measurement)
            try AVAudioSession.sharedInstance().setActive(true)
            engine.prepare(); try engine.start()
        } catch { err = "麦克风启动失败。"; return }
        listening = true
        task = rec.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                if let r = result { self?.text = r.bestTranscription.formattedString }
                if error != nil || (result?.isFinal ?? false) { self?.stop() }
            }
        }
    }
    func stop() {
        engine.stop(); engine.inputNode.removeTap(onBus: 0)
        request?.endAudio(); task?.cancel()
        listening = false
        try? AVAudioSession.sharedInstance().setActive(false)
    }
}
struct VoiceView: View {
    @EnvironmentObject var s: Store
    @Environment(\.presentationMode) var pm
    @StateObject var v = VoiceRecognizer()
    var body: some View {
        NavigationView {
            VStack(spacing: 20) {
                Text("说一句就能记账").font(.title3.bold())
                Text("比如「午饭花了32」「打车花了25块」「工资到账8000」")
                    .font(.subheadline).foregroundColor(.secondary)
                ZStack {
                    Circle().fill(v.listening ? Color.red : kOrange).frame(width: 96, height: 96)
                    Image(systemName: "mic.fill").font(.system(size: 40)).foregroundColor(.white)
                }.onTapGesture { v.listening ? v.stop() : v.start() }
                Text(v.listening ? "正在听…说完点一下停止" : "点麦克风开始说")
                    .foregroundColor(.secondary).font(.subheadline)
                if !v.text.isEmpty {
                    Text(v.text).font(.title3.weight(.medium))
                        .padding(16).frame(maxWidth: .infinity)
                        .background(kCard).cornerRadius(16)
                    if let e = Parser.parse(v.text, source: "语音记账") {
                        Text("识别：\(e.isIncome ? "收入" : e.isRepay ? "还款" : "消费") \(money(e.amount)) · \(e.category)")
                            .foregroundColor(kBlue).font(.subheadline.weight(.semibold))
                    } else {
                        Text("没听清金额，再说一次，带上多少钱。")
                            .foregroundColor(.red).font(.subheadline)
                    }
                }
                if !v.err.isEmpty { Text(v.err).foregroundColor(.red).font(.subheadline) }
                Button {
                    s.addText(v.text, source: "语音记账")
                    pm.wrappedValue.dismiss()
                } label: {
                    Text("记这一笔").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(kBlue).foregroundColor(.white).cornerRadius(16)
                }.disabled(v.text.isEmpty)
                Spacer()
            }.padding(20)
            .background(kBG.ignoresSafeArea())
            .navigationBarTitle("语音记账", displayMode: .inline)
            .navigationBarItems(leading: Button("取消") { v.stop(); pm.wrappedValue.dismiss() })
            .onDisappear { v.stop() }
        }
    }
}

// MARK: - 首页
struct HomeView: View {
    @EnvironmentObject var s: Store
    @Binding var tab: Int
    @State var editing: Entry?
    @State var showVoice = false
    @State var showAdd = false
    var body: some View {
        let m = sums(s.items, period: 1)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("探索记账").font(.largeTitle.bold())
                Text("轻敲背面，账就记好了").foregroundColor(.secondary)
                VStack(alignment: .leading, spacing: 10) {
                    Text("本月支出").foregroundColor(Color.white.opacity(0.75))
                    Text(money(m.expense)).font(.system(size: 40, weight: .bold)).foregroundColor(.white)
                    HStack {
                        Text("本月收入  \(money0(m.income))").foregroundColor(Color(red: 0.47, green: 0.9, blue: 0.7))
                        Spacer()
                        Text("结余  \(money0(m.balance))").foregroundColor(Color(red: 1, green: 0.78, blue: 0.51))
                    }.font(.subheadline.weight(.medium))
                    HStack(spacing: 10) {
                    Button { tab = 3 } label: {
                        Text("轻敲背面记一笔").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(kOrange).foregroundColor(.white).cornerRadius(20)
                    }
                    Button { showVoice = true } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "mic.fill")
                            Text("语音记账")
                        }.font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(Color.white.opacity(0.18)).foregroundColor(.white).cornerRadius(20)
                    }
                    }
                }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                .background(kDeep).cornerRadius(26)
                if !s.msg.isEmpty {
                    Text(s.msg).font(.footnote).foregroundColor(.secondary)
                }
                Text("最近账单").font(.title3.bold())
                if s.items.isEmpty {
                    Text("还没有账单。支付后轻敲背面两下，或去「设置」先设置快捷指令。")
                        .foregroundColor(.secondary).font(.subheadline)
                }
                ForEach(Array(s.items.prefix(10))) { e in
                    EntryRow(e: e).onTapGesture { editing = e }
                }
            }
            .padding(18)
            .padding(.bottom, 96)
        }
        .background(kBG.ignoresSafeArea())
        .sheet(item: $editing) { EditEntryView(entry: $0).environmentObject(s) }
        .sheet(isPresented: $showVoice) { VoiceView().environmentObject(s) }
        .sheet(isPresented: $showAdd) {
            EditEntryView(entry: Entry(amount: 0, note: "", source: "手动记账", category: "餐饮", date: Date(), hash: UUID().uuidString), isNew: true).environmentObject(s)
        }
        .overlay(
            Button { showAdd = true } label: {
                Image(systemName: "plus").font(.system(size: 26, weight: .bold)).foregroundColor(.white)
                    .frame(width: 60, height: 60).background(kOrange).clipShape(Circle())
                    .shadow(color: Color.black.opacity(0.25), radius: 8, y: 4)
            }.padding(.trailing, 20).padding(.bottom, 110),
            alignment: .bottomTrailing
        )
    }
}

// MARK: - 账单 / 还款
struct BillsView: View {
    @EnvironmentObject var s: Store
    @State var showPicker = false
    @State var editing: Entry?
    @State var showAddRepay = false
    @State var query = ""
    @State var showRestore = false
    var repays: [Entry] {
        var seen = Set<String>()
        return s.items.filter { $0.isRepay && $0.repayDay != nil }
            .filter { seen.insert("\($0.note)-\($0.repayDay ?? 0)").inserted }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("账单").font(.largeTitle.bold())
                let ms = sums(s.items, period: 1)
                HStack(spacing: 12) {
                    VStack(spacing: 4) { Text("本月收入").font(.caption).foregroundColor(.secondary)
                        Text(money(ms.income)).font(.subheadline.bold()).foregroundColor(kGreen) }
                        .frame(maxWidth: .infinity).padding(.vertical, 14).background(kCard).cornerRadius(18)
                    VStack(spacing: 4) { Text("本月支出").font(.caption).foregroundColor(.secondary)
                        Text(money(ms.expense)).font(.subheadline.bold()).foregroundColor(kOrange) }
                        .frame(maxWidth: .infinity).padding(.vertical, 14).background(kCard).cornerRadius(18)
                    VStack(spacing: 4) { Text("结余").font(.caption).foregroundColor(.secondary)
                        Text(money(ms.balance)).font(.subheadline.bold()).foregroundColor(kBlue) }
                        .frame(maxWidth: .infinity).padding(.vertical, 14).background(kCard).cornerRadius(18)
                }
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                    TextField("搜索账单：商家/分类/备注", text: $query)
                }.padding(12).background(kCard).cornerRadius(14)
                Text("还款提醒 · 各平台分开记").foregroundColor(.secondary)
                if repays.isEmpty {
                    Text("还没有还款提醒。打开花呗/白条/月付/银行账单页轻敲背面，自动认出平台和每月哪天还款。")
                        .foregroundColor(.secondary).font(.subheadline)
                }
                ForEach(repays) { e in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            ZStack {
                                let badge = platformBadge(e.note)
                                Circle().fill(badge.1).frame(width: 46, height: 46)
                                Text(badge.0).font(.system(size: 20, weight: .bold)).foregroundColor(.white)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(e.note).font(.headline).lineLimit(1)
                                Text("每月 \(e.repayDay ?? 0) 日还款").foregroundColor(.secondary).font(.subheadline)
                            }
                        }
                        Text("还有 \(daysLeft(e.repayDay ?? 1)) 天 · 提前1天提醒")
                            .font(.footnote.weight(.medium)).foregroundColor(kBlue)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(kBlue.opacity(0.1)).cornerRadius(16)
                    }
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                    .background(kCard).cornerRadius(22)
                    .onTapGesture { editing = e }
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("轻敲背面添加还款日").font(.title3.bold())
                    Text("打开花呗、借呗、白条、月付、分付或银行账单页，轻敲背面两下，自动认出平台和还款日，各平台分开提醒。还款不计入消费统计，提前一天提醒。")
                        .foregroundColor(.secondary).font(.subheadline)
                    Button { showAddRepay = true } label: {
                        Text("手动添加还款提醒").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(kOrange).foregroundColor(.white).cornerRadius(20)
                    }
                    Button("备用：手动选截屏") { showPicker = true }
                        .font(.footnote).foregroundColor(.secondary)
                }
                .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(kCard).cornerRadius(22)
                HStack {
                    Text("全部账单").font(.title3.bold())
                    Spacer()
                    Button("导出CSV") { exportCSV() }.font(.subheadline.weight(.semibold)).foregroundColor(kBlue)
                    Button("备份") { exportBackup() }.font(.subheadline.weight(.semibold)).foregroundColor(kBlue)
                    Button("恢复") { showRestore = true }.font(.subheadline.weight(.semibold)).foregroundColor(kBlue)
                }
                ForEach(s.items.filter { query.isEmpty || $0.note.contains(query) || $0.category.contains(query) || $0.source.contains(query) }) { e in
                    EntryRow(e: e).onTapGesture { editing = e }
                        .contextMenu { Button { s.delete(e) } label: { Text("删除") } }
                }
            }
            .padding(18)
            .padding(.bottom, 96)
        }
        .background(kBG.ignoresSafeArea())
        .sheet(isPresented: $showPicker) {
            ImagePicker { img in ocr(img) }
        }
        .sheet(item: $editing) { EditEntryView(entry: $0).environmentObject(s) }
        .sheet(isPresented: $showAddRepay) { AddRepayView().environmentObject(s) }
        .sheet(isPresented: $showRestore) { DocPicker { url in restore(url) } }
    }
    func share(_ url: URL) {
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let root = UIApplication.shared.windows.first(where: { $0.isKeyWindow })?.rootViewController {
            var top = root
            while let presented = top.presentedViewController { top = presented }
            vc.popoverPresentationController?.sourceView = top.view
            top.present(vc, animated: true, completion: nil)
        }
    }
    func exportCSV() {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm"
        var csv = "\u{FEFF}日期,类型,分类,金额,备注,来源\n"
        for e in s.items {
            let kind = e.isRepay ? "还款" : e.isIncome ? "收入" : "消费"
            csv += "\(df.string(from: e.date)),\(kind),\(e.category),\(String(format: "%.2f", e.amount)),\(e.note.replacingOccurrences(of: ",", with: " ")),\(e.source)\n"
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("探索记账账单.csv")
        try? csv.data(using: .utf8)?.write(to: url); share(url)
    }
    func exportBackup() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("探索记账备份.json")
        if let d = try? JSONEncoder().encode(s.items) { try? d.write(to: url); share(url) }
    }
    func restore(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Entry].self, from: d) else {
            s.msg = "备份文件不对，恢复失败"; return
        }
        s.items = list.sorted { $0.date > $1.date }; s.save()
        s.msg = "已恢复 \(list.count) 笔账单"
    }
    func ocr(_ img: UIImage) {
        guard let cg = img.cgImage else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let req = VNRecognizeTextRequest { req, _ in
                let text = (req.results as? [VNRecognizedTextObservation] ?? [])
                    .compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                DispatchQueue.main.async { s.addText(text, source: "截屏OCR") }
            }
            // 中文 OCR 是 iOS 16 才有；老系统只设它支持的语言，避免整单失败
            if #available(iOS 15.0, *) {
                let supported = (try? req.supportedRecognitionLanguages()) ?? []
                let want = ["zh-Hans", "en-US"].filter { supported.contains($0) }
                if !want.isEmpty { req.recognitionLanguages = want }
            } else {
                req.recognitionLanguages = ["en-US"] // iOS 14 无中文 OCR，备用入口以数字识别为主
            }
            req.recognitionLevel = .accurate
            try? VNImageRequestHandler(cgImage: cg).perform([req])
        }
    }
}

// MARK: - 统计（柱顶标金额 / 分类横条标金额+占比）
struct StatsView: View {
    @EnvironmentObject var s: Store
    @State var period = 1 // 0日 1月 2年
    @AppStorage("monthBudget") var budget = 0.0
    @State var budgetText = ""
    @AppStorage("saveGoal") var saveGoal = 0.0
    @AppStorage("saveNow") var saveNow = 0.0
    @State var goalText = ""
    @State var showFixed = false
    var buckets: [(String, Double)] {
        let cal = Calendar.current
        let exp = s.items.filter { !$0.isIncome && !$0.isRepay }
        if period == 0 {
            return (0..<12).map { i in
                let h = i * 2
                let v = exp.filter { cal.isDateInToday($0.date) && cal.component(.hour, from: $0.date) / 2 == i }
                    .reduce(0) { $0 + $1.amount }
                return ("\(h)时", v)
            }
        } else if period == 1 {
            let days = cal.range(of: .day, in: .month, for: Date())?.count ?? 30
            let today = cal.component(.day, from: Date())
            let start = max(1, today - 11)
            return (start...min(days, start + 11)).map { d in
                let v = exp.filter {
                    cal.isDate($0.date, equalTo: Date(), toGranularity: .month)
                        && cal.component(.day, from: $0.date) == d
                }.reduce(0) { $0 + $1.amount }
                return ("\(d)日", v)
            }
        } else {
            return (1...12).map { mo in
                let v = exp.filter {
                    cal.isDate($0.date, equalTo: Date(), toGranularity: .year)
                        && cal.component(.month, from: $0.date) == mo
                }.reduce(0) { $0 + $1.amount }
                return ("\(mo)月", v)
            }
        }
    }
    var byCat: [(String, Double)] {
        let cal = Calendar.current
        let f = s.items.filter {
            !$0.isIncome && !$0.isRepay && (period == 0 ? cal.isDateInToday($0.date)
                : period == 1 ? cal.isDate($0.date, equalTo: Date(), toGranularity: .month)
                : cal.isDate($0.date, equalTo: Date(), toGranularity: .year))
        }
        return Dictionary(grouping: f, by: { $0.category })
            .map { ($0.key, $0.value.reduce(0) { $0 + $1.amount }) }
            .sorted { $0.1 > $1.1 }
    }
    var body: some View {
        let sum = sums(s.items, period: period)
        let bs = buckets
        let maxV = max(1, bs.map { $0.1 }.max() ?? 1)
        let total = max(1, byCat.reduce(0) { $0 + $1.1 })
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("统计").font(.largeTitle.bold())
                Text("日 / 月 / 年，一眼看清").foregroundColor(.secondary)
                Picker("", selection: $period) {
                    Text("日").tag(0); Text("月").tag(1); Text("年").tag(2)
                }.pickerStyle(.segmented)
                HStack(spacing: 12) {
                    statCard("支出", sum.expense, kOrange)
                    statCard("收入", sum.income, kGreen)
                    statCard("结余", sum.balance, kBlue)
                }
                VStack(alignment: .leading, spacing: 14) {
                    Text(period == 0 ? "今日每2小时支出" : period == 1 ? "本月每日支出" : "今年每月支出")
                        .font(.headline)
                    HStack(alignment: .bottom, spacing: 6) {
                        ForEach(Array(bs.enumerated()), id: \.offset) { _, b in
                            VStack(spacing: 4) {
                                Text(b.1 > 0 ? String(format: "%.0f", b.1) : "")
                                    .font(.system(size: 10, weight: .medium)).lineLimit(1)
                                    .minimumScaleFactor(0.6)
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(b.1 == maxV && b.1 > 0 ? kOrange : kBlue)
                                    .frame(height: max(4, 150 * CGFloat(b.1 / maxV)))
                                Text(b.0).font(.system(size: 10)).foregroundColor(.secondary).lineLimit(1)
                                    .minimumScaleFactor(0.6)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 200, alignment: .bottom)
                }
                .padding(18).background(kCard).cornerRadius(22)
                VStack(alignment: .leading, spacing: 14) {
                    Text("花在哪了").font(.headline)
                    if byCat.isEmpty { Text("暂无消费数据").foregroundColor(.secondary).font(.subheadline) }
                    ForEach(byCat, id: \.0) { c in
                        HStack(spacing: 10) {
                            let icon = categoryIconByName(c.0)
                            ZStack {
                                Circle().fill(icon.1.opacity(0.15)).frame(width: 34, height: 34)
                                Image(systemName: safeSymbol(icon.0)).font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(icon.1)
                            }
                            Text(c.0).frame(width: 48, alignment: .leading)
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.12))
                                    RoundedRectangle(cornerRadius: 8).fill(kOrange)
                                        .frame(width: max(8, g.size.width * CGFloat(c.1 / total)))
                                }
                            }.frame(height: 16)
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(money0(c.1)).font(.subheadline.weight(.semibold))
                                Text("\(Int(c.1 / total * 100))%").font(.caption).foregroundColor(.secondary)
                            }.frame(width: 76, alignment: .trailing)
                        }
                    }
                }
                .padding(18).background(kCard).cornerRadius(22)

                // 预算提醒
                VStack(alignment: .leading, spacing: 10) {
                    Text("本月预算").font(.headline)
                    let me = sums(s.items, period: 1).expense
                    if budget > 0 {
                        Text("已花 \(money(me)) / 预算 \(money(budget))\(me > budget ? "，超了 \(money(me - budget))！" : "，还剩 \(money(budget - me))")")
                            .font(.subheadline.weight(.semibold)).foregroundColor(me > budget ? .red : kBlue)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.12))
                                RoundedRectangle(cornerRadius: 8).fill(me > budget ? Color.red : kOrange)
                                    .frame(width: min(g.size.width, g.size.width * CGFloat(me / budget)))
                            }
                        }.frame(height: 16)
                    }
                    HStack {
                        TextField("填月预算，如 3000", text: $budgetText).keyboardType(.decimalPad)
                        Button("保存预算") { budget = Double(budgetText) ?? 0 }.foregroundColor(kBlue)
                    }.padding(12).background(kBG).cornerRadius(12)
                }.padding(18).background(kCard).cornerRadius(22)
                // 分类占比环图
                VStack(alignment: .leading, spacing: 12) {
                    Text("分类占比").font(.headline)
                    if byCat.isEmpty { Text("暂无消费数据").foregroundColor(.secondary).font(.subheadline) }
                    else {
                        HStack(spacing: 18) {
                            ZStack {
                                ForEach(Array(byCat.enumerated()), id: \.offset) { i, c in
                                    let start = byCat.prefix(i).reduce(0) { $0 + $1.1 } / total
                                    Circle().trim(from: CGFloat(start), to: CGFloat(start + c.1 / total))
                                        .stroke(categoryIconByName(c.0).1, lineWidth: 26)
                                        .rotationEffect(.degrees(-90))
                                }
                            }.frame(width: 130, height: 130)
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(byCat.prefix(6), id: \.0) { c in
                                    HStack(spacing: 6) {
                                        Circle().fill(categoryIconByName(c.0).1).frame(width: 10, height: 10)
                                        Text("\(c.0) \(Int(c.1 / total * 100))%").font(.caption)
                                    }
                                }
                            }
                            Spacer()
                        }
                    }
                }.padding(18).background(kCard).cornerRadius(22)
                // 每月报告 + 存钱目标 + 固定支出
                VStack(alignment: .leading, spacing: 10) {
                    Text("每月报告").font(.headline)
                    let m = sums(s.items, period: 1)
                    let top = byCat.first
                    Text("本月收入 \(money(m.income))，支出 \(money(m.expense))，结余 \(money(m.balance))。\(top.map { "花得最多的是\($0.0) \(money($0.1))。" } ?? "")")
                        .font(.subheadline).foregroundColor(.secondary)
                    Divider()
                    Text("存钱目标").font(.headline)
                    if saveGoal > 0 {
                        Text("已存 \(money(saveNow)) / 目标 \(money(saveGoal))（\(Int(min(100, saveNow / saveGoal * 100)))%）")
                            .font(.subheadline.weight(.semibold)).foregroundColor(kGreen)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.12))
                                RoundedRectangle(cornerRadius: 8).fill(kGreen)
                                    .frame(width: min(g.size.width, g.size.width * CGFloat(saveNow / saveGoal)))
                            }
                        }.frame(height: 16)
                        HStack {
                            Button("存100") { saveNow += 100 }.foregroundColor(kBlue)
                            Button("存500") { saveNow += 500 }.foregroundColor(kBlue)
                            Button("清零") { saveNow = 0 }.foregroundColor(.red)
                        }.font(.subheadline.weight(.semibold))
                    }
                    HStack {
                        TextField("填存钱目标，如 10000", text: $goalText).keyboardType(.decimalPad)
                        Button("保存目标") { saveGoal = Double(goalText) ?? 0 }.foregroundColor(kBlue)
                    }.padding(12).background(kBG).cornerRadius(12)
                    Divider()
                    Button { showFixed = true } label: {
                        HStack { Image(systemName: "repeat"); Text("固定支出自动记（房租/话费）") }
                            .font(.subheadline.weight(.semibold)).foregroundColor(kBlue)
                    }
                }.padding(18).background(kCard).cornerRadius(22)
            }
            .padding(18)
            .padding(.bottom, 96)
        }
        .background(kBG.ignoresSafeArea())
        .sheet(isPresented: $showFixed) { FixedView().environmentObject(s) }
    }
    func statCard(_ t: String, _ v: Double, _ c: Color) -> some View {
        VStack(spacing: 4) {
            Text(t).font(.caption).foregroundColor(.secondary)
            Text(money(v)).font(.subheadline.bold()).foregroundColor(c).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 14)
        .background(kCard).cornerRadius(18)
    }
}


// MARK: - 固定支出
struct FixedView: View {
    @EnvironmentObject var s: Store
    @Environment(\.presentationMode) var pm
    @State var list: [FixedItem] = []
    @State var note = ""; @State var amountText = ""; @State var category = "住房"; @State var day = 1
    func load() {
        if let d = UserDefaults.standard.data(forKey: "fixedItems"),
           let l = try? JSONDecoder().decode([FixedItem].self, from: d) { list = l }
    }
    func persist() {
        if let d = try? JSONEncoder().encode(list) { UserDefaults.standard.set(d, forKey: "fixedItems") }
        s.applyFixed()
    }
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("每月到日子自动记一笔").foregroundColor(.secondary).font(.subheadline)
                    ForEach(list) { f in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(f.note).font(.body.weight(.medium))
                                Text("每月\(f.day)号 · \(f.category)").font(.caption).foregroundColor(.secondary)
                            }
                            Spacer(); Text(money(f.amount)).font(.body.weight(.semibold))
                            Button { list.removeAll { $0.id == f.id }; persist() } label: {
                                Image(systemName: "trash").foregroundColor(.red)
                            }
                        }.padding(14).background(kCard).cornerRadius(16)
                    }
                    TextField("名称，如房租", text: $note).padding(14).background(kCard).cornerRadius(16)
                    TextField("金额", text: $amountText).keyboardType(.decimalPad)
                        .padding(14).background(kCard).cornerRadius(16)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 10)], spacing: 10) {
                        ForEach(kCategories, id: \.self) { c in
                            Button { category = c } label: {
                                Text(c).font(.caption.weight(.medium))
                                    .foregroundColor(category == c ? .white : .primary)
                                    .frame(maxWidth: .infinity).padding(.vertical, 9)
                                    .background(category == c ? kBlue : kCard).cornerRadius(12)
                            }
                        }
                    }
                    HStack {
                        Text("每月几号记")
                        Spacer()
                        Button { day = max(1, day - 1) } label: { Image(systemName: "minus.circle.fill") }
                        Text("\(day) 号").frame(width: 56)
                        Button { day = min(28, day + 1) } label: { Image(systemName: "plus.circle.fill") }
                    }.padding(14).background(kCard).cornerRadius(16)
                    Button {
                        guard let a = Double(amountText), a > 0, !note.isEmpty else { return }
                        list.append(FixedItem(note: note, amount: a, category: category, day: day))
                        persist(); note = ""; amountText = ""
                    } label: {
                        Text("添加固定支出").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(kOrange).foregroundColor(.white).cornerRadius(16)
                    }
                }.padding(18)
            }.background(kBG.ignoresSafeArea())
            .navigationBarTitle("固定支出", displayMode: .inline)
            .navigationBarItems(leading: Button("完成") { pm.wrappedValue.dismiss() })
            .onAppear { load() }
        }
    }
}

// MARK: - 设置（分组列表：轻敲背面/通知扫描/数据离线/公众号/关于）
struct MineView: View {
    @EnvironmentObject var s: Store
    var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "v\(v) (\(b))"
    }
    @State var copied = false
    @State var importing = false
    @State var importMsg = ""
    @State var qrMsg = ""
    @State var copiedName = false
    let template = "jizhang://add?text="
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("设置").font(.largeTitle.bold())
                Text("ios探索社 出品").foregroundColor(.secondary)

                // 设置分组
                groupTitle("记账设置")
                VStack(alignment: .leading, spacing: 0) {
                    setRow("hand.tap.fill", kBlue, "轻敲背面", "截屏只看一眼，不存相册")
                    VStack(alignment: .leading, spacing: 12) {
                        step(1, "点「一键导入快捷指令」，弹出分享菜单后选「快捷指令」（新版敲完不进 App，弹窗选消费/收入和分类）")
                        step(2, "在快捷指令里点「添加快捷指令」")
                        step(3, "最后绑定：设置 → 辅助功能 → 触控 → 轻点背面 → 轻点两下 → 选「探索记账」。这一步 iOS 不让 App 代劳，必须自己点。")
                        Button {
                            importShortcut()
                        } label: {
                            Text(importing ? "正在准备…" : "一键导入快捷指令").font(.headline)
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                                .background(kBlue).foregroundColor(.white).cornerRadius(24)
                        }
                        .disabled(importing)
                        if !importMsg.isEmpty {
                            Text(importMsg).font(.footnote).foregroundColor(.secondary)
                        }
                        Text("说明：iOS 15 以上只让导入带签名的快捷指令，点导入时 App 会联网把这个指令文件发去签名服务签一次（只有指令本身，不含你的账单），签好立刻弹出导入。没网或签名失败时，可按下面手动建（iOS 14 备用，会打开 App）：截屏 → 提取图像中的文本 → URL 编码 → 文本「jizhang://add?text=已编码文本」→ 打开 URL；iOS 16+ 手动建：截屏 →「探索记账识别」（支付截屏选截屏结果，App 内识别）→ 显示通知。iOS 14 还可在设置 → 快捷指令里打开「允许不受信任的快捷指令」后导入未签名文件。")
                            .font(.caption).foregroundColor(.secondary)
                        HStack(spacing: 12) {
                            Button {
                                if let u = URL(string: "shortcuts://create-shortcut"),
                                   UIApplication.shared.canOpenURL(u) {
                                    UIApplication.shared.open(u, options: [:], completionHandler: nil)
                                } else if let u2 = URL(string: "shortcuts://"),
                                          UIApplication.shared.canOpenURL(u2) {
                                    UIApplication.shared.open(u2, options: [:], completionHandler: nil)
                                }
                            } label: {
                                Text("手动新建（备用）").font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 16).padding(.vertical, 11)
                                    .background(kBlue.opacity(0.12)).foregroundColor(kBlue).cornerRadius(22)
                            }
                            Button {
                                UIPasteboard.general.string = template
                                copied = true
                            } label: {
                                Text(copied ? "已复制" : "复制链接前缀").font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 16).padding(.vertical, 11)
                                    .background(kBlue.opacity(0.12)).foregroundColor(kBlue).cornerRadius(22)
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 16)
                    Divider().padding(.leading, 64)
                    Button { s.scanNotifications() } label: {
                        setRow("bell.fill", kOrange, "支付通知扫描", "巨魔版读支付通知自动记账")
                    }
                    .buttonStyle(PlainButtonStyle())
                    if !s.msg.isEmpty {
                        Text(s.msg).font(.footnote).foregroundColor(.secondary)
                            .padding(.horizontal, 16).padding(.bottom, 14)
                    }
                }
                .background(kCard).cornerRadius(22)

                groupTitle("数据")
                VStack(spacing: 0) {
                    setRow("lock.fill", kGreen, "数据与离线", "数据只存手机 · 全离线 · 无广告")
                }
                .background(kCard).cornerRadius(22)

                groupTitle("公众号")
                VStack(alignment: .leading, spacing: 0) {
                    setRow("qrcode", kBlue, "公众号 ios探索社", "保存二维码去微信扫，或复制名字搜一搜")
                    HStack(alignment: .top, spacing: 16) {
                        if let ui = UIImage(named: "qr") {
                            Image(uiImage: ui).resizable().scaledToFit()
                                .frame(width: 104, height: 104).cornerRadius(14)
                        } else {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14).fill(kBlue.opacity(0.12))
                                    .frame(width: 104, height: 104)
                                Text("ios探索社").font(.caption).foregroundColor(kBlue)
                            }
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Button {
                                saveQR()
                            } label: {
                                Text("保存二维码").font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14).padding(.vertical, 9)
                                    .background(kBlue).foregroundColor(.white).cornerRadius(20)
                            }
                            Button {
                                UIPasteboard.general.string = "ios探索社"
                                copiedName = true
                                qrMsg = "已复制，去微信搜一搜粘贴关注。"
                            } label: {
                                Text(copiedName ? "已复制" : "复制 ios探索社")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14).padding(.vertical, 9)
                                    .background(kBlue.opacity(0.12)).foregroundColor(kBlue).cornerRadius(20)
                            }
                            if !qrMsg.isEmpty {
                                Text(qrMsg).font(.caption).foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16).padding(.bottom, 16)
                }
                .background(kCard).cornerRadius(22)

                groupTitle("关于")
                VStack(spacing: 0) {
                    setRow("info.circle.fill", Color.gray, "关于探索记账", "版本 " + appVersion + " · ios探索社出品")
                }
                .background(kCard).cornerRadius(22)
            }
            .padding(18)
            .padding(.bottom, 96)
        }
        .background(kBG.ignoresSafeArea())
    }
    func groupTitle(_ t: String) -> some View {
        Text(t).font(.footnote.weight(.semibold)).foregroundColor(.secondary)
            .padding(.leading, 6).padding(.top, 4)
    }
    func setRow(_ icon: String, _ color: Color, _ title: String, _ subtitle: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(color).frame(width: 36, height: 36)
                Image(systemName: safeSymbol(icon))
                    .font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundColor(.primary)
                Text(subtitle).font(.caption).foregroundColor(.secondary).lineLimit(2)
            }
            Spacer()
            Image(systemName: safeSymbol("chevron.right"))
                .font(.system(size: 14, weight: .semibold)).foregroundColor(Color.gray.opacity(0.6))
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    // 保存公众号二维码到相册（只申请「添加照片」权限，不读相册）
    func saveQR() {
        guard let qr = UIImage(named: "qr") else {
            qrMsg = "二维码图片没打包进去，复制名字去微信搜吧。"
            return
        }
        // 白底加边距+名字，微信从相册识别更稳
        let size = CGSize(width: 900, height: 1020)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            qr.draw(in: CGRect(x: 90, y: 60, width: 720, height: 720))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 64),
                .foregroundColor: UIColor.black]
            let name = "微信公众号 ios探索社" as NSString
            let w = name.size(withAttributes: attrs).width
            name.draw(at: CGPoint(x: (size.width - w) / 2, y: 830), withAttributes: attrs)
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            DispatchQueue.main.async {
                guard status == .authorized || status == .limited else {
                    qrMsg = "没给相册权限，保存不了。可以复制名字去微信搜一搜，或在设置里允许「添加照片」。"
                    return
                }
                PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.creationRequestForAsset(from: img)
                } completionHandler: { ok, _ in
                    DispatchQueue.main.async {
                        qrMsg = ok ? "已保存到相册，去微信扫一扫从相册选这张图关注。"
                                   : "保存失败，复制名字去微信搜一搜吧。"
                    }
                }
            }
        }
    }
    // 一键导入：内置未签名指令 -> Shortcuty 签名服务签一次 -> 分享菜单选「快捷指令」导入
    // iOS 15+ 拒绝未签名 .shortcut 且已移除「允许不受信任的快捷指令」开关，必须签名。
    func importShortcut() {
        guard !importing else { return }
        guard let path = Bundle.main.path(forResource: "unsigned", ofType: "shortcut"),
              let raw = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            importMsg = "指令文件没打包进去，请用下面手动新建。"
            return
        }
        importing = true
        importMsg = "正在签名，稍等几秒…"
        let boundary = "JiZhangBoundary\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"探索记账.shortcut\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(raw)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        var req = URLRequest(url: URL(string: "https://sign.shortcuty.app/api/v1/sign")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        URLSession.shared.dataTask(with: req) { data, resp, err in
            DispatchQueue.main.async {
                importing = false
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard err == nil, code == 200, let data = data,
                      data.count > 4, data.prefix(4) == Data("AEA1".utf8) else {
                    // 签名失败兜底：分享未签名文件（iOS 14 允许不受信任时可导入）
                    importMsg = "签名没成功（检查网络再试）。已弹出未签名文件，iOS 14 打开「允许不受信任的快捷指令」可导入；iOS 15 以上请联网重试或手动新建。"
                    shareFile(raw)
                    return
                }
                importMsg = "签好了，在分享菜单里选「快捷指令」，再点「添加快捷指令」。"
                shareFile(data)
            }
        }.resume()
    }
    func shareFile(_ data: Data) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("探索记账.shortcut")
        try? data.write(to: url)
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let root = UIApplication.shared.windows.first(where: { $0.isKeyWindow })?.rootViewController {
            var top = root
            while let presented = top.presentedViewController { top = presented }
            vc.popoverPresentationController?.sourceView = top.view
            vc.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
            top.present(vc, animated: true, completion: nil)
        }
    }
    func step(_ n: Int, _ t: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(kBlue).frame(width: 26, height: 26)
                Text("\(n)").font(.caption.bold()).foregroundColor(.white)
            }
            Text(t).font(.subheadline)
            Spacer()
        }
    }
}

struct DocPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void
    @Environment(\.presentationMode) var pm
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(documentTypes: ["public.json", "public.data"], in: .import)
        vc.delegate = context.coordinator; return vc
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coord { Coord(self) }
    final class Coord: NSObject, UIDocumentPickerDelegate {
        let parent: DocPicker; init(_ p: DocPicker) { parent = p }
        func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let u = urls.first { parent.onPick(u) }; parent.pm.wrappedValue.dismiss()
        }
        func documentPickerWasCancelled(_ c: UIDocumentPickerViewController) { parent.pm.wrappedValue.dismiss() }
    }
}
// iOS 14 备用选图（替代 iOS 16 的 PhotosPicker）
struct ImagePicker: UIViewControllerRepresentable {
    var onPick: (UIImage) -> Void
    @Environment(\.presentationMode) var presentationMode
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .photoLibrary
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: ImagePicker
        init(_ parent: ImagePicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage { parent.onPick(img) }
            parent.presentationMode.wrappedValue.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.presentationMode.wrappedValue.dismiss()
        }
    }
}
