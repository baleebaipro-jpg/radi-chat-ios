// RADI Chat — защита рабочих аккаунтов (GPL-2.0, как исходный код Telegram).
//
// 1) isForbidden(name) — проверяется в Network.request для КАЖДОГО запроса к серверу Telegram:
//    запрещённый запрос не уходит, вызывающий получает ошибку RADI_FORBIDDEN.
// 2) Удаление / очистка чатов и выход из аккаунта блокируются и на телефоне (см. apply_ios.py).
// 3) Вход по ключу: пароль рабочего аккаунта считает сервер компании (radiPasswordParams / radiAuthorizeWithSRP).

import Foundation
import Postbox
import SwiftSignalKit
import TelegramApi
import MtProtoKit

public final class RadiGuard {
    /// Копии экрана (PortalView) в анимации отправки: экран защищён от скриншотов, копия выходит чёрной — мигание.
    /// Не константа — чтобы компилятор не считал код «недостижимым».
    public static var portals = false
    /// Показ сообщения «запрещено» (ставит приложение, TelegramUI/RadiToast.swift).
    public static var onDenied: (() -> Void)?
    /// Показ любого короткого сообщения (закрепление чатов, воронки).
    public static var onMessage: ((String) -> Void)?

    static let forbiddenFunctions: Set<String> = [
        // удаление сообщений, истории, чатов; автоудаление
        "messages.deleteMessages",
        "channels.deleteMessages",
        "messages.deleteHistory",
        "channels.deleteHistory",
        "messages.deleteChat",
        "messages.deleteChatUser",
        "channels.deleteChannel",
        "channels.deleteParticipantHistory",
        "channels.leaveChannel",
        "messages.deleteSavedHistory",
        "messages.deleteTopicHistory",
        "messages.setHistoryTTL",
        "messages.setDefaultHistoryTTL",
        "messages.deletePhoneCallHistory",
        "messages.discardEncryption",
        "messages.requestEncryption",
        // выход, сеансы, удаление аккаунта, смена номера, пароль 2FA
        "auth.logOut",
        "auth.resetAuthorizations",
        "account.resetAuthorization",
        "account.changeAuthorizationSettings",
        "account.resetWebAuthorization",
        "account.resetWebAuthorizations",
        "account.deleteAccount",
        "account.setAccountTTL",
        "account.sendChangePhoneCode",
        "account.changePhone",
        "account.updatePasswordSettings",
        // профиль компании: имя, юзернейм, фото
        "account.updateProfile",
        "account.updateUsername",
        "photos.uploadProfilePhoto",
        "photos.updateProfilePhoto",
        "photos.deletePhotos",
        // бизнес-бот контроля (CRM): нельзя отключить или поставить на паузу
        "account.updateConnectedBot",
        "account.toggleConnectedBotPaused",
        "account.disablePeerConnectedBot",
        // прочее
        "account.setPrivacy",
        "contacts.deleteContacts",
        "contacts.deleteByPhones",
        "stories.deleteStories"
    ]

    /// Удаление чата целиком / выход из группы — разрешается переключателем «Удалять чаты целиком» в кабинете.
    static let chatDeleteFunctions: Set<String> = [
        "messages.deleteHistory",
        "messages.deleteChat",
        "messages.deleteChatUser",
        "channels.deleteChannel",
        "channels.leaveChannel"
    ]

    static func isForbidden(_ name: String) -> Bool {
        if !RadiGuard.forbiddenFunctions.contains(name) {
            return false
        }
        if RadiGuard.chatDeleteFunctions.contains(name) && RadiAssign.allowed("delete_chats") {
            return false
        }
        return true
    }

    /// Всегда true (не константа — чтобы компилятор не ругался на «недостижимый код» после запрета).
    static func denyAlways() -> Bool {
        RadiGuard.denied()
        return RadiGuard.forbiddenFunctions.count > 0
    }

    public static func denied() {
        DispatchQueue.main.async {
            RadiGuard.onDenied?()
        }
    }

    public static func toast(_ text: String) {
        DispatchQueue.main.async {
            RadiGuard.onMessage?(text)
        }
    }

    /// Исчезающее фото / видео от менеджера: таймер снимается, сообщение уходит обычным.
    static func dropMediaTimer() -> Bool {
        RadiGuard.denied()
        return RadiGuard.forbiddenFunctions.count > 0
    }

    /// Исчезающее от клиента не исчезает с телефона (таймер не ставится).
    static func keepDisappearing() -> Bool {
        return RadiArchive.enabled
    }

    /// Среди удаляемых есть сообщения с сервера (не отложенные, не быстрые ответы, не неотправленные).
    static func hasServerMessages(_ ids: [MessageId]) -> Bool {
        for id in ids {
            if id.namespace == Namespaces.Message.Cloud && id.peerId.namespace != Namespaces.Peer.SecretChat {
                return true
            }
        }
        return false
    }
}

/// Выход из аккаунта пользователем запрещён; выход по решению сервера (сеанс закрыт) — как в Telegram.
public func logoutFromAccount(id: AccountRecordId, accountManager: AccountManager<TelegramAccountManagerTypes>, alreadyLoggedOutRemotely: Bool) -> Signal<Void, NoError> {
    if !alreadyLoggedOutRemotely {
        RadiGuard.denied()
        return .complete()
    }
    return radiForcedLogoutFromAccount(id: id, accountManager: accountManager, alreadyLoggedOutRemotely: alreadyLoggedOutRemotely)
}

public struct RadiSrpParams {
    public let g: Int32
    public let p: Data
    public let salt1: Data
    public let salt2: Data
    public let srpB: Data
    public let srpId: Int64
}

/// Параметры облачного пароля рабочего аккаунта (сам пароль знает только сервер компании).
public func radiPasswordParams(account: UnauthorizedAccount) -> Signal<RadiSrpParams?, NoError> {
    return _internal_twoStepAuthData(account.network)
    |> map { authData -> RadiSrpParams? in
        guard let derivation = authData.currentPasswordDerivation, let srpSessionData = authData.srpSessionData else {
            return nil
        }
        switch derivation {
        case let .sha256_sha256_PBKDF2_HMAC_sha512_sha256_srp(salt1: salt1, salt2: salt2, iterations: _, g: g, p: p):
            return RadiSrpParams(g: g, p: p, salt1: salt1, salt2: salt2, srpB: srpSessionData.B, srpId: srpSessionData.id)
        case .unknown:
            return nil
        }
    }
    |> `catch` { _ -> Signal<RadiSrpParams?, NoError> in
        return .single(nil)
    }
}

/// Завершение входа: A и M1 посчитал сервер компании (как authorizeWithPassword, но без пароля на телефоне).
public func radiAuthorizeWithSRP(accountManager: AccountManager<TelegramAccountManagerTypes>, account: UnauthorizedAccount, srpId: Int64, A: Data, M1: Data, syncContacts: Bool) -> Signal<Void, AuthorizationPasswordVerificationError> {
    return account.network.request(Api.functions.auth.checkPassword(password: .inputCheckPasswordSRP(.init(srpId: srpId, A: Buffer(data: A), M1: Buffer(data: M1)))), automaticFloodWait: false)
    |> `catch` { error -> Signal<Api.auth.Authorization, AuthorizationPasswordVerificationError> in
        if error.errorDescription.hasPrefix("FLOOD_WAIT") {
            return .fail(.limitExceeded)
        } else if error.errorDescription == "PASSWORD_HASH_INVALID" {
            return .fail(.invalidPassword)
        } else {
            return .fail(.generic)
        }
    }
    |> mapToSignal { result -> Signal<Void, AuthorizationPasswordVerificationError> in
        return account.postbox.transaction { transaction -> Signal<Void, NoError> in
            switch result {
            case let .authorization(authorizationData):
                let (futureAuthToken, apiUser) = (authorizationData.futureAuthToken, authorizationData.user)
                if let futureAuthToken = futureAuthToken {
                    storeFutureLoginToken(accountManager: accountManager, token: futureAuthToken.makeData())
                }

                let user = TelegramUser(user: apiUser)
                let state = AuthorizedAccountState(isTestingEnvironment: account.testingEnvironment, masterDatacenterId: account.masterDatacenterId, peerId: user.id, state: nil, invalidatedChannels: [])
                initializedAppSettingsAfterLogin(transaction: transaction, appVersion: account.networkArguments.appVersion, syncContacts: syncContacts)
                transaction.setState(state)

                return accountManager.transaction { transaction -> Void in
                    switchToAuthorizedAccount(transaction: transaction, account: account, isSupportUser: false)
                }
            case .authorizationSignUpRequired:
                return .complete()
            }
        }
        |> switchToLatest
        |> mapError { _ -> AuthorizationPasswordVerificationError in
        }
    }
}
