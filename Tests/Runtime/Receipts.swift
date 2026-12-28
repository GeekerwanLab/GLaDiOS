import Foundation
@main struct Checks {
    typealias R=BCDLocalFXReceipt
    static let both = deckText("两段均已生效", "Both Stages Active")
    static let onlySpatial = deckText("仅检测到空域", "Only Spatial Upscaling Detected")
    static let onlyTemporal = deckText("仅检测到时域", "Only Temporal Upscaling Detected")
    static let resized = deckText("实际尺寸有变化", "Actual Dimensions Changed")
    static let gpuFailure = deckText("GPU 执行失败", "GPU Execution Failed")
    static let noFrames = deckText("未收到超分帧", "No Upscaled Frames Received")

    // A second launch reuses the profile's files. No pass from the previous
    // launch may supply, or invalidate, a stage of the new request.
    static func dualLaunch(_ dims:String) throws {
        let id=String(format:"%016llx",UInt64.random(in:1...UInt64.max))
        let base=R.base(id)!
        let request=base.appendingPathExtension("request")
        let t=URL(fileURLWithPath:base.path+"-0.txt")
        let s=URL(fileURLWithPath:base.path+"-1.txt")
        let files=[request,t,s]
        precondition(files.allSatisfy{ !FileManager.default.fileExists(atPath:$0.path) })
        defer { for file in files { try? FileManager.default.removeItem(at:file) } }
        R.mark(id,"dual",dims)
        let token=String(cString:getenv("BCD_FX_LAUNCH")!)
        let line=try String(contentsOf:request,encoding:.utf8)
        precondition(line=="\(token) dual \(dims)")
        try "\(token) 1 772 504 1158 756".write(to:t,atomically:true,encoding:.utf8)
        try "\(token) 1 1158 756 2316 1512".write(to:s,atomically:true,encoding:.utf8)
        precondition(R.read(id,matching:token)?.status==both)
        R.mark(id,"xess",dims)
        precondition(R.read(id,matching:token)==nil)
        precondition(R.read(id)?.status==noFrames)
    }

    static func main() throws {
        let n="0123456789abcdef"
        let dims="772,504,1158,756,2316,1512"
        let a=n+" ngx "+dims
        let b=n+" native "+dims
        let t=n+" 1 772 504 1158 756"
        let s=n+" 1 1158 756 2316 1512"
        precondition(R.parse(a,t,s)?.status==both)
        precondition(R.parse(a,"0000000000000000 1 772 504 1158 756",s)?.status==onlySpatial)
        precondition(R.parse(a,t,nil)?.status==onlyTemporal)
        precondition(R.parse(b,nil,s)?.status==deckText("空域已生效", "Spatial Upscaling Active"))
        precondition(R.parse(a,n+" 0 772 504 1158 756",s)?.status==gpuFailure)
        precondition(R.parse(a,n+" 1 810 504 1158 756",s)?.status==resized)
        precondition(R.parse(a,t,n+" 1 1158 756 2200 1512")?.status==resized)
        precondition(R.parse(a,nil,nil)?.status==noFrames)
        precondition(R.parse(n+" ngx 772,504,1158,756,1158,756",t,nil)?.status==deckText("时域已生效", "Temporal Upscaling Active"))
        precondition(R.parse(a,String(repeating:"%",count:120),s)?.temporal==nil)
        precondition(R.parse(n+" ngx 772,504",nil,nil)==nil)
        precondition(R.parse(a,n+" 1 -1 360 256 820",nil)?.temporal==nil)
        precondition(R.base("../../../../tmp/")==nil)
        precondition(R.parse(a,t,s)?.hud?.0=="772×504")
        precondition(R.parse(a,t,s)?.hud?.1=="2316×1512")
        precondition(R.parse(a,t,s)?.hud?.2==deckText("时域 1158×756 › 空域 2316×1512", "Temporal 1158×756 › Spatial 2316×1512"))
        precondition(R.parse(a,nil,s)?.hud?.2==deckText("空域 2316×1512", "Spatial 2316×1512"))
        precondition(R.parse(a,t,nil)?.hud?.2==deckText("时域 1158×756", "Temporal 1158×756"))
        precondition(R.parse(a,nil,nil)?.hud==nil)
        precondition(R.parse(a,t,n+" 1 1200 800 2316 1512")?.hud?.0=="1200×800")
        precondition(R.parse(n+" unknown "+dims,t,s)==nil)
        let observed = n+" 1 776 508 1158 756"
        let live = R.parse(a,observed,s)
        precondition(live?.status==both)
        precondition(live?.note.contains("776×508")==true)
        precondition(live?.temporal?.w==776 && live?.temporal?.h==508)
        precondition(R.parse(a,observed,n+" 1 1158 754 2316 1512")?.status==resized)
        precondition(R.parse(a,n+" 1 776 508 1158 752",s)?.status==resized)
        precondition(R.parse(a,n+" 1 780 504 1158 756",s)?.status==resized)
        let letter = R.parse(a,n+" 1 776 436 1158 651",s)
        precondition(letter?.status==both)
        precondition(letter?.hud?.0=="776×436" && letter?.hud?.1=="2316×1512")
        precondition(letter?.hud?.2==deckText("时域 1158×651 · 空域 1158×756›2316×1512", "Temporal 1158×651 · Spatial 1158×756›2316×1512"))
        precondition(letter?.note.contains(deckText("合成", "composited"))==true)
        precondition(R.parse(a,n+" 1 600 338 1158 651",s)?.status==resized)
        precondition(R.parse(a,n+" 1 776 508 1158 651",s)?.status==resized)
        precondition(R.parse(a,n+" 1 776 508 1200 764",s)?.status==resized)
        precondition(R.parse(a,n+" 1 640 504 960 756",s)?.status==both)
        precondition(R.parse(a,n+" 1 772 504 1158 756",n+" 1 1200 800 2316 1512")?.status==resized)
        let xe=n+" xess "+dims
        precondition(R.parse(xe,t,s)?.status==both)
        precondition(R.parse(xe,nil,s)?.status==onlySpatial)
        precondition(R.parse(xe,"0000000000000000 1 772 504 1158 756",s)?.temporal==nil)
        precondition(R.parse(xe,n+" 0 772 504 1158 756",s)?.status==gpuFailure)
        let dual=n+" dual "+dims
        precondition(R.parse(dual,t,s)?.hud?.2==deckText("时域 1158×756 › 空域 2316×1512", "Temporal 1158×756 › Spatial 2316×1512"))
        precondition(R.parse(dual,n+" 0 772 504 1158 756",s)?.status==gpuFailure)
        precondition(R.parse(dual,"0000000000000000 0 772 504 1158 756",s)?.status==onlySpatial)
        precondition(R.parse(dual,t,"0000000000000000 1 1158 756 2316 1512")?.status==onlyTemporal)
        precondition(R.parse(dual,nil,nil)?.hud==nil)
        precondition(R.parse(n+" dualx "+dims,t,s)==nil)
        try dualLaunch(dims)
        print("PASS: FX receipts across NGX, XeSS, dual and native launches")
    }
}
