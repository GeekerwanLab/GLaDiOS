// SPDX-License-Identifier: GPL-3.0-only
import UserNotifications

/// The system draws the leading icon. A new, user-requested local notification
/// lets the owner compare it to DeckMark without a game, download or account.
enum DeckNotificationCheck {
    static let identifier = "gladios.notification.icon-check"

    static func schedule() async -> String {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            return deckText("尚未申请通知权限。下载游戏时可按提示允许通知。",
                    "You haven’t been asked for notification access yet. You can allow notifications when downloading a game.")
        case .denied:
            return deckText("通知权限已关闭。可在系统「设置 › 通知 › GLaDiOS」中开启。", "Notifications are off. Turn them on in Settings › Notifications › GLaDiOS.")
        case .authorized, .provisional, .ephemeral:
            break
        @unknown default:
            return deckText("无法确认通知权限，未发送测试通知。", "Couldn’t check notification access. No test notification was sent.")
        }
        let instructions: String
        if settings.alertSetting == .enabled {
            instructions = deckText("已安排测试。请在 5 秒内返回主屏幕，查看新通知。", "Test scheduled. Go to the Home Screen within 5 seconds to see the notification.")
        } else if settings.notificationCenterSetting == .enabled {
            instructions = deckText("已安排测试。请返回主屏幕，5 秒后在通知中心查看。", "Test scheduled. Return to the Home Screen and check Notification Center in 5 seconds.")
        } else if settings.lockScreenSetting == .enabled {
            instructions = deckText("已安排测试。请在 5 秒内锁屏，查看新通知。", "Test scheduled. Lock the screen within 5 seconds to see the notification.")
        } else {
            return deckText("没有可见的通知样式。可在系统设置中开启横幅、锁定屏幕或通知中心。", "No alert style is active. Enable Banners, Lock Screen or Notification Center in Settings.")
        }
        let content = UNMutableNotificationContent()
        content.title = deckText("GLaDiOS 通知图标测试", "GLaDiOS Notification Icon Test")
        content.body = deckText("请核对左侧的橙眼图标。此测试未启动下载。", "Check for the orange eye icon on the left. This test didn’t start a download.")
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        do {
            // A second tap replaces only our pending check, leaving downloads,
            // pairing and background session notifications alone.
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
            return instructions
        } catch {
            return deckText("未能安排测试通知，请稍后再试。", "Couldn’t schedule a test notification. Try again later.")
        }
    }
}
