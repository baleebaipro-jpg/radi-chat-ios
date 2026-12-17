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
                      ("ChatListUI/RadiFunnelBar.swift", "ChatListUI/Sources/RadiFunnelBar.swift")):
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
         "        if RadiGuard.denyAlways() {  // RADI\n" + deny_void + "        }\n"),
        ("        public func removePeerChats(peerIds: [PeerId], deleteGloballyIfPossible: Bool = false) -> Signal<Never, NoError> {\n",
         "        public func removePeerChats(peerIds: [PeerId], deleteGloballyIfPossible: Bool = false) -> Signal<Never, NoError> {\n"
         "        if RadiGuard.denyAlways() {  // RADI\n" + deny_void + "        }\n"),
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
    # 10b. Панель воронок внизу главного списка чатов.
    edit(sub / "ChatListUI/Sources/ChatListController.swift", [
        ("        self.validLayout = layout\n        \n        self.updateLayout(layout: layout, transition: transition)\n",
         "        self.validLayout = layout\n        \n        self.updateLayout(layout: layout, transition: transition)\n"
         "        RadiFunnelBar.update(controller: self, layout: layout, show: self.location == .chatList(groupId: .root))  // RADI\n")])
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

    # 11. В чате с клиентом: 💎 карточка RADI ERP и 🗂 перемещение в воронку.
    edit(sub / "TelegramUI/Sources/ChatController.swift", [
        ("        self.suspendNavigationBarLayout = true\n        super.containerLayoutUpdated(layout, transition: transition)\n",
         "        self.suspendNavigationBarLayout = true\n        super.containerLayoutUpdated(layout, transition: transition)\n"
         "        RadiChatButtons.update(controller: self, peer: self.presentationInterfaceState.renderedPeer?.peer, accountPeerId: self.context.account.peerId, layout: layout, top: self.navigationLayout(layout: layout).navigationFrame.maxY, preview: self.isPreviewingMode)  // RADI\n")])

    print("RADI iOS patches: applied")


if __name__ == "__main__":
    main()
