import CoreGraphics
// Window id of the given process's floating panel (pass the PID, so another running Kipimo is never picked).
let pid = Int(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in list where (w[kCGWindowOwnerPID as String] as? Int) == pid && (w[kCGWindowLayer as String] as? Int ?? 0) > 0 {
    print(w[kCGWindowNumber as String]!); break
}
