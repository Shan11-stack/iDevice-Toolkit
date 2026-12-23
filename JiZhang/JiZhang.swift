
import SwiftUI
import Vision
import PhotosUI
import UIKit

struct Entry: Codable, Identifiable {
 var id=UUID(); var amount:Double; var note:String; var source:String; var category:String; var date:Date; var hash:String
}
struct Parser {
 static func parse(_ text:String, source:String)->Entry? {
  let t=text.replacingOccurrences(of:",",with:"")
  let patterns=["(?:¥|￥|CNY|人民币)\\s*([0-9]+(?:\\.[0-9]{1,2})?)","(?:支付|付款|消费|支出|扣款|金额)[^0-9]{0,12}([0-9]+(?:\\.[0-9]{1,2})?)\\s*元?","([0-9]+\\.[0-9]{2})\\s*元"]
  var amt:Double?
  for p in patterns { if let r=try? NSRegularExpression(pattern:p), let m=r.firstMatch(in:t,range:NSRange(t.startIndex...,in:t)), m.numberOfRanges>1, let rr=Range(m.range(at:1),in:t) { amt=Double(t[rr]); break } }
  guard let a=amt,a>0,a<1000000 else{return nil}
  let src = t.contains("微信") ? "微信支付" : t.contains("支付宝") ? "支付宝" : (t.contains("信用卡")||t.contains("银行")) ? "信用卡/银行" : source
  let cat = ["餐饮":["餐","饭","外卖","咖啡","奶茶"],"交通":["打车","地铁","公交","加油","停车"],"购物":["淘宝","京东","拼多多","超市","商场"],"缴费":["电费","水费","话费","燃气"]].first{ $0.value.contains{ t.contains($0)} }?.key ?? "其他"
  let line=t.split(separator:"\n").map(String.init).first{ $0.count>1 && $0.count<40 } ?? src
  return Entry(amount:a,note:line,source:src,category:cat,date:Date(),hash:String(abs((t+String(a)).hashValue)))
 }
}
final class Store:ObservableObject{
 @Published var items:[Entry]=[]; @Published var msg=""
 let file=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("entries.json")
 init(){ if let d=try? Data(contentsOf:file),let v=try? JSONDecoder().decode([Entry].self,from:d){items=v} }
 func save(){ if let d=try? JSONEncoder().encode(items){try? d.write(to:file)} }
 func add(_ e:Entry){ if items.contains(where:{$0.hash==e.hash}){msg="已记过，跳过重复";return}; items.insert(e,at:0);save();msg="已记 ¥\(String(format:"%.2f",e.amount))" }
 func scanNotifications(){
  // TrollStore no-sandbox: scan BulletinBoard stores for payment text (best-effort, iOS16)
  let roots=["/var/mobile/Library/BulletinBoard","/var/mobile/Library/UserNotifications","/private/var/mobile/Library/BulletinBoard"]
  var found=0
  for root in roots{
   guard let en=FileManager.default.enumerator(atPath:root) else{continue}
   for case let f as String in en{
    let path=root+"/"+f
    guard let d=try? Data(contentsOf:URL(fileURLWithPath:path)), d.count<20_000_000 else{continue}
    let s=String(decoding:d,as:UTF8.self)
    if (s.contains("微信")||s.contains("支付宝")||s.contains("信用卡")||s.contains("消费")) , let e=Parser.parse(s,source:"通知"){ if !items.contains(where:{$0.hash==e.hash}){items.insert(e,at:0);found+=1} }
   }
  }
  save(); msg=found>0 ? "通知扫描新增 \(found) 笔" : "通知里没扫到新支付（微信没通知时用截屏OCR）"
 }
}
@main struct AppMain:App{ @StateObject var s=Store(); var body:some Scene{WindowGroup{ContentView().environmentObject(s).onOpenURL{url in
 if let c=URLComponents(url:url,resolvingAgainstBaseURL:false),let a=c.queryItems?.first(where:{$0.name=="amount"})?.value,let v=Double(a){s.add(Entry(amount:v,note:c.queryItems?.first(where:{$0.name=="note"})?.value ?? "快捷指令",source:"快捷指令",category:"其他",date:Date(),hash:UUID().uuidString))}
}}}}
struct ContentView:View{
 @EnvironmentObject var s:Store; @State var amt=""; @State var note=""; @State var pick:PhotosPickerItem?
 var monthTotal:Double{ s.items.filter{Calendar.current.isDate($0.date,equalTo:Date(),toGranularity:.month)}.reduce(0){$0+$1.amount} }
 var body:some View{NavigationView{VStack{
  Text("本月支出 ¥\(String(format:"%.2f",monthTotal))").font(.title2.bold())
  if !s.msg.isEmpty{Text(s.msg).foregroundColor(.secondary).font(.footnote)}
  HStack{TextField("金额",text:$amt).keyboardType(.decimalPad);TextField("备注",text:$note);Button("记一笔"){if let v=Double(amt){s.add(Entry(amount:v,note:note.isEmpty ? "手动":note,source:"手动",category:"其他",date:Date(),hash:UUID().uuidString));amt="";note=""}}}
  HStack{
   Button("扫描支付通知"){s.scanNotifications()}
   PhotosPicker(selection:$pick,matching:.images){Text("截屏OCR记账")}
  }.buttonStyle(.borderedProminent)
  Text("背敲截屏后打开本App选最新截图即可OCR；全离线，数据只存本机。").font(.footnote).foregroundColor(.secondary)
  List{ForEach(s.items){e in HStack{VStack(alignment:.leading){Text(e.note);Text("\(e.source) · \(e.category) · \(e.date.formatted(date:.abbreviated,time:.shortened))").font(.caption).foregroundColor(.secondary)};Spacer();Text("¥\(String(format:"%.2f",e.amount))")}}.onDelete{idx in s.items.remove(atOffsets:idx);s.save()}}
 }.padding().navigationTitle("自动记账")
 .onChange(of:pick){item in Task{ guard let item,let d=try? await item.loadTransferable(type:Data.self),let img=UIImage(data:d),let cg=img.cgImage else{return}
   let req=VNRecognizeTextRequest{req,_ in let text=(req.results as? [VNRecognizedTextObservation] ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:"\n"); DispatchQueue.main.async{ if let e=Parser.parse(text,source:"截屏OCR"){s.add(e)}else{s.msg="截图里没识别到金额"} } }
   req.recognitionLanguages=["zh-Hans","en-US"]; req.recognitionLevel=.accurate
   try? VNImageRequestHandler(cgImage:cg).perform([req]) } }
 }}
}
