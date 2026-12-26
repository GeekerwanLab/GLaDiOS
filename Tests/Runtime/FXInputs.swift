import Foundation
@main struct Run {
 static func main() throws {
  typealias F = BCDLocalFX
  let pad=F.Size(2316,1512)
  func plan(_ s:[String:String],_ screen:F.Size = F.Size(2316,1512),_ base:String="968x632")throws->F.Plan?{
   try F.plan(s,resolution:base,screen:screen).get()
  }
  let off=try plan([:])
  precondition(off==nil)
  for p in F.presets{
   for base in ["968x632","1920x1080","1024x768","1280x720",""]{
    for size in [pad,F.Size(1512,2316),F.Size(2388,1668),F.Size(2732,2048),F.Size(2048,1536),F.Size(3840,2160),F.Size(2360,1640)] {
     let result=try plan([F.key:p.0],size,base)!
     if base=="968x632" && size==pad {print(p.1,result.labels,result.factors)}
     precondition((1...2).contains(result.t) && (1...2).contains(result.s))
     precondition(abs(result.t-p.2)<0.01 && abs(result.s-p.3)<0.01)
     for v in [result.render,result.middle,result.output] {
      precondition(v.w%2==0 && v.h%2==0 && v.w<=max(size.w,size.h) && v.h<=min(size.w,size.h))
     }
     let expected=(F.Size.parse(base)?.ratio ?? size.ratio)
     if !base.isEmpty { precondition(abs(result.output.ratio/expected - 1)<0.006) }
    }
   }
  }
  func custom(_ i:String,_ t:String,_ s:String)->[String:String]{ [F.key:"custom",F.input:i,F.temporal:t,F.spatial:s] }
  let a=try plan(custom("772×504","1.5","2"))!
  precondition(a.gameScale == "67%")
  precondition(a.gameNote(path:"ngx",wukong:true).contains("DLAA"))
  precondition(!a.gameNote(path:"native",wukong:true).contains("DLAA"))
  precondition(!a.gameNote(path:"ngx",wukong:false).contains("DLAA"))
  for v in [custom("772 x 504","","2"),custom("772X504","1,5",""),custom("","1.50","2.0")] {
   let b=try plan(v);precondition(b==a)
  }
  for v in [custom("772×504","1.5","1.1"),custom("1280x720","1.1",""),custom("1x1","",""),custom("","NaN","2"),custom("","2","inf"),custom("","0.99","2"),custom("","2.01","2"),custom("0x100","1","1"),custom("640x480\nx=1","1","1"),custom("","-1","1"),custom("100000000000000000000x10000000000000000000","1","2"),custom("771x504","1.5","2")]{
    do{_ = try plan(v);fatalError("invalid plan accepted \(v)")}catch is F.Issue{}
  }
  print("175 aspect and device cases, disable, auto field solving, invalid and overflow inputs PASS")
 }
}
