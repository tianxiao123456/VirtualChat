import Foundation

@MainActor private final class FakeNotificationBackend: StudioNotificationBackend {
    var authorization: StudioNotificationPermission = .notDetermined
    var activations=0
    var requests=0
    var deliveries=[StudioNotificationEnvelope]()
    var grant=true
    func activate(){activations += 1}
    func permission() async -> StudioNotificationPermission { authorization }
    func requestPermission() async throws -> Bool {
        requests += 1
        authorization = grant ? .allowed : .denied
        return grant
    }
    func deliver(_ notification:StudioNotificationEnvelope) async throws {deliveries.append(notification)}
}

@main struct NotificationSmoke {
    @MainActor static func main() async throws {
        let suite = "studio.notification.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer{defaults.removePersistentDomain(forName:suite)}
        let fake = FakeNotificationBackend()
        let controller = StudioNotifications(defaults:defaults,backend:fake,localize:{"L:"+$0})
        precondition(!controller.enabled)
        precondition(StudioNotificationEvent.allCases.allSatisfy{controller.isEnabled($0)})
        await controller.refreshPermission()
        controller.activate()
        controller.emit(.chatReply,id:UUID(),preview:"PRIVATE_TOKEN")
        try await settle()
        precondition(fake.requests==0 && fake.deliveries.isEmpty && fake.activations==0)
        controller.setEnabled(true)
        try await settle()
        precondition(fake.requests==1 && controller.permission == .allowed)
        let id=UUID()
        controller.emit(.chatReply,id:id,preview:"SECRET API KEY DO NOT EXPOSE")
        controller.emit(.chatReply,id:id)
        controller.emit(.workProgress,id:id,preview:"hidden tool output")
        controller.emit(.workComplete,id:id)
        controller.emit(.workNeedsAttention,id:id)
        controller.emit(.voiceReply,id:id,preview:"private dialogue")
        try await settle()
        precondition(fake.deliveries.count==5)
        precondition(fake.deliveries.allSatisfy{$0.title.hasPrefix("L:") && $0.body.hasPrefix("L:")})
        precondition(fake.deliveries.allSatisfy{!($0.title+$0.body+$0.identifier).contains("SECRET")
            && UUID(uuidString:$0.identifier) != nil})
        let count=fake.deliveries.count
        for event in StudioNotificationEvent.allCases {controller.setEvent(event,enabled:false)}
        for event in StudioNotificationEvent.allCases {controller.emit(event,id:UUID())}
        try await settle()
        precondition(fake.deliveries.count==count)
        controller.setEvent(.voiceReply,enabled:true)
        controller.emit(.voiceReply,id:UUID())
        controller.emit(.chatReply,id:UUID())
        try await settle()
        precondition(fake.deliveries.count==count+1)
        let restored=StudioNotifications(defaults:defaults,backend:fake)
        precondition(restored.enabled && restored.isEnabled(.voiceReply) && !restored.isEnabled(.chatReply))
        restored.activate()
        await restored.refreshPermission()
        precondition(fake.requests==1)
        restored.setEnabled(false)
        restored.emit(.voiceReply,id:UUID())
        try await settle()
        precondition(fake.deliveries.count==count+1)
        // Permission denial and repeated toggling never prompt again once denied.
        fake.authorization = .notDetermined; fake.grant=false
        restored.setEnabled(true);try await settle()
        precondition(fake.requests==2 && restored.permission == .denied)
        restored.emit(.voiceReply,id:UUID());try await settle()
        restored.setEnabled(false);restored.setEnabled(true);try await settle()
        precondition(fake.requests==2 && fake.deliveries.count==count+1)
        print("PASS: default off, explicit permission only, five independently persisted switches, event-ID de-duplication, non-sensitive content, denial handling")
    }

    static func settle() async throws {
        try await Task.sleep(for:.milliseconds(60))
    }
}
