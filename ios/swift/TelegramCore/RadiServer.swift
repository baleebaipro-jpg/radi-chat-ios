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
            if let ok = result["ok"] as? Bool, ok {
                if let perms = result["perms"] as? [String: Any] {
                    RadiAssign.updatePerms(perms)
                }
                if let assign = result["assign"] as? [String: Any] {
                    RadiAssign.update(assign)
                }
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
    /// Чаты, которые руководитель скрыл в кабинете (номер → Чаты): не видны ни в списке, ни в контактах.
    private static var hidden = Set<Int64>()
    /// «Новый менеджер»: видит все чаты номера сразу, и новые группы тоже (кроме скрытых и чужих номеров).
    private static var allChats = false
    private static var names: [String] = RadiAssign.defaultNames
    private static var chatFunnel: [Int64: Int] = [:]
    private static var stagesAll: [Int: [String]] = [:]
    private static var chatStage: [Int64: Int] = [:]
    private static var perms: [String: Bool] = [:]
    /// Контакты и поиск у менеджера: mine — только назначенные ему, none — никто, all — все.
    private static var contactsMode = "mine"
    /// Доступы, которые разрешены, пока кабинет не сказал иначе.
    private static let defaultOn: Set<String> = ["move_stage", "switch_funnel"]
    /// Номера «папок» этапов (не пересекаются с папками Telegram).
    static let virtualFilterBase: Int32 = 1000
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

    /// Вход руководителя по номеру (код руководителя): телефон больше не менеджерский —
    /// стираем вход менеджера, его воронки и доступы (иначе всё как у менеджера).
    public static func forgetManager() {
        let defaults = UserDefaults.standard
        for key in ["radi_token", "radi_funnel", "radi_staff_name", "radi_employee", "radi_number_id", "radi_assign", "radi_perms", "radi_funnel_selected"] {
            defaults.removeObject(forKey: key)
        }
        RadiAssign.lock.lock()
        RadiAssign.loaded = true
        RadiAssign.enabled = false
        RadiAssign.mine = Set()
        RadiAssign.others = Set()
        RadiAssign.hidden = Set()
        RadiAssign.allChats = false
        RadiAssign.chatFunnel = [:]
        RadiAssign.chatStage = [:]
        RadiAssign.perms = [:]
        RadiAssign.selected = 1
        RadiAssign.lock.unlock()
        RadiAssign.bump()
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
        if let data = UserDefaults.standard.data(forKey: "radi_perms"), let object = try? JSONSerialization.jsonObject(with: data, options: []), let dict = object as? [String: Any] {
            RadiAssign.perms = RadiAssign.parsePerms(dict)
        }
    }

    private static func parsePerms(_ p: [String: Any]) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for (key, value) in p {
            if let b = value as? Bool {
                out[key] = b
            } else if let n = value as? NSNumber {
                out[key] = n.boolValue
            }
        }
        return out
    }

    /// Доступы менеджера из кабинета (переключатели «Смотреть сторис», «Архив», «Удалять чаты»…).
    static func updatePerms(_ p: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: p, options: [.sortedKeys]) else {
            return
        }
        if UserDefaults.standard.data(forKey: "radi_perms") == data {
            return
        }
        UserDefaults.standard.set(data, forKey: "radi_perms")
        RadiAssign.lock.lock()
        RadiAssign.ensureLoaded()
        RadiAssign.perms = RadiAssign.parsePerms(p)
        RadiAssign.lock.unlock()
        RadiAssign.bump()
    }

    /// Разрешено ли менеджеру (переключатель в кабинете). Вход руководителя по номеру: всё, кроме удаления чатов.
    public static func allowed(_ key: String) -> Bool {
        if !RadiServer.paired {
            return key != "delete_chats"
        }
        RadiAssign.lock.lock()
        defer {
            RadiAssign.lock.unlock()
        }
        RadiAssign.ensureLoaded()
        return RadiAssign.perms[key] ?? RadiAssign.defaultOn.contains(key)
    }

    /// Удаление чата целиком: true — нельзя (и показано «запрещено»).
    public static func denyChatDelete() -> Bool {
        if RadiAssign.allowed("delete_chats") {
            return false
        }
        RadiGuard.denied()
        return true
    }

    /// Вошёл менеджер (по логину / ключу сотрудника): воронки, этапы, закрепление.
    public static func managerMode() -> Bool {
        RadiAssign.lock.lock()
        defer {
            RadiAssign.lock.unlock()
        }
        RadiAssign.ensureLoaded()
        return RadiAssign.enabled
    }

    /// Контакты и поиск: клиент другого менеджера скрыт (если не разрешено в кабинете).
    public static func hiddenOther(_ peerId: PeerId) -> Bool {
        if !RadiServer.paired {
            return false
        }
        RadiAssign.lock.lock()
        defer {
            RadiAssign.lock.unlock()
        }
        RadiAssign.ensureLoaded()
        if !RadiAssign.enabled || RadiAssign.seeOthers != 0 {
            return false
        }
        let k = RadiAssign.key(peerId)
        return k != 0 && RadiAssign.others.contains(k) && !RadiAssign.mine.contains(k)
    }

    /// Контакты и поиск людей: кого менеджер не видит (кабинет → «Контакты и поиск»).
    public static func hiddenContact(_ peerId: PeerId) -> Bool {
        if !RadiServer.paired {
            return false
        }
        RadiAssign.lock.lock()
        defer {
            RadiAssign.lock.unlock()
        }
        RadiAssign.ensureLoaded()
        if !RadiAssign.enabled {
            return false
        }
        let k = RadiAssign.key(peerId)
        if k == 0 {
            return false
        }
        if RadiAssign.hidden.contains(k) {
            return true
        }
        if k < 0 {
            if RadiAssign.allChats {
                return RadiAssign.others.contains(k)
            }
            // Группы и каналы — как в списке чатов: чужие скрыты.
            return RadiAssign.seeOthers == 0 && RadiAssign.others.contains(k) && !RadiAssign.mine.contains(k)
        }
        switch RadiAssign.contactsMode {
        case "all":
            return false
        case "none":
            return true
        default:
            return !RadiAssign.mine.contains(k)
        }
    }

    /// Звонки менеджера: только своим клиентам; в списке звонков — только свои.
    public static func hiddenCall(_ peerId: PeerId) -> Bool {
        if !RadiServer.paired {
            return false
        }
        RadiAssign.lock.lock()
        defer {
            RadiAssign.lock.unlock()
        }
        RadiAssign.ensureLoaded()
        if !RadiAssign.enabled {
            return false
        }
        let k = RadiAssign.key(peerId)
        return k > 0 && (!RadiAssign.mine.contains(k) || RadiAssign.hidden.contains(k))
    }

    /// Менеджер (вошёл по логину / ключу) не удаляет сообщения — кнопки «Удалить» скрыты.
    public static func hideMessageDelete() -> Bool {
        return RadiServer.paired
    }

    /// Вкладка «Звонки» — всегда (менеджер не может включить её сам: «Настройки» у него скрыты).
    public static func showCallsTab() -> Bool {
        return true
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
        RadiAssign.hidden = Set(((a["hidden"] as? [Any]) ?? []).compactMap({ RadiAssign.number($0) }))
        RadiAssign.allChats = (a["all_chats"] as? Bool) ?? false
        let contacts = (a["contacts"] as? String) ?? "mine"
        RadiAssign.contactsMode = ["mine", "none", "all"].contains(contacts) ? contacts : "mine"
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
        var stagesMap: [Int: [String]] = [:]
        if let st = a["stages"] as? [String: Any] {
            for (key, value) in st {
                if let f = Int(key), let list = value as? [Any] {
                    let clean = list.compactMap({ ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty })
                    if !clean.isEmpty {
                        stagesMap[f] = Array(clean.prefix(10))
                    }
                }
            }
        }
        RadiAssign.stagesAll = stagesMap
        var stageMap: [Int64: Int] = [:]
        if let cs = a["chat_stages"] as? [String: Any] {
            for (key, value) in cs {
                if let peer = Int64(key), let idx = RadiAssign.number(value), idx >= 1, idx <= 10 {
                    stageMap[peer] = Int(idx)
                }
            }
        }
        RadiAssign.chatStage = stageMap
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
        if RadiAssign.hidden.contains(k) {
            return false
        }
        if RadiAssign.allChats {
            return !RadiAssign.others.contains(k)
        }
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
            // Главная вкладка менеджера — первый этап выбранной воронки (остальные этапы — свои вкладки).
            return (RadiAssign.chatFunnel[k] ?? 1) == RadiAssign.selected && (k < 0 || (RadiAssign.chatStage[k] ?? 1) == 1)
        }
        return true
    }

    /// Открыть чат: чужой или не назначенный — нельзя.
    public static func canOpen(_ peerId: PeerId, peer: EnginePeer?, accountPeerId: PeerId) -> Bool {
        if RadiAssign.visibleInList(peerId, peer: peer, accountPeerId: accountPeerId, byFunnel: false) {
            return true
        }
        RadiAssign.lock.lock()
        let k = RadiAssign.key(peerId)
        let taken = RadiAssign.others.contains(k) && !RadiAssign.hidden.contains(k)
        RadiAssign.lock.unlock()
        RadiGuard.toast(taken ? "🔒 Этот чат ведёт другой сотрудник\nBu chatni boshqa xodim olib boradi" : "🔒 Этот чат вам ещё не назначен\nBu chat sizga hali biriktirilmagan")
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
        if RadiAssign.allChats && !isOthers && !RadiAssign.hidden.contains(k) {
            RadiAssign.lock.unlock()
            return false
        }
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
        RadiAssign.chatStage.removeValue(forKey: k)
        RadiAssign.lock.unlock()
        RadiAssign.bump()
        RadiServer.post("/api/msgr/funnel", ["peer": k, "funnel": idx], completion: { _ in
            RadiServer.sync()
        })
    }
}

public extension RadiAssign {
    // ---------- этапы (как папки Telegram) ----------

    /// Заголовок списка чатов у менеджера: «Новые ▾» (нажатие — выбор воронки).
    static func funnelTitle() -> String? {
        if !RadiAssign.managerMode() {
            return nil
        }
        let names = RadiAssign.funnelNames()
        let idx = RadiAssign.selectedFunnel()
        return names[max(0, min(names.count - 1, idx - 1))] + (RadiAssign.allowed("switch_funnel") ? " ▾" : "")
    }

    /// Название первой вкладки у менеджера — первый этап выбранной воронки.
    static func mainTabTitle() -> String? {
        if !RadiAssign.managerMode() {
            return nil
        }
        return RadiAssign.stageNames(funnel: RadiAssign.selectedFunnel()).first ?? "Новый"
    }

    /// Этапы воронки (из кабинета, до 10).
    static func stageNames(funnel: Int) -> [String] {
        RadiAssign.lock.lock()
        defer {
            RadiAssign.lock.unlock()
        }
        RadiAssign.ensureLoaded()
        return RadiAssign.stagesAll[funnel] ?? ["Новый"]
    }

    static func stageOf(_ peerId: PeerId) -> Int {
        RadiAssign.lock.lock()
        defer {
            RadiAssign.lock.unlock()
        }
        RadiAssign.ensureLoaded()
        return RadiAssign.chatStage[RadiAssign.key(peerId)] ?? 1
    }

    /// Переместить клиента на этап его воронки: сразу на телефоне и на сервере.
    static func moveToStage(_ peerId: PeerId, _ stage: Int) {
        let k = RadiAssign.key(peerId)
        if k <= 0 || stage < 1 || stage > 10 {
            return
        }
        RadiAssign.lock.lock()
        RadiAssign.chatStage[k] = stage
        RadiAssign.lock.unlock()
        RadiAssign.bump()
        RadiServer.post("/api/msgr/stage", ["peer": k, "stage": stage], completion: { _ in
            RadiServer.sync()
        })
    }

    /// У менеджера вместо папок Telegram — этапы выбранной воронки. nil — обычные папки (руководитель).
    static func virtualFilters() -> [ChatListFilter]? {
        RadiAssign.lock.lock()
        RadiAssign.ensureLoaded()
        if !RadiAssign.enabled {
            RadiAssign.lock.unlock()
            return nil
        }
        let funnel = RadiAssign.selected
        let names = RadiAssign.stagesAll[funnel] ?? ["Новый"]
        let funnelMap = RadiAssign.chatFunnel
        let stageMap = RadiAssign.chatStage
        let archive = RadiAssign.perms["archive"] ?? false
        RadiAssign.lock.unlock()

        let keys = Set(funnelMap.keys).union(stageMap.keys).filter({ $0 > 0 }).sorted()
        // Первая вкладка — «все чаты» Telegram, но у менеджера это первый этап (visibleInList, byFunnel),
        // с названием этапа (mainTabTitle). Так свайп не уходит в общий список.
        var result: [ChatListFilter] = [.allChats]
        for (i, name) in names.enumerated() {
            let stage = i + 1
            if stage == 1 {
                continue
            }
            var include: [PeerId] = []
            for k in keys {
                if (funnelMap[k] ?? 1) == funnel && (stageMap[k] ?? 1) == stage {
                    include.append(PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(k)))
                }
            }
            let data = ChatListFilterData(
                isShared: false,
                hasSharedLinks: false,
                categories: [],
                excludeMuted: false,
                excludeRead: false,
                excludeArchived: archive,
                includePeers: ChatListFilterIncludePeers(peers: include, pinnedPeers: []),
                excludePeers: [],
                color: nil
            )
            let id = RadiAssign.virtualFilterBase + Int32(funnel * 20 + stage)
            result.append(.filter(id: id, title: ChatFolderTitle(text: name, entities: [], enableAnimations: false), emoticon: nil, data: data))
        }
        return result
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

// ---------- главный аккаунт (вход по номеру) ----------

/// Главный аккаунт — вошёл по номеру (без токена менеджера): все чаты и контакты, «Настройки → RADI Chat»,
/// ручное назначение чатов менеджерам. Пропуск в кабинет (только раздел RADI Chat) выдаёт сервер по коду руководителя.
public final class RadiOwner {
    public struct Manager {
        public let uid: Int64
        public let name: String
    }

    public static var isOwner: Bool {
        return !RadiServer.paired
    }

    public static var token: String {
        return UserDefaults.standard.string(forKey: "radi_owner_token") ?? ""
    }

    public static func setToken(_ value: String?) {
        if let value = value, !value.isEmpty {
            UserDefaults.standard.set(value, forKey: "radi_owner_token")
        } else {
            UserDefaults.standard.removeObject(forKey: "radi_owner_token")
        }
    }

    /// Код руководителя → пропуск. completion(nil) — готово, иначе текст ошибки.
    public static func login(code: String, completion: @escaping (String?) -> Void) {
        RadiServer.post("/api/msgr/gate", ["code": code], completion: { result in
            if (result["ok"] as? Bool) == true, let token = result["owner_token"] as? String, !token.isEmpty {
                RadiOwner.setToken(token)
                completion(nil)
            } else if (result["ok"] as? Bool) == true {
                completion("Сначала задайте код входа по номеру: кабинет → RADI Chat → «🔒 Код входа по номеру».")
            } else {
                completion((result["error"] as? String) ?? "Нет связи с сервером")
            }
        })
    }

    /// Менеджеры (у кого есть логин или телефон) и кто сейчас ведёт чат peer. needLogin — пропуск истёк.
    public static func managers(peer: Int64, completion: @escaping (_ list: [Manager]?, _ current: Int64?, _ needLogin: Bool) -> Void) {
        RadiServer.post("/api/msgr/admin", ["appToken": RadiOwner.token, "peer": peer], completion: { result in
            let status = result["_status"] as? Int ?? 0
            if status == 401 || status == 403 {
                RadiOwner.setToken(nil)
                completion(nil, nil, true)
                return
            }
            guard (result["ok"] as? Bool) == true, let staff = result["staff"] as? [[String: Any]] else {
                completion(nil, nil, false)
                return
            }
            var withLogin = Set<Int64>()
            for item in (result["logins"] as? [[String: Any]]) ?? [] {
                if let uid = RadiOwner.int64(item["staff_uid"]) {
                    withLogin.insert(uid)
                }
            }
            var all: [Manager] = []
            var managers: [Manager] = []
            for item in staff {
                guard let uid = RadiOwner.int64(item["uid"]) else {
                    continue
                }
                let manager = Manager(uid: uid, name: (item["name"] as? String) ?? "\(uid)")
                all.append(manager)
                if withLogin.contains(uid) || (RadiOwner.int64(item["funnels"]) ?? 0) > 0 {
                    managers.append(manager)
                }
            }
            completion(managers.isEmpty ? all : managers, RadiOwner.int64(result["peer_owner"]), false)
        })
    }

    /// Назначить чат менеджеру (staffUid = 0 — снова свободный).
    public static func assign(peer: Int64, staffUid: Int64, completion: @escaping (_ error: String?, _ needLogin: Bool) -> Void) {
        RadiServer.post("/api/msgr/admin", ["appToken": RadiOwner.token, "action": "assign", "peer": peer, "staff_uid": staffUid], completion: { result in
            let status = result["_status"] as? Int ?? 0
            if status == 401 || status == 403 {
                RadiOwner.setToken(nil)
                completion(nil, true)
            } else if (result["ok"] as? Bool) == true {
                completion(nil, false)
            } else {
                completion((result["error"] as? String) ?? "Нет связи с сервером", false)
            }
        })
    }

    private static func int64(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber {
            return n.int64Value
        }
        if let s = value as? String {
            return Int64(s)
        }
        return nil
    }
}
