
import SwiftUI
import Vision
import PhotosUI
import UIKit
import UserNotifications

struct Entry: Codable, Identifiable {
 var id=UUID(); var amount:Double; var note:String; var source:String; var category:String; var date:Date; var hash:String
 var isIncome:Bool=false; var repayDay:Int?=nil
 var isRepay:Bool{ category=="还款" }
}
struct Parser {
 static func parse(_ text:String, source:String)->Entry? {
  let t=text.replacingOccurrences(of:",",with:"")
  var repayDay:Int?
  if let r=try? NSRegularExpression(pattern:"(?:还款日|每月)[^0-9]{0,6}([0-9]{1,2})\\s*[日号]"),let m=r.firstMatch(in:t,range:NSRange(t.startIndex...,in:t)),m.numberOfRanges>1,let rr=Range(m.range(at:1),in:t){repayDay=Int(t[rr])}
  let isRepay=t.contains("还款")||t.contains("账单日")||repayDay != nil
  let patterns=["(?:¥|￥|CNY|人民币)\\s*([0-9]+(?:\\.[0-9]{1,2})?)","(?:支付|付款|消费|支出|扣款|金额|应还|还款)[^0-9]{0,12}([0-9]+(?:\\.[0-9]{1,2})?)\\s*元?","([0-9]+\\.[0-9]{2})\\s*元"]
  var amt:Double?
  for p in patterns { if let r=try? NSRegularExpression(pattern:p), let m=r.firstMatch(in:t,range:NSRange(t.startIndex...,in:t)), m.numberOfRanges>1, let rr=Range(m.range(at:1),in:t) { amt=Double(t[rr]); break } }
  if amt==nil && isRepay { amt=0 }
  guard let a=amt,a>=0,a<1000000 else{return nil}
  let src=t.contains("微信") ? "微信支付" : t.contains("支付宝") ? "支付宝" : (t.contains("信用卡")||t.contains("银行")) ? "信用卡/银行" : source
  let income=t.contains("收款")||t.contains("到账")||t.contains("收入")||t.contains("工资")
  let cat=isRepay ? "还款" : (["餐饮":["餐","饭","外卖","咖啡","奶茶"],"交通":["打车","地铁","公交","加油","停车"],"购物":["淘宝","京东","拼多多","超市","商场"],"缴费":["电费","水费","话费","燃气"]].first{ $0.value.contains{ t.contains($0)} }?.key ?? "其他")
  let line=t.split(separator:"\n").map(String.init).first{ $0.count>1 && $0.count<40 } ?? src
  return Entry(amount:a,note:line,source:src,category:cat,date:Date(),hash:String(abs((t+String(a)).hashValue)),isIncome:income,repayDay:repayDay)
 }
}
final class Store:ObservableObject{
 @Published var items:[Entry]=[]; @Published var msg=""
 let file=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("entries.json")
 init(){ if let d=try? Data(contentsOf:file),let v=try? JSONDecoder().decode([Entry].self,from:d){items=v} }
 func save(){ if let d=try? JSONEncoder().encode(items){try? d.write(to:file)} }
 func add(_ e:Entry){ if items.contains(where:{$0.hash==e.hash}){msg="已记过，跳过重复";return}; items.insert(e,at:0);save();msg=e.isRepay ? "已记还款日\(e.repayDay.map{String($0)} ?? "?")号（不计消费）" : "已记 ¥\(String(format:"%.2f",e.amount))"; if let d=e.repayDay{scheduleRepay(day:d,note:e.note)} }
 func scheduleRepay(day:Int,note:String){
  let c=UNUserNotificationCenter.current(); c.requestAuthorization(options:[.alert,.sound]){_,_ in}
  var dc=DateComponents(); dc.day=max(1,day-1); dc.hour=9
  let content=UNMutableNotificationContent(); content.title="明天还款日"; content.body="\(note) 明天\(day)号还款，记得处理"; content.sound=.default
  c.add(UNNotificationRequest(identifier:"repay-\(day)-\(note)",content:content,trigger:UNCalendarNotificationTrigger(dateMatching:dc,repeats:true)))
 }
 func scanNotifications(){
  let roots=["/var/mobile/Library/BulletinBoard","/var/mobile/Library/UserNotifications","/private/var/mobile/Library/BulletinBoard"]
  var found=0
  for root in roots{ guard let en=FileManager.default.enumerator(atPath:root) else{continue}
   for case let f as String in en{ let path=root+"/"+f
    guard let d=try? Data(contentsOf:URL(fileURLWithPath:path)),d.count<20_000_000 else{continue}
    let s=String(decoding:d,as:UTF8.self)
    if (s.contains("微信")||s.contains("支付宝")||s.contains("信用卡")||s.contains("消费")),let e=Parser.parse(s,source:"通知"),!items.contains(where:{$0.hash==e.hash}){items.insert(e,at:0);found+=1;if let rd=e.repayDay{scheduleRepay(day:rd,note:e.note)}}
   } }
  save(); msg=found>0 ? "通知扫描新增 \(found) 笔" : "通知里没扫到新支付（微信没通知时用截屏OCR）"
 }
}
@main struct AppMain:App{ @StateObject var s=Store(); var body:some Scene{WindowGroup{RootView().environmentObject(s).onOpenURL{url in
 if let c=URLComponents(url:url,resolvingAgainstBaseURL:false),let a=c.queryItems?.first(where:{$0.name=="amount"})?.value,let v=Double(a){s.add(Entry(amount:v,note:c.queryItems?.first(where:{$0.name=="note"})?.value ?? "快捷指令",source:"快捷指令",category:"其他",date:Date(),hash:UUID().uuidString))}
}}}}
struct RootView:View{ @State var splash=true; var body:some View{ ZStack{ ContentView(); if splash{ SplashView().onTapGesture{splash=false} } }.onAppear{DispatchQueue.main.asyncAfter(deadline:.now()+2.5){splash=false}} } }
struct SplashView:View{ var body:some View{ ZStack{ Color.black.ignoresSafeArea()
 VStack(spacing:14){
  if let p=Bundle.main.path(forResource:"splash",ofType:"png"),let ui=UIImage(contentsOfFile:p){Image(uiImage:ui).resizable().scaledToFit()}
  Text("ios探索社 · 探索记账").foregroundColor(.white).font(.headline)
  Text("轻敲背面，账就记好了").foregroundColor(.gray).font(.footnote)
  if let p=Bundle.main.path(forResource:"qr",ofType:"png"),let ui=UIImage(contentsOfFile:p){Image(uiImage:ui).resizable().scaledToFit().frame(width:110,height:110).background(Color.white).cornerRadius(10)}
  Text("扫码关注公众号 ios探索社").foregroundColor(.gray).font(.caption)
 }.padding() } } }
struct ContentView:View{
 @EnvironmentObject var s:Store; @State var amt=""; @State var note=""; @State var pick:PhotosPickerItem?; @State var period=1; @State var income=false
 func inPeriod(_ d:Date)->Bool{ let cal=Calendar.current; return period==0 ? cal.isDateInToday(d) : period==1 ? cal.isDate(d,equalTo:Date(),toGranularity:.month) : cal.isDate(d,equalTo:Date(),toGranularity:.year) }
 var filtered:[Entry]{s.items.filter{inPeriod($0.date)}}
 var expense:Double{filtered.filter{!$0.isIncome && !$0.isRepay}.reduce(0){$0+$1.amount}}
 var incomeSum:Double{filtered.filter{$0.isIncome}.reduce(0){$0+$1.amount}}
 var byCat:[(String,Double)]{ Dictionary(grouping:filtered.filter{!$0.isIncome && !$0.isRepay},by:{$0.category}).map{($0.key,$0.value.reduce(0){$0+$1.amount})}.sorted{$0.1>$1.1} }
 var body:some View{NavigationView{ScrollView{VStack(spacing:14){
  Picker("",selection:$period){Text("日").tag(0);Text("月").tag(1);Text("年").tag(2)}.pickerStyle(.segmented)
  HStack(spacing:12){
   card("支出",expense,.orange); card("收入",incomeSum,.green); card("结余",incomeSum-expense,.blue)
  }
  if !byCat.isEmpty{ VStack(alignment:.leading){Text("消费分类（还款不计）").bold()
   ForEach(byCat,id:\.0){c in HStack{Text(c.0).frame(width:50,alignment:.leading); GeometryReader{g in RoundedRectangle(cornerRadius:5).fill(LinearGradient(colors:[.orange,.pink],startPoint:.leading,endPoint:.trailing)).frame(width:max(6,g.size.width*CGFloat(c.1/max(1,byCat.first?.1 ?? 1))))}.frame(height:14); Text("¥\(String(format:"%.0f",c.1))").font(.caption)} }
  }.padding().background(Color(.secondarySystemBackground)).cornerRadius(16) }
  let repays=s.items.filter{$0.isRepay && $0.repayDay != nil}
  if !repays.isEmpty{ VStack(alignment:.leading){Text("还款提醒（提前一天）").bold(); ForEach(repays){e in Text("每月\(e.repayDay!)号 · \(e.note)").font(.footnote)} }.frame(maxWidth:.infinity,alignment:.leading).padding().background(Color.orange.opacity(0.12)).cornerRadius(16) }
  if !s.msg.isEmpty{Text(s.msg).foregroundColor(.secondary).font(.footnote)}
  HStack{TextField("金额",text:$amt).keyboardType(.decimalPad);TextField("备注",text:$note);Toggle("收入",isOn:$income).fixedSize();Button("记"){if let v=Double(amt){s.add(Entry(amount:v,note:note.isEmpty ? "手动":note,source:"手动",category:note.contains("还款") ? "还款":"其他",date:Date(),hash:UUID().uuidString,isIncome:income));amt="";note=""}}}
  VStack(alignment:.leading,spacing:6){Text("轻敲背面自动记账").bold()
   Text("1. 快捷指令新建：截屏 → 提取图像中的文本 → 打开URL jizhang://add?amount=金额").font(.footnote)
   Text("2. 设置→辅助功能→触控→轻点背面→轻点两下，选刚建的快捷指令").font(.footnote)
   Text("3. 支付后轻敲背面两下即可；也可回本App用截屏OCR").font(.footnote)
   Button("打开快捷指令App"){if let u=URL(string:"shortcuts://"){UIApplication.shared.open(u)}}
  }.frame(maxWidth:.infinity,alignment:.leading).padding().background(Color.blue.opacity(0.10)).cornerRadius(16)
  HStack{ Button("扫描支付通知"){s.scanNotifications()}; PhotosPicker(selection:$pick,matching:.images){Text("截屏OCR记账")} }.buttonStyle(.borderedProminent)
  Text("背敲截屏后选最新截图OCR；还款截图自动提取还款日。全部离线。").font(.footnote).foregroundColor(.secondary)
  ForEach(s.items){e in HStack{VStack(alignment:.leading){Text(e.note);Text("\(e.source) · \(e.category)\(e.repayDay.map{" · 每月\($0)号"} ?? "") · \(e.date.formatted(date:.abbreviated,time:.shortened))").font(.caption).foregroundColor(.secondary)};Spacer();Text("\(e.isIncome ? "+":"-")¥\(String(format:"%.2f",e.amount))").foregroundColor(e.isRepay ? .gray : e.isIncome ? .green : .primary)}.padding(.vertical,4)}
 }.padding()}.navigationTitle("探索记账")
 .onChange(of:pick){item in Task{ guard let item,let d=try? await item.loadTransferable(type:Data.self),let img=UIImage(data:d),let cg=img.cgImage else{return}
   let req=VNRecognizeTextRequest{req,_ in let text=(req.results as? [VNRecognizedTextObservation] ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:"\n"); DispatchQueue.main.async{ if let e=Parser.parse(text,source:"截屏OCR"){s.add(e)}else{s.msg="截图里没识别到金额/还款日"} } }
   req.recognitionLanguages=["zh-Hans","en-US"]; req.recognitionLevel=.accurate
   try? VNImageRequestHandler(cgImage:cg).perform([req]) } }
 }}
 func card(_ t:String,_ v:Double,_ c:Color)->some View{ VStack{Text(t).font(.caption).foregroundColor(.secondary);Text("¥\(String(format:"%.2f",v))").bold().foregroundColor(c)}.frame(maxWidth:.infinity).padding().background(Color(.secondarySystemBackground)).cornerRadius(16) }
}
