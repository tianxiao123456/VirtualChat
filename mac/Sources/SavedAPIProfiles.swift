import Foundation
import SwiftUI
import CryptoKit

struct SavedAPIModel: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var model: String
    var effort: String = "auto"
}
struct SavedAPIProfile: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    let baseURL: String
    var models: [SavedAPIModel]
}
/// Per-model preference for the legacy/default endpoint and account. The
/// opaque metadata keys identify canonical endpoints and model IDs, never API
/// credentials. Removing a destination's entries on key replacement isolates
/// the new default account even if the Base URL happens to be unchanged.
enum DefaultModelEfforts {
    static let revisionKey="defaultModelEfforts.revision.v1"
    private static let storageKey="defaultModelEfforts.v1"
    private static func digest(_ value:String)->String {
        SHA256.hash(data:Data(value.utf8)).map{String(format:"%02x",$0)}.joined()
    }
    private static func prefix(_ baseURL:String)->String? {
        guard let endpoint=try? ChatAPI.endpoint(baseURL).absoluteString else{return nil}
        return digest(endpoint)+"."
    }
    private static func identity(_ baseURL:String,_ model:String)->String? {
        let clean=model.trimmingCharacters(in:.whitespacesAndNewlines)
        guard ModelSelection.validModel(clean),let prefix=prefix(baseURL) else{return nil}
        return prefix+digest(clean)
    }
    private static func records(_ defaults:UserDefaults)->[String:String] {
        guard let data=defaults.data(forKey:storageKey),data.count<=512_000,
              let values=try? JSONDecoder().decode([String:String].self,from:data),values.count<=3000 else{return [:]}
        return values.filter{key,value in key.count==129 && (value=="auto" || ModelSelection.allowedEfforts.contains(value))}
    }
    static func effort(baseURL:String,model:String,defaults:UserDefaults = .standard)->String? {
        guard let id=identity(baseURL,model)else{return nil}
        return records(defaults)[id]
    }
    @discardableResult static func save(_ effort:String,baseURL:String,model:String,defaults:UserDefaults = .standard)->Bool {
        guard let id=identity(baseURL,model),effort=="auto" || ModelSelection.allowedEfforts.contains(effort) else{return false}
        var values=records(defaults)
        if values[id]==effort{return true}
        guard values[id] != nil || values.count<3000 else{return false}
        values[id]=effort
        guard let data=try? JSONEncoder().encode(values),data.count<=512_000 else{return false}
        defaults.set(data,forKey:storageKey);bump(defaults)
        return true
    }
    static func rotateCredentialScope(baseURL:String,defaults:UserDefaults = .standard) {
        guard let prefix=prefix(baseURL) else{return}
        let values=records(defaults).filter{!$0.key.hasPrefix(prefix)}
        guard let data=try? JSONEncoder().encode(values) else{return}
        defaults.set(data,forKey:storageKey);bump(defaults)
    }
    private static func bump(_ defaults:UserDefaults){
        defaults.set(defaults.integer(forKey:revisionKey) &+ 1,forKey:revisionKey)
    }
}
private struct ProfileError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Credentials live only in private local files, isolated by immutable profile
/// UUID and exact canonical endpoint. Existing Keychain items remain untouched.
struct ProfileSecrets {
    var read: (String) throws -> String
    var write: (String, String) throws -> Void
    var remove: (String) throws -> Void
    var migrateLegacy: ((String)throws->Bool)? = nil
    static var localFiles:ProfileSecrets { fileStorage(.local) }
    static func fileStorage(_ files:APICredentialFiles)->ProfileSecrets { ProfileSecrets(
        read: {
            guard let value=try files.read(service:"saved-api-profiles.v1",account:$0) else {
                throw ProfileError("请为此连接重新录入 API Key，或手动迁移旧密钥。")
            }
            return value
        },
        write: { try files.save($1,service:"saved-api-profiles.v1",account:$0) },
        remove: { try files.remove(service:"saved-api-profiles.v1",account:$0) },
        migrateLegacy: { account in
            try files.migrate(service:"saved-api-profiles.v1",account:account) {
                try LegacyAPICredentials.read(service:(Bundle.main.bundleIdentifier ?? "local.virtualchat.unbundled")+".saved-api-profiles.v1",account:account)
            }
        }
    ) }
}
/// Local metadata only. No model refresh, no migrated credentials, no background API requests.
@MainActor final class SavedAPIProfiles: ObservableObject {
    @Published private(set) var profiles:[SavedAPIProfile]=[]
    private let defaults:UserDefaults
    private let secrets:ProfileSecrets
    private static let storage="savedAPIProfiles.v1"
    init(defaults:UserDefaults = .standard,secrets:ProfileSecrets = .localFiles) {
        self.defaults=defaults;self.secrets=secrets
        if let data=defaults.data(forKey:Self.storage),data.count<=1_048_576,
           let decoded=try? JSONDecoder().decode([SavedAPIProfile].self,from:data),
           let valid=try? Self.validateCatalog(decoded) {profiles=valid}
    }
    func profile(_ id:String) -> SavedAPIProfile? {profiles.first{$0.id.uuidString==id}}
    static func credentialAccount(_ profile:SavedAPIProfile) throws -> String {
        let endpoint=try ChatAPI.endpoint(profile.baseURL).absoluteString
        let digest=SHA256.hash(data:Data(endpoint.utf8)).map{String(format:"%02x",$0)}.joined()
        return profile.id.uuidString+"."+digest
    }
    private static func cleanText(_ value:String,max:Int) throws -> String {
        let value=value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty,value.count<=max,
              !value.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)}) else {
            throw ProfileError("请填写有效的连接名称或模型 ID。")
        }
        return value
    }
    private static func checkedModels(_ models:[SavedAPIModel]) throws -> [SavedAPIModel] {
        guard !models.isEmpty,models.count<=100,Set(models.map(\.id)).count==models.count else {throw ProfileError("每个连接须保留 1 至 100 个模型。")}
        let valid=try models.map{ model -> SavedAPIModel in
            let name=try cleanText(model.model,max:256)
            guard ModelSelection.validModel(name) else {throw ProfileError("模型 ID 无效。")}
            _=try ModelSelection.checkedEffort(model.effort)
            return SavedAPIModel(id:model.id,model:name,effort:model.effort)
        }
        guard Set(valid.map(\.model)).count==valid.count else {throw ProfileError("同一连接下的模型 ID 不可重复。")}
        return valid
    }
    private static func validateCatalog(_ items:[SavedAPIProfile]) throws -> [SavedAPIProfile] {
        guard items.count<=50,Set(items.map(\.id)).count==items.count else {throw ProfileError("连接数量或 ID 无效。")}
        return try items.map{p in
            let base=p.baseURL.trimmingCharacters(in:.whitespacesAndNewlines)
            _=try ChatAPI.endpoint(base)
            return SavedAPIProfile(id:p.id,name:try cleanText(p.name,max:100),baseURL:base,models:try checkedModels(p.models))
        }
    }
    private func save(_ items:[SavedAPIProfile]) throws {
        let valid=try Self.validateCatalog(items)
        let data=try JSONEncoder().encode(valid)
        guard data.count<=1_048_576 else {throw ProfileError("连接配置过大。")}
        defaults.set(data,forKey:Self.storage);profiles=valid
    }
    private static func cleanKey(_ key:String) throws -> String {
        let key=key.trimmingCharacters(in:.whitespacesAndNewlines)
        guard key.utf8.count<=16384,!key.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)}) else {
            throw ProfileError("API Key 格式无效。")
        }
        return key
    }
    @discardableResult func add(name:String,baseURL:String,models:[SavedAPIModel],key:String) throws -> SavedAPIProfile {
        let p=try Self.validateCatalog([SavedAPIProfile(name:name,baseURL:baseURL,models:models)])[0]
        _=try Self.validateCatalog(profiles+[p])
        let account=try Self.credentialAccount(p)
        try secrets.write(account,Self.cleanKey(key))
        do {try save(profiles+[p])}
        catch {try? secrets.remove(account);throw error}
        return p
    }
    func update(_ id:String,name:String,models:[SavedAPIModel],replacementKey:String?=nil) throws {
        guard let old=profile(id) else {throw ProfileError("此连接已删除。")}
        let new=try Self.validateCatalog([SavedAPIProfile(id:old.id,name:name,baseURL:old.baseURL,models:models)])[0]
        let candidate=profiles.map{$0.id==old.id ? new:$0}
        _=try Self.validateCatalog(candidate)
        if let replacementKey {try secrets.write(Self.credentialAccount(old),Self.cleanKey(replacementKey))}
        try save(candidate)
    }
    func delete(_ id:String) throws {
        guard let p=profile(id) else {return}
        try secrets.remove(Self.credentialAccount(p))
        try save(profiles.filter{$0.id != p.id})
    }
    /// Update only the selected model's metadata; no credential access.
    func setEffort(_ effort:String,profileID:String,modelID:String) throws {
        _=try ModelSelection.checkedEffort(effort)
        guard let p=profile(profileID),p.models.contains(where:{$0.model==modelID}) else {
            throw ProfileError("所选模型已从此连接移除，请重新选择。")
        }
        var models=p.models
        guard let index=models.firstIndex(where:{$0.model==modelID})else{return}
        if models[index].effort==effort{return}
        models[index].effort=effort
        try update(profileID,name:p.name,models:models)
    }
    func resolve(selection:String,fallback:APISettings,modelOverride:String,effort:String) throws -> APISettings {
        // Validate the incoming binding even when a model-specific preference
        // is authoritative. Never send invalid or stale reasoning parameters.
        let effortValue = try ModelSelection.checkedEffort(effort.isEmpty ? "auto":effort)
        guard !selection.isEmpty else {
            let model=ModelSelection.resolvedModel(override:modelOverride,defaultModel:fallback.model)
            let saved=DefaultModelEfforts.effort(baseURL:fallback.baseURL,model:model,defaults:defaults)
            let value = try saved != nil ? ModelSelection.checkedEffort(saved) : effortValue
            return APISettings(baseURL:fallback.baseURL,model:model,reasoningEffort:value)
        }
        guard let p=profile(selection) else {throw ProfileError("所选 API 连接已删除，请重新选择模型。")}
        let model=ModelSelection.resolvedModel(override:modelOverride,defaultModel:p.models.first?.model ?? "")
        guard let entry=p.models.first(where:{$0.model==model}) else {throw ProfileError("所选模型已从此连接移除，请重新选择。")}
        return APISettings(baseURL:p.baseURL,model:model,reasoningEffort:try ModelSelection.checkedEffort(entry.effort))
    }
    /// Only invoked by a user-initiated migration for this exact profile.
    func migrateLegacy(_ id:String)throws->Bool {
        guard let p=profile(id) else {throw ProfileError("此连接已删除。")}
        guard let migrate=secrets.migrateLegacy else {return false}
        return try migrate(Self.credentialAccount(p))
    }
    func key(for selection:String,expectedBase:String) throws -> String {
        guard !selection.isEmpty else {return try KeyStore.load(baseURL:expectedBase)}
        guard let p=profile(selection),!APIExtras.credentialDestinationChanged(from:p.baseURL,to:expectedBase) else {
            throw ProfileError("API 连接或目标地址已变化，请重新选择。")
        }
        return try secrets.read(Self.credentialAccount(p))
    }
}
