// RADI Chat — список чатов менеджера (GPL-2.0).
//
// • Заголовок «Новые ▾»: нажатие — выбор воронки (3 воронки).
// • Этапы воронки — вкладками, как папки Telegram (TelegramCore/RadiServer.swift → RadiAssign.virtualFilters).
// • Долгое нажатие на чат: только «Закрепить» и этапы, куда перенести клиента.
// • Контакты и поиск: по кабинету — только назначенные / никто / все (RadiAssign.hiddenContact).
// • Главный аккаунт (вход по номеру): долгое нажатие — ещё «👤 Назначить менеджеру» (RadiOwnerUI.swift).
// • Свайп: без «Удалить» (и без «Архив»), если не разрешено в кабинете.

import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import ContextUI
import AccountContext
import ItemListUI

// ---------- заголовок: выбор воронки ----------

final class RadiFunnelTitle: UIButton {
    static let viewTag = 0x7AD1F

    weak var controller: ChatListControllerImpl?
    private var enabledByLocation = false
    private var versionDisposable: Disposable?

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.tag = RadiFunnelTitle.viewTag
        self.backgroundColor = .clear
        self.addTarget(self, action: #selector(self.pressed), for: .touchUpInside)
        self.versionDisposable = (RadiAssign.versionSignal()
        |> deliverOnMainQueue).startStrict(next: { [weak self] _ in
            self?.refresh()
        })
    }

    required init?(coder: NSCoder) {
        return nil
    }

    deinit {
        self.versionDisposable?.dispose()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if self.isHidden || (self.controller?.isSearchActive ?? true) {
            return nil
        }
        return super.hitTest(point, with: event)
    }

    /// Вызывается из ChatListControllerImpl.containerLayoutUpdated. show — это главный список чатов.
    static func update(controller: ChatListControllerImpl, layout: ContainerViewLayout, show: Bool) {
        if !controller.isViewLoaded {
            return
        }
        var button = controller.view.viewWithTag(RadiFunnelTitle.viewTag) as? RadiFunnelTitle
        if button == nil {
            if !show {
                return
            }
            let created = RadiFunnelTitle(frame: CGRect())
            created.controller = controller
            controller.view.addSubview(created)
            button = created
        }
        guard let view = button else {
            return
        }
        view.enabledByLocation = show
        let width: CGFloat = max(80.0, min(220.0, layout.size.width - 160.0))
        let top = layout.statusBarHeight ?? 20.0
        view.frame = CGRect(x: floor((layout.size.width - width) / 2.0), y: top, width: width, height: 44.0)
        view.refresh()
        controller.view.bringSubviewToFront(view)
    }

    private func refresh() {
        self.isHidden = !(self.enabledByLocation && RadiAssign.managerMode())
    }

    @objc private func pressed() {
        guard let controller = self.controller, !controller.isSearchActive else {
            return
        }
        if !RadiAssign.allowed("switch_funnel") {
            RadiGuard.toast("🔒 Переключать воронку запрещено руководителем")
            return
        }
        let sheet = UIAlertController(title: "Воронка", message: nil, preferredStyle: .actionSheet)
        let names = RadiAssign.funnelNames()
        let current = RadiAssign.selectedFunnel()
        for (i, name) in names.enumerated() {
            sheet.addAction(UIAlertAction(title: (i + 1 == current ? "✓ " : "") + name, style: .default, handler: { _ in
                RadiAssign.selectFunnel(i + 1)
            }))
        }
        sheet.addAction(UIAlertAction(title: "Отмена", style: .cancel, handler: nil))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = self
            popover.sourceRect = self.bounds
        }
        var top = self.window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        top?.present(sheet, animated: true, completion: nil)
    }
}

// ---------- долгое нажатие на чат ----------

func chatContextMenuItems(context: AccountContext, peerId: EnginePeer.Id, promoInfo: ChatListNodeEntryPromoInfo?, source: ChatContextMenuSource, chatListController: ChatListControllerImpl?, joined: Bool) -> Signal<[ContextMenuItem], NoError> {
    let original = radiOrigChatContextMenuItems(context: context, peerId: peerId, promoInfo: promoInfo, source: source, chatListController: chatListController, joined: joined)
    if !RadiAssign.managerMode() {
        // Главный аккаунт (вход по номеру): всё как в Telegram + «👤 Назначить менеджеру» (личные чаты и группы).
        let key = RadiAssign.key(peerId)
        if RadiOwner.isOwner && key != 0 && (peerId.namespace == Namespaces.Peer.CloudUser || peerId.namespace == Namespaces.Peer.CloudGroup || peerId.namespace == Namespaces.Peer.CloudChannel) {
            return original
            |> map { items -> [ContextMenuItem] in
                var result: [ContextMenuItem] = [.action(ContextMenuActionItem(text: "👤 Назначить менеджеру", icon: { _ in
                    return nil
                }, action: { _, f in
                    f(.default)
                    radiOwnerAssign(peerKey: key)
                }))]
                if !items.isEmpty {
                    result.append(.separator)
                }
                result.append(contentsOf: items)
                return result
            }
        }
        return original
    }
    let strings = context.sharedContext.currentPresentationData.with({ $0 }).strings
    let pinTitles: Set<String> = [strings.ChatList_Context_Pin, strings.ChatList_Context_Unpin]
    return original
    |> map { items -> [ContextMenuItem] in
        var result: [ContextMenuItem] = []
        for item in items {
            if case let .action(action) = item, pinTitles.contains(action.text) {
                result.append(item)
            }
        }
        if peerId.namespace == Namespaces.Peer.CloudUser && RadiAssign.key(peerId) > 0 && RadiAssign.allowed("move_stage") {
            let funnel = RadiAssign.funnelOf(peerId)
            let current = RadiAssign.stageOf(peerId)
            let names = RadiAssign.stageNames(funnel: funnel)
            if !result.isEmpty && !names.isEmpty {
                result.append(.separator)
            }
            for (i, name) in names.enumerated() {
                let stage = i + 1
                let isCurrent = stage == current
                result.append(.action(ContextMenuActionItem(text: (isCurrent ? "✓ " : "→ ") + name, icon: { _ in
                    return nil
                }, action: { _, f in
                    f(.default)
                    if !isCurrent {
                        RadiAssign.moveToStage(peerId, stage)
                    }
                })))
            }
        }
        return result
    }
}

// ---------- поиск ----------

func radiFilterSearchEntries(_ entries: [ChatListSearchEntry]) -> [ChatListSearchEntry] {
    if !RadiAssign.managerMode() {
        return entries
    }
    return entries.filter { entry -> Bool in
        switch entry {
        case let .localPeer(peer, _, _, _, _, _, _, _, _, _, _, _):
            return !RadiAssign.hiddenContact(peer.id)
        case let .recentlySearchedPeer(peer, _, _, _, _, _, _, _, _, _):
            return !RadiAssign.hiddenContact(peer.id)
        case let .globalPeer(found,_, _, _, _, _, _, _, _, _, _):
            return !RadiAssign.hiddenContact(found.peer.id)
        case let .message(_, peer, _, _, _, _, _, _, _, _, _, _, _, _, _):
            return !RadiAssign.hiddenOther(peer.peerId)
        default:
            return true
        }
    }
}

// ---------- свайп по чату ----------

func radiFilterRevealOptions(_ options: [ItemListRevealOption], deleteKey: Int32, archiveKey: Int32) -> [ItemListRevealOption] {
    let canDelete = RadiAssign.allowed("delete_chats")
    let canArchive = RadiAssign.allowed("archive_chats")
    if canDelete && canArchive {
        return options
    }
    return options.filter { option -> Bool in
        if option.key == deleteKey {
            return canDelete
        }
        if option.key == archiveKey {
            return canArchive
        }
        return true
    }
}
