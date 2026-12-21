// RADI Chat — главный аккаунт (вход по номеру) (GPL-2.0).
//
// • «Настройки → RADI Chat»: раздел RADI Chat кабинета внутри приложения (менеджеры, логины и пароли, доступы,
//   сессии, воронки и этапы, робот-распределитель). Пропуск — по коду руководителя (RadiOwner в RadiServer.swift).
// • Долгое нажатие на чат → «👤 Назначить менеджеру».

import Foundation
import UIKit
import WebKit
import TelegramCore

func radiTopController() -> UIViewController? {
    var top: UIViewController?
    for scene in UIApplication.shared.connectedScenes {
        if let windowScene = scene as? UIWindowScene {
            for window in windowScene.windows where window.isKeyWindow {
                top = window.rootViewController
            }
        }
    }
    while let presented = top?.presentedViewController {
        top = presented
    }
    return top
}

private func radiAlert(_ title: String, _ message: String) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "OK", style: .default, handler: nil))
    radiTopController()?.present(alert, animated: true, completion: nil)
}

/// Есть пропуск — сразу дальше; нет — спросить код руководителя (тот же, что при входе по номеру).
private func radiEnsureOwnerToken(_ then: @escaping () -> Void) {
    if !RadiOwner.token.isEmpty {
        then()
        return
    }
    let alert = UIAlertController(title: "🔒 Код руководителя", message: "Тот же код, что при входе по номеру.", preferredStyle: .alert)
    alert.addTextField { field in
        field.placeholder = "Код"
        field.isSecureTextEntry = true
    }
    alert.addAction(UIAlertAction(title: "Отмена", style: .cancel, handler: nil))
    alert.addAction(UIAlertAction(title: "Далее", style: .default, handler: { [weak alert] _ in
        let code = alert?.textFields?.first?.text ?? ""
        RadiOwner.login(code: code, completion: { error in
            if let error = error {
                radiAlert("Не получилось", error)
            } else {
                then()
            }
        })
    }))
    radiTopController()?.present(alert, animated: true, completion: nil)
}

// ---------- «Настройки → RADI Chat» ----------

/// Телефон аккаунта (для «Подключить этот номер», если он ещё не рабочий).
public func radiAccountPhone(_ peer: EnginePeer?) -> String {
    if case let .user(user) = peer {
        return user.phone ?? ""
    }
    return ""
}

/// meTg / mePhone — аккаунт, под которым вошли: в настройках только этот рабочий номер.
public func radiOpenOwnerSettings(meTg: Int64 = 0, mePhone: String = "") {
    radiEnsureOwnerToken {
        let controller = RadiOwnerWebController(token: RadiOwner.token, meTg: meTg, mePhone: mePhone)
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .fullScreen
        radiTopController()?.present(navigation, animated: true, completion: nil)
    }
}

private final class RadiWeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: RadiOwnerWebController?

    init(_ target: RadiOwnerWebController) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        self.target?.relogin()
    }
}

final class RadiOwnerWebController: UIViewController {
    private let token: String
    private let meTg: Int64
    private let mePhone: String
    private var webView: WKWebView?

    init(token: String, meTg: Int64, mePhone: String) {
        self.token = token
        self.meTg = meTg
        self.mePhone = mePhone.filter({ $0.isNumber })
        super.init(nibName: nil, bundle: nil)
        self.title = "RADI Chat"
    }

    required init?(coder: NSCoder) {
        return nil
    }

    deinit {
        self.webView?.configuration.userContentController.removeScriptMessageHandler(forName: "radi")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.view.backgroundColor = UIColor(red: 0.05, green: 0.055, blue: 0.11, alpha: 1.0)
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Закрыть", style: .done, target: self, action: #selector(self.closeTapped))
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(self.reloadTapped))

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.default()
        let content = WKUserContentController()
        let tokenLiteral: String
        if let data = try? JSONSerialization.data(withJSONObject: [self.token], options: []), let s = String(data: data, encoding: .utf8) {
            tokenLiteral = s
        } else {
            tokenLiteral = "[\"\"]"
        }
        // пропуск кладём до загрузки страницы — кабинет берёт его из localStorage (как приложения RADI Team / ERP)
        let script = "try { localStorage.setItem('radi_app_token', \(tokenLiteral)[0]); } catch (e) {}"
        content.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.add(RadiWeakMessageHandler(self), name: "radi")
        configuration.userContentController = content

        let webView = WKWebView(frame: self.view.bounds, configuration: configuration)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.isOpaque = false
        webView.backgroundColor = self.view.backgroundColor
        self.view.addSubview(webView)
        self.webView = webView
        if let url = URL(string: RadiServer.base + "/?app=radichat&me_tg=\(self.meTg)&me_phone=\(self.mePhone)") {
            webView.load(URLRequest(url: url))
        }
    }

    @objc private func closeTapped() {
        self.dismiss(animated: true, completion: nil)
    }

    @objc private func reloadTapped() {
        self.webView?.reload()
    }

    /// Страница сказала «пропуск истёк» — закрыть и спросить код заново.
    func relogin() {
        RadiOwner.setToken(nil)
        self.dismiss(animated: true, completion: {
            radiOpenOwnerSettings(meTg: self.meTg, mePhone: self.mePhone)
        })
    }
}

// ---------- долгое нажатие: «👤 Назначить менеджеру» ----------

func radiOwnerAssign(peerKey: Int64) {
    radiEnsureOwnerToken {
        RadiOwner.managers(peer: peerKey, completion: { list, current, needLogin in
            if needLogin {
                radiOwnerAssign(peerKey: peerKey)  // пропуск истёк — спросим код ещё раз
                return
            }
            guard let list = list else {
                radiAlert("Нет связи", "Не удалось получить список менеджеров. Попробуйте ещё раз.")
                return
            }
            let sheet = UIAlertController(title: "👤 Назначить менеджеру", message: "Чат будет только у выбранного менеджера.", preferredStyle: .actionSheet)
            for manager in list {
                let isCurrent = manager.uid == current
                sheet.addAction(UIAlertAction(title: (isCurrent ? "✓ " : "") + manager.name, style: .default, handler: { _ in
                    if isCurrent {
                        return
                    }
                    RadiOwner.assign(peer: peerKey, staffUid: manager.uid, completion: { error, _ in
                        if let error = error {
                            radiAlert("Не получилось", error)
                        } else {
                            RadiGuard.toast("👤 Чат назначен: " + manager.name)
                        }
                    })
                }))
            }
            if current != nil {
                sheet.addAction(UIAlertAction(title: "Снять назначение (чат свободный)", style: .destructive, handler: { _ in
                    RadiOwner.assign(peer: peerKey, staffUid: 0, completion: { error, _ in
                        if let error = error {
                            radiAlert("Не получилось", error)
                        } else {
                            RadiGuard.toast("Чат снова свободный")
                        }
                    })
                }))
            }
            sheet.addAction(UIAlertAction(title: "Отмена", style: .cancel, handler: nil))
            if let popover = sheet.popoverPresentationController, let top = radiTopController() {
                popover.sourceView = top.view
                popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1.0, height: 1.0)
            }
            radiTopController()?.present(sheet, animated: true, completion: nil)
        })
    }
}
