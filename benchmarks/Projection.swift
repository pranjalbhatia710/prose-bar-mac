// Diagnostic only. Time the same 1,024 by 4,096 projection on the system BLAS.
// Reusing one matrix strongly favors caches. This is not a model benchmark.
import Accelerate
import CoreML
import Foundation

guard ProcessInfo.processInfo.environment["RUNNER_ENVIRONMENT"] == "github-hosted" else { exit(2) }
if #available(macOS 14, *) {
    for device in MLModel.availableComputeDevices {
        switch device {
        case .cpu: print("DEVICE CPU")
        case .gpu: print("DEVICE GPU")
        case .neuralEngine: print("DEVICE Neural Engine")
        @unknown default: print("DEVICE Other")
        }
    }
}
let k:Int32 = 1024, n:Int32 = 4096
let b = (0..<Int(k*n)).map { Float($0%17)/17 }
for m:Int32 in [40,72,188] {
    let a = (0..<Int(k*m)).map { Float($0%13)/13 }
    var c = [Float](repeating:0,count:Int(n*m))
    let reps = 12
    let start = ProcessInfo.processInfo.systemUptime
    for _ in 0..<reps {
        cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasTrans,m,n,k,1,a,k,b,k,0,&c,n)
    }
    let elapsed = ProcessInfo.processInfo.systemUptime-start
    guard c.allSatisfy({ $0.isFinite && $0 > 0 }) else { exit(1) }
    let rate = 2*Double(k)*Double(m)*Double(n)*Double(reps)/1e9/elapsed
    print("PROJECTION",m,"ms",String(format:"%.3f",elapsed*1000/Double(reps)),"GFLOP/s",Int(rate))
}
