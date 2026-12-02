// Drives TimeTracker's QA hooks:  swift qa.swift show review   |   swift qa.swift snapshot review
import Foundation
let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: qa.swift show|snapshot <page|name>"); exit(1) }
DistributedNotificationCenter.default().postNotificationName(
    .init("com.consumemedia.timetracker.qa.\(args[1])"), object: args[2], userInfo: nil, deliverImmediately: true)
RunLoop.current.run(until: Date().addingTimeInterval(0.3))
