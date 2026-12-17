// RADI Chat — панель 3 воронок менеджера внизу списка чатов (как в Android-версии) (GPL-2.0).
// Нажатие переключает воронку: в списке остаются только чаты этой воронки.

import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore

final class RadiFunnelBar: UIView {
    static let viewTag = 0x7AD1F

    private var buttons: [UIButton] = []
    private var versionDisposable: Disposable?
    private var enabledByLocation = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.tag = RadiFunnelBar.viewTag
        self.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.97)
        self.layer.cornerRadius = 22.0
        self.layer.shadowColor = UIColor.black.cgColor
        self.layer.shadowOpacity = 0.15
        self.layer.shadowRadius = 6.0
        self.layer.shadowOffset = CGSize(width: 0.0, height: 2.0)
        for i in 0 ..< RadiAssign.funnelCount {
            let button = UIButton(type: .custom)
            button.tag = i + 1
            button.titleLabel?.font = UIFont.systemFont(ofSize: 14.0, weight: .medium)
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.layer.cornerRadius = 18.0
            button.addTarget(self, action: #selector(self.buttonPressed(_:)), for: .touchUpInside)
            self.addSubview(button)
            self.buttons.append(button)
        }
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

    /// Вызывается из ChatListControllerImpl.containerLayoutUpdated. show — это главный список чатов.
    static func update(controller: UIViewController, layout: ContainerViewLayout, show: Bool) {
        if !controller.isViewLoaded {
            return
        }
        var bar = controller.view.viewWithTag(RadiFunnelBar.viewTag) as? RadiFunnelBar
        if bar == nil {
            if !show {
                return
            }
            let created = RadiFunnelBar(frame: CGRect())
            controller.view.addSubview(created)
            bar = created
        }
        guard let view = bar else {
            return
        }
        view.enabledByLocation = show
        let height: CGFloat = 44.0
        let width = layout.size.width - layout.safeInsets.left - layout.safeInsets.right - 24.0
        view.frame = CGRect(x: layout.safeInsets.left + 12.0, y: layout.size.height - layout.intrinsicInsets.bottom - height - 10.0, width: width, height: height)
        let itemWidth = (width - 8.0) / CGFloat(max(1, view.buttons.count))
        for (i, button) in view.buttons.enumerated() {
            button.frame = CGRect(x: 4.0 + CGFloat(i) * itemWidth + 2.0, y: 4.0, width: itemWidth - 4.0, height: height - 8.0)
        }
        view.refresh()
        controller.view.bringSubviewToFront(view)
    }

    private func refresh() {
        self.isHidden = !(self.enabledByLocation && RadiAssign.hasFunnels())
        let names = RadiAssign.funnelNames()
        let selected = RadiAssign.selectedFunnel()
        for button in self.buttons {
            let on = button.tag == selected
            let index = button.tag - 1
            button.setTitle(index < names.count ? names[index] : "\(button.tag)", for: .normal)
            button.setTitleColor(on ? .white : .label, for: .normal)
            button.backgroundColor = on ? .systemBlue : .clear
        }
    }

    @objc private func buttonPressed(_ sender: UIButton) {
        RadiAssign.selectFunnel(sender.tag)
        self.refresh()
    }
}
