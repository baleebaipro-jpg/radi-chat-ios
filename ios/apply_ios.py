#!/usr/bin/env python3
"""RADI Chat (iOS): изменения RADI поверх исходников Telegram-iOS (коммит из ios/UPSTREAM).

Запуск:  python3 ios/apply_ios.py <путь к Telegram-iOS>
Переменные окружения:
  RADI_FAKE_SIGN=1   — пробная сборка с тестовой подписью Telegram (их профили просрочены —
                       отключаем проверку срока). Для TestFlight не используется.
  TG_API_ID, TG_API_HASH, APPLE_TEAM_ID — для настоящей сборки: пишется
                       build-system/radi-configuration.json (без них — пропускается).
  RADI_APP_VERSION   — версия приложения (по умолчанию 1.0).

Применять к свежему checkout (скрипт не идемпотентен).
"""
import json
import os
import re
import shutil
import sys
from pathlib import Path

for _s in (sys.stdout, sys.stderr):
    try:
        _s.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

BUNDLE_ID = "uz.radi.chat"
APP_NAME = "RADI Chat"
APPSTORE_ID = "6848164875"      # App Store Connect → RADI Chat (Apple ID приложения)
URL_SCHEME = "radichat"
HERE = Path(__file__).resolve().parent


def die(msg):
    sys.exit("apply_ios: " + msg)


def edit(path: Path, pairs, count=1):
    """Заменить точные фрагменты; каждый должен встретиться ровно count раз (None — хотя бы раз)."""
    text = path.read_text(encoding="utf-8")
    for old, new in pairs:
        n = text.count(old)
        if (count is None and n == 0) or (count is not None and n != count):
            die(f"{path}: expected {count} of {old!r}, found {n} (upstream changed?)")
        text = text.replace(old, new)
    path.write_text(text, encoding="utf-8")


def main():
    if len(sys.argv) != 2:
        die("usage: apply_ios.py <path-to-Telegram-iOS>")
    src = Path(sys.argv[1])
    if not (src / "build-system" / "Make" / "Make.py").is_file():
        die(f"not a Telegram-iOS checkout: {src}")

    # 0. Пробная сборка с тестовой подписью Telegram.
    if os.environ.get("RADI_FAKE_SIGN") == "1":
        edit(src / "build-system/bazel-rules/rules_apple/tools/plisttool/plisttool.py", [(
            "    if expire and expire < datetime.datetime.now():",
            "    if False and expire and expire < datetime.datetime.now():")])
        print("RADI: fake-signing test build (profile expiry check disabled)")

    # 1. Конфигурация сборки: свой bundle id, ключи Telegram API, команда Apple.
    api_id, api_hash, team = (os.environ.get(k, "") for k in ("TG_API_ID", "TG_API_HASH", "APPLE_TEAM_ID"))
    if api_id and api_hash and team:
        conf = {
            "bundle_id": BUNDLE_ID,
            "api_id": api_id,
            "api_hash": api_hash,
            "team_id": team,
            "app_center_id": "0",
            "is_internal_build": "false",
            "is_appstore_build": "true",
            "appstore_id": APPSTORE_ID,
            "app_specific_url_scheme": URL_SCHEME,
            "premium_iap_product_id": "",
            "enable_siri": False,
            "enable_icloud": False,
        }
        (src / "build-system" / "radi-configuration.json").write_text(json.dumps(conf, indent=2), encoding="utf-8")
        print("RADI: build-system/radi-configuration.json written")
    else:
        print("RADI: TG_API_ID / TG_API_HASH / APPLE_TEAM_ID not set — configuration skipped")

    # 2. Версия приложения RADI Chat (не версия Telegram).
    vpath = src / "versions.json"
    versions = json.loads(vpath.read_text(encoding="utf-8"))
    versions["app"] = os.environ.get("RADI_APP_VERSION", "1.0")
    vpath.write_text(json.dumps(versions, indent=4) + "\n", encoding="utf-8")

    # 3. Без расширений (виджет, «Поделиться», Siri, уведомления, трансляция экрана):
    #    одно приложение — один профиль подписи. Флаг //Telegram:disableExtensions уже есть в BUILD.
    edit(src / "build-system/Make/Make.py", [(
        "        if self.disable_provisioning_profiles:\n"
        "            combined_arguments += ['--//Telegram:disableProvisioningProfiles']\n",
        "        if self.disable_provisioning_profiles:\n"
        "            combined_arguments += ['--//Telegram:disableProvisioningProfiles']\n"
        "        combined_arguments += ['--//Telegram:disableExtensions']  # RADI\n")], count=None)

    # 4. Название: RADI Chat вместо Telegram (под иконкой и в системе).
    build = src / "Telegram" / "BUILD"
    text = build.read_text(encoding="utf-8")
    text, n1 = re.subn(r"(<key>CFBundleDisplayName</key>\s*<string>)Telegram(</string>)", r"\g<1>" + APP_NAME + r"\2", text)
    text, n2 = re.subn(r"(<key>CFBundleName</key>\s*<string>)Telegram(</string>)", r"\g<1>" + APP_NAME + r"\2", text)
    if n1 < 2 or n2 < 1:
        die(f"Telegram/BUILD: app name not found (display={n1}, name={n2})")
    build.write_text(text, encoding="utf-8")

    for strings in sorted((src / "Telegram" / "Telegram-iOS").glob("*.lproj/InfoPlist.strings")):
        t = strings.read_text(encoding="utf-8")
        t = re.sub(r'"(CFBundleDisplayName|CFBundleName)" = "[^"]*";', r'"\1" = "' + APP_NAME + '";', t)
        if strings.parent.name in ("en.lproj", "ru.lproj"):
            t = t.replace("Telegram", APP_NAME)
        strings.write_text(t, encoding="utf-8")

    # 5. Иконка RADI (белый конверт «RADI» на чёрном) вместо самолётика Telegram.
    icon_dir = src / "Telegram/Telegram-iOS/Telegram.icon"
    shutil.copyfile(HERE / "brand/radi-glyph.png", icon_dir / "Assets/radi.png")
    edit(icon_dir / "icon.json", [
        ('"image-name" : "Plane.svg"', '"image-name" : "radi.png"'),
        ('"display-p3:0.21569,0.68627,0.89020,1.00000"', '"srgb:0.12000,0.12000,0.12000,1.00000"'),
        ('"srgb:0.11373,0.57647,0.82353,1.00000"', '"srgb:0.00000,0.00000,0.00000,1.00000"'),
        ('"automatic-gradient" : "srgb:0.00000,0.47843,1.00000,1.00000"', '"automatic-gradient" : "srgb:0.00000,0.00000,0.00000,1.00000"'),
    ])

    # 6. Свой код RADI (Swift) — в модули Telegram.
    sub = src / "submodules"
    for rel, dest in (("TelegramCore/RadiGuard.swift", "TelegramCore/Sources/RadiGuard.swift"),
                      ("TelegramUI/RadiToast.swift", "TelegramUI/Sources/RadiToast.swift"),
                      ("AuthorizationUI/RadiKeyLogin.swift", "AuthorizationUI/Sources/RadiKeyLogin.swift"),
                      ("TelegramCore/RadiServer.swift", "TelegramCore/Sources/RadiServer.swift"),
                      ("TelegramUI/RadiChatButtons.swift", "TelegramUI/Sources/RadiChatButtons.swift"),
                      ("ChatListUI/RadiChatList.swift", "ChatListUI/Sources/RadiChatList.swift"),
                      ("ChatListUI/RadiOwnerUI.swift", "ChatListUI/Sources/RadiOwnerUI.swift")):
        shutil.copyfile(HERE / "swift" / rel, sub / dest)

    # 6a. Запрещённые запросы не уходят на сервер Telegram (удаление, выход, смена номера, профиль…).
    edit(sub / "TelegramCore/Sources/Network/Network.swift", [(
        "        let requestService = self.requestService\n"
        "        return Signal { [requestService] subscriber in\n",
        "        if RadiGuard.isForbidden(data.0.name) {  // RADI\n"
        "            RadiGuard.denied()\n"
        "            return .fail(MTRpcError(errorCode: 403, errorDescription: \"RADI_FORBIDDEN\"))\n"
        "        }\n"
        "        let requestService = self.requestService\n"
        "        return Signal { [requestService] subscriber in\n")], count=2)

    # 6b. Удаление сообщений / очистка / удаление чатов — не выполняются и на телефоне.
    deny_void = "            RadiGuard.denied()\n            return .complete()\n"
    edit(sub / "TelegramCore/Sources/TelegramEngine/Messages/TelegramEngineMessages.swift", [
        ("        public func deleteMessagesInteractively(messageIds: [MessageId], type: InteractiveMessagesDeletionType, deleteAllInGroup: Bool = false) -> Signal<Void, NoError> {\n",
         "        public func deleteMessagesInteractively(messageIds: [MessageId], type: InteractiveMessagesDeletionType, deleteAllInGroup: Bool = false) -> Signal<Void, NoError> {\n"
         "        if RadiGuard.hasServerMessages(messageIds) {  // RADI\n" + deny_void + "        }\n"),
        ("        public func clearHistoryInteractively(peerId: PeerId, threadId: Int64?, type: InteractiveHistoryClearingType) -> Signal<Void, NoError> {\n",
         "        public func clearHistoryInteractively(peerId: PeerId, threadId: Int64?, type: InteractiveHistoryClearingType) -> Signal<Void, NoError> {\n"
         "        if type != .scheduledMessages {  // RADI\n" + deny_void + "        }\n"),
        ("        public func clearAuthorHistory(peerId: PeerId, memberId: PeerId) -> Signal<Void, NoError> {\n",
         "        public func clearAuthorHistory(peerId: PeerId, memberId: PeerId) -> Signal<Void, NoError> {\n"
         "        if RadiGuard.denyAlways() {  // RADI\n" + deny_void + "        }\n"),
        ("        public func deleteAllMessagesWithAuthor(peerId: PeerId, authorId: PeerId, namespace: MessageId.Namespace) -> Signal<Never, NoError> {\n",
         "        public func deleteAllMessagesWithAuthor(peerId: PeerId, authorId: PeerId, namespace: MessageId.Namespace) -> Signal<Never, NoError> {\n"
         "        if RadiGuard.denyAlways() {  // RADI\n" + deny_void + "        }\n"),
        ("        public func deleteAllMessagesWithForwardAuthor(peerId: EnginePeer.Id, forwardAuthorId: EnginePeer.Id, namespace: MessageId.Namespace) -> Signal<Never, NoError> {\n",
         "        public func deleteAllMessagesWithForwardAuthor(peerId: EnginePeer.Id, forwardAuthorId: EnginePeer.Id, namespace: MessageId.Namespace) -> Signal<Never, NoError> {\n"
         "        if RadiGuard.denyAlways() {  // RADI\n" + deny_void + "        }\n"),
    ])
    edit(sub / "TelegramCore/Sources/TelegramEngine/Peers/TelegramEnginePeers.swift", [
        ("        public func removePeerChat(peerId: PeerId, reportChatSpam: Bool, deleteGloballyIfPossible: Bool = false) -> Signal<Void, NoError> {\n",
         "        public func removePeerChat(peerId: PeerId, reportChatSpam: Bool, deleteGloballyIfPossible: Bool = false) -> Signal<Void, NoError> {\n"
         "        if RadiAssign.denyChatDelete() {  // RADI\n            return .complete()\n        }\n"),
        ("        public func removePeerChats(peerIds: [PeerId], deleteGloballyIfPossible: Bool = false) -> Signal<Never, NoError> {\n",
         "        public func removePeerChats(peerIds: [PeerId], deleteGloballyIfPossible: Bool = false) -> Signal<Never, NoError> {\n"
         "        if RadiAssign.denyChatDelete() {  // RADI\n            return .complete()\n        }\n"),
    ])

    # 6c. Выход из аккаунта: пользователем — запрещён (RadiGuard.swift); по решению сервера — как раньше.
    edit(sub / "TelegramCore/Sources/Account/AccountManager.swift", [
        ("public func logoutFromAccount(id: AccountRecordId,", "public func radiForcedLogoutFromAccount(id: AccountRecordId,")])
    edit(sub / "TelegramUI/Sources/ApplicationContext.swift", [
        ("logoutFromAccount(id: accountId, accountManager: accountManager, alreadyLoggedOutRemotely: false)",
         "radiForcedLogoutFromAccount(id: accountId, accountManager: accountManager, alreadyLoggedOutRemotely: false)"),
        ("logoutFromAccount(id: strongSelf.context.account.id, accountManager: strongSelf.context.sharedContext.accountManager, alreadyLoggedOutRemotely: false)",
         "radiForcedLogoutFromAccount(id: strongSelf.context.account.id, accountManager: strongSelf.context.sharedContext.accountManager, alreadyLoggedOutRemotely: false)"),
    ])
    edit(sub / "TelegramUI/Sources/AppDelegate.swift", [
        ("        testIsLaunched = true\n", "        testIsLaunched = true\n        RadiToast.install()  // RADI\n")])

    # 6d. Вход сотрудника по ключу / логину менеджера (экран RADI поверх экрана номера).
    edit(sub / "AuthorizationUI/Sources/AuthorizationSequencePhoneEntryControllerNode.swift", [
        ("    private var qrNode: ASImageNode?\n",
         "    private var qrNode: ASImageNode?\n    let radiLogin = RadiKeyLogin()\n"),
        ("    private func refreshQrToken() {\n", "    func refreshQrToken() {\n"),
        ("            case let .displayToken(token):\n                var tokenString = token.value.base64EncodedString()\n",
         "            case let .displayToken(token):\n"
         "                if strongSelf.radiLogin.onToken(token.value) {\n                    return\n                }\n"
         "                var tokenString = token.value.base64EncodedString()\n"),
        ("            case .loggedIn, .passwordRequested:\n                strongSelf.exportTokenDisposable.set(nil)\n",
         "            case .loggedIn:\n"
         "                strongSelf.exportTokenDisposable.set(nil)\n"
         "                strongSelf.radiLogin.onLoggedIn()\n"
         "            case let .passwordRequested(passwordAccount):\n"
         "                strongSelf.exportTokenDisposable.set(nil)\n"
         "                strongSelf.radiLogin.onPasswordRequested(account: passwordAccount, accountManager: strongSelf.sharedContext.accountManager)\n"),
        ("        self.titleNode.view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.debugTap(_:))))\n",
         "        self.titleNode.view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.debugTap(_:))))\n"
         "        self.radiLogin.attach(node: self)\n"),
        ("    func activateInput() {\n",
         "    func activateInput() {\n        if self.radiLogin.isShown {\n            return\n        }\n"),
        ("    func containerLayoutUpdated(_ layout: ContainerViewLayout, navigationBarHeight: CGFloat, transition: ContainedViewLayoutTransition) {\n",
         "    func containerLayoutUpdated(_ layout: ContainerViewLayout, navigationBarHeight: CGFloat, transition: ContainedViewLayoutTransition) {\n"
         "        self.radiLogin.bringToFront()\n"),
    ])

    # 7. Запрет скриншотов и записи экрана: весь экран приложения защищён (снимок выходит чёрным).
    edit(sub / "TelegramUI/Sources/AppDelegate.swift", [
        ("        hostView.containerView.layer.addSublayer(MetalEngine.shared.rootLayer)\n",
         "        hostView.containerView.layer.addSublayer(MetalEngine.shared.rootLayer)\n"
         "        setLayerDisableScreenshots(hostView.containerView.layer, true)  // RADI\n")])

    # 8. Исчезающие сообщения.
    # 8a. Таймер автоудаления в чате включить нельзя (выключить — можно).
    edit(sub / "TelegramCore/Sources/TelegramEngine/Messages/DeleteMessages.swift", [
        ("func _internal_setChatMessageAutoremoveTimeoutInteractively(account: Account, peerId: PeerId, timeout: Int32?) -> Signal<Never, SetChatMessageAutoremoveTimeoutError> {\n",
         "func _internal_setChatMessageAutoremoveTimeoutInteractively(account: Account, peerId: PeerId, timeout: Int32?) -> Signal<Never, SetChatMessageAutoremoveTimeoutError> {\n"
         "    if timeout != nil, RadiGuard.denyAlways() {  // RADI\n        return .fail(.generic)\n    }\n")])
    # 8b. Исчезающее фото / видео от менеджера уходит обычным (таймер снимается).
    edit(sub / "TelegramCore/Sources/PendingMessages/EnqueueMessage.swift", [
        ("            } else {\n                attributes.append(AutoclearTimeoutMessageAttribute(timeout: attribute.timeout, countdownBeginTime: nil))\n            }\n",
         "            } else if !RadiGuard.dropMediaTimer() {  // RADI\n                attributes.append(AutoclearTimeoutMessageAttribute(timeout: attribute.timeout, countdownBeginTime: nil))\n            }\n")])
    # 8c. Исчезающее от клиента и автоудаление чата: на телефоне не исчезает.
    store = sub / "TelegramCore/Sources/ApiUtils/StoreMessage_Telegram.swift"
    edit(store, [
        ("                    if let expirationTimer, expirationTimer > 0 {\n",
         "                    if let expirationTimer, expirationTimer > 0, !RadiGuard.keepDisappearing() {  // RADI\n"),
        ("                        if let expirationTimer = expirationTimer, expirationTimer > 0 {\n",
         "                        if let expirationTimer = expirationTimer, expirationTimer > 0, !RadiGuard.keepDisappearing() {  // RADI\n")])
    edit(store, [
        ("                if let ttlPeriod = ttlPeriod {\n                    attributes.append(AutoremoveTimeoutMessageAttribute(timeout: ttlPeriod, countdownBeginTime: date))\n",
         "                if let ttlPeriod = ttlPeriod, !RadiGuard.keepDisappearing() {  // RADI\n                    attributes.append(AutoremoveTimeoutMessageAttribute(timeout: ttlPeriod, countdownBeginTime: date))\n")],
        count=2)

    # 9. Архив удалённого: что удалил собеседник, остаётся на телефоне с пометкой 🗑 у времени.
    edit(sub / "TelegramCore/Sources/State/AccountStateManagementUtils.swift", [
        ("            case let .DeleteMessagesWithGlobalIds(ids):\n",
         "            case let .DeleteMessagesWithGlobalIds(ids):\n"
         "                if RadiArchive.keepGlobal(ids) {  // RADI\n                    break\n                }\n"),
        ("            case let .DeleteMessages(ids):\n",
         "            case let .DeleteMessages(radiAllIds):\n"
         "                let ids = RadiArchive.filterDeletes(radiAllIds)  // RADI\n")])
    status = sub / "TelegramUI/Components/Chat/ChatMessageDateAndStatusNode/Sources/StringForMessageTimestampStatus.swift"
    edit(status, [("public func stringForMessageTimestampStatus(\n", "func radiOrigStringForMessageTimestampStatus(\n")])
    status.write_text(status.read_text(encoding="utf-8") + """
// RADI: сообщение, удалённое собеседником, помечается 🗑 рядом со временем.
public func stringForMessageTimestampStatus(
    context: AccountContext,
    message: EngineMessage,
    dateTimeFormat: PresentationDateTimeFormat,
    nameDisplayOrder: PresentationPersonNameOrder,
    strings: PresentationStrings,
    format: MessageTimestampStatusFormat = .regular,
    associatedData: ChatMessageItemAssociatedData,
    ignoreAuthor: Bool = false
) -> String {
    let value = radiOrigStringForMessageTimestampStatus(context: context, message: message, dateTimeFormat: dateTimeFormat, nameDisplayOrder: nameDisplayOrder, strings: strings, format: format, associatedData: associatedData, ignoreAuthor: ignoreAuthor)
    if RadiArchive.isDeleted(message.id) {
        return "🗑 " + value
    }
    return value
}
""", encoding="utf-8")

    # 10. Закрепление чатов за сотрудниками и воронки.
    # 10a. Список чатов: только свои (и свободные, если разрешено) и только выбранной воронки.
    edit(sub / "ChatListUI/Sources/Node/ChatListNodeEntries.swift", [
        ("        if let peerId = peerId, state.pendingRemovalItemIds.contains(ChatListNodeState.ItemId(peerId: peerId, threadId: threadId)) {\n            continue loop\n        }\n",
         "        if let peerId = peerId, state.pendingRemovalItemIds.contains(ChatListNodeState.ItemId(peerId: peerId, threadId: threadId)) {\n            continue loop\n        }\n"
         "        if let peerId = peerId, threadId == nil, !RadiAssign.visibleInList(peerId, peer: entry.renderedPeer.peer, accountPeerId: accountPeerId, byFunnel: isMainTab) {  // RADI\n            continue loop\n        }\n")])
    edit(sub / "ChatListUI/Sources/Node/ChatListNode.swift", [
        ("        let chatListNodeViewTransition = combineLatest(queue: viewProcessingQueue,\n            hideArchivedFolderByDefault,\n",
         "        let radiHideArchived: Signal<Bool, NoError> = combineLatest(hideArchivedFolderByDefault, RadiAssign.versionSignal())  // RADI\n"
         "        |> map { value, _ -> Bool in\n            return value\n        }\n"
         "        let chatListNodeViewTransition = combineLatest(queue: viewProcessingQueue,\n"
         "            radiHideArchived,\n")])
    # 10b. Воронка в заголовке списка чатов («Новые ▾», нажатие — выбор воронки).
    clc = sub / "ChatListUI/Sources/ChatListController.swift"
    edit(clc, [
        ("        self.validLayout = layout\n        \n        self.updateLayout(layout: layout, transition: transition)\n",
         "        self.validLayout = layout\n        \n        self.updateLayout(layout: layout, transition: transition)\n"
         "        RadiFunnelTitle.update(controller: self, layout: layout, show: self.location == .chatList(groupId: .root))  // RADI\n"),
        ("                defaultTitle = presentationData.strings.DialogList_Title\n",
         "                defaultTitle = RadiAssign.funnelTitle() ?? presentationData.strings.DialogList_Title  // RADI\n"),
        ("                self.titleDisposable = combineLatest(queue: .mainQueue(),\n",
         "                let radiStoryPostingAvailable: Signal<Bool, NoError> = combineLatest(storyPostingAvailable, RadiAssign.versionSignal())  // RADI\n"
         "                |> map { value, _ -> Bool in\n                    return value\n                }\n"
         "                self.titleDisposable = combineLatest(queue: .mainQueue(),\n"),
        ("                    parentController.updatedPresentationData.1,\n                    storyPostingAvailable\n                ).startStrict(",
         "                    parentController.updatedPresentationData.1,\n                    radiStoryPostingAvailable\n                ).startStrict("),
    ])
    # 10e. Удалить чат целиком — только если разрешено в кабинете (иначе «запрещено»).
    edit(clc, [
        ("    func deletePeerChat(peerId: PeerId, joined: Bool) {\n",
         "    func deletePeerChat(peerId: PeerId, joined: Bool) {\n        if RadiAssign.denyChatDelete() {  // RADI\n            return\n        }\n"),
        ("    private func schedulePeerChatRemoval(peer: EngineRenderedPeer, type: InteractiveMessagesDeletionType, deleteGloballyIfPossible: Bool, completion: @escaping () -> Void) {\n",
         "    private func schedulePeerChatRemoval(peer: EngineRenderedPeer, type: InteractiveMessagesDeletionType, deleteGloballyIfPossible: Bool, completion: @escaping () -> Void) {\n"
         "        if RadiAssign.denyChatDelete() {  // RADI\n            return\n        }\n"),
    ])
    # 10f. Свайп по чату: без «Удалить» / «Архив», если не разрешено.
    edit(sub / "ChatListUI/Sources/Node/ChatListItem.swift", [
        ("strongSelf.setRevealOptions((left: peerLeftRevealOptions, right: peerRevealOptions), enableAnimations:",
         "strongSelf.setRevealOptions((left: radiFilterRevealOptions(peerLeftRevealOptions, deleteKey: RevealOptionKey.delete.rawValue, archiveKey: RevealOptionKey.archive.rawValue), "
         "right: radiFilterRevealOptions(peerRevealOptions, deleteKey: RevealOptionKey.delete.rawValue, archiveKey: RevealOptionKey.archive.rawValue)), enableAnimations:"),
    ])
    # 10g. Этапы воронки — вкладками, как папки Telegram (у менеджера вместо папок Telegram; на сервер Telegram не уходят).
    filt = sub / "TelegramCore/Sources/TelegramEngine/Peers/ChatListFiltering.swift"
    edit(filt, [
        ("func _internal_updatedChatListFilters(postbox: Postbox, hiddenIds: Signal<Set<Int32>, NoError> = .single(Set())) -> Signal<[ChatListFilter], NoError> {\n",
         "func radiOrigUpdatedChatListFilters(postbox: Postbox, hiddenIds: Signal<Set<Int32>, NoError>) -> Signal<[ChatListFilter], NoError> {\n"),
        ("func _internal_updatedChatListFiltersInfo(postbox: Postbox) -> Signal<(filters: [ChatListFilter], synchronized: Bool), NoError> {\n",
         "func radiOrigUpdatedChatListFiltersInfo(postbox: Postbox) -> Signal<(filters: [ChatListFilter], synchronized: Bool), NoError> {\n"),
        ("func _internal_currentChatListFilters(postbox: Postbox) -> Signal<[ChatListFilter], NoError> {\n",
         "func radiOrigCurrentChatListFilters(postbox: Postbox) -> Signal<[ChatListFilter], NoError> {\n"),
        ("func _internal_updateChatListFiltersInteractively(postbox: Postbox, _ f: @escaping ([ChatListFilter]) -> [ChatListFilter]) -> Signal<[ChatListFilter], NoError> {\n",
         "func radiOrigUpdateChatListFiltersInteractively(postbox: Postbox, _ f: @escaping ([ChatListFilter]) -> [ChatListFilter]) -> Signal<[ChatListFilter], NoError> {\n"),
        ("func _internal_updateChatListFiltersInteractively(transaction: Transaction, _ f: ([ChatListFilter]) -> [ChatListFilter]) {\n",
         "func _internal_updateChatListFiltersInteractively(transaction: Transaction, _ f: ([ChatListFilter]) -> [ChatListFilter]) {\n"
         "    if RadiAssign.managerMode() {  // RADI: этапы менеджера не сохраняются как папки Telegram\n        return\n    }\n"),
    ])
    filt.write_text(filt.read_text(encoding="utf-8") + """
// RADI: у менеджера вместо папок Telegram — этапы выбранной воронки (RadiAssign.virtualFilters).
func _internal_updatedChatListFilters(postbox: Postbox, hiddenIds: Signal<Set<Int32>, NoError> = .single(Set())) -> Signal<[ChatListFilter], NoError> {
    return combineLatest(radiOrigUpdatedChatListFilters(postbox: postbox, hiddenIds: hiddenIds), RadiAssign.versionSignal())
    |> map { filters, _ -> [ChatListFilter] in
        return RadiAssign.virtualFilters() ?? filters
    }
    |> distinctUntilChanged
}

func _internal_updatedChatListFiltersInfo(postbox: Postbox) -> Signal<(filters: [ChatListFilter], synchronized: Bool), NoError> {
    return combineLatest(radiOrigUpdatedChatListFiltersInfo(postbox: postbox), RadiAssign.versionSignal())
    |> map { info, _ -> (filters: [ChatListFilter], synchronized: Bool) in
        if let virtual = RadiAssign.virtualFilters() {
            return (virtual, true)
        }
        return info
    }
    |> distinctUntilChanged(isEqual: { lhs, rhs -> Bool in
        return lhs.filters == rhs.filters && lhs.synchronized == rhs.synchronized
    })
}

func _internal_currentChatListFilters(postbox: Postbox) -> Signal<[ChatListFilter], NoError> {
    return radiOrigCurrentChatListFilters(postbox: postbox)
    |> map { filters -> [ChatListFilter] in
        return RadiAssign.virtualFilters() ?? filters
    }
}

func _internal_updateChatListFiltersInteractively(postbox: Postbox, _ f: @escaping ([ChatListFilter]) -> [ChatListFilter]) -> Signal<[ChatListFilter], NoError> {
    if let virtual = RadiAssign.virtualFilters() {
        return .single(virtual)
    }
    return radiOrigUpdateChatListFiltersInteractively(postbox: postbox, f)
}
""", encoding="utf-8")
    # 10h. Долгое нажатие на чат у менеджера: только «Закрепить» и этапы (RadiChatList.swift).
    edit(sub / "ChatListUI/Sources/ChatContextMenus.swift", [
        ("func chatContextMenuItems(context: AccountContext, peerId: EnginePeer.Id, promoInfo: ChatListNodeEntryPromoInfo?, source: ChatContextMenuSource, chatListController: ChatListControllerImpl?, joined: Bool) -> Signal<[ContextMenuItem], NoError> {\n",
         "func radiOrigChatContextMenuItems(context: AccountContext, peerId: EnginePeer.Id, promoInfo: ChatListNodeEntryPromoInfo?, source: ChatContextMenuSource, chatListController: ChatListControllerImpl?, joined: Bool) -> Signal<[ContextMenuItem], NoError> {\n"),
        ("        if case let .chatList(filter) = source, let chatFilter = filter {\n            location = .filter(chatFilter.id)\n",
         "        if case let .chatList(filter) = source, let chatFilter = filter, !RadiAssign.managerMode() {  // RADI: закрепление — общее\n            location = .filter(chatFilter.id)\n"),
    ])
    # 10i. Поиск: клиенты других менеджеров скрыты (если не разрешено).
    edit(sub / "ChatListUI/Sources/ChatListSearchListPaneNode.swift", [
        ("                var peers: [EnginePeer] = []\n                if let entries = entriesAndFlags {\n",
         "                if let radiEntries = entriesAndFlags {  // RADI\n                    entriesAndFlags = radiFilterSearchEntries(radiEntries)\n                }\n"
         "                var peers: [EnginePeer] = []\n                if let entries = entriesAndFlags {\n"),
    ])
    # 10j. Контакты: клиенты других менеджеров скрыты (если не разрешено).
    edit(sub / "ContactListUI/Sources/ContactListNode.swift", [
        ("    interaction: ContactListNodeInteraction\n) -> [ContactListNodeEntry] {\n",
         "    interaction: ContactListNodeInteraction\n) -> [ContactListNodeEntry] {\n"
         "    let peers = peers.filter { item -> Bool in  // RADI\n"
         "        if case let .peer(peer, _, _) = item {\n            return !RadiAssign.hiddenContact(peer.id)\n        }\n        return true\n    }\n"
         "    let topPeers = topPeers.filter { !RadiAssign.hiddenContact($0.id) }\n"),
    ])
    # 10k. Папка «Архив» — только если разрешено.
    edit(sub / "ChatListUI/Sources/Node/ChatListNodeEntries.swift", [
        ("    var groupItems = view.groupItems\n    if isMainTab && state.archiveStoryState != nil && groupItems.isEmpty {\n",
         "    let radiArchive = RadiAssign.allowed(\"archive\")  // RADI\n"
         "    var groupItems = radiArchive ? view.groupItems : []\n    if isMainTab && state.archiveStoryState != nil && groupItems.isEmpty && radiArchive {\n"),
    ])
    # 10l. Сторис — только если разрешено (иначе лента сторис пустая).
    edit(sub / "TelegramCore/Sources/TelegramEngine/Messages/TelegramEngineMessages.swift", [
        ("        public func storySubscriptions(isHidden: Bool, tempKeepNewlyArchived: Bool = false) -> Signal<EngineStorySubscriptions, NoError> {\n",
         "        public func storySubscriptions(isHidden: Bool, tempKeepNewlyArchived: Bool = false) -> Signal<EngineStorySubscriptions, NoError> {  // RADI\n"
         "            let original = self.radiOrigStorySubscriptions(isHidden: isHidden, tempKeepNewlyArchived: tempKeepNewlyArchived)\n"
         "            return RadiAssign.versionSignal()\n"
         "            |> map { _ -> Bool in\n                return RadiAssign.allowed(\"stories\")\n            }\n"
         "            |> distinctUntilChanged\n"
         "            |> mapToSignal { allowed -> Signal<EngineStorySubscriptions, NoError> in\n"
         "                if allowed {\n                    return original\n                }\n"
         "                return .single(EngineStorySubscriptions(accountItem: nil, items: [], hasMoreToken: nil))\n"
         "            }\n        }\n\n"
         "        func radiOrigStorySubscriptions(isHidden: Bool, tempKeepNewlyArchived: Bool) -> Signal<EngineStorySubscriptions, NoError> {\n"),
    ])
    # 10c. Чужой / не назначенный чат не открывается.
    edit(sub / "TelegramUI/Sources/NavigateToChatController.swift", [
        ("public func navigateToChatControllerImpl(_ params: NavigateToChatControllerParams) {\n",
         "public func navigateToChatControllerImpl(_ params: NavigateToChatControllerParams) {\n"
         "    if case let .peer(radiPeer) = params.chatLocation, !RadiAssign.canOpen(radiPeer.id, peer: radiPeer, accountPeerId: params.context.account.peerId) {  // RADI\n"
         "        return\n    }\n")])
    # 10d. Отправка: в чужой чат нельзя; свободный в режиме «кто первый» закрепляется за мной.
    edit(sub / "TelegramCore/Sources/PendingMessages/EnqueueMessage.swift", [
        ("public func enqueueMessages(account: Account, peerId: PeerId, messages: [EnqueueMessage]) -> Signal<[MessageId?], NoError> {\n",
         "public func enqueueMessages(account: Account, peerId: PeerId, messages: [EnqueueMessage]) -> Signal<[MessageId?], NoError> {\n"
         "    if RadiAssign.blockSend(peerId, accountPeerId: account.peerId) {  // RADI\n"
         "        return .single(messages.map { _ -> MessageId? in nil })\n    }\n")])

    # 10m. Вкладка «Настройки» (профиль, «Добавить аккаунт») — только если разрешено; «Звонки» — всегда;
    #      при трёх вкладках «Чаты» посередине.
    edit(sub / "TelegramUI/Sources/TelegramRootController.swift", [
        ("    private var storyUploadEventsDisposable: Disposable?\n",
         "    private var storyUploadEventsDisposable: Disposable?\n"
         "    private var radiShowCallsTab = false\n"
         "    private let radiTabsDisposable = MetaDisposable()\n"),
        ("        controllers.append(accountSettingsController)\n                \n"
         "        tabBarController.setControllers(controllers, selectedIndex: restoreSettignsController != nil ? (controllers.count - 1) : (controllers.count - 2))\n",
         "        if RadiAssign.allowed(\"settings\") {  // RADI\n"
         "            controllers.append(accountSettingsController)\n"
         "        }\n"
         "        radiChatsInMiddle(&controllers, chatListController)\n"
         "        let radiChatsIndex = controllers.firstIndex(where: { $0 === chatListController }) ?? 0\n"
         "        tabBarController.setControllers(controllers, selectedIndex: restoreSettignsController != nil && controllers.last === accountSettingsController ? (controllers.count - 1) : radiChatsIndex)\n"),
        ("        self.rootTabController = tabBarController\n        self.pushViewController(tabBarController, animated: false)\n",
         "        self.rootTabController = tabBarController\n        self.pushViewController(tabBarController, animated: false)\n"
         "        self.radiShowCallsTab = showCallsTab\n"
         "        self.radiTabsDisposable.set((RadiAssign.versionSignal() |> deliverOnMainQueue).startStrict(next: { [weak self] _ in\n"
         "            guard let self, let tabs = self.rootTabController, let settings = self.accountSettingsController else {\n"
         "                return\n"
         "            }\n"
         "            if tabs.controllers.contains(where: { $0 === settings }) != RadiAssign.allowed(\"settings\") {\n"
         "                self.updateRootControllers(showCallsTab: self.radiShowCallsTab)\n"
         "            }\n"
         "        }))\n"),
        ("        controllers.append(self.accountSettingsController!)\n        \n"
         "        rootTabController.setControllers(controllers, selectedIndex: nil)\n",
         "        self.radiShowCallsTab = showCallsTab\n"
         "        var radiCurrent: ViewController? = rootTabController.selectedIndex < rootTabController.controllers.count ? rootTabController.controllers[rootTabController.selectedIndex] : nil\n"
         "        if RadiAssign.allowed(\"settings\") {  // RADI\n"
         "            controllers.append(self.accountSettingsController!)\n"
         "        } else if radiCurrent === self.accountSettingsController {\n"
         "            radiCurrent = self.chatListController\n"
         "        }\n"
         "        radiChatsInMiddle(&controllers, self.chatListController!)\n"
         "        let radiSelect = controllers.firstIndex(where: { $0 === radiCurrent })\n"
         "        rootTabController.setControllers(controllers, selectedIndex: radiSelect)\n"),
        ("public final class TelegramRootController: NavigationController, TelegramRootControllerInterface {\n",
         "/// RADI: три вкладки — «Чаты» посередине (Контакты · Чаты · Звонки / Настройки).\n"
         "private func radiChatsInMiddle(_ controllers: inout [ViewController], _ chats: ViewController) {\n"
         "    if controllers.count == 3, let index = controllers.firstIndex(where: { $0 === chats }), index != 1 {\n"
         "        let item = controllers.remove(at: index)\n"
         "        controllers.insert(item, at: 1)\n"
         "    }\n"
         "}\n\n"
         "public final class TelegramRootController: NavigationController, TelegramRootControllerInterface {\n"),
    ])

    edit(sub / "TelegramUI/Sources/TelegramRootController.swift", [
        ("        if showCallsTab {\n", "        if RadiAssign.showCallsTab() {  // RADI: «Звонки» всегда\n"),
    ], count=2)

    # 10n. Экран входа при «Добавить аккаунт»: кнопка «Отмена» поверх экрана RADI (иначе назад не выйти).
    edit(sub / "AuthorizationUI/Sources/AuthorizationSequencePhoneEntryController.swift", [
        ("        }, hasOtherAccounts: self.otherAccountPhoneNumbers.0 != nil)\n",
         "        }, hasOtherAccounts: self.otherAccountPhoneNumbers.0 != nil)\n"
         "        if !self.otherAccountPhoneNumbers.1.isEmpty {  // RADI\n"
         "            let back = self.back\n"
         "            self.controllerNode.radiLogin.onCancel = {\n"
         "                back()\n"
         "            }\n"
         "        }\n"),
    ])

    # 10o. Первая вкладка менеджера — первый этап воронки (вместо «Все»), свайп не уходит в общий список.
    edit(sub / "ChatListUI/Sources/ChatListControllerNode.swift", [
        ("                            title = HorizontalTabsComponent.Tab.Title(text: self.presentationData.strings.ChatList_Tabs_All, entities: [], enableAnimations: false)\n",
         "                            title = HorizontalTabsComponent.Tab.Title(text: RadiAssign.mainTabTitle() ?? self.presentationData.strings.ChatList_Tabs_All, entities: [], enableAnimations: false)  // RADI\n"),
    ])

    # 10p. Главный аккаунт (вход по номеру): «Настройки → RADI Chat» — раздел RADI Chat кабинета (RadiOwnerUI.swift).
    edit(sub / "TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoSettingsItems.swift", [
        ("import WalletContext\n", "import WalletContext\nimport ChatListUI\n"),
        ("        interaction.openSettings(.chatFolders)\n    }))\n",
         "        interaction.openSettings(.chatFolders)\n    }))\n"
         "    if RadiOwner.isOwner {  // RADI: главный аккаунт — менеджеры, доступы, логины, этапы, робот\n"
         "        items[.shortcuts]!.append(PeerInfoScreenDisclosureItem(id: 99, text: \"RADI Chat — настройки\", icon: PresentationResourcesSettings.devices, action: {\n"
         "            radiOpenOwnerSettings(meTg: context.account.peerId.id._internalGetInt64Value(), mePhone: radiAccountPhone(data.peer))  // только этот номер\n"
         "        }))\n"
         "    }\n"),
    ])
    # 10q. Менеджер не удаляет сообщения и чаты: «Удалить» нет в долгом нажатии, в выборе сообщений и в «Изменить».
    edit(sub / "TelegramUI/Sources/ChatInterfaceStateContextMenus.swift", [
        ("            if let autoremoveDeadline = autoremoveDeadline, !isEditing, !isSending {\n",
         "            if RadiAssign.hideMessageDelete() && !isSending {  // RADI: менеджер не удаляет\n"
         "            } else if let autoremoveDeadline = autoremoveDeadline, !isEditing, !isSending {\n"),
    ])
    edit(sub / "TelegramUI/Components/Chat/ChatMessageSelectionInputPanelNode/Sources/ChatMessageSelectionInputPanelNode.swift", [
        ("        var width = width\n        if additionalSideInsets.right > 0.0 {\n",
         "        if RadiAssign.hideMessageDelete() {  // RADI: менеджер не удаляет\n"
         "            self.deleteButton.isEnabled = false\n"
         "            self.deleteButton.isHidden = true\n"
         "        }\n"
         "        var width = width\n        if additionalSideInsets.right > 0.0 {\n"),
    ])
    edit(sub / "ChatListUI/Sources/ChatListController.swift", [
        ("rightAction: ToolbarAction(title: presentationData.strings.Common_Delete, isEnabled: options.delete)",
         "rightAction: (RadiAssign.allowed(\"delete_chats\") ? ToolbarAction(title: presentationData.strings.Common_Delete, isEnabled: options.delete) : nil)"),
    ], count=3)
    # 10s. Архивировать чаты — только если разрешено («🗄 Убирать чаты в архив» в кабинете).
    edit(clc, [
        ("middleAction: displayArchive ? ToolbarAction(",
         "middleAction: (displayArchive && RadiAssign.allowed(\"archive_chats\")) ? ToolbarAction("),
        ("    func archiveChats(peerIds: [PeerId]) {\n",
         "    func archiveChats(peerIds: [PeerId]) {\n        if !RadiAssign.allowed(\"archive_chats\") {  // RADI\n"
         "            RadiGuard.toast(\"🗄 Убирать чаты в архив нельзя\\nArxivga olib bo'lmaydi\")\n            return\n        }\n"),
    ])
    # 10t. Этапы менеджера — не настоящие папки Telegram, поэтому список чатов догружаем в фоне до конца
    # (как Telegram делает при папках), иначе вкладка этапа долго висит на загрузке.
    edit(sub / "TelegramCore/Sources/State/ManagedChatListHoles.swift", [
        ("            if let preferencesView = combinedView.views[filtersKey] as? PreferencesView, let filtersState = preferencesView.values[PreferencesKeys.chatListFilters]?.get(ChatListFiltersState.self), !filtersState.filters.isEmpty {\n",
         "            if RadiAssign.managerMode() || ((combinedView.views[filtersKey] as? PreferencesView)?.values[PreferencesKeys.chatListFilters]?.get(ChatListFiltersState.self)?.filters.isEmpty == false) {  // RADI\n"),
    ])
    # 10u. Отправка сообщения: без копии экрана в анимации (на защищённом экране она чёрная — экран мигал).
    edit(sub / "TelegramUI/Sources/ChatMessageTransitionNode.swift", [
        ("            if let portalTargetView = PortalView(matchPosition: true) {\n",
         "            if RadiGuard.portals, let portalTargetView = PortalView(matchPosition: true) {  // RADI\n"),
    ])
    # 10r. Звонки менеджера — только своим клиентам; в списке звонков — только свои.
    edit(sub / "TelegramCallsUI/Sources/PresentationCallManager.swift", [
        ("    public func requestCall(context: AccountContext, peerId: PeerId, isVideo: Bool, endCurrentIfAny: Bool) -> RequestCallResult {\n",
         "    public func requestCall(context: AccountContext, peerId: PeerId, isVideo: Bool, endCurrentIfAny: Bool) -> RequestCallResult {\n"
         "        if RadiAssign.hiddenCall(peerId) {  // RADI\n"
         "            RadiGuard.toast(\"📞 Звонить можно только своим клиентам\")\n"
         "            return .requested\n"
         "        }\n"),
    ])
    edit(sub / "CallListUI/Sources/CallListNodeEntries.swift", [
        ("            case let .message(topMessage, messages):\n                result.append(.messageEntry(",
         "            case let .message(topMessage, messages):\n"
         "                if RadiAssign.hiddenCall(topMessage.id.peerId) {  // RADI: только свои клиенты\n"
         "                    continue\n"
         "                }\n"
         "                result.append(.messageEntry("),
    ])
    # 11. В чате с клиентом: 💎 карточка RADI ERP и 🗂 перемещение в воронку / на этап.
    edit(sub / "TelegramUI/Sources/ChatController.swift", [
        ("        self.suspendNavigationBarLayout = true\n        super.containerLayoutUpdated(layout, transition: transition)\n",
         "        self.suspendNavigationBarLayout = true\n        super.containerLayoutUpdated(layout, transition: transition)\n"
         "        RadiChatButtons.update(controller: self, peer: self.presentationInterfaceState.renderedPeer?.peer, accountPeerId: self.context.account.peerId, layout: layout, top: self.navigationLayout(layout: layout).navigationFrame.maxY, preview: self.isPreviewingMode)  // RADI\n")])

    print("RADI iOS patches: applied")


if __name__ == "__main__":
    main()
