# Kaban for macOS — one browser, a separate profile for every project

[Русский](README.md) · [User guide](docs/help.en.md) · [Contributing (RU)](CONTRIBUTING.md) · [Security (RU)](SECURITY.md)

[Online guide](https://browser.free/en/kaban/help) · [Справка на русском](https://browser.free/kaban/help)

Use several accounts on the same website at once. Each Kaban profile opens in its own WebKit window with separate cookies and website data. The control center brings together profiles, tabs, documents, notes and mail.

## [Download Kaban 1.2 for Apple silicon](https://github.com/AffPapa/Kaban/releases/download/v1.2.0/Kaban-1.2-arm64.dmg)

Requires macOS 14.4 or later and a Mac with Apple silicon. [Intel Macs can still download Kaban 1.1](https://github.com/AffPapa/Kaban/releases/download/v1.1.0/Kaban-1.1-universal.dmg). Quit Kaban, open the disk image and drag Kaban into Applications. When updating a GitHub installation, replace the previous app. Back up the database and export important documents and notes first.

**New in 1.2** — search saved mail headers, text and spreadsheets with ⌘K. Recover documents from Trash within 30 days, restore an earlier version as a copy or bring back a single profile. Check sleeping tabs in the Hub.

![Spreadsheet editor in Kaban for Mac](docs/images/sheet-en.png)

## Your first five minutes

1. Create a profile called “Project A” and open a website.
2. In the control center, press **⌘N**, name the second profile “Project B” and press **⌘↩**. Open the same site. This profile has its own session.
3. Press **⌘K** and type a profile name, tab title or command. You can also reach sections hidden from the sidebar.

## What you can do

| Task | Where to start |
| --- | --- |
| Organize profiles by project | In Profiles, assign groups and tags, choose columns and save a filtered list. |
| Pick up where you left off | Pin profiles to Home and add reminders and recent documents. |
| Configure a connection | Add and check a proxy in Proxies, then assign it to a profile. |
| Write and calculate | Create a text document or spreadsheet in Documents. Keep quick notes in the browser sidebar. |
| Read messages | Connect a read-only IMAP mailbox in Mail. Open Telegram in the sidebar. |

## Build from source

[Download source ZIP](https://github.com/AffPapa/Kaban/archive/refs/heads/main.zip) · [Release notes](https://github.com/AffPapa/Kaban/releases)

This build uses its own macOS container, `com.github.affpapa.kaban`.

Use an Apple silicon Mac with Xcode 26 or later and XcodeGen installed. The app targets **macOS 14.4** and later.

Run these commands from the repository root.

```sh
xcodegen generate
open Kaban.xcodeproj
```

Xcode is configured for local signing. A paid developer membership is unnecessary for this local build.

In Xcode, choose the **Kaban** scheme and **My Mac**. If Xcode asks for a signing team, select your own under **Signing & Capabilities**. Press **⌘B** to build or **⌘R** to run.

[project.yml](project.yml) defines the project. Regenerate it after adding or removing files or changing project settings. Use separate test profiles when trying a local build.

## Where your data goes

- Profiles, documents, spreadsheets and notes live on your Mac. Website, proxy and mailbox passwords are kept in macOS Keychain.
- Websites and connected services receive network requests. Search suggestions contact your selected search engine. Proxy checks use external IP address services.
- Temporary Mail is a separate network service. Opening that section contacts the service directly, outside the profile proxy. The service stores temporary addresses and incoming messages on its server.
- Kaban’s lock hides windows until you authenticate. Use macOS disk protection to secure files at rest.

## Frequently asked questions

### Do I need a proxy?

No. A browser profile can connect directly. An IMAP mailbox without a proxy needs separate permission to connect directly.

### What do profiles share?

Profiles have separate website storage on the same device and operating system. Documents and shared notes are available from the control center. Separate profiles do not guarantee anonymity.

### What does a database backup include?

It preserves Kaban’s database. Only password-protected backups can include passwords. Cookies and website storage are excluded. Save important documents and notes separately.

### What are the limitations?

Kaban uses the system WebKit engine. Local network addresses may connect directly even with a proxy configured. Website notifications require an open tab. The built-in IMAP client is read-only.

## Source map

[Startup and menus](Kaban/App/) · [Tabs and WebKit](Kaban/Core/) · [Control center](Kaban/UI/ControlCenter/) · [Profiles](Kaban/Profiles/) · [Storage](Kaban/Storage/) · [Documents](Kaban/Documents/) · [Notes](Kaban/Notes/) · [Mail](Kaban/Mail/)

## License

[MIT](LICENSE)
