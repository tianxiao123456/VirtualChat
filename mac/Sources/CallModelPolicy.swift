import Foundation
import CryptoKit

/// Offline call routing. Only user-entered/detected IDs; no billing, probes, or
/// model-name inference across accounts. Speed is a preference, not a measured guarantee.
enum CallModelPolicy {
    static let catalogKey="studio.call.defaultCatalog.v1"
    static let pinKey="studio.call.manualModel.v1"
    static func scope(_ base:String,account:String)->String {
        guard !account.isEmpty,let endpoint=try? ChatAPI.endpoint(base) else{return ""}
        return SHA256.hash(data:Data((account+"\0"+endpoint.absoluteString).utf8)).map{String(format:"%02x",$0)}.joined()
    }
    static func clean(_ models:[String])->[String] {
        var seen=Set<String>()
        return models.compactMap{raw in
            let value=raw.trimmingCharacters(in:.whitespacesAndNewlines)
            return ModelSelection.validModel(value) && seen.insert(value).inserted ? value:nil
        }
    }
    struct Catalog:Codable {
        let scope:String
        let models:[String]
        init(base:String,models:[String]) {
            scope=CallModelPolicy.scope(base,account:"default")
            let valid=CallModelPolicy.clean(models)
            self.models=Array((valid.filter(CallModelPolicy.isFlash)+valid.filter{!CallModelPolicy.isFlash($0)}).prefix(512))
        }
        static func read(_ data:Data,base:String)->[String] {
            guard data.count<1_048_576,let value=try? JSONDecoder().decode(Self.self,from:data),
                  value.models.count<=512,!value.scope.isEmpty,value.scope==CallModelPolicy.scope(base,account:"default") else{return []}
            return CallModelPolicy.clean(value.models)
        }
    }
    struct Pin:Codable {
        let scope:String
        let model:String
        private static func records(_ data:Data)->[String:String] {
            guard data.count<=128_000 else{return [:]}
            if let mapped=try? JSONDecoder().decode([String:String].self,from:data),mapped.count<=128 {
                return mapped.filter{$0.key.count==64 && ModelSelection.validModel($0.value)}
            }
            if let pin=try? JSONDecoder().decode(Self.self,from:data),pin.scope.count==64,ModelSelection.validModel(pin.model){return [pin.scope:pin.model]}
            return [:]
        }
        static func read(_ data:Data,scope:String)->String? {
            guard scope.count==64 else{return nil};return records(data)[scope]
        }
        static func updated(_ data:Data,scope:String,model:String?)->Data? {
            guard scope.count==64 else{return nil}
            var values=records(data)
            if let model {
                guard ModelSelection.validModel(model),values[scope] != nil || values.count<128 else{return nil}
                values[scope]=model
            }else{values.removeValue(forKey:scope)}
            guard let encoded=try? JSONEncoder().encode(values),encoded.count<=128_000 else{return nil}
            return encoded
        }
    }
    /// A pending choice contains display metadata only; constructing/cancelling it never persists anything.
    struct Choice:Identifiable {
        let id=UUID()
        let route:String
        let scope:String
        let model:String?
        let effective:String
        let provider:String
        func confirmed(pins:Data,active:Bool,liveScope:String,liveAuto:String)->Data? {
            guard !active,!scope.isEmpty,scope==liveScope,(model != nil || liveAuto==effective),ModelSelection.validModel(effective) else{return nil}
            return Pin.updated(pins,scope:scope,model:model)
        }
    }
    private static func tokens(_ id:String)->Set<String>{
        Set(id.lowercased().split{!$0.isLetter && !$0.isNumber}.map(String.init))
    }
    static func isFlash(_ id:String)->Bool {
        let parts=tokens(id)
        let incompatible:Set<String>=["tts","audio","video","image","images","embedding","embeddings","rerank","asr","realtime","live","transcribe","speech","ocr","robotics","voice","edit","translate","translation","safety","moderation","search","legal"]
        let family=parts.contains("flash") || (parts.contains("glm") && parts.contains("flashx"))
        return ModelSelection.validModel(id) && family && parts.isDisjoint(with:incompatible)
    }
    static func automatic(current:String,models:[String])->String {
        let ids=clean(models),flashes=ids.filter(isFlash)
        // Prefer generally available text models; keep a preview eligible when
        // it is the only detected Flash. A provider listing does not prove quota,
        // so keep an already configured, detected stable Flash. Prefer Flash
        // to the potentially differently billed FlashX when both are present.
        let stable=flashes.filter{tokens($0).isDisjoint(with:["preview","exp","experimental","thinking"])}
        let ranked=stable.isEmpty ? flashes:stable
        if ranked.contains(current){return current}
        let regular=ranked.filter{!tokens($0).contains("flashx")}
        return (regular.isEmpty ? ranked:regular).sorted{$0.compare($1,options:[.numeric,.caseInsensitive]) == .orderedDescending}.first ?? current
    }
}
