// RADI Chat — короткое сообщение «действие запрещено» поверх приложения (GPL-2.0).

import Foundation
import UIKit
import TelegramCore

public final class RadiToast {
    private static var lastShown: Double = 0.0
    private static var lastText = ""
    private static var screenshotObserver: NSObjectProtocol?

    public static func install() {
        RadiGuard.onDenied = {
            let lang = Locale.preferredLanguages.first ?? "ru"
            if RadiToast.show(lang.hasPrefix("uz") ? "🚫 RADI Chat: bu amal taqiqlangan" : "🚫 RADI Chat: это действие запрещено") {
                RadiServer.violation("other", peer: 0, detail: "iOS")
            }
        }
        RadiGuard.onMessage = { text in
            let _ = RadiToast.show(text)
        }
        // Скриншоты: экран и так защищён (снимок выходит чёрным), руководителю — запись в журнал.
        RadiToast.screenshotObserver = NotificationCenter.default.addObserver(forName: UIApplication.userDidTakeScreenshotNotification, object: nil, queue: .main, using: { _ in
            let _ = RadiToast.show("📸 Скриншоты в RADI Chat запрещены\nRADI Chat'da skrinshot taqiqlangan")
            RadiServer.violation("screenshot", peer: 0, detail: "iOS")
        })
        RadiServer.start()
    }

    public static var keyWindow: UIWindow? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
        return windows.first(where: { $0.isKeyWindow }) ?? windows.first
    }

    /// true — сообщение показано (одинаковые подряд не чаще раза в 2 секунды).
    static func show(_ text: String) -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        if now - RadiToast.lastShown < 2.0 && text == RadiToast.lastText {
            return false
        }
        RadiToast.lastShown = now
        RadiToast.lastText = text

        guard let window = RadiToast.keyWindow else {
            return false
        }

        let label = UILabel()
        label.text = text
        label.textColor = .white
        label.font = UIFont.systemFont(ofSize: 15.0, weight: .semibold)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.backgroundColor = UIColor(white: 0.0, alpha: 0.85)
        label.layer.cornerRadius = 14.0
        label.clipsToBounds = true

        let maxWidth = window.bounds.width - 48.0
        let size = label.sizeThatFits(CGSize(width: maxWidth - 32.0, height: 200.0))
        let width = min(maxWidth, size.width + 32.0)
        let height = size.height + 24.0
        label.frame = CGRect(x: (window.bounds.width - width) / 2.0, y: window.safeAreaInsets.top + 12.0, width: width, height: height)
        label.alpha = 0.0
        window.addSubview(label)

        UIView.animate(withDuration: 0.2, animations: {
            label.alpha = 1.0
        }, completion: { _ in
            UIView.animate(withDuration: 0.3, delay: 2.0, options: [], animations: {
                label.alpha = 0.0
            }, completion: { _ in
                label.removeFromSuperview()
            })
        })
        return true
    }
}
