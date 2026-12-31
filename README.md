# QuotaGlance

**English** · [简体中文](README_zh.md)

Track Codex and Antigravity quotas, reset times, and your DeepSeek balance at a glance. QuotaGlance puts them on your Mac desktop in a small or medium widget.

[Install](#install)　·　[Data sources](#data-sources)　·　[Desktop refresh](#desktop-refresh)　·　[Reset alerts](#codex-reset-alerts)　·　[Credentials and privacy](#credentials-and-privacy)　·　[Development](#development)

![Small and medium widgets with simulated quotas and balances](docs/images/widget-preview.png)

*The preview uses simulated data. Percentages show the remaining quota. A dash means the service did not report that time window.*

## Data sources

| Service | Display | Requirements |
|---|---|---|
| OpenAI Codex | Five-hour and weekly quotas with reset times | Sign in to Codex locally. The app queries `account/rateLimits/read`. |
| Google Antigravity | Separate Gemini and shared Claude/GPT quotas | Sign in with `agy` and verify `agy usage --json`. |
| DeepSeek | API account balance | Set your API key in the app. |

The shared Claude/GPT pool belongs to Antigravity. No separate Claude subscription is required. Only the three services above appear in the app and widgets. Upgrading preserves credentials for previously configured services.

## Install

Build from source with macOS 14 or later and a full Xcode installation that includes Swift 6.

```sh
git clone https://github.com/zhaoyiming/QuotaGlance.git
cd QuotaGlance
open QuotaGlance.xcodeproj
```

1. In **Signing & Capabilities**, choose the same development team for `QuotaGlance`, `QuotaWidget` and `PlanQuery`. No team is preset.
2. Quit an older copy before updating. From the repository root, run `LOCAL_COMPACT=1 ./scripts/install.sh`. The script builds for your Mac, verifies signatures and installs to `/Applications`.
3. Enable providers in the app. Right-click the desktop, select **Edit Widgets**, then search for **QuotaGlance**.

**Upgrading from AIprogress?** Quit the old app and run the installer above. QuotaGlance keeps the existing app and widget identifiers, settings, and Keychain group. The installer moves the previous app to the Trash after a successful upgrade.

For DeepSeek, paste a key from the [DeepSeek console](https://platform.deepseek.com/) and select **验证并保存**. The app replaces the saved key only after a successful balance check. Leave the field empty and select **测试连接** to test the saved key.

## Desktop refresh

Click the widget’s refresh button to check enabled services and notices in parallel. When the app is running, it handles subscription queries. After ⌘Q, the widget can start a one-time background task through its bundled PlanQuery service. The task exits after the refresh without opening a window or registering a login item. If the handoff fails, the widget runs the checks itself.

The balance can appear first, followed by individual subscription results. The widget shows progress for up to 15 seconds and keeps the last successful quota if a query fails. The subscription timestamp reflects the oldest successful row. DeepSeek has its own timestamp. The app updates each row as it arrives and combines widget updates while the dashboard is visible.

While the app runs, it checks Codex about every two minutes and Antigravity about every five minutes. Closing the window keeps monitoring active when subscriptions or preview alerts are enabled. After ⌘Q, [WidgetKit schedules updates](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date). Sleep and system scheduling can delay updates and notifications.

## Codex reset alerts

The medium widget can show active quota and reset announcements from [Tibo](https://x.com/thsottiaux), with links to the original post and [codex-reset.com](https://codex-reset.com/). The banner and notifications show the original time zone and Beijing time. Personal reset times use Beijing time.

With the banner or preview alerts enabled, the app checks the [feed](https://codex-reset.com/api/feed) and [forecast](https://codex-reset.com/api/forecast) about once an hour. Manual refresh checks immediately, subject to the [service’s one-minute interval](https://codex-reset.com/developers) and any retry delay. These requests contain no account information, credentials or usage data.

Allow notifications in macOS and choose either or both options in the app.

- **新重置预告** sends one alert per new, active reset announcement.
- **我的 Codex 额度已重置** checks the signed-in Codex account. A five-hour or weekly quota must recover to full, or increase as the reset window advances. A countdown reaching zero or a public forecast alone cannot trigger a personal alert.

## Credentials and privacy

- Codex and Antigravity use authenticated local command-line tools. The widget reads quota snapshots.
- For signed builds, add **Keychain Sharing** in Xcode to both the app and the widget. Use the same group `$(AppIdentifierPrefix)io.github.zhaoyiming.AIprogress.shared` and matching profiles. Quit old copies and open the app first. It imports the manual credentials, verifies the Keychain readback, then removes matching JSON files. Conflicting copies are preserved. Restore the same signing group on updates.
- Builds without this entitlement retain the local file backend. After Keychain activation the app refuses to fall back to file writes. In file mode, the app stores the DeepSeek API key in **unencrypted JSON** in the widget container's `credentials.json`, mode `0600`. Other programs running as your account may read it. Keep credentials and real balance screenshots out of commits and issues.
- Each provider contacts its service. The preview script uses simulated data and requires no login.

## Development

```sh
./scripts/test.sh
swift build
LOCAL_COMPACT=1 NO_SIGN=1 ./scripts/build.sh
./scripts/widget-preview.sh
```

`swift build` compiles QuotaCore. `build.sh` builds the app and extension in `dist/QuotaGlance.app`. Unsigned builds only check compilation. Installing the widget requires signing. [Preview source](scripts/WidgetPreview/main.swift)

## Credits and license

Based on [ModelQuotaBar](https://github.com/skysh3n/ModelQuotaBar/tree/19b668a6009c0762392c54df67d8596349a5c44e) by Shen Kai (skysh3n). This version adds Codex and Antigravity queries, combined widgets and compact builds. Original copyright notices are retained under the [MIT license](LICENSE).
