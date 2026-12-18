// RADI Chat — кнопки в чате с клиентом: 💎 карточка клиента RADI ERP и 🗂 воронка (GPL-2.0).

import Foundation
import UIKit
import Display
import Postbox
import TelegramCore

final class RadiChatButtons: UIView {
    static let viewTag = 0x7AD1C

    private var peerId: PeerId?
    private var tgId: Int64 = 0
    private var phone = ""
    private var title = ""
    private let cardButton = UIButton(type: .system)
    private let funnelButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.tag = RadiChatButtons.viewTag
        for (button, text) in [(self.cardButton, "💎"), (self.funnelButton, "🗂")] {
            button.setTitle(text, for: .normal)
            button.titleLabel?.font = UIFont.systemFont(ofSize: 20.0)
            button.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.95)
            button.layer.cornerRadius = 20.0
            button.layer.shadowColor = UIColor.black.cgColor
            button.layer.shadowOpacity = 0.18
            button.layer.shadowRadius = 4.0
            button.layer.shadowOffset = CGSize(width: 0.0, height: 1.0)
            self.addSubview(button)
        }
        self.cardButton.addTarget(self, action: #selector(self.cardPressed), for: .touchUpInside)
        self.funnelButton.addTarget(self, action: #selector(self.funnelPressed), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// Вызывается из ChatControllerImpl.containerLayoutUpdated.
    static func update(controller: UIViewController, peer: Peer?, accountPeerId: PeerId, layout: ContainerViewLayout, top: CGFloat, preview: Bool) {
        if !controller.isViewLoaded {
            return
        }
        let existing = controller.view.viewWithTag(RadiChatButtons.viewTag) as? RadiChatButtons
        var user: TelegramUser?
        if let candidate = peer as? TelegramUser, candidate.botInfo == nil, candidate.id != accountPeerId, candidate.id.id._internalGetInt64Value() != 777000 {
            user = candidate
        }
        guard let client = user, !preview, RadiServer.paired else {
            existing?.isHidden = true
            return
        }
        let view: RadiChatButtons
        if let existing = existing {
            view = existing
        } else {
            view = RadiChatButtons(frame: CGRect())
            controller.view.addSubview(view)
        }
        view.isHidden = false
        view.peerId = client.id
        view.tgId = client.id.id._internalGetInt64Value()
        view.phone = client.phone ?? ""
        view.title = [client.firstName, client.lastName].compactMap({ $0 }).joined(separator: " ")
        let showFunnel = RadiAssign.hasFunnels() && RadiAssign.allowed("move_stage")
        view.funnelButton.isHidden = !showFunnel
        let size: CGFloat = 40.0
        let height = showFunnel ? size * 2.0 + 8.0 : size
        view.frame = CGRect(x: layout.size.width - layout.safeInsets.right - size - 10.0, y: top + 10.0, width: size, height: height)
        view.cardButton.frame = CGRect(x: 0.0, y: 0.0, width: size, height: size)
        view.funnelButton.frame = CGRect(x: 0.0, y: size + 8.0, width: size, height: size)
        controller.view.bringSubviewToFront(view)
    }

    static func topController() -> UIViewController? {
        var controller = RadiToast.keyWindow?.rootViewController
        while let presented = controller?.presentedViewController {
            controller = presented
        }
        return controller
    }

    @objc private func cardPressed() {
        let card = RadiErpCard(tgId: self.tgId, phone: self.phone, title: self.title)
        let navigation = UINavigationController(rootViewController: card)
        navigation.modalPresentationStyle = .pageSheet
        RadiChatButtons.topController()?.present(navigation, animated: true, completion: nil)
    }

    @objc private func funnelPressed() {
        guard let peerId = self.peerId else {
            return
        }
        let names = RadiAssign.funnelNames()
        let current = RadiAssign.funnelOf(peerId)
        let sheet = UIAlertController(title: "Воронка и этап клиента", message: nil, preferredStyle: .actionSheet)
        for i in 0 ..< names.count {
            let idx = i + 1
            let name = names[i]
            sheet.addAction(UIAlertAction(title: "Воронка \(idx) · \(name)" + (current == idx ? "  ✓" : ""), style: .default, handler: { _ in
                RadiAssign.moveToFunnel(peerId, idx)
                RadiGuard.toast("➡️ Клиент в воронке: \(name)")
            }))
        }
        let stage = RadiAssign.stageOf(peerId)
        let stages = RadiAssign.stageNames(funnel: current)
        for i in 0 ..< stages.count {
            let idx = i + 1
            let name = stages[i]
            sheet.addAction(UIAlertAction(title: "Этап · \(name)" + (stage == idx ? "  ✓" : ""), style: .default, handler: { _ in
                RadiAssign.moveToStage(peerId, idx)
                RadiGuard.toast("➡️ Клиент на этапе: \(name)")
            }))
        }
        sheet.addAction(UIAlertAction(title: "Отмена", style: .cancel, handler: nil))
        sheet.popoverPresentationController?.sourceView = self.funnelButton
        sheet.popoverPresentationController?.sourceRect = self.funnelButton.bounds
        RadiChatButtons.topController()?.present(sheet, animated: true, completion: nil)
    }
}

/// 💎 Карточка клиента из RADI ERP: баллы, замороженные бонусы, долг, покупки, заметки.
final class RadiErpCard: UIViewController, UITextFieldDelegate {
    private let tgId: Int64
    private let phone: String
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private var searchField: UITextField?
    private var results: UIStackView?

    init(tgId: Int64, phone: String, title: String) {
        self.tgId = tgId
        self.phone = phone
        super.init(nibName: nil, bundle: nil)
        self.title = title.isEmpty ? "💎 Клиент" : "💎 " + title
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.view.backgroundColor = .systemBackground
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(self.closePressed))
        self.scroll.alwaysBounceVertical = true
        self.scroll.keyboardDismissMode = .interactive
        self.view.addSubview(self.scroll)
        self.stack.axis = .vertical
        self.stack.spacing = 6.0
        self.scroll.addSubview(self.stack)
        self.load(linkPhone: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        self.scroll.frame = self.view.bounds
        let width = self.view.bounds.width - 40.0
        let size = self.stack.systemLayoutSizeFitting(CGSize(width: width, height: 0.0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        self.stack.frame = CGRect(x: 20.0, y: 16.0, width: width, height: size.height)
        self.scroll.contentSize = CGSize(width: self.view.bounds.width, height: size.height + 40.0)
    }

    @objc private func closePressed() {
        self.dismiss(animated: true, completion: nil)
    }

    private func clear() {
        for view in self.stack.arrangedSubviews {
            self.stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        self.searchField = nil
        self.results = nil
    }

    private func relayout() {
        self.view.setNeedsLayout()
    }

    private func load(linkPhone: String?) {
        self.clear()
        self.stack.addArrangedSubview(RadiErpCard.label(linkPhone == nil ? "💎 Загрузка…" : "🔗 Привязываю…", size: 16.0, bold: true, gray: false))
        self.relayout()
        var body: [String: Any] = ["tg_id": self.tgId, "phone": self.phone]
        if let linkPhone = linkPhone {
            body["link_phone"] = linkPhone
        }
        RadiServer.post("/api/msgr/erp_client", body, completion: { [weak self] result in
            guard let self = self else {
                return
            }
            self.clear()
            if !((result["ok"] as? Bool) ?? false) {
                self.stack.addArrangedSubview(RadiErpCard.label("🚫 " + ((result["error"] as? String) ?? "Нет связи с сервером"), size: 15.0, bold: false, gray: false))
            } else if (result["found"] as? Bool) ?? false {
                self.renderCard(result)
            } else {
                self.renderSearch(result)
            }
            self.relayout()
        })
    }

    private func renderCard(_ r: [String: Any]) {
        self.stack.addArrangedSubview(RadiErpCard.label((r["name"] as? String) ?? "Без имени", size: 21.0, bold: true, gray: false))
        self.stack.addArrangedSubview(RadiErpCard.label((r["phone"] as? String) ?? "", size: 15.0, bold: false, gray: true))
        if let birth = r["birth"] as? String, !birth.isEmpty {
            self.row("🎂 Дата рождения", birth)
        }
        for part in (r["companies"] as? [[String: Any]]) ?? [] {
            self.gap(14.0)
            let company = (part["company"] as? String) ?? ""
            let tier = (part["tier"] as? String) ?? ""
            self.stack.addArrangedSubview(RadiErpCard.label("🏬 " + company + (tier.isEmpty ? "" : " · " + tier), size: 17.0, bold: true, gray: false))
            self.row("🎁 Баллы", RadiErpCard.money(part["points"]))
            if RadiErpCard.value(part["frozen"]) > 0 {
                let until = (part["frozen_until"] as? String) ?? ""
                self.row("❄️ Заморожено", RadiErpCard.money(part["frozen"]) + (until.isEmpty ? "" : " до " + until))
            }
            if RadiErpCard.value(part["debt"]) > 0 {
                let due = (part["debt_due"] as? String) ?? ""
                let late = Int(RadiErpCard.value(part["overdue_days"]))
                self.row("💳 Долг", RadiErpCard.money(part["debt"]) + (due.isEmpty ? "" : " · срок " + due) + (late > 0 ? " · просрочка \(late) дн." : ""))
            } else {
                self.row("💳 Долг", "нет")
            }
            self.row("🛍 Сумма покупок", RadiErpCard.money(part["purchases"]))
            self.row("🧾 Покупок", "\(Int(RadiErpCard.value(part["visits"])))")
            self.row("🗓 Первая покупка", (part["first_tx"] as? String) ?? "")
            self.row("🗓 Последняя покупка", (part["last_tx"] as? String) ?? "")
            if let note = part["last_note"] as? String, !note.isEmpty {
                self.row("📝 Заметка", note)
            }
        }
        if let note = r["note"] as? String, !note.isEmpty {
            self.gap(12.0)
            self.stack.addArrangedSubview(RadiErpCard.label("📝 О клиенте", size: 15.0, bold: true, gray: false))
            self.stack.addArrangedSubview(RadiErpCard.label(note, size: 14.0, bold: false, gray: false))
        }
        self.notes(r["notes"])
        self.gap(16.0)
        let relink = UIButton(type: .system)
        relink.setTitle("🔗 Это другой клиент? Привязать заново", for: .normal)
        relink.contentHorizontalAlignment = .left
        relink.addTarget(self, action: #selector(self.relinkPressed), for: .touchUpInside)
        self.stack.addArrangedSubview(relink)
    }

    @objc private func relinkPressed() {
        self.clear()
        self.renderSearch([:])
        self.relayout()
    }

    private func renderSearch(_ r: [String: Any]) {
        self.stack.addArrangedSubview(RadiErpCard.label("💎 Клиент не найден в RADI ERP", size: 18.0, bold: true, gray: false))
        self.stack.addArrangedSubview(RadiErpCard.label("Найдите его по номеру или имени и нажмите на нужного — привязка сохранится для всех.", size: 14.0, bold: false, gray: true))
        self.notes(r["notes"])
        self.gap(10.0)
        let field = UITextField()
        field.borderStyle = .roundedRect
        field.placeholder = "Номер или имя"
        field.returnKeyType = .search
        field.clearButtonMode = .whileEditing
        field.delegate = self
        field.text = self.phone.isEmpty ? "" : self.phone
        field.heightAnchor.constraint(equalToConstant: 40.0).isActive = true
        self.stack.addArrangedSubview(field)
        self.searchField = field
        let go = UIButton(type: .system)
        go.setTitle("🔍 Найти", for: .normal)
        go.titleLabel?.font = UIFont.systemFont(ofSize: 17.0, weight: .semibold)
        go.addTarget(self, action: #selector(self.searchPressed), for: .touchUpInside)
        self.stack.addArrangedSubview(go)
        let results = UIStackView()
        results.axis = .vertical
        results.spacing = 2.0
        self.stack.addArrangedSubview(results)
        self.results = results
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        self.searchPressed()
        return true
    }

    @objc private func searchPressed() {
        guard let results = self.results else {
            return
        }
        self.searchField?.resignFirstResponder()
        for view in results.arrangedSubviews {
            results.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        results.addArrangedSubview(RadiErpCard.label("Ищу…", size: 14.0, bold: false, gray: true))
        self.relayout()
        RadiServer.post("/api/msgr/erp_search", ["q": self.searchField?.text ?? ""], completion: { [weak self, weak results] result in
            guard let self = self, let results = results else {
                return
            }
            for view in results.arrangedSubviews {
                results.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            let items = (result["items"] as? [[String: Any]]) ?? []
            if items.isEmpty {
                results.addArrangedSubview(RadiErpCard.label("Никого не нашли", size: 14.0, bold: false, gray: true))
            }
            for item in items {
                let phone = (item["phone"] as? String) ?? ""
                let name = (item["name"] as? String) ?? ""
                let erp = (item["erp"] as? Bool) ?? false
                let button = RadiErpCard.PhoneButton(type: .system)
                button.phone = phone
                button.setTitle(name + "\n" + phone + (erp ? " · 🎁 " + RadiErpCard.money(item["points"]) : " · нет в RADI ERP"), for: .normal)
                button.titleLabel?.numberOfLines = 2
                button.contentHorizontalAlignment = .left
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: 56.0).isActive = true
                button.addTarget(self, action: #selector(self.resultPressed(_:)), for: .touchUpInside)
                results.addArrangedSubview(button)
            }
            self.relayout()
        })
    }

    final class PhoneButton: UIButton {
        var phone = ""
    }

    @objc private func resultPressed(_ sender: UIButton) {
        guard let button = sender as? RadiErpCard.PhoneButton else {
            return
        }
        self.load(linkPhone: button.phone)
    }

    // ---------- элементы ----------

    private func gap(_ height: CGFloat) {
        let view = UIView()
        view.heightAnchor.constraint(equalToConstant: height).isActive = true
        self.stack.addArrangedSubview(view)
    }

    private func row(_ title: String, _ value: String) {
        if value.isEmpty {
            return
        }
        let left = RadiErpCard.label(title, size: 15.0, bold: false, gray: true)
        let right = RadiErpCard.label(value, size: 15.0, bold: true, gray: false)
        right.textAlignment = .right
        left.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        left.setContentCompressionResistancePriority(.required, for: .horizontal)
        let line = UIStackView(arrangedSubviews: [left, right])
        line.axis = .horizontal
        line.spacing = 12.0
        line.alignment = .top
        self.stack.addArrangedSubview(line)
    }

    private func notes(_ value: Any?) {
        guard let list = value as? [[String: Any]], !list.isEmpty else {
            return
        }
        self.gap(12.0)
        self.stack.addArrangedSubview(RadiErpCard.label("📝 Заметки CRM", size: 15.0, bold: true, gray: false))
        for note in list.prefix(10) {
            let meta = [(note["who"] as? String) ?? "", (note["at"] as? String) ?? ""].filter({ !$0.isEmpty }).joined(separator: " · ")
            self.stack.addArrangedSubview(RadiErpCard.label(((note["text"] as? String) ?? "") + (meta.isEmpty ? "" : "\n" + meta), size: 14.0, bold: false, gray: false))
        }
    }

    static func label(_ text: String, size: CGFloat, bold: Bool, gray: Bool) -> UILabel {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = bold ? UIFont.systemFont(ofSize: size, weight: .semibold) : UIFont.systemFont(ofSize: size)
        label.textColor = gray ? .secondaryLabel : .label
        return label
    }

    static func value(_ v: Any?) -> Double {
        if let n = v as? NSNumber {
            return n.doubleValue
        }
        if let s = v as? String {
            return Double(s) ?? 0.0
        }
        return 0.0
    }

    static func money(_ v: Any?) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = " "
        formatter.maximumFractionDigits = 0
        return (formatter.string(from: NSNumber(value: RadiErpCard.value(v))) ?? "0") + " сум"
    }
}
