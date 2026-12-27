import Foundation
// Offline SwiftUI fixture: no default store, no real credentials, no network.
enum GoogleTTSProvider:String,Codable,CaseIterable {case local,gemini,cloud}
enum GoogleTTSMode:String,Codable,CaseIterable {case chat,speech,call}
enum GoogleTTSCloudAuth:String,Codable {case adc,manualToken}
struct GoogleTTSPreferences:Codable {
 var chat:GoogleTTSProvider = .local, speech:GoogleTTSProvider = .local, call:GoogleTTSProvider = .local
 var geminiModel="gemini-3.8-flash-lite-tts",geminiVoice="Kore",geminiStyle="",cloudProject="",cloudVoice="",cloudLanguage="cmn-CN"
 var cloudAuth:GoogleTTSCloudAuth = .adc
 func provider(for m:GoogleTTSMode)->GoogleTTSProvider{ switch m{case .chat:return chat;case .speech:return speech;case .call:return call} }
 mutating func setProvider(_ p:GoogleTTSProvider,for m:GoogleTTSMode){ switch m{case .chat:chat=p;case .speech:speech=p;case .call:call=p} }
 static func load()->Self{fatalError("fixture touched default store")};func save(){fatalError("fixture wrote default store")}
}
enum GoogleTTSCredentials {
 static func hasCredential(_ p:GoogleTTSProvider)->Bool {fatalError("fixture read live credential")}
 static func save(_ value:String,for p:GoogleTTSProvider)throws{fatalError("fixture wrote live credential")}
 static func clear(_ p:GoogleTTSProvider)throws{fatalError("fixture cleared live credential")}
 static func safe(_ v:String)throws->String{guard v.utf8.allSatisfy({$0>=33 && $0<=126}),v.count<=8192 else{throw CocoaError(.fileWriteInapplicableStringEncoding)};return v}
}
struct GoogleTTSVoice {let id:String;let displayName:String;let languageCodes:[String]}
enum GoogleTTSClient {static func valid(_ p:GoogleTTSProvider,_ v:GoogleTTSPreferences)->Bool{switch p{case .local:return true;case .gemini:return !v.geminiModel.isEmpty && !v.geminiVoice.isEmpty;case .cloud:return !v.cloudProject.isEmpty && !v.cloudLanguage.isEmpty}};static func listVoices(provider:GoogleTTSProvider,preferences:GoogleTTSPreferences)async throws->[GoogleTTSVoice]{fatalError("unexpected network request")}}
