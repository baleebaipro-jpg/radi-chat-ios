// RADI Chat — вход сотрудника в рабочий аккаунт без номера и пароля (GPL-2.0).
//
// Поверх экрана номера — экран RADI: «Войти (менеджер)», «Войти по ключу», «Войти по номеру (руководитель)».
// Поток (как «Подключить устройство» по QR, без сканирования):
//   1) auth.exportLoginToken — токен входа (refreshQrToken экрана номера);
//   2) токен + ключ (или логин/пароль) → сервер компании подтверждает вход от имени рабочего аккаунта;
//   3) Telegram присылает updateLoginToken → повторный exportLoginToken → вошли;
//   4) облачный пароль: параметры → сервер считает SRP (пароль остаётся у него) → auth.checkPassword.

import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore

final class RadiKeyLogin: NSObject {
    static let base = "https://staff-bot-production-7a47ab13.up.railway.app"
    /// Вход идёт дальше, даже если экран номера закрылся (например, Telegram открыл экран пароля).
    private static var active: RadiKeyLogin?

    private enum Mode {
        case none
        case key(String)
        case login(String, String)
    }

    private weak var node: AuthorizationSequencePhoneEntryControllerNode?
    private var overlay: UIView?
    private var spinner: UIActivityIndicatorView?
    private var buttons: [UIButton] = []
    private var mode: Mode = .none
    private var sentToken = false
    private var awaitingConfirm = false
    private var retries = 0
    private var finished = true
    private var attempt = 0
    private var steps: [String] = []
    private let passwordDisposable = MetaDisposable()
    private var cancelButton: UIButton?

    /// «Отмена» — только при «Добавить аккаунт» (есть куда вернуться).
    var onCancel: (() -> Void)? {
        didSet {
            self.cancelButton?.isHidden = self.onCancel == nil
        }
    }

    var isShown: Bool {
        return self.overlay != nil
    }

    deinit {
        self.passwordDisposable.dispose()
    }

    // MARK: - экран

    func attach(node: AuthorizationSequencePhoneEntryControllerNode) {
        self.node = node
        if self.overlay != nil {
            return
        }
        let root = node.view
        let overlay = UIView(frame: root.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.backgroundColor = UIColor.systemBackground

        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 14.0
        stack.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 28.0),
            stack.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -28.0)
        ])

        let title = UILabel()
        title.text = "RADI Chat"
        title.font = UIFont.boldSystemFont(ofSize: 28.0)
        title.textAlignment = .center
        title.textColor = UIColor.label
        stack.addArrangedSubview(title)

        let subtitle = UILabel()
        subtitle.text = "Как войти в приложение?\nIlovaga qanday kirish?"
        subtitle.font = UIFont.systemFont(ofSize: 15.0)
        subtitle.textAlignment = .center
        subtitle.textColor = UIColor.secondaryLabel
        subtitle.numberOfLines = 0
        stack.addArrangedSubview(subtitle)
        stack.setCustomSpacing(24.0, after: subtitle)

        let byLogin = self.makeButton("👤 Войти (менеджер)", primary: true, action: #selector(self.loginTapped))
        let byKey = self.makeButton("🔑 Войти по ключу", primary: false, action: #selector(self.keyTapped))
        let byPhone = self.makeButton("📱 Войти по номеру (руководитель)", primary: false, action: #selector(self.phoneTapped))
        stack.addArrangedSubview(byLogin)
        stack.addArrangedSubview(byKey)
        stack.addArrangedSubview(byPhone)
        self.buttons = [byLogin, byKey, byPhone]

        let spinner = UIActivityIndicatorView(style: .large)
        spinner.hidesWhenStopped = true
        stack.addArrangedSubview(spinner)
        self.spinner = spinner

        let cancel = UIButton(type: .system)
        cancel.setTitle("Отмена", for: .normal)
        cancel.titleLabel?.font = UIFont.systemFont(ofSize: 17.0)
        cancel.translatesAutoresizingMaskIntoConstraints = false
        cancel.isHidden = self.onCancel == nil
        cancel.addTarget(self, action: #selector(self.cancelTapped), for: .touchUpInside)
        overlay.addSubview(cancel)
        NSLayoutConstraint.activate([
            cancel.topAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.topAnchor, constant: 6.0),
            cancel.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 16.0),
            cancel.heightAnchor.constraint(equalToConstant: 44.0)
        ])
        self.cancelButton = cancel

        root.addSubview(overlay)
        self.overlay = overlay
    }

    func bringToFront() {
        if let overlay = self.overlay, let superview = overlay.superview {
            superview.bringSubviewToFront(overlay)
        }
    }

    private func makeButton(_ title: String, primary: Bool, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 17.0, weight: .semibold)
        button.setTitleColor(primary ? UIColor.white : UIColor.label, for: .normal)
        button.backgroundColor = primary ? UIColor.systemBlue : UIColor.secondarySystemBackground
        button.layer.cornerRadius = 14.0
        button.heightAnchor.constraint(equalToConstant: 54.0).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func setBusy(_ busy: Bool) {
        for button in self.buttons {
            button.isEnabled = !busy
            button.alpha = busy ? 0.5 : 1.0
        }
        if busy {
            self.spinner?.startAnimating()
        } else {
            self.spinner?.stopAnimating()
        }
    }

    private func hideOverlay() {
        self.overlay?.removeFromSuperview()
        self.overlay = nil
        self.node?.activateInput()
    }

    private func topController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
        var controller = self.node?.view.window?.rootViewController ?? (windows.first(where: { $0.isKeyWindow }) ?? windows.first)?.rootViewController
        while let presented = controller?.presentedViewController {
            controller = presented
        }
        return controller
    }

    private func alert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default, handler: nil))
        self.topController()?.present(alert, animated: true, completion: nil)
    }

    // MARK: - кнопки

    @objc private func cancelTapped() {
        self.onCancel?()
    }

    @objc private func loginTapped() {
        let alert = UIAlertController(title: "👤 Вход менеджера", message: "Логин и пароль дал руководитель.\nLogin va parolni rahbar berdi.", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Логин"
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addTextField { field in
            field.placeholder = "Пароль"
            field.isSecureTextEntry = true
        }
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "Войти", style: .default, handler: { [weak self, weak alert] _ in
            let login = (alert?.textFields?[0].text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let password = alert?.textFields?[1].text ?? ""
            if login.isEmpty || password.isEmpty {
                return
            }
            self?.start(.login(login, password))
        }))
        self.topController()?.present(alert, animated: true, completion: nil)
    }

    @objc private func keyTapped() {
        let alert = UIAlertController(title: "🔑 Вход по ключу", message: "Ключ даёт руководитель (кабинет → RADI Chat).\nKalitni rahbar beradi.", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Ключ"
            field.autocapitalizationType = .allCharacters
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "Войти", style: .default, handler: { [weak self, weak alert] _ in
            let key = (alert?.textFields?[0].text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty {
                return
            }
            self?.start(.key(key))
        }))
        self.topController()?.present(alert, animated: true, completion: nil)
    }

    @objc private func phoneTapped() {
        let alert = UIAlertController(title: "📱 Вход по номеру", message: "Только для руководителя. Введите код.", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Код"
            field.isSecureTextEntry = true
        }
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "Далее", style: .default, handler: { [weak self, weak alert] _ in
            guard let self else {
                return
            }
            let code = alert?.textFields?[0].text ?? ""
            self.setBusy(true)
            self.post("/api/msgr/gate", ["code": code], completion: { [weak self] result in
                guard let self else {
                    return
                }
                self.setBusy(false)
                if (result["ok"] as? Bool) == true {
                    RadiAssign.forgetManager()  // RADI: телефон руководителя — все чаты, «Настройки»
                    UserDefaults.standard.set(true, forKey: "radi_perm_save_restricted")
                    RadiOwner.setToken(result["owner_token"] as? String)  // пропуск в «Настройки → RADI Chat»
                    self.hideOverlay()
                } else {
                    self.alert("Код не подошёл", (result["error"] as? String) ?? "Неверный код")
                }
            })
        }))
        self.topController()?.present(alert, animated: true, completion: nil)
    }

    // MARK: - вход

    private func log(_ text: String) {
        self.steps.append(text)
    }

    private func start(_ mode: Mode) {
        guard let node = self.node else {
            return
        }
        self.mode = mode
        self.sentToken = false
        self.awaitingConfirm = false
        self.retries = 0
        self.finished = false
        self.steps = []
        self.attempt += 1
        RadiKeyLogin.active = self
        let attempt = self.attempt
        self.setBusy(true)
        self.log("1) запрос токена")
        node.refreshQrToken()
        DispatchQueue.main.asyncAfter(deadline: .now() + 60.0, execute: { [weak self] in
            guard let self, self.attempt == attempt, !self.finished else {
                return
            }
            self.fail("Нет ответа. Проверьте интернет и попробуйте ещё раз.")
        })
    }

    private func fail(_ message: String) {
        if self.finished {
            return
        }
        self.finished = true
        self.mode = .none
        self.awaitingConfirm = false
        RadiKeyLogin.active = nil
        self.log("СТОП: " + message)
        self.setBusy(false)
        self.alert("Вход не выполнен", message + "\n\n" + self.steps.joined(separator: "\n"))
    }

    /// Экран номера получил токен входа. true — токен обработан здесь (QR не показывать).
    func onToken(_ token: Data) -> Bool {
        if self.finished {
            return false
        }
        if case .none = self.mode {
            return false
        }
        if !self.sentToken {
            self.sentToken = true
            self.sendToServer(token)
        } else if self.retries < 8 {
            self.retries += 1
            self.log("ещё не подтверждён, повтор \(self.retries)")
            let attempt = self.attempt
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: { [weak self] in
                guard let self, self.attempt == attempt, !self.finished else {
                    return
                }
                self.node?.refreshQrToken()
            })
        } else {
            self.fail("Вход не подтверждён (сервер принял ключ, но Telegram не выдал вход). Получите новый ключ.")
        }
        return true
    }

    func onLoggedIn() {
        if self.finished {
            return
        }
        self.finished = true
        self.awaitingConfirm = false
        RadiKeyLogin.active = nil
        self.log("успех")
        self.setBusy(false)
    }

    private func sendToServer(_ token: Data) {
        var body: [String: Any] = [
            "login_token": RadiKeyLogin.base64url(token),
            "device": "iPhone (iOS \(UIDevice.current.systemVersion))"
        ]
        let path: String
        switch self.mode {
        case let .key(key):
            body["key"] = key
            path = "/api/msgr/keylogin"
        case let .login(login, password):
            body["login"] = login
            body["password"] = password
            path = "/api/msgr/login"
        case .none:
            return
        }
        self.log("2) сервер подтверждает вход…")
        let attempt = self.attempt
        self.post(path, body, completion: { [weak self] result in
            guard let self, self.attempt == attempt, !self.finished else {
                return
            }
            if (result["ok"] as? Bool) == true {
                self.log("3) сервер принял вход")
                let defaults = UserDefaults.standard
                defaults.set((result["token"] as? String) ?? "", forKey: "radi_token")
                defaults.set((result["funnel"] as? String) ?? "", forKey: "radi_funnel")
                defaults.set((result["name"] as? String) ?? "", forKey: "radi_staff_name")
                defaults.set(true, forKey: "radi_employee")
                if let numberId = result["number_id"] as? Int {
                    defaults.set(numberId, forKey: "radi_number_id")
                }
                self.awaitingConfirm = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: { [weak self] in
                    guard let self, self.attempt == attempt, self.awaitingConfirm, !self.finished else {
                        return
                    }
                    self.node?.refreshQrToken()
                })
            } else {
                self.fail("Сервер: " + ((result["error"] as? String) ?? "не подтвердил вход"))
            }
        })
    }

    /// Нужен облачный пароль рабочего аккаунта — его считает сервер компании.
    func onPasswordRequested(account: UnauthorizedAccount, accountManager: AccountManager<TelegramAccountManagerTypes>) {
        if self.finished {
            return
        }
        if case .none = self.mode {
            return
        }
        self.awaitingConfirm = false
        self.log("4) пароль: сервер считает…")
        let attempt = self.attempt
        self.passwordDisposable.set((radiPasswordParams(account: account)
        |> deliverOnMainQueue).startStrict(next: { [weak self] params in
            guard let self, self.attempt == attempt, !self.finished else {
                return
            }
            guard let params else {
                self.fail("Не удалось получить параметры пароля.")
                return
            }
            let body: [String: Any] = [
                "params": [
                    "g": Int(params.g),
                    "p": RadiKeyLogin.base64url(params.p),
                    "salt1": RadiKeyLogin.base64url(params.salt1),
                    "salt2": RadiKeyLogin.base64url(params.salt2),
                    "srp_B": RadiKeyLogin.base64url(params.srpB),
                    "srp_id": String(params.srpId)
                ] as [String: Any]
            ]
            self.post("/api/msgr/srp", body, completion: { [weak self] result in
                guard let self, self.attempt == attempt, !self.finished else {
                    return
                }
                guard (result["ok"] as? Bool) == true,
                      let srpIdString = result["srp_id"] as? String, let srpId = Int64(srpIdString),
                      let aString = result["A"] as? String, let a = Data(base64Encoded: aString),
                      let m1String = result["M1"] as? String, let m1 = Data(base64Encoded: m1String) else {
                    self.fail((result["error"] as? String) ?? "Сервер не смог проверить пароль.")
                    return
                }
                self.passwordDisposable.set((radiAuthorizeWithSRP(accountManager: accountManager, account: account, srpId: srpId, A: a, M1: m1, syncContacts: true)
                |> deliverOnMainQueue).startStrict(error: { [weak self] _ in
                    self?.fail("Пароль не принят.")
                }, completed: { [weak self] in
                    self?.onLoggedIn()
                }))
            })
        }))
    }

    // MARK: - сервер компании

    static func base64url(_ data: Data) -> String {
        var s = data.base64EncodedString()
        s = s.replacingOccurrences(of: "+", with: "-")
        s = s.replacingOccurrences(of: "/", with: "_")
        s = s.replacingOccurrences(of: "=", with: "")
        return s
    }

    private func post(_ path: String, _ body: [String: Any], completion: @escaping ([String: Any]) -> Void) {
        guard let url = URL(string: RadiKeyLogin.base + path) else {
            completion(["ok": false, "error": "Ошибка адреса"])
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20.0
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(UserDefaults.standard.string(forKey: "radi_token") ?? "", forHTTPHeaderField: "X-Radi-Token")
        request.setValue("ios", forHTTPHeaderField: "X-Radi-Version")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])
        let task = URLSession.shared.dataTask(with: request, completionHandler: { data, _, error in
            var result: [String: Any] = [:]
            if let data, let object = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] {
                result = object
            } else if error != nil {
                result = ["ok": false, "error": "Нет связи с сервером"]
            }
            DispatchQueue.main.async {
                completion(result)
            }
        })
        task.resume()
    }
}
