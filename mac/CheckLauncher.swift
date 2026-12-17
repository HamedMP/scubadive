// Read only Skydive's launcher metadata. Never print desktop or conversation text.
import AppKit
import ApplicationServices

func attr(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var v:CFTypeRef?
    guard AXUIElementCopyAttributeValue(e,key as CFString,&v) == .success else {return nil}
    return v
}
for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.sky.dive") {
    let root=AXUIElementCreateApplication(app.processIdentifier)
    let windows=attr(root,kAXWindowsAttribute) as? [AXUIElement] ?? []
    print("Skydive windows",windows.count,"hidden",app.isHidden,"access",AXIsProcessTrusted())
    for window in windows {
        let launcher=(attr(window,kAXTitleAttribute) as? String)=="Skydive Launcher"
        var nodes=[window]
        var buttons=0
        var matches=Set<String>()
        for _ in 0..<256 {
            guard let node=nodes.popLast() else { break }
            if attr(node,kAXRoleAttribute) as? String == kAXButtonRole {
                buttons+=1
                for field in [kAXHelpAttribute,kAXTitleAttribute,kAXDescriptionAttribute] {
                    guard let text=attr(node,field) as? String, text.count<48 else {continue}
                    if ["mic","mute","listen","speak","voice"].contains(where:{ text.lowercased().contains($0) }) {
                        matches.insert(text)
                    }
                }
            }
            nodes.append(contentsOf:(attr(node,kAXChildrenAttribute) as? [AXUIElement]) ?? [])
        }
        print("launcher",launcher,"buttons",buttons,"voice controls",matches)
    }
}
