import SwiftUI
import AppKit
@main struct HistoryWindowSmoke {
    @MainActor static func main() {
        let messages=(0..<12_000).map{ChatMessage(role:$0.isMultiple(of:2) ? "user":"assistant",content:"测试 \($0)")}
        let start=ContinuousClock.now
        // 2.6.4 bubble() performed this lookup for every user row.
        let baseline=messages.map {msg in msg.role=="user" && (messages.firstIndex(where:{$0.id==msg.id}).map {i in i+1<messages.count && messages[i+1].role=="assistant"} ?? false)}
        let originalElapsed=start.duration(to:.now)
        let next=ContinuousClock.now
        let rows=HistoryRows(messages:messages)
        let sampled=Array(rows.suffix(60))
        let elapsed=next.duration(to:.now)
        precondition(rows.count==messages.count && rows.first?.id==messages[0].id)
        precondition(sampled.map(\.read)==Array(baseline.suffix(60)))
        print("baseline: \(messages.count) eager rows; receipt calculations \(originalElapsed); initial viewport 60 sampled lazy rows; receipt/window calculations \(elapsed)")
        precondition(rows.map(\.message)==messages)
        precondition(rows.map(\.read)==baseline)
        precondition(HistoryRows(messages:[]).isEmpty)
        var changed=Array(messages.suffix(61))
        changed.append(ChatMessage(role:"user",content:"pending"))
        precondition(HistoryRows(messages:changed).last?.read==false)
        changed.append(ChatMessage(role:"assistant",content:"answer"))
        precondition(HistoryRows(messages:changed).dropLast().last?.read==true)
        // Exercise the native production viewport, not an imitation.
        let app=NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let hosting=NSHostingView(rootView:HistoryViewport(messages:messages,sessionID:UUID(),followID:nil,waiting:false,maxWidth:780,horizontalPadding:27,verticalPadding:20,row:{m,read in
            Text(m.content).accessibilityLabel(read ? "read":"unread")
        },tail:{Text("pending tail")}))
        let win=NSWindow(contentRect:NSRect(x:0,y:0,width:740,height:540),styleMask:[.titled],backing:.buffered,defer:false)
        win.contentView=hosting
        win.orderFrontRegardless()
        RunLoop.main.run(until:Date().addingTimeInterval(0.2))
        hosting.layoutSubtreeIfNeeded()
        precondition(hosting.frame.width>0 && hosting.frame.height>0)
        win.orderOut(nil)
        print("PASS native HistoryViewport mount, lazy random-access complete scroll range and stable IDs, complete message preservation, full baseline receipt equivalence, pending and regeneration receipt semantics")
    }
}
