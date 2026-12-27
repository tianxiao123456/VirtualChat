import SwiftUI

/// Random-access rows are produced only when SwiftUI asks for one. Keeping
/// the Array value uses copy-on-write and preserves the complete scroll range.
struct HistoryRows: RandomAccessCollection {
    let messages:[ChatMessage]
    var startIndex:Int {messages.startIndex}
    var endIndex:Int {messages.endIndex}
    subscript(index:Int)->HistoryWindowRow {
        let m=messages[index]
        return HistoryWindowRow(message:m,read:m.role == "user" &&
            index + 1 < messages.count && messages[index + 1].role == "assistant")
    }
}
struct HistoryWindowRow: Identifiable {
    let message: ChatMessage
    let read: Bool
    var id: UUID { message.id }
}

/// Call sites identify the view by conversation ID so switching sessions resets the viewport.
/// Stable message IDs preserve action and hover identity. The full scroll range
/// remains available without an additional button; LazyVStack builds rows on demand.
struct HistoryViewport<Row: View, Tail: View>: View {
    let messages: [ChatMessage]
    let sessionID: UUID?
    let followID: UUID?
    let waiting: Bool
    let maxWidth: CGFloat
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let row: (ChatMessage, Bool) -> Row
    @ViewBuilder let tail: () -> Tail
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:9) {
                    ForEach(HistoryRows(messages:messages)){item in row(item.message,item.read).id(item.id)}
                    tail()
                    Color.clear.frame(height:1).id("history.bottom")
                }.frame(maxWidth:maxWidth).padding(.horizontal,horizontalPadding)
                    .padding(.vertical,verticalPadding).frame(maxWidth:.infinity)
            }
            .onChange(of:messages.count){_,_ in proxy.scrollTo("history.bottom",anchor:.bottom)}
            .onChange(of:followID){_,_ in proxy.scrollTo("history.bottom",anchor:.bottom)}
            .onChange(of:waiting){_,_ in proxy.scrollTo("history.bottom",anchor:.bottom)}
            .onAppear{Task { @MainActor in
                await Task.yield()
                proxy.scrollTo("history.bottom",anchor:.bottom)
            }}
        }
    }
}
