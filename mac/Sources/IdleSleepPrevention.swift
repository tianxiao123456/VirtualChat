import Foundation
import SwiftUI
import IOKit.pwr_mgt

/// A user-idle *system* sleep assertion only. It does not prevent manual
/// shutdown, closing the lid, display sleep or macOS safety sleep conditions.
protocol IdleSleepBackend {
    func acquire()->UInt32?
    func release(_ id:UInt32)
}
struct MacIdleSleepBackend:IdleSleepBackend {
    func acquire()->UInt32? {
        var assertion:IOPMAssertionID=0
        let result=IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),"VirtualChat agent reply" as CFString,&assertion)
        return result==kIOReturnSuccess && assertion != 0 ? assertion:nil
    }
    func release(_ id:UInt32){_ = IOPMAssertionRelease(id)}
}
@MainActor final class IdleSleepPrevention:ObservableObject {
    static let preferenceKey="studio.preventIdleSleepWhileResponding.v1"
    private let backend:IdleSleepBackend
    private var held:UInt32?
    init(backend:IdleSleepBackend=MacIdleSleepBackend()){self.backend=backend}
    func update(enabled:Bool,active:Bool){
        if enabled && active {
            if held==nil{held=backend.acquire()}
        }else if let id=held{backend.release(id);held=nil}
    }
    deinit {if let id=held{backend.release(id)}}
}
struct IdleSleepPreventionSettingsView:View {
    @AppStorage(IdleSleepPrevention.preferenceKey) private var prevent=false
    var body:some View {
        Section("电源") {
            Toggle("阻止自动休眠",isOn:$prevent).toggleStyle(.switch)
            Text("仅在智能体回复、执行已批准的任务或语音通话回复时阻止系统自动休眠；任务结束或等待确认后自动释放。不阻止显示器休眠、合盖或手动休眠。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
