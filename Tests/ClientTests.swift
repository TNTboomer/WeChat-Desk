import Foundation
@main struct RunTests {
    static func main() {
        let a=Client(path:"/A",bundle:"A",name:"A")
        let b=Client(path:"/B",bundle:"B",name:"B")
        var disabled=b
        disabled.selected=false
        precondition(LaunchPlan.pending([a,b,b],running:["/A"]) == [b])
        precondition(LaunchPlan.pending([a,disabled],running:[]) == [a])
        let now=Date(timeIntervalSince1970:0)
        var cal=Calendar(identifier:.gregorian)
        cal.timeZone=TimeZone(secondsFromGMT:0)!
        let day=Schedule.due(now:now,minute:0,lastDay:"",calendar:cal)!
        precondition(Schedule.due(now:now,minute:0,lastDay:day,calendar:cal) == nil)
        precondition(Schedule.due(now:now,minute:1,lastDay:"",calendar:cal) == nil)
        print("Launch plan and schedule OK")
        if CommandLine.arguments.contains("--scan") {
            for c in Client.scan(in:[URL(fileURLWithPath:"/Applications")]) {
                let check=Check.inspect(c)
                print(check.version,check.build,check.status.rawValue)
            }
        }
    }
}
