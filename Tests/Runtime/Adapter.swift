import Foundation
struct LogStore {
    static let shared = LogStore()
    func log(_ line: String) {}
}
@main enum Test {
    static func main() {
        typealias A = BCDLocalFXAdapter
        let initial = ["dxgi.customDeviceId=2544","dxgi.customVendorId=1002","dxgi.customDeviceDesc=\"Apple\"","dxgi.maxFrameLatency=2"]
        let identity = ["dxgi.customVendorId=10de", "dxgi.customDeviceId=2684", "dxgi.customDeviceDesc=\"NVIDIA GeForce RTX 4090\""]
        var opts = initial
        for opt in ["","native","invalid"] {
            setenv("BCD_FX_PATH",opt,1)
            A.apply(&opts)
            precondition(opts==initial)
        }
        setenv("BCD_FX_PATH","ngx",1)
        A.apply(&opts)
        precondition(opts==["dxgi.maxFrameLatency=2"]+identity)
        let env = ["MADEIRA_GPU_DEVICE":"2684","MADEIRA_GPU_VENDOR":"10de","MADEIRA_NVAPI_DEVICE_ID":"2684","MADEIRA_GPU_NAME":A.card.name,
                   "DXMT_ENABLE_NVEXT":"1","MADEIRA_KMT_ADAPTER":"1","MADEIRA_DXGI_SRC":"1"]
        for (k,v) in env {precondition(String(cString:getenv(k))==v)}
        for len in 0...300 {
            let base=["dxgi.option="+String(repeating:"x",count:len)]
            let expected=base+identity
            precondition(A.options(base)==(expected.joined(separator:";").utf16.count<=259 ? expected : nil))
            precondition(A.options(base+identity)==A.options(base))
        }
        print("PASS 614 NVIDIA session and DXGI checks")
    }
}
