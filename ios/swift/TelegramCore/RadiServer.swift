// RADI Chat — связь с сервером компании, закрепление чатов и воронки, архив удалённого (GPL-2.0).
//
// RadiServer  — запросы к серверу (бот staff-bot), настройки раз в минуту (/api/msgr/config).
// RadiAssign  — какие чаты видит и где может писать сотрудник; 3 воронки менеджера (как в Android-версии).
// RadiArchive — сообщения, которые удалил собеседник, остаются на телефоне с пометкой 🗑.

import Foundation
import Postbox
import SwiftSignalKit

public final class RadiServer {
    public static let base = "https://staff-bot-production-7a47ab13.up.railway.app"
    private static var timer: Foundation.Timer?

    /// Токен телефона (сохраняется при входе по ключу или логину). Пусто — вход руководителя по номеру.
    public static var token: String {
        return UserDefaults.standard.string(forKey: "radi_token") ?? ""
    }

    public static var paired: Bool {
        return !RadiServer.token.isEmpty
    }

    /// POST JSON на сервер компании; ответ — в главном потоке (с полем "_status").
    public static func post(_ path: String, _ body: [String: Any], completion: (([String: Any]) -> Void)?) {
        guard let url = URL(string: RadiServer.base + path) else {
            return
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20.0)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(RadiServer.token, forHTTPHeaderField: "X-Radi-Token")
        request.setValue("ios", forHTTPHeaderField: "X-Radi-Version")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])
        URLSession.shared.dataTask(with: request, completionHandler: { data, response, _ in
            var result: [String: Any] = [:]
            if let data = data, let object = try? JSONSerialization.jsonObject(with: data, options: []), let dict = object as? [String: Any] {
                result = dict
            }
            result["_status"] = (response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async {
                completion?(result)
            }
        }).resume()
    }

    /// Запуск приложения: настройки сразу и потом раз в минуту.
    public static func start() {
        if RadiServer.timer != nil {
            return
        }
        RadiServer.sync()
        RadiServer.timer = Foundation.Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true, block: { _ in
            RadiServer.sync()
        })
    }

    public static func sync() {
        if !RadiServer.paired {
            return
        }
        RadiServer.post("/api/msgr/config", [:], completion: { result in
            if let ok = result["ok"] as? Bool, ok, let assign = result["assign"] as? [String: Any] {
                RadiAssign.update(assign)
            }
        })
    }

    /// Журнал нарушений у руководителя (кабинет → RADI Chat).
    public static func violation(_ kind: String, peer: Int64, detail: String) {
        if !RadiServer.paired {
            return
        }
        RadiServer.post("/api/msgr/violation", ["kind": kind, "peer": peer, "detail": detail], completion: nil)
    }
}

public final class RadiAssign {
    public static let funnelCount = 3
    private static let defaultNames = ["Новые", "Повторные", "Постоянные"]

    private static let lock = NSLock()
    private static var loaded = false
    private static var enabled = false
    private static var mode = "first"
    private static var unassignedVisible = true
    private static var seeOthers = 0
    private static var mine = Set<Int64>()
    private static var others = Set<Int64>()
    private static var names: [String] = RadiAssign.defaultNames
    private static var chatFunnel: [Int64: Int] = [:]
    private static var selected = 1
    private static var versionValue = 0
    private static let versionPromise = ValuePromise<Int>(0, ignoreRepeated: true)

    /// Меняется, когда нужно перерисовать список чатов (назначения, воронки, выбранная воронка).
    public static func versionSignal() -> Signal<Int, NoError> {
        return RadiAssign.versionPromise.get()
    }

    private static func bump() {
        RadiAssign.lock.lock()
        RadiAssign.versionValue += 1
        let value = RadiAssign.versionValue
        RadiAssign.lock.unlock()
        RadiAssign.versionPromise.set(value)
    }

    private static func number(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber {
            return n.int64Value
        }
        if let s = value as? String {
            return Int64(s)
        }
        return nil
    }

    // ---------- данные с сервера ----------

    private static func ensureLoaded() {
        if RadiAssign.loaded {
            return
        }
        RadiAssign.loaded = true
        if let data = UserDefaults.standard.data(forKey: "radi_assign"), let object = try? JSONSerialization.jsonObject(with: data, options: []), let dict = object as? [String: Any] {
            RadiAssign.apply(dict)
        }
        RadiAssign.selected = max(1, min(RadiAssign.funnelCount, UserDefaults.standard.integer(forKey: "radi_funnel_selected")))
    }

    static func update(_ assign: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: assign, options: [.sortedKeys]) else {
            return
        }
        let before = UserDefaults.standard.data(forKey: "radi_assign")
        if before == data {
            return
        }
        UserDefaults.standard.set(data, forKey: "radi_assign")
        RadiAssign.lock.lock()
        RadiAssign.loaded = true
        RadiAssign.apply(assign)
        RadiAssign.lock.unlock()
        RadiAssign.bump()
    }

    private static func apply(_ a: [String: Any]) {
        RadiAssign.enabled = (a["enabled"] as? Bool) ?? false
        RadiAssign.mode = (a["mode"] as? String) ?? "first"
        RadiAssign.unassignedVisible = (a["unassigned_visible"] as? Bool) ?? true
        RadiAssign.seeOthers = Int(RadiAssign.number(a["see_others"]) ?? 0)
        RadiAssign.mine = Set(((a["mine"] as? [Any]) ?? []).compactMap({ RadiAssign.number($0) }))
        RadiAssign.others = Set(((a["others"] as? [Any]) ?? []).compactMap({ RadiAssign.number($0) }))
        if let list = a["funnels"] as? [Any], list.count == RadiAssign.funnelCount {
            var updated: [String] = []
            for i in 0 ..< RadiAssign.funnelCount {
                let name = ((list[i] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                updated.append(name.isEmpty ? RadiAssign.defaultNames[i] : name)
            }
            RadiAssign.names = updated
        }
        var map: [Int64: Int] = [:]
        if let cf = a["chat_funnels"] as? [String: Any] {
            for (key, value) in cf {
                if let peer = Int64(key), let idx = RadiAssign.number(value), idx >= 1, idx <= Int64(RadiAssign.funnelCount) {
                    map[peer] = Int(idx)
                }
            }
        }
        RadiAssign.chatFunnel = map
    }

    // ---------- чаты ----------

    /// id чата как на сервере (как в Android): человек — его id, группа / канал — минус id.
    public static func key(_ peerId: PeerId) -> Int64 {
        let raw = peerId.id._internalGetInt64Value()
        if peerId.namespace == Namespaces.Peer.CloudUser {
            return raw
        } else if peerId.namespace == Namespaces.Peer.CloudGroup || peerId.namespace == Namespaces.Peer.CloudChannel {
            return -raw
        } else {
            return 0
        }
    }

    private static func alwaysVisible(_ peerId: PeerId, isBot: Bool, accountPeerId: PeerId) -> Bool {
        if peerId == accountPeerId || isBot {
            return true
        }
        if peerId.namespace == Namespaces.Peer.CloudUser && peerId.id._internalGetInt64Value() == 777000 {
            return true
        }
        return false
    }

    private static func isBot(_ peer: EnginePeer?) -> Bool {
        if case let .user(user)? = peer, user.botInfo != nil {
            return true
        }
        return false
    }

    private static func baseVisible(_ k: Int64) -> Bool {
        if RadiAssign.mine.contains(k) {
            return true
        }
        if RadiAssign.others.contains(k) {
            return RadiAssign.seeOthers > 0
        }
        return k > 0 && RadiAssign.unassignedVisible
    }

    /// Список чатов: только свои (и свободные, если разрешено) и только выбранной воронки.
    public static func visibleInList(_ peerId: PeerId, peer: EnginePeer?, accountPeerId: PeerId, byFunnel: Bool) -> Bool {
        RadiAssign.lock.lock()
        defer {
            RadiAssign.lock.unlock()
        }
        RadiAssign.ensureLoaded()
        if !RadiAssign.enabled || RadiAssign.alwaysVisible(peerId, isBot: RadiAssign.isBot(peer), accountPeerId: accountPeerId) {
            return true
        }
        let k = RadiAssign.key(peerId)
        if k == 0 || !RadiAssign.baseVisible(k) {
            return false
        }
        if byFunnel {
            return (RadiAssign.chatFunnel[k] ?? 1) == RadiAssign.selected
        }
        return true
    }

    /// Открыть чат: чужой или не назначенный — нельзя.
    public static func canOpen(_ peerId: PeerId, peer: EnginePeer?, accountPeerId: PeerId) -> Bool {
        if RadiAssign.visibleInList(peerId, peer: peer, accountPeerId: accountPeerId, byFunnel: false) {
            return true
        }
        RadiGuard.toast("🔒 Этот чат назначен другому сотруднику\nBu chat boshqa xodimga biriktirilgan")
        return false
    }

    /// Отправка: true — не отправлять. Свободный чат в режиме «кто первый» закрепляется за мной.
    static func blockSend(_ peerId: PeerId, accountPeerId: PeerId) -> Bool {
        RadiAssign.lock.lock()
        RadiAssign.ensureLoaded()
        let k = RadiAssign.key(peerId)
        if !RadiAssign.enabled || k == 0 || RadiAssign.alwaysVisible(peerId, isBot: false, accountPeerId: accountPeerId) || RadiAssign.mine.contains(k) {
            RadiAssign.lock.unlock()
            return false
        }
        let isOthers = RadiAssign.others.contains(k)
        let canClaim = !isOthers && k > 0 && RadiAssign.mode == "first"
        if canClaim {
            RadiAssign.mine.insert(k)
        }
        RadiAssign.lock.unlock()
        if !canClaim {
            RadiGuard.toast(isOthers ? "👀 Только чтение: чат ведёт другой сотрудник\nFaqat o'qish: chatni boshqa xodim olib boradi" : "🔒 Этот чат вам не назначен\nBu chat sizga biriktirilmagan")
            return true
        }
        DispatchQueue.main.async {
            RadiServer.post("/api/msgr/claim", ["peer": k], completion: { result in
                if let taken = result["taken"] as? Bool, taken {
                    RadiAssign.lock.lock()
                    RadiAssign.mine.remove(k)
                    RadiAssign.others.insert(k)
                    RadiAssign.lock.unlock()
                    let by = (result["by"] as? String) ?? ""
                    RadiGuard.toast("🔒 Клиента уже ведёт \(by)\nMijozni \(by) olib bormoqda")
                }
                RadiServer.sync()
            })
        }
        return false
    }

    // ---------- воронки ----------

    public static func hasFunnels() -> Bool {
        RadiAssign.lock.lock()
        defer {
            RadiAssign.lock.unlock()
        }
        RadiAssign.ensureLoaded()
        return RadiAssign.enabled
    }

    public static func funnelNames() -> [String] {
        RadiAssign.lock.lock()
        defer {
            RadiAssign.lock.unlock()
        }
        RadiAssign.ensureLoaded()
        return RadiAssign.names
    }

    public static func selectedFunnel() -> Int {
        RadiAssign.lock.lock()
        defer {
            RadiAssign.lock.unlock()
        }
        RadiAssign.ensureLoaded()
        return RadiAssign.selected
    }

    public static func selectFunnel(_ idx: Int) {
        if idx < 1 || idx > RadiAssign.funnelCount {
            return
        }
        RadiAssign.lock.lock()
        RadiAssign.selected = idx
        RadiAssign.lock.unlock()
        UserDefaults.standard.set(idx, forKey: "radi_funnel_selected")
        RadiAssign.bump()
    }

    public static func funnelOf(_ peerId: PeerId) -> Int {
        RadiAssign.lock.lock()
        defer {
            RadiAssign.lock.unlock()
        }
        RadiAssign.ensureLoaded()
        return RadiAssign.chatFunnel[RadiAssign.key(peerId)] ?? 1
    }

    /// Переместить клиента в воронку: сразу на телефоне и на сервере.
    public static func moveToFunnel(_ peerId: PeerId, _ idx: Int) {
        let k = RadiAssign.key(peerId)
        if k == 0 || idx < 1 || idx > RadiAssign.funnelCount {
            return
        }
        RadiAssign.lock.lock()
        if idx == 1 {
            RadiAssign.chatFunnel.removeValue(forKey: k)
        } else {
            RadiAssign.chatFunnel[k] = idx
        }
        RadiAssign.lock.unlock()
        RadiAssign.bump()
        RadiServer.post("/api/msgr/funnel", ["peer": k, "funnel": idx], completion: { _ in
            RadiServer.sync()
        })
    }
}

public final class RadiArchive {
    /// Не константа — чтобы компилятор не считал код после проверки «недостижимым».
    public static var enabled = true

    private static let lock = NSLock()
    private static var keys: Set<String>?
    private static let maxKeys = 50000

    private static func loadKeys() -> Set<String> {
        if let keys = RadiArchive.keys {
            return keys
        }
        let loaded = Set(UserDefaults.standard.stringArray(forKey: "radi_deleted") ?? [])
        RadiArchive.keys = loaded
        return loaded
    }

    private static func add(_ newKeys: [String]) {
        if newKeys.isEmpty {
            return
        }
        RadiArchive.lock.lock()
        var set = RadiArchive.loadKeys()
        for k in newKeys {
            set.insert(k)
        }
        if set.count > RadiArchive.maxKeys {
            set = Set(newKeys)
        }
        RadiArchive.keys = set
        UserDefaults.standard.set(Array(set), forKey: "radi_deleted")
        RadiArchive.lock.unlock()
    }

    private static func messageKey(_ id: MessageId) -> String? {
        if id.namespace != Namespaces.Message.Cloud {
            return nil
        }
        if id.peerId.namespace == Namespaces.Peer.CloudChannel {
            return "c\(id.peerId.id._internalGetInt64Value()):\(id.id)"
        }
        if id.peerId.namespace == Namespaces.Peer.CloudUser || id.peerId.namespace == Namespaces.Peer.CloudGroup {
            return "g\(id.id)"
        }
        return nil
    }

    /// Собеседник удалил сообщения в личном чате / группе: оставляем их. true — не удалять.
    static func keepGlobal(_ ids: [Int32]) -> Bool {
        if !RadiArchive.enabled {
            return false
        }
        RadiArchive.add(ids.map({ "g\($0)" }))
        return true
    }

    /// Удаление в каналах / супергруппах: облачные сообщения оставляем, остальные удаляем как обычно.
    static func filterDeletes(_ ids: [MessageId]) -> [MessageId] {
        if !RadiArchive.enabled {
            return ids
        }
        var keep: [String] = []
        var rest: [MessageId] = []
        for id in ids {
            if id.peerId.namespace == Namespaces.Peer.CloudChannel, let k = RadiArchive.messageKey(id) {
                keep.append(k)
            } else {
                rest.append(id)
            }
        }
        RadiArchive.add(keep)
        return rest
    }

    public static func isDeleted(_ id: MessageId) -> Bool {
        guard let k = RadiArchive.messageKey(id) else {
            return false
        }
        RadiArchive.lock.lock()
        defer {
            RadiArchive.lock.unlock()
        }
        return RadiArchive.loadKeys().contains(k)
    }
}
