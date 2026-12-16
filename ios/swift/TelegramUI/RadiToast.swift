// RADI Chat — короткое сообщение «действие запрещено» поверх приложения (GPL-2.0).

import Foundation
import UIKit
import TelegramCore

public final class RadiToast {
    private static var lastShown: Double = 0.0

    public static func install() {
        RadiGuard.onDenied = {
            RadiToast.show()
        }
    }

    static func show() {
        let now = CFAbsoluteTimeGetCurrent()
        if now - RadiToast.lastShown < 2.0 {
            return
        }
        RadiToast.lastShown = now

        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else {
            return
        }
        let lang = Locale.preferredLanguages.first ?? "ru"
        let text = lang.hasPrefix("uz") ? "🚫 RADI Chat: bu amal taqiqlangan" : "🚫 RADI Chat: это действие запрещено"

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
    }
}
