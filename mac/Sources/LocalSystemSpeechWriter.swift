import Foundation
import AVFoundation

/// Reuses Apple's native speech-buffer renderer; no microphone, external API,
/// or playback. The generated base signal is a temporary local RVC input.
@MainActor final class LocalSystemSpeechWriter {
    private enum Failure:LocalizedError {
        case busy,invalid,timeout
        var errorDescription:String?{switch self{case .busy:return "系统语音正在预热";case .invalid:return "系统语音缓冲无效";case .timeout:return "系统语音生成超时"}}
    }
    private final class Job:@unchecked Sendable{
        let url:URL
        private let lock=NSLock()
        private var continuation:CheckedContinuation<URL,Error>?
        private var file:AVAudioFile?
        private var completed:Result<URL,Error>?
        init(url:URL){self.url=url}
        func connect(_ cont:CheckedContinuation<URL,Error>)->Bool{
            lock.lock()
            if let completed{lock.unlock();cont.resume(with:completed);return false}
            continuation=cont;lock.unlock();return true
        }
        private func finishLocked(_ result:Result<URL,Error>)->CheckedContinuation<URL,Error>?{
            guard completed==nil else{return nil};completed=result;file=nil
            let cont=continuation;continuation=nil;return cont
        }
        func fail(_ error:Error){
            lock.lock()
            guard completed==nil else{lock.unlock();return}
            let cont=finishLocked(.failure(error));lock.unlock()
            try? FileManager.default.removeItem(at:url);cont?.resume(throwing:error)
        }
        func accept(_ buffer:AVAudioBuffer){
            guard let pcm=buffer as? AVAudioPCMBuffer else{fail(Failure.invalid);return}
            lock.lock()
            guard completed==nil else{lock.unlock();return}
            do{
                if pcm.frameLength==0{
                    guard (file?.length ?? 0)>0 else{throw Failure.invalid}
                    let cont=finishLocked(.success(url));lock.unlock();cont?.resume(returning:url);return
                }
                if file==nil{file=try AVAudioFile(forWriting:url,settings:pcm.format.settings,commonFormat:pcm.format.commonFormat,interleaved:pcm.format.isInterleaved)}
                try file?.write(from:pcm);lock.unlock()
            }catch{
                let cont=finishLocked(.failure(error));lock.unlock();try? FileManager.default.removeItem(at:url);cont?.resume(throwing:error)
            }
        }
    }
    private let synth=AVSpeechSynthesizer()
    private var active:Job?
    func cancel(){let job=active;job?.fail(CancellationError());synth.stopSpeaking(at:.immediate)}
    func render(text:String,language:String,fast:Bool)async throws->URL{
        guard active==nil else{throw Failure.busy}
        try Task.checkCancellation()
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("virtualchat-native-"+UUID().uuidString+".wav")
        let job=Job(url:url);active=job
        let utterance=AVSpeechUtterance(string:text)
        let locale=["zh":"zh-CN","en":"en-US","ja":"ja-JP","ko":"ko-KR","yue":"zh-HK"][language] ?? AVSpeechSynthesisVoice.currentLanguageCode()
        utterance.voice=AVSpeechSynthesisVoice(language:locale)
        if fast{utterance.rate=min(AVSpeechUtteranceMaximumSpeechRate,AVSpeechUtteranceDefaultSpeechRate*1.12)}
        let timeout=Task{@MainActor [weak self] in
            do{try await Task.sleep(for:.seconds(8))}catch{return}
            guard let self,self.active === job else{return}
            job.fail(Failure.timeout);self.synth.stopSpeaking(at:.immediate)
        }
        defer{timeout.cancel();if active === job{active=nil}}
        return try await withTaskCancellationHandler{
            let result=try await withCheckedThrowingContinuation{(cont:CheckedContinuation<URL,Error>) in
                if job.connect(cont){synth.write(utterance){buffer in job.accept(buffer)}}
            }
            if Task.isCancelled{try? FileManager.default.removeItem(at:result);throw CancellationError()}
            let audio=try AVAudioFile(forReading:result)
            guard audio.length>0 else{try? FileManager.default.removeItem(at:result);throw Failure.invalid}
            return result
        }onCancel:{
            job.fail(CancellationError());Task{@MainActor [weak self] in if self?.active === job{self?.synth.stopSpeaking(at:.immediate)}}
        }
    }
}
