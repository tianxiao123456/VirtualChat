import Foundation
import AVFoundation
@main struct CallVolumeFixture {
    static func makeWAV(_ frames:Int,channels:Int,values:[Int16])->Data{
        var d=Data()
        func tag(_ t:String){d.append(contentsOf:t.utf8)}
        func w16(_ v:UInt16){var x=v.littleEndian;withUnsafeBytes(of:&x){d.append(contentsOf:$0)}}
        func w32(_ v:UInt32){var x=v.littleEndian;withUnsafeBytes(of:&x){d.append(contentsOf:$0)}}
        let bytes=frames*channels*2
        tag("RIFF");w32(UInt32(bytes+36));tag("WAVE");tag("fmt ");w32(16);w16(1);w16(UInt16(channels));w32(32000);w32(UInt32(32000*channels*2));w16(UInt16(channels*2));w16(16);tag("data");w32(UInt32(bytes))
        for i in 0..<frames*channels{w16(UInt16(bitPattern:values[i % values.count]))}
        return d
    }
    static func pcm(_ data:Data,_ i:Int)->Int16{let k=44+i*2;return Int16(bitPattern:UInt16(data[k]) | (UInt16(data[k+1])<<8))}
    @MainActor static func main()async throws{
        let suite="org.virtualchat.callvolume.fixture."+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!;defer{defaults.removePersistentDomain(forName:suite)}
        defaults.set(Float(0.63),forKey:"studio.outputVolume")
        precondition(abs(CallVolumePreference.load(defaults)-0.63)<0.001)
        defaults.set(Float(0.15),forKey:"studio.outputVolume")
        precondition(abs(CallVolumePreference.load(defaults)-0.63)<0.001)
        CallVolumePreference.save(1.8,defaults);precondition(CallVolumePreference.load(defaults)==1.8 && defaults.float(forKey:"studio.outputVolume")==0.15)
        CallVolumePreference.save(0,defaults);precondition(CallVolumePreference.load(defaults)==0)
        CallVolumePreference.save(3,defaults);precondition(CallVolumePreference.load(defaults)==1.8)
        CallVolumePreference.save(-1,defaults);precondition(CallVolumePreference.load(defaults)==0)
        CallVolumePreference.save(.nan,defaults);precondition(CallVolumePreference.load(defaults)==0)
        precondition(CallVolumePreference.valid(0) && CallVolumePreference.valid(1.8) && !CallVolumePreference.valid(1.81) && !CallVolumePreference.valid(.infinity))
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("call-volume-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer{try? FileManager.default.removeItem(at:dir)}
        let stereo=dir.appendingPathComponent("stereo.wav"), mono=dir.appendingPathComponent("mono.wav")
        let original=makeWAV(9600,channels:2,values:[8192,-8192,32767,-32768]);try original.write(to:stereo)
        let boosted=try CallPCMBoost.wav(stereo,gain:1.8)
        precondition(boosted.count==original.count && abs(Int(pcm(boosted,0))-14745)<=2 && abs(Int(pcm(boosted,1))+14745)<=2)
        precondition(pcm(boosted,2)>30000 && pcm(boosted,2)<32767 && pcm(boosted,3)<(-30000) && pcm(boosted,3) > -32768)
        let reread=try Data(contentsOf:stereo);precondition(reread==original)
        precondition(CallPCMBoost.sample(.greatestFiniteMagnitude,gain:1.8)<32767 && CallPCMBoost.sample(.nan,gain:1.8)==0)
        let decoded=try AVAudioPlayer(data:boosted);precondition(abs(decoded.duration-0.3)<0.01 && decoded.numberOfChannels==2)
        let quiet=makeWAV(9600,channels:1,values:[0]);try quiet.write(to:mono)
        let boostedSilence=try CallPCMBoost.wav(mono,gain:1.8)
        precondition(boostedSilence.count==quiet.count && boostedSilence.dropFirst(44).allSatisfy{$0==0})
        // Actual playback uses all-zero audio, never changes system volume.
        let player=CallAudioPlayer()
        try await player.play(mono,volume:1.8)
        try await player.play(mono,volume:0)
        try await player.play(mono,volume:1)
        let interrupted=Task{@MainActor in try await player.play(mono,volume:1.8)}
        try await Task.sleep(for:.milliseconds(60));player.stop()
        do{try await interrupted.value;fatalError("cancel returned successful completion")}catch is CancellationError{}
        try await player.play(mono,volume:1.8)
        let t=ContinuousClock.now
        let longer=dir.appendingPathComponent("long.wav");try makeWAV(32000*30,channels:1,values:[8192,-8192]).write(to:longer)
        var checks=0
        do{_ = try CallPCMBoost.wav(longer,gain:1.8,shouldCancel:{checks+=1;return checks>2});fatalError("cancelled gain succeeded")}catch is CancellationError{}
        let start=ContinuousClock.now;let data=try CallPCMBoost.wav(longer,gain:1.8)
        precondition(data.count==44+32000*30*2)
        print("PASS migration, persistence, 0/180 range, 1.8x linear gain, unclipped peaks, stereo, original unchanged, actual silent 180/0/100 and interruption/reuse; 30s PCM gain elapsed",start.duration(to:.now),"fixture",t.duration(to:.now))
    }
}
