// swiftc Native/PhraseMap.swift Tools/check-grid-trust.swift -o /tmp/check-grid-trust
// /tmp/check-grid-trust
// Exercise production timingTrust without loading the app, audio engine or models.
import Foundation

let pi=Double.pi
func clamp(_ value:Double,_ low:Double=0,_ high:Double=1)->Double {min(high,max(low,value))}

// Stand-ins for the unrelated PhraseMap.incorporate signature and its point type.
struct MusicStructure {
    struct Change:Codable { let at,strength,rise:Double }
    let points:[Change],beats:[Double],downbeats:[Double],agreement:Double,confidence:Double
}

@main enum CheckTimingTrust {
    static func main() throws {
        let feature=["level":0.7,"brightness":0.4,"attack":0.2,"bass":0.4]
        // 20 seconds at 120 BPM. Times below use half-second slots relative
        // to a proposed switch, whose normal location is ten seconds.
        func trust(_ slots:[Double]?,at pivot:Double=10,half:Int=8,agreement:Double=1)throws->Double {
            var values:[String:Any]=["beat":0.5,"origin":0.0,"marks":[],
                "profile":Array(repeating:feature,count:40)]
            if let slots {
                values["pulses"]=slots.map{pivot+$0*0.5}.sorted()
                values["pulseAgreement"]=agreement
            }
            let raw=try JSONSerialization.data(withJSONObject:values)
            let map=try JSONDecoder().decode(PhraseMap.self,from:raw)
            return map.timingTrust(at:pivot,half:half)
        }
        let full=(-8...8).map(Double.init)
        let following=(0...8).map(Double.init)
        let before=(-8...0).map(Double.init)
        func check(_ score:Double,_ range:ClosedRange<Double>,_ why:String){
            precondition(range.contains(score),"\(why) scored \(score)")
        }
        let reject=0.0...0.40,accept=0.65...1.0
        check(try trust(nil),0.78...0.78,"legacy analysis")
        check(try trust([]),reject,"empty neural result")
        check(try trust([-50,50]),reject,"empty overlap between sections")
        check(try trust([-7,-3,1,6]),reject,"four isolated pulses")
        check(try trust([-3,-2,-1,1,2]),reject,"short central fill")
        check(try trust(full),accept,"steady passage")
        check(try trust(full.map{$0+0.21}),reject,"phase error")
        check(try trust(full.filter{$0.truncatingRemainder(dividingBy:2)==0}),accept,"half-time pulse")
        check(try trust((0..<16).map{Double($0)/1000}),reject,"repeated attack")
        check(try trust(before),reject,"rhythm disappears")
        check(try trust(following),accept,"return after a breakdown")
        check(try trust([-4.03,-2.04,0,1.99,3.99,5.98,7.97]),accept,"half-time return")
        check(try trust([-4,-2,0,1,2,3,4]),reject,"brief fill mistaken for half time")
        check(try trust(Array(following.dropFirst())),reject,"first beat missing after breakdown")
        check(try trust([-4.8,-3.8,-2.8,-1.8]+following),reject,"conflicting lead-in")
        check(try trust(following,at:0),accept,"start of recording")
        check(try trust(before,at:20),accept,"end of recording")
        check(try trust(following,half:16),reject,"short recovery cannot justify long blend")
        check(try trust((0...16).map(Double.init),half:16),accept,"long sustained recovery")
        print("19 timing confidence regressions passed")
    }
}
