# Kaban for macOS user guide

[Overview and build](../README.md) · [Русский](help.md)

Each browser window belongs to a profile. Kaban Hub brings together profiles, documents, spreadsheets, notes, mail and bookmarks. Use automation only where you have permission.

<a name="guide-index"></a>

## Contents

### Getting started and windows

- [Getting started: two profiles in two minutes](#guide-start)
- [Kaban Hub](#guide-hub)
- [Home: the “+” button and blocks](#guide-home)
- [A mistake across many profiles](#guide-undo)
- [Filter and your own lists](#guide-lists)
- [Stages: where each profile is](#guide-stages)
- [Reminders and the profile log](#guide-today)
- [The colored dot and Needs Attention](#guide-health)
- [Opening many windows at once](#guide-sets)
- [Two pages side by side](#guide-split)
- [Translate, screenshot and record a page](#guide-page)
- [Main shortcuts](#guide-keys)
- [Quick Open: shortcuts](#guide-quick)
- [Window profile](#guide-window)

### Sign-in, tabs and panels

- [Telling windows apart](#guide-color)
- [Passwords](#guide-passwords)
- [Two-step sign-in codes and account details](#guide-codes)
- [Telegram beside your pages](#guide-workchats)
- [Tab sidebar](#guide-tabsidebar)
- [Hub sidebar and settings inside it](#guide-pultsidebar)
- [Web Panel](#guide-sidepanel)

### Work and communication

- [Notes](#guide-notes)
- [Documents](#guide-documents)
- [Email](#guide-mail)
- [Temporary Mail](#guide-tempmail)
- [Bookmarks: shared and per profile](#guide-bookmarks)
- [Messengers in a profile](#guide-msg)
- [Unread counts](#guide-unread)
- [Inbox and website notifications](#guide-inbox)
- [Do Not Disturb](#guide-quiet)
- [Quick replies and typing](#guide-replies)
- [Close a profile and its tabs wait for you](#guide-parked)
- [Tabs: one-click shortcuts](#guide-tabtools)
- [Profile websites, links and the materials folder](#guide-websites)

### Automation, device and network

- [Warm-Up and Window Sync](#guide-robot)
- [Scenarios: show it once and Kaban repeats it](#guide-scenarios)
- [Kaban in the Shortcuts app and Spotlight](#guide-commands)
- [Device](#guide-fp)
- [Proxies](#guide-proxy)
- [Traffic saving: no images or video](#guide-traffic)
- [Many profiles at once](#guide-batch)
- [Paste an account list](#guide-accounts)
- [Cookies: are they still valid?](#guide-cookies)
- [Assign proxies to many profiles at once](#guide-deal)
- [Replace proxies that don’t respond](#guide-replace)

### Migration, protection and troubleshooting

- [Move a profile to another Mac](#guide-move)
- [Move from another browser](#guide-import)
- [Backing up Kaban data and restoring it](#guide-backup)
- [Kaban Lock and Hide All Windows](#guide-lock)
- [What Kaban does on its own](#guide-auto)
- [The limit: 150 profiles per launch](#guide-limit)
- [Video in Separate Window](#guide-video)
- [What to do if…](#guide-faq)

---

<a name="guide-start"></a>

## Getting started: two profiles in two minutes

1. **Each profile has separate sign-ins, cookies and history.** Use one profile per project to keep accounts organized. Separate profiles do not guarantee anonymity.
2. **Create a profile.** On the first screen type a name — for example, “Client A” — and click “Create and Open”. A window of that profile opens.
3. **A proxy is optional.** Without one the profile goes online like a regular browser, from your own address. You need a proxy when websites must not see that accounts are opened from one address; you can add it later in the profile card.
4. **Whose window it is** — look at the colored chip with the profile name on the left of the address bar. Every new profile gets its own color.
5. **All profiles live in Kaban Hub.** The Hub is the window with the profile list: <kbd>⇧⌘P</kbd>, the “All Profiles” tile on a new tab, or “Kaban Hub” in the profile chip menu.
6. **The second profile.** In the Hub click + (<kbd>⌘N</kbd>): the profile appears in the table right away and its card opens next to it. Type a name and press Return; <kbd>⌘↩</kbd> names it and opens it. Have a proxy ready? Click the arrow next to + → New Profile with Proxy…. To open the profile’s window, click ▶ in its row or double-click it.

“Personal” in the list is your regular browser, without masking. Read the rest of this help whenever you need it.

**“What will you use?”** On first launch, right after the welcome sheet, Kaban asks what you need: profiles and the browser are always there, the rest are checkboxes: proxies, documents, spreadsheets, notes, mail, temporary mail, passwords, warm-up and scenarios, the synchronizer. At the top are ready sets — Browser only, Browser and office, Show Everything — with a line saying what is kept. Clearing a checkbox only hides the section from the left menu and from Home; no data is deleted. Skip shows everything and changes nothing. To choose again: Settings → Appearance → Kaban Sections → What to Show….

While you have few profiles, First steps are shown on Home and above the table: create a profile, give it a proxy (optional), open it. Click a line to go straight to it; the checkmarks appear by themselves. The cross removes the hint for good.

[↑ Contents](#guide-index)

---

<a name="guide-hub"></a>

## Kaban Hub

In the full sidebar, choose Activity and Sleeping Tabs next to Settings. Check how many profiles are open now and how many you have used since launch. Choose Check and Sleep next to a background tab. Save your work first. The page may reload when it wakes up.

Everything is managed in one window, Kaban Hub: press <kbd>⇧⌘P</kbd>, click Hub in the window toolbar, or choose Profiles → Kaban Hub. The sidebar is arranged by task: Home and Inbox, profiles with their groups, lists, stages and tags, then Web, Writing, Mail and Tools — the full order is in [Hub sidebar](#guide-pultsidebar). On a normal launch, Kaban Hub opens above restored browser windows. Press <kbd>⌘,</kbd> or click the gear. Settings open in the Hub when it is active and in a tab when a profile window is active. For a separate window, hold ⌥ when choosing Settings… or turn on Settings → Advanced → Settings in a separate window. From a profile window, <kbd>⇧⌘P</kbd> and the Hub button take you to that profile; from anywhere else Kaban Hub opens where you left it. All sections are also in the Tools menu.

**Home** is where Kaban starts: a page of blocks — profiles, things to do, documents, email. How it is arranged, and how to put the profiles table back on it, is in [Home](#guide-home).

**Make it yours** in Settings (<kbd>⌘,</kbd>) → Appearance: which section opens at launch, the Kaban theme, the table on Home and its row height, the sidebar, toolbar buttons, the new tab page and the tab bar. Restore Default Appearance is there too; General, Websites, Notifications and Advanced end with “Reset this section” (undoable). Protection, Backup and Warm-Up cannot be reset with one button. The theme changes only Kaban’s own windows: websites see the macOS theme. The quickest way to choose the first section is to right-click it in the sidebar → Open at Launch. The same menu has Hide from Sidebar; use Customize Sidebar… (also View → Customize Hub Sidebar…) to change the order of sections and rows: the sidebar switches to edit mode, drag a row or a whole section by its handle, the eye hides and shows a row, Restore Defaults brings the usual layout back; without a mouse use the arrow keys, Space and <kbd>⌥⌘↑</kbd>, <kbd>⌥⌘↓</kbd>. Sections collapse with the arrow next to their title. Settings always stays at the bottom; Home and All Profiles cannot be hidden. In the Hub, <kbd>⌘1</kbd>…<kbd>⌘9</kbd> open sections in the order they appear in the sidebar. Hidden items are always available through <kbd>⌘K</kbd>. Reorder groups with the mouse or with Move Up and Move Down.

“Menu bar icon” (also under Appearance) puts Kaban next to the clock: what’s new, open profiles, Do Not Disturb and Hide All Windows. While Kaban is locked, that menu has only Unlock.

In Profiles, the + button creates a profile and the card on the right holds its settings. Double-click a profile to open its window.

**Going back.** If you went from a profile card to Cookies or Proxies, <kbd>⌘[</kbd> or the arrow at the top left takes you back to where you were: the same section, selected profiles, filter, search and place in the list. <kbd>⌘]</kbd> goes forward.

The profile table has an Accounts column: the website and the user name of a sign-in saved in the profile’s Passwords, for example “instagram.com · shop_brand” — the most recently used sign-in comes first. If there are several, you see “+2”; hover to see the list. Search in the table and Quick Open <kbd>⌘K</kbd> find a profile by website, by user name, by the email from Account Details, by the text of its note, or by its number — `#37`. Passwords are never shown in the table. To hide the column, right-click the table header. Kaban remembers sorting and filters separately for each section, including after a restart: open a group and it looks the way you left it.

The table hides empty columns — Accounts, Group, Tags, Stage — and shows them as soon as the first value appears. If you turn a column on yourself by right-clicking the header, it stays. In a narrow window, only Profile and Proxy stay next to the open card; close the card and the other columns come back.

If other people can see your screen, turn on Settings → Protection → “Hide logins”: the table and Quick Open show “a•••@mail.com” instead of the user name. The website stays visible, search by user name works as before, and the profile’s Passwords still show names in full.

“Hide profile name in windows” is there too: the window’s profile button, its title, the Window menu and notifications show “Profile #37” instead of the name, and the color stays. The same goes for every menu that lists profiles: Profiles in the menu bar, New Profile Window, Open This Page in Profile, Open Link in Profile. Names remain visible in Kaban Hub, Settings and Quick Open, where you choose a profile by name.

You can edit a profile’s note right in the table: click the note in a row that is already selected, or choose More → Edit Note in the row menu. <kbd>↩</kbd> saves, <kbd>Esc</kbd> leaves it as it was. This edits the first line of the note; the whole of a long note is in the profile card.

The arrow next to + → New Profile with Proxy… opens the New Profile window: name, color and group at the top, and a “Proxy — optional” section below. Without a proxy the profile works as a regular browser; you can add a proxy later in the profile card. <kbd>⌘↩</kbd> creates the profile and opens its window right away. You can leave the name empty: Kaban names the profile itself — “Profile 12”, or “Client 3” in a group called Client. The name you’ll get is shown in gray in the field.

[↑ Contents](#guide-index)

---

<a name="guide-home"></a>

## Home: the “+” button and blocks

Home is the first row of the hub sidebar. At the top are the title and today’s date, with the “+” and Customize buttons on the right. “+” is the create menu: New Profile, New Document, New Table, New Note, then Add a mailbox and Add proxy — one click creates the item and opens it. There is no row of large tiles under the header by default; if you prefer it, turn it on in Customize → Action tiles.

**Blocks.** Profiles (pinned ones first, then those open now and recent ones), To Do (Needs Attention comes first, then reminders), Documents, Tables, Notes (the latest shared notes), Email (the number of new messages and the latest messages), New, Not Opened in a While. Each block has Open, which takes you to its section. Click a profile card to open the profile or bring its window forward; right-click for the profile menu. To pin a profile, right-click it → Pin to Top. A block with nothing to show takes no space or is a single quiet line with no header or card — for example, “Notes · Create your first note” or “Email · Add a mailbox”. In a wide window Documents and Tables, and Notes and Email, sit in pairs in two columns; Not Opened in a While is one line by default. With the keyboard, the arrows move between tiles and cards, and <kbd>↩</kbd> opens. The Email block shows only messages that are already downloaded and doesn’t check mailboxes itself. While you have few profiles, the Profiles block lists all of them; with no profiles at all, the table gives way to a “Create First Profile” line.

**Block view.** Each block has its own view — the “…” button in its header, next to Open. Profiles on Home are normally shown as a table; if you have already customized the page, your view stays. Profiles: Table, Cards or List. Table is the real profiles table right on the page (columns, sorting, selection, right-click, search, filter, the bar for several selected profiles), with its own scrolling; the same menu sets the table height (Fit window height by default: no taller than 15 rows, so the blocks below the table stay visible, or fits its rows when there are few profiles; the All Profiles → link under the table opens the full list; or exactly 8, 15 or 30 rows) and which profiles to show (all or pinned). Documents and Tables: Cards, Cards with preview or List. Notes: Cards or List. Email: Message list or Mailbox summary. To Do, New and Not Opened in a While: Rows or One line. The menu also has the item count, Half width (two such blocks in a row sit side by side in a wide window), Up, Down and Hide block. With the keyboard, <kbd>↓</kbd> and <kbd>Tab</kbd> lead into the table; from its first row <kbd>↑</kbd> returns to the block above, and <kbd>Tab</kbd> goes to the block below.

**Customize.** Presets are at the top: Like Desk (profiles as cards), Workbench (the profiles table with documents, tables and notes as lists below it) and Profiles only — just the table of all profiles with tiles above it, as in All Profiles. Below is the list of blocks: the checkbox shows a block, next to it are its view, width and number of cards; drag a row, or move it with <kbd>⌥⌘↑</kbd> and <kbd>⌥⌘↓</kbd>. The Action tiles tab turns on the row of tiles under the header (“Show a row of tiles under the header”) and sets which tiles are in it and in what order: besides the usual four you can add Add proxy and Open Email; you can also remove a tile by right-clicking it. Restore Defaults brings back the usual view, with the profiles table. The same options are in Settings → Appearance.

**What’s Next.** While you have five profiles or fewer, the What’s Next block sits at the bottom of Home: New Profile, Add Proxy, What to Show…. While First steps are on the page, this block is absent. The row with search, Filter and Columns above the table appears as you grow: none up to five profiles, search from six, everything from nine. The “+” menu doesn’t offer things whose section you have hidden. The blue frame around a block shows where you are moving with the keyboard (arrows, <kbd>Tab</kbd>); a mouse click turns it off.

When Kaban is locked, Home shows only a lock and the line “Kaban Is Locked”: no profiles, documents or messages.

[↑ Contents](#guide-index)

---

<a name="guide-undo"></a>

## A mistake across many profiles

To make several profiles match one, select them and choose More → Make Like…. Pick the example: its group, tags and stage are copied. Tick the proxy and device yourself if you need them: when they are the same, it is easier for a website to link the profiles.

Passwords opens on the profile you are working with: the one selected in the table, or the one whose window was in front last. The passwords themselves stay hidden behind dots until you ask to see them. Not sure which profile has the sign-in? Choose All Profiles at the top and search by website or name.

When you change several profiles at once — group, tag, stage, pinning, proxy, or bringing them back from the archive — a line like “Stage changed for profiles: 75” appears with an Undo button. Click it, or press <kbd>⌘Z</kbd> in Kaban Hub, and everything goes back. <kbd>⌘Z</kbd> still works after the line is gone; several changes in a row are undone one at a time, the latest first. A deleted group, a renamed tag and a note edited in the table come back the same way. One exception is Undo after an [account list](#guide-accounts): it erases the added profiles together with their passwords and cookies, so with <kbd>⌘Z</kbd> it asks first and is available for ten minutes.

A proxy comes back together with the time zone and location Kaban matched to it; windows of open profiles restart when that happens. Undo leaves alone anything you fixed by hand after the bulk change. A profile deleted for good doesn’t come back.

Undo tells you plainly how it went. It says “Restored” only when everything came back. If something can no longer be restored, Kaban says how much and why: “Restored: 2 of 4. Not restored: profile deleted — 1, changed after the edit — 1”. The line with the Undo button doesn’t disappear when a warning shows up next: the warning goes above it.

[↑ Contents](#guide-index)

---

<a name="guide-lists"></a>

## Filter and your own lists

Groups and tags are set in one small box: select profiles, click Group or Tags, type part of the name and press <kbd>↩</kbd>. The <kbd>↑</kbd> <kbd>↓</kbd> arrows pick a row. If there is no such name, the box offers to create it.

The Filter button next to search in the profile table combines conditions: stage; proxy — has one, has none, not responding, not checked; proxy country; group; tag; “Not opened for a while” — from three days to three months; has accounts or not; has unread items; Needs Attention. For stage, proxy, country, group and tag you can check several values: “Banned or Paused” shows both. Different conditions add up: only profiles that match all of them stay. The popover says so itself: a line at the top explains that sections apply all together, stage, proxy, group, tag and country are marked “Any of the selected”, and More Conditions is marked “Every selected”. Once there are more than a dozen stages, groups, tags and countries, a “Find a stage, group, tag or country” field appears at the top: start typing and only matching items stay. Above the table you see “Showing 12 of 300” and the conditions in words; Reset clears them.

Save the conditions you need often with Save as List. The list appears in the Kaban Hub sidebar under Lists, with the number of matching profiles. A list isn’t a folder: you don’t put profiles into it — it is built again every time from the profiles that match. Right-click a list for Rename, Replace with Current Filter, Delete List (deleted by mistake? click Undo) and Open All and Arrange. Quick Open <kbd>⌘K</kbd> finds a list by its name. A list remembers text from the search field only if you check “Also save the search text” in the Filter popover: opening the list then fills the search field, and the sidebar counter shows as many profiles as the table will. For an open list the same checkbox shows whether it remembers the text; clear it and the list forgets. Lists saved earlier don’t remember any text. If a group or tag used in a list was deleted, Kaban says so and offers to remove the condition.

A list also remembers its own columns — which are shown, in what order and how wide: one layout for accounts, another for proxies. A new list takes the columns currently in the table; whatever you change in the columns inside a list stays in that list and doesn’t affect All Profiles. A list saved earlier uses the shared columns until you change them in it. Set up columns with the Columns button next to Filter (checkboxes and order arrows; in a list, the Shared Columns button gives it the shared columns back) or, as before, by right-clicking the table headers. The button is shown once you have more than eight profiles or a saved list; in a narrow Hub window it is hidden to leave room for the search field.

Rename several profiles at once: select them → More → Rename…. Enter the text, the number of the first profile and the digits in the number — you get “Shop 001”, “Shop 002”… in table row order. The window shows the first five names and the last one. After renaming, Undo (and <kbd>⌘Z</kbd>) brings the old names back, except those you have edited by hand since.

Click a column header to sort the table, including by tags and note. To go back, right-click the headers → Default order, or use <kbd>⌘K</kbd>.

[↑ Contents](#guide-index)

---

<a name="guide-stages"></a>

## Stages: where each profile is

Stage is the former Status: your statuses became stages by themselves. Click in the Stage column and choose one. At the bottom of the same menu, Edit Stages… lets you add, rename, recolor, reorder and delete stages. If the stage you delete has profiles, Kaban asks where to move them; such a stage can’t be brought back with a button. An empty stage comes back with Undo.

The Kaban Hub sidebar lists stages with the number of profiles. Click one to see its profiles, or drag a profile onto a stage. Empty built-in stages aren’t shown, and neither is the whole section while you have eight profiles or fewer.

Kaban sets the Warm-Up stage by itself when warm-up starts and clears it when warm-up ends. It doesn’t change a stage you set yourself.

[↑ Contents](#guide-index)

---

<a name="guide-today"></a>

## Reminders and the profile log

1. Right-click a profile in the table → Remind Me…. It works for several selected profiles at once and is in the profile card too.
2. Choose the day and time and write what to do. If you need it, set a repeat: every day, week or month.
3. Overdue and today’s items are on Home; the rest are there too, under All Reminders. Done and Move to Tomorrow are there too; clicked by mistake? Choose Undo (<kbd>⌘Z</kbd>).

Kaban itself shows the notification, so **it won’t arrive while Kaban is closed**: you’ll see it the next time you open the app. To have Kaban open by itself, turn on Settings → General → Open at Login. With Do Not Disturb on, it waits until the quiet time ends. When Kaban is locked, the notification contains neither the profile name nor the text. Reminders of an archived profile stay silent but aren’t lost. Reminders move with the profile in a profile file and in a CSV table; a backup has them too.

The profile card shows what happened to the profile in Profile Log: created, opened, proxy changed, warmed up, stage changed, reminder done. The last 100 events are kept. Opening a profile again within five minutes isn’t recorded separately; the log contains no proxy addresses.

[↑ Contents](#guide-index)

---

<a name="guide-health"></a>

## The colored dot and Needs Attention

Every profile in the table has a dot before its name. Green means all good. Yellow means “Worth checking”. Red means “Can’t work”. Hover over the dot to read the reason. Kaban goes by the last proxy check and the profile’s device, and makes no network requests for this. The dot doesn’t know whether an account got signed out on a website or whether the profile has been warmed up.

Red: the proxy is not responding; or the profile may only go online through a proxy and has none.

Yellow — one of ten reasons:

- the proxy has never been checked;
- the proxy worked, but was last checked more than a week ago;
- the check found neither the proxy’s time zone nor its location;
- the device’s time zone differs from the proxy’s;
- the device’s location differs from the proxy’s;
- the device’s language is unusual for the proxy’s country — if you set the language yourself;
- there is no proxy, and the device’s time zone isn’t this Mac’s;
- a sign-in to a well-known website is about to expire or is gone;
- while the profile was closed, its proxy changed country: get the old one back by changing the address or the proxy, or click Keep New Country — Kaban won’t warn about that country again;
- the proxy’s payment runs out in three days or less.

When there are such profiles, the Kaban Hub sidebar shows Needs Attention with their number. It lists only yellow and red profiles, red first. Above the list are buttons that fix every profile with the same problem at once: Assign Free Proxies, Check Again and Match Device (which you can reverse with Undo). Where one button can’t fix it — with Manual masking, for example — the reason stays in the dot’s tooltip. Once everything is fixed, the item leaves the sidebar by itself.

[↑ Contents](#guide-index)

---

<a name="guide-sets"></a>

## Opening many windows at once

Open All and Arrange opens profile windows and tiles them in a grid, without overlap, on the screen where Kaban Hub is. You’ll find it in the Window menu, in Quick Open <kbd>⌘K</kbd>, and when you right-click a group, tag or list in the sidebar. If two or more profiles are selected in the table, those are opened: the command is then called Open Selected and Arrange, and it is also in the row menu and under the arrow next to the Open button. Otherwise all the profiles shown are opened. Archived profiles aren’t opened. A profile that is already open doesn’t get a second window: its window just moves to its place in the grid.

If there are more than twenty new windows, Kaban asks first. It won’t open more than what is left before [the limit of 150 profiles per launch](#guide-limit), and tells you how many didn’t open. When there are too many windows for the screen, the next ones are stacked in a second layer, slightly offset.

Arrange Windows in Grid tiles the windows that are already open. Close All Profile Windows closes them all at once; Kaban Hub and private windows stay. Changed your mind? Click Undo or press <kbd>⌘Z</kbd>: the windows come back with their tabs, in the same places. You have two minutes to undo. Both commands are in the Window menu, in <kbd>⌘K</kbd> and in the Open section.

The ■ button in a profile’s row closes its windows. If there were several tabs, “Tabs closed: 5” appears at the bottom with an Undo button, also for two minutes. If there is unsent text on a page, Kaban asks first: not every website brings back what you typed. It can’t see text inside pages embedded in another page. Close All Profile Windows doesn’t ask about unsent text.

[↑ Contents](#guide-index)

---

<a name="guide-split"></a>

## Two pages side by side

Right-click a tab and choose Open Side by Side: the window splits into two halves. For a link, choose Open Link Side by Side; for an empty page, View → Two Pages Side by Side → New Page Side by Side (<kbd>⌃⌘2</kbd>, press again to show one at a time). The address bar and all commands apply to the half with the colored line; to switch, click the other half or press <kbd>⌃⌘E</kbd>. Drag the divider to resize, double-click it to go back to the usual width. The cross in the header removes a half; its tab stays in the window.

Right-click a chat tab to keep it as a Narrow Column; its links open in the other half. Both halves are tabs of the same profile: pages of different profiles are never shown in one window. While the window is being synced it shows one page; the halves come back afterward.

[↑ Contents](#guide-index)

---

<a name="guide-page"></a>

## Translate, screenshot and record a page

**Translation** (macOS 15 and later). When a page isn’t in your language, a translate icon appears on the right of the address bar: click it to translate, click again for the original. View → Translate Page does the same. Your Mac does the translation itself, into the first language in macOS settings; the text isn’t sent anywhere. Each language has to be downloaded once: Kaban shows a line with a Download Language… button. Text fields, text in images and pages embedded in this one aren’t translated. The website may notice that the page is being translated; if the profile uses a different language, Kaban asks first.

**Screenshot.** File → Save Full-Page Screenshot (<kbd>⌥⌘S</kbd>) saves a picture of the whole page to Downloads; Copy Full-Page Screenshot puts it on the clipboard. The page scrolls by itself during the capture — don’t touch it. The limit is 30,000 points in height: for a longer page only the beginning is captured, and Kaban says so.

**Recording.** File → Record Tab as Video records up to 5 minutes, without sound. While it runs, the window shows a red line with the time and a Stop button. Switch to another tab and the recording pauses. The video goes to Downloads. Screenshots and videos contain everything visible on the page, including a password shown in the open.

[↑ Contents](#guide-index)

---

<a name="guide-keys"></a>

## Main shortcuts

<kbd>⌘T</kbd> new tab · <kbd>⌘W</kbd> close · <kbd>⇧⌘T</kbd> reopen closed tab · <kbd>⌘L</kbd> address bar · <kbd>⌘K</kbd> Quick Open (tabs, profiles, #number, history, commands) ·
<kbd>⇧⌘&#92;</kbd> tab overview · <kbd>⌘D</kbd> bookmark · <kbd>⌘F</kbd> find on page · <kbd>⇧⌘N</kbd> private window · <kbd>⌃⌘V</kbd> video in separate window · <kbd>⇧⌘P</kbd> Kaban Hub · <kbd>⌥⌘1…9</kbd> profile window · <kbd>⌥⌘0</kbd> Home · <kbd>⌥⌘T</kbd> Telegram in the Hub · <kbd>⌃⌘M</kbd> Telegram beside · <kbd>⌃⌘S</kbd> Web Panel · <kbd>⌃⇧⌘S</kbd> stop Window Sync · <kbd>⌘Z</kbd> in Kaban Hub — undo the last change · <kbd>⌘↩</kbd> in New Profile — create and open · <kbd>⌃⌘&#92;</kbd> insert sign-in code · <kbd>⌃⌘L</kbd> lock Kaban · <kbd>⌃⌘H</kbd> hide all windows · <kbd>⌃⌘R</kbd> quick reply · <kbd>⌃⌥⌘V</kbd> paste as typing · <kbd>⌃⌘2</kbd> two pages side by side · <kbd>⌃⌘E</kbd> go to the other half · <kbd>⌥⌘S</kbd> full-page screenshot · <kbd>⌘,</kbd> Settings · <kbd>⌘Y</kbd> history · <kbd>⌥⌘B</kbd> bookmarks · <kbd>⌥⌘L</kbd> downloads · <kbd>⌥⌘P</kbd> proxies · <kbd>⌥⌘I</kbd> profile card in the Hub · <kbd>⌘1…9</kbd> tab by number, a section in the Hub · <kbd>⌘[</kbd> and <kbd>⌘]</kbd> back and forward · <kbd>⇧⌘L</kbd> tab sidebar · <kbd>⇧⌘R</kbd> Reader · <kbd>⌘&#92;</kbd> fill login and password · <kbd>⌃⌘N</kbd> new note · <kbd>⌃⌘.</kbd> stop all automation

[↑ Contents](#guide-index)

---

<a name="guide-quick"></a>

## Quick Open: shortcuts

Press ⌘K to find a sender, subject, phrase in a document or spreadsheet value on this Mac. Mail search uses locally saved IMAP headers. Choose the current profile or group to narrow the results. Choose All Results to include shared documents. Leave the field blank for recent work. To search the web, click the web search row or select it and press ⌘↩.

<kbd>⌘K</kbd> also matches the first letters of words: <kbd>np</kbd> finds the “New Profile with Proxy” command, <kbd>sb</kbd> finds a profile named Shop Brazil. The numbers on the right of the first nine rows are <kbd>⌘1…9</kbd>: pick a row without the arrows. A line with arithmetic is calculated on the spot: <kbd>1500*1.2</kbd>, <kbd>340+20%</kbd> (plus 20 percent), <kbd>20% of 340</kbd>; the answer is the first row and <kbd>↩</kbd> copies it. Dates, addresses and proxy lines are not calculated. None of this goes to the internet.

With an empty field, <kbd>⌘K</kbd> shows the five most recently closed tabs of this window, and a word also finds older ones: <kbd>↩</kbd> brings back exactly that tab, in its place. The address in the list has no tracking marks. Clearing history and Clear Data for This Website… remove the tabs from here too; closed tabs of a private window live only in memory and disappear with the window.

To send a link from a chat to the right account, use File → Open Link in Profile… or the same command in <kbd>⌘K</kbd>. The address comes from the clipboard (only when it holds a single website address; read only by this command) or is asked for; if you typed an address into <kbd>⌘K</kbd>, choose Open Address in Profile…. Then pick a profile: recent ones first, and you can search by name. The link opens as a tab in that profile’s window, without the sender’s mark; a profile that isn’t running starts as usual. <kbd>⌘↩</kbd> also remembers the website for that profile.

[↑ Contents](#guide-index)

---

<a name="guide-window"></a>

## Window profile

The button with the profile name in the address bar opens the profile menu: card, cookies, passwords, messengers, What Websites See. Right-click a link to open it in another profile.

[↑ Contents](#guide-index)

---

<a name="guide-color"></a>

## Telling windows apart

Every working profile has its own color. In a profile window the chip at the left of the address bar is filled with that color and shows the profile icon, name and number (#37), and a thin line of the same color runs under the toolbar. In the Window menu each profile window has a dot in the profile color, the profile name and its number. You can change the color in the profile card. The Personal profile and private windows have no color or number.

To the left of the name on the chip there is a health dot — the same one as [the dot in the Kaban Hub table](#guide-health): green, yellow or red, with the reason in the tooltip. A profile without a proxy shows the dot only when something is wrong.

A profile window opens in the same place and at the same size as when you closed it. If the screen got smaller or the second display was disconnected, the window moves so that it fits. The position of a private window, a full-screen window, or a window Kaban placed in a grid itself isn’t remembered.

[↑ Contents](#guide-index)

---

<a name="guide-passwords"></a>

## Passwords

Kaban offers to save a password after you sign in. <kbd>⌘&#92;</kbd> fills the username and password (after Touch ID), <kbd>⌥⌘&#92;</kbd> inserts a new strong password. Each profile has its own passwords.

On its own, Kaban fills a password only at the website address the sign-in was saved for. If a sign-in was saved for another address of the same website — say, for shop.example while the open page is my.shop.example — it is listed separately in the key menu in the address bar, under “Saved for another address of this website”. Choose it and Kaban asks “Fill a sign-in saved for another address?” and shows both addresses. Fill it only if this really is the same website: that way a look-alike page at a similar address doesn’t get your password. The sign-in code isn’t filled in automatically after such a password. On platforms that hand out addresses to anyone (website builders, blogs), a sign-in from a neighboring address isn’t offered at all.

[↑ Contents](#guide-index)

---

<a name="guide-codes"></a>

## Two-step sign-in codes and account details

If a website uses two-step sign-in, you don’t need a separate app for the codes. Open Kaban Hub → Passwords, select an entry and click Account Details…. Paste the setup key into the “Setup Key for Sign-In Codes” field: the website shows it next to the QR code when you turn on two-step sign-in. Kaban then generates the codes itself — on this Mac, with no network involved. Kaban doesn’t scan QR codes: the key is entered as text. It works with codes that change over time, like the ones in authenticator apps.

The Passwords table gets a Sign-In Code column. Click the eye and, after Touch ID, you see the code and how many seconds it is still valid. One click copies it. On a page where the website asks for a code, press <kbd>⌘&#92;</kbd> and Kaban fills it in. And if Kaban itself has just filled in the password on that website, it fills in the code too, as soon as the website shows a field for it. If there is no such field, you get the line “No field for the code was found on the page” with a Copy Code button. Edit → Insert Sign-In Code (<kbd>⌃⌘&#92;</kbd>) and the command in <kbd>⌘K</kbd> do the same: if this website has one sign-in with a setup key, the code is filled in right away; if there are several, Kaban shows a menu by the address bar.

Account Details also holds the email, phone, backup codes and a note for the entry. They are shown below the table, and one click copies any of them. Clicking a backup code copies it and marks it as used, so you can see how many remain: “Left: 7 of 10”. Search in Passwords also finds an entry by its email, phone and note. Importing passwords from Safari, 1Password and Bitwarden brings the setup key and the note along.

The setup key and the backup codes are stored in the macOS Keychain, like passwords. The email, phone and note of an entry are kept in Kaban’s database unencrypted — don’t put passwords, codes or answers to security questions in the note. A copied code is marked “this Mac only”. Losing the setup key means losing access to the account, so after you replace or remove it Kaban shows an Undo button.

[↑ Contents](#guide-index)

---

<a name="guide-workchats"></a>

## Telegram beside your pages

Telegram is an icon in the Web Panel on the right (in the Hub and in browser windows); the Hub section opens from Tools → Telegram (<kbd>⌥⌘T</kbd>) and <kbd>⌘K</kbd> — it is not in the Hub sidebar. In a browser window — the Telegram icon in the Web Panel on the right, <kbd>⌃⌘M</kbd> or View → Telegram Beside: it opens right away — in a window, as a column on the right. Sign in with the code: phone → Settings → Devices → Link Device. You stay signed in after Kaban restarts. There is one page: open it in another window or in the Hub, and it moves there together with your draft.

Telegram beside your pages is yours, for work: websites in profiles know nothing about it. A profile’s Telegram is an ordinary tab in that profile. WhatsApp and other messengers open the same way, as tabs; a tab can be kept as a narrow column — see [Two pages side by side](#guide-split).

The line above the page always shows how Telegram connects. At first it connects directly, from this Mac’s address. If you need a proxy, click Via Proxy… before you sign in: Telegram opens fresh, and the previous address won’t be linked to your account. You can change the connection after signing in, too; you’ll stay signed in. If the proxy stops responding, Telegram closes; Kaban will not let it connect directly.

For a second account, choose Add Account… under the button with three dots; you can have up to ten, each with its own sign-in and connection. You can also add an account inside the Telegram page itself, but then they share one network address and one storage.

**Always Connected** is on for the first three accounts: their messages arrive right away. The others go to sleep after half an hour without attention, and Kaban checks them every 15 minutes. While Kaban is closed, there are no notifications.

If you don’t click in the page itself for several days, macOS may erase the sign-in. Kaban reminds you on the fourth day, and from the fifth day it doesn’t open that account without you — click Open. A sign-in can also be lost when the Mac is almost out of disk space.

No longer need an account? Choose Delete Account… in the same menu: Kaban erases its sign-in on this Mac, and your messages stay in Telegram. To also remove the sign-in from Telegram’s device list, log out in Telegram’s own settings first.

To show colleagues a page from a profile, use To Telegram in the tab menu: Kaban copies the link or a snapshot and opens Telegram, and you paste and send it yourself. A backup doesn’t carry the accounts’ sign-ins: sign in again on another Mac.

[↑ Contents](#guide-index)

---

<a name="guide-tabsidebar"></a>

## Tab sidebar

The tab bar at the top is always there, with a single tab too; if you prefer the Safari way, turn on Settings → Appearance → “Hide the tab bar with a single tab”. The Tab Sidebar button at the left of the window bar (<kbd>⇧⌘L</kbd>) opens a tab list on the left next to it; close the list and the tabs stay at the top. Pick the layout in View → Tab Layout: Top, Top and Left, or Left Only (the shown list then replaces the top bar, and hiding the list brings the bar back). The tab list sits on the left in one of three styles: **full**, **icons** (a narrow strip: website icon, unread count, marks for pinned, muted and asleep tabs) and **hidden**. The button at the left of the window bar and <kbd>⇧⌘L</kbd> hide and bring back the sidebar; <kbd>⌥⇧⌘L</kbd> or the Collapse to Icons button (two arrows) in its header collapses it to icons and expands it again. Right-click the button in the window bar, or use View → Tab Sidebar Style, to pick a style directly.

You can drag the sidebar’s edge: pull it toward the side and it snaps to icons, pull further and it hides; a double-click on the edge switches full ↔ icons. In the icons style (and, when the sidebar is hidden, at the left edge of the window) rest the pointer for a quarter of a second and the full sidebar floats over the page without moving it. It folds away when the pointer leaves; while you drag a tab or its menu is open it stays. Keep Sidebar Open in the floating header keeps it full.

The icon strip does everything the full list does: select a tab, a close button on hover, the right-click menu, drag to reorder — a tab dropped among the pinned ones becomes pinned (and the other way round) — Up and Down arrows, <kbd>Return</kbd> and <kbd>Delete</kbd>. You can drag a tab into another window of the same profile. The style is remembered per profile; the common choice is in Settings → View → Tab Sidebar Style.

[↑ Contents](#guide-index)

---

<a name="guide-pultsidebar"></a>

## Hub sidebar and settings inside it

The hub sidebar also comes in three styles: **full**, **icons** (a narrow strip: a section icon, a tooltip with its name, and a small badge with the number for “All Profiles”, “Proxies”, “Needs Attention”; groups and stages are colored icons, tags are not shown in the strip) and **hidden**. The button at the left of the window bar and ⇧⌘L hide and bring back the sidebar, ⌥⇧⌘L collapses it to icons; right-click on the button or the strip, a double-click on its edge, and View → “Hub Sidebar” set the style at once. In the strip you can pick a section, use the right-click menu and drag a profile onto a group, a stage or the archive.

With icons only, or with the sidebar hidden, resting the pointer on it for a quarter of a second opens the full sidebar over the content (the table does not move); for a hidden sidebar, rest the pointer on the left edge of the window. The style is remembered; the shared choice and reset are in Settings → “View”.

**Sidebar sections, top to bottom.** Home and Inbox; profiles — All Profiles, Open Now, Needs Attention, Archive; Groups, Lists, Stages, Tags; Web — Proxies, Bookmarks &amp; History, Cookies; Writing — Documents, Tables, Notes; Mail — Email, Temporary Mail; Tools — Downloads, Passwords, Warm-Up, Scenarios, Window Sync; Settings at the very bottom. First who you work with, then the web, writing, mail and utilities. Every group has a heading with an arrow: click it to collapse the group, and Kaban remembers that. There is no Telegram section in the sidebar: open it with the Telegram icon in the Web Panel, <kbd>⌘K</kbd> or the Tools menu.

**Customize Hub Sidebar….** Right-click in the sidebar → Customize Sidebar…, or View → Customize Hub Sidebar…: the sidebar switches to editing mode in place. Drag a row or a whole section by its handle, use the eye to hide a row or bring it back, and click Done to finish. Without a mouse: the arrows, Space for the eye, <kbd>⌥⌘↑</kbd> and <kbd>⌥⌘↓</kbd> to move up and down. To hide a single row faster, right-click it → Hide from Sidebar. Home, All Profiles and Settings can’t be hidden; hidden sections still open from <kbd>⌘K</kbd> and the Tools menu. Groups collapse with the arrow next to the heading.

**Make the sidebar yours.** Drag rows right in the sidebar; in editing mode a row can also be dragged into another group. Right-click a row: Pin to Top (the row moves to Favorites), Move to Group, Rename, Icon, Color, Hide from Sidebar. Right-click a group heading: collapse, rename, move up or down, New Group (up to six of your own), delete your own group; a heading can be dragged onto another heading. In editing mode the Sidebar Options button offers ready layouts — By Task, Like Desk (colored icons and thin dividers instead of headings) and Minimal — row size (Compact, Normal, Large), colored or single-color icons, counters, Pin Profile and Pin Document. Restore Defaults brings the whole standard sidebar back. Drag the right edge of the sidebar to change its width — it is remembered.

**How to get the usual look back.** Restore Defaults in editing mode shows everything hidden, returns the usual order and expands the sections. Settings → Appearance → Restore Default Appearance resets the whole look of Kaban, including the sidebar and Home.

The gear at the right of the hub window bar and ⌘, (while the hub is in front) open Settings **as a hub section** — the row at the very bottom of the sidebar: the same sections, search and “Reset this section” buttons. Hold ⌥, or use “Settings — in a separate window”, for the old window.

[↑ Contents](#guide-index)

---

<a name="guide-sidepanel"></a>

## Web Panel

At the right edge of a profile window there is a narrow strip of icons: Telegram, another messenger or any website. Click an icon and the page opens as a column beside the window’s page; click it again and the column closes. The number on an icon is the unread count. Drag icons to reorder them, or use Move Up and Move Down in the icon menu — both shared pages and profile pages (each among their own kind); drag the column’s edge to resize it: every page remembers its own width. When there are more icons than fit, the strip scrolls and “+” stays in view. The Web Panel button in the window’s toolbar — the same as View → Web Panel (<kbd>⌃⌘S</kbd>) — hides and shows the strip; the pages are also in Quick Open: <kbd>⌘K</kbd> → “Web Panel: name” (a profile page — only in the window of its profile, and the command says so).

**In the control center** the same panel stands at the right edge of the start window: the same shared pages as in profile windows (sign in to a messenger once and it works in both), without “This Profile Only” pages. Click an icon and the page opens as a column to the right of the section; click it again and the column folds back to icons. A page lives in one place: open it in the control center and it leaves the profile window, and vice versa; a Telegram shown on the left in the Telegram section is marked with a blue dot in the strip (tooltip: open on the left), and its icon takes you to the section. Every page has a “Like on a Phone” / “Like on a Computer” switch — in the column header and in the icon’s menu; changing it reloads the page, the sign-in stays. The strip is hidden and brought back with the button in the window bar (not shown in a narrow window), View → Web Panel and <kbd>⌃⌘S</kbd> when the control center is in front; its state is remembered separately from profile windows, and the “Show the web panel in the control center” row is in Settings → Look.

**To add a page**, click “+” under the last icon: pick a service from the list (Telegram, WhatsApp, Discord, Slack, VK, Instagram, Gmail, Google Chat, Facebook) or type a website address; the name is filled in for you and can be edited. The sheet first asks who the page is for. **For All Windows** is a shared page: one separate sign-in, available from every window; its cookies and connection (direct or via a proxy) are its own, not the profile’s. It is not the same website with each window’s account but one account you can see from any window. **This Profile Only** is a profile page: this profile’s cookies, proxy and protection, like its tabs; every profile has its own sign-in to the same service. There can be up to fifteen shared pages, up to ten of them Telegram; a profile can have up to ten of its own.

**Pages of this profile** sit on the strip below a divider, with a small mark in the profile’s color on the icon and “this profile only” in the tooltip. Windows of other profiles and private windows do not show these icons. Such a page uses the network like a tab of the profile: if the profile’s proxy is not responding, the page does not open — Kaban never lets it go direct. Close the profile’s last window and the page is closed; the sign-in stays in the profile. These are the same pages as in the profile’s Messengers window: the window works as before, and a page is open in one place — in the panel or in the window. The icon menu has Reload, Open in a Tab, Move Up, Move Down, Rename…, Remove from Panel…; removing does not erase the sign-in or data — these are the profile’s cookies.

A panel page is not a profile tab. It has its own sign-in and its own connection, it is one for all windows, and it knows nothing about profiles — just as websites in profiles know nothing about it. A link to another website clicked in the panel opens as a tab of the window. Under a shared page’s name the column always says “Shared page · separate sign-in” and its connection. In a private window a shared page keeps its usual sign-in — the private window does not apply to it, and a mark “Not private: sign-in is kept” says so.

**When a page is not checking messages.** A page that has not been shown for half an hour falls asleep; an ordinary website then stays silent until you open it. You can see it: the icon of a sleeping page is dimmed and marked with a moon, and its count is gray — it dates from when the page fell asleep; the tooltip and the menu say “Sleeping since 2:35 PM — messages are not checked” and offer Wake Up (the page wakes with the same sign-in and the same connection, and the column does not open). A page that has not been opened since Kaban started (dimmed icon) and a page whose proxy is not responding (orange mark) are just as easy to tell. A sleeping page that stands in the column in front of you is woken by Kaban itself; while it cannot be woken (Kaban is locked, the window is minimized or hidden), the column shows “The page is asleep” and a Wake Up button, with no loading indicator. A sleeping Telegram is checked by Kaban every 15 minutes. To keep a page awake, turn on Always Connected — three pages in the whole panel can have it; the line under the item shows how many are in use.

**If a page does not open: its record is damaged.** The “+” button of the strip gets an orange mark, and clicking it opens a menu: Add a Page… and Remove Record…. Only the record leaves the list; the website data stays on this Mac. If it belongs to no one else, in a week Settings (Advanced) will show the line “Data without an owner” with a Delete… button — Kaban does not erase it on its own. The same line is shown in Kaban Hub, in the Telegram section.

Right-click an icon (or use the three-dot button in the column): Reload, Open in a Profile Tab — with the Profile’s Sign-In and Network, Mute, Notifications, Show Count, Always Connected, Connection…, Move Up, Move Down, Rename…, Delete…, and also Zoom, View: Like on a Phone (or View: Like on a Computer), and Camera and Microphone. Open in a Profile Tab opens not the page itself but its address as a regular tab: with the profile’s cookies and proxy; the shared page’s sign-in does not move there. Sound, notifications and the count are three separate switches: Mute silences the page and its sign-in window, but the count and notifications stay; without Notifications there are no banners, yet the page works and the count is kept; Show Count hides the number on the icon and in the column header. The column header has small Back, Forward and Reload buttons. Deleting erases the page’s sign-in and data on this Mac; nothing changes on the website itself.

**Signing in through another window.** If a website in a shared page opens a sign-in window of another service, Kaban shows it as a separate small window with the same cookies and the same connection as the page itself; a profile tab never gets it. The window closes by itself when the sign-in is done, or with <kbd>⌘W</kbd>. **Zoom** is per page and is remembered. **Page view.** The column is narrow, so shared pages and Telegram open **like on a phone**; the View menu item switches to Like on a Computer and back, and also sets the view for new pages (the same choice is in the add sheet). A website in the phone view gets a phone browser line and screen and reopens — the sign-in stays. Pages added before this update do not change their view on their own: such a page shows one line in the column header, “Pages now open as on a phone” — Accept or Keep the Old View (until you answer, the page stays like on a computer, so the website does not see another device with the same sign-in). Telegram’s device never changes: “like on a phone” keeps it in one column (the page is no wider than 600 points), “like on a computer” puts the list and the chat side by side once the column is wider than 600 points; the page does not reload. A “this profile only” page is seen by the website as the profile’s device by default; Phone View for it is turned on by hand — the website then sees a phone, not the profile’s device, like a second device of the same account; a sign-in window that such a website opens uses the profile’s device. **Camera and Microphone** shows what the page is allowed; Take Permissions Back also stops a capture in progress. The icon shows the website’s own icon instead of a letter once the website has provided it.

**Keys in the column** (after you clicked in a panel page): <kbd>⌘+</kbd> <kbd>⌘−</kbd> <kbd>⌘0</kbd> — zoom, <kbd>⌘R</kbd> — reload, <kbd>⌘F</kbd> — find in the page, <kbd>⌘[</kbd> <kbd>⌘]</kbd> — back and forward.

If the connection is changed before Kaban has noticed a sign-in while the page already holds sign-in data, Kaban asks: Keep Sign-In (the other side sees the same session from a new address) or Start Over (the data is erased, and the old address is not linked to the new one).

What not to expect: Google may refuse sign-in in an embedded window — that is its rule, not a Kaban error; Slack calls work only in Chrome and Firefox. Window Sync windows have no strip, and the column lies over the page there so that clicks match across windows; it also lies over the page in a narrow window.

[↑ Contents](#guide-index)

---

<a name="guide-notes"></a>

## Notes

Above the Web Panel icons there is a “Notes” icon. Click it and the notes column opens on the right; click again to close it. The same: View → “Notes”. A new note from anywhere in the window — <kbd>⌃⌘N</kbd>. <kbd>⌘K</kbd> has “Notes”, “New Note” and the notes themselves by title.

**The “Notes” section of the Control Center.** In the Control Center sidebar, under “Documents” and “Tables”, there is a “Notes” section — the same shared notes in two columns: cards on the left, the note itself on the right. In the window’s toolbar, to the right of the section name: a label picker (“All labels”), the archive button, “…” (import and export), the “Note” button with a plus sign (new note) and search by title and text (<kbd>⌘F</kbd>). A note has “Labels” (check an existing one, add a new one, remove), pin, a color label, “Make a Document” (the text moves to “Documents”, and the note can be brought back for two minutes), export to a file, “Move to Archive” and delete with “Undo”. An archived note disappears from lists and from <kbd>⌘K</kbd> but is not deleted: the archive button shows such notes and brings them back. A link in a note opened in the Control Center never opens by itself — Kaban asks which profile to open it in. Profile notes are not shown in the Control Center: they are visible only in windows of their profile.

**Whose notes.** The switch at the top: “Shared” notes are visible in every Kaban window, “This Profile” notes only in windows of this profile; they cannot be opened or found from another profile’s window. A private window has shared notes only. Right-click a note to move it from one section to the other.

**The list.** A card shows the title (the first line), the beginning of the text and the date. Right-click to pin it to the top, give it a color label, export or delete it. A deleted note can be brought back for two minutes with “Undo”; there is no trash. Search covers titles and the whole text.

**The editor.** A note is stored as plain Markdown text and is styled on screen right away: headings, **bold**, *italic*, <u>underline</u>, strikethrough, lists, numbering, checkboxes, quotes, code, links, a divider. Markup signs (`#`, `**`, <code>&#91; &#93;(…)</code>) are hidden until the cursor enters their line — there they are shown in gray and can be edited. A checkbox is toggled with a click. The first line of a note is its name and is shown large. Above the text there is a row of buttons: bold, italic, underline, strikethrough · list, numbering, checkboxes · the Text style menu, quote, code, link, divider. It offers Title, Heading, Subheading and Body (Body removes a heading, a list and a quote); a checkmark shows the style of the line with the cursor. Keys: <kbd>⌘B</kbd> bold, <kbd>⌘I</kbd> italic, <kbd>⌘U</kbd> underline, <kbd>⇧⌘X</kbd> strikethrough, <kbd>⌘K</kbd> link, <kbd>Tab</kbd> and <kbd>⇧Tab</kbd> — item nesting, <kbd>Enter</kbd> — next item (on an empty one — leave the list), <kbd>⌘Z</kbd> undo, <kbd>⌘F</kbd> find in the note. Saving is automatic; an empty new note is not kept. If writing to disk fails (no space, folder unavailable), the typed text stays in memory and a bar “Couldn’t save the note” appears above the list: “Try Saving Again” or “Save as File…”. A note you cleared completely is removed with an “Undo” toast (two minutes). The right-click menu in a note has no dictionary lookup, translation, “Share” or “Services” items, no opening a link in the system, no writing tools: text and addresses do not leave Kaban without your decision; spell checking runs on this Mac.

**From a page to a note.** Select text on a page → right-click → “To Note”. The text goes in as a quote, with the page title and address under it, tracking marks removed. If a note from the same section is open in the column, the text is appended to it and the toast names the note and the section; otherwise a new note appears (from a profile tab — in the notes of that profile; from a shared page or a private window — in the shared ones). Text is never appended to a shared note from a profile window. A link in a note opens as a tab of the same window by the usual link rules: with a clean address, and a website pinned to another profile opens in that profile. Text from a note can be copied or dragged into a field on a page.

**Import and export.** The three-dot button in the list header: “Import .md or .txt…” (or drag files onto the list; up to 200 files and 30 MB are taken at a time, Kaban tells you about the rest), “Export All Shared Notes…” or “Export All Notes of This Profile…” — as a folder where every note is a separate file named after its title. One note — “Export…” or drag the card to Finder. Existing files are never overwritten: a number is added to the name.

**What notes do not do.** A note never goes to the internet: a picture by address is neither shown nor requested — a caption link stands in its place. A locked Kaban shows no notes. Automation (scenarios, the synchronizer) does not read notes. Notes are not included in the database copy — save them with export. When a profile is deleted forever, Kaban asks about its notes: delete them with the profile (no trash) or keep them as shared; if even one note could not be moved, the profile is not deleted — Kaban shows which are left, and the move can be repeated. Do not keep passwords in notes: “Passwords” is the place for them. Limits: 200 thousand characters per note, 2000 notes per section.

**Labels and the archive.** A note can have up to 20 labels; a new note created while a label is selected above the list gets that label right away. An archived note is not shown in the list, in the window column or on Home, and its file stays where it is.

[↑ Contents](#guide-index)

---

<a name="guide-documents"></a>

## Documents

Open Document Trash to recover a document within 30 days, even after restarting Kaban. In a text document or spreadsheet, choose Version History and restore an earlier version as a copy. The current document stays intact. Kaban saves the previous version at most once every five minutes as you edit, up to 20 versions and 64 MiB per document.

Hub → “Documents” and “Tables”: texts, tables and files right in Kaban, with no network. These are two sidebar sections: “Documents” holds texts, PDFs and pictures, “Tables” holds tables; they are stored together and share one “Document Trash”, which opens from either section. The window bar has search and a button with the plus sign: “Document” (a new text) in “Documents”, “Table” (a new table) in “Tables”; the arrow next to it has “Open File…”, which takes a file from this Mac. You can also drag files into a section: an Excel or CSV table goes to “Tables” by itself, everything else goes to “Documents”. Open a document with a double-click or <kbd>↩</kbd>; right-click to rename, pin to top, save as a file or delete (you can “Undo” for two minutes). Everything is saved automatically.

**Tables and profiles.** Select profiles and choose “Add to Table” (right-click → “More”): you get a ledger where the name, stage, group, proxy and last opening come from the profiles by themselves, while expenses, income, due date and note are yours to fill in. A row of any table can be linked to a profile with a right-click; the dot by the row number opens the profile. Passwords, cookies and proxy addresses never get into the table.

**What opens.** For editing: .xlsx, .ods, .csv, .tsv as a table; .docx, .doc, .rtf, .rtfd, .odt, .txt, .md as text. View only: PDF, pictures, .xls, .pptx, Pages, Numbers and Keynote. Kaban takes a copy, your file does not change; if something was not carried over, it says so above the document.

**What does not open.** Web pages, emails, .svg and .webarchive: when shown, they contact websites on their own and would reveal your real address. Programs and archives do not open either. The reason is shown in the section, with a “Show in Finder” button. Kaban does not open links inside PDFs.

**Getting files out.** “Save As…” saves in another format or the original file unchanged; if the chosen format would lose something, Kaban asks. “Export All…” (above the list, on the right) puts all documents as files in a new folder. Documents are not included in the database backup. A locked Kaban does not show documents.

**Section view: As List or As Cards.** The switch is next to sorting, and your choice is remembered. A card shows a thumbnail of the real content: the first rows of a table, the beginning of a text, the first page of a PDF, the image itself; below it are the name, type and date, and a pin on a pinned document. Everything works as in the list: one click selects, a double-click or <kbd>↩</kbd> opens, <kbd>Delete</kbd> deletes (with Undo), the same right-click menu, the same search, filter and sorting. Thumbnails are built on this Mac, with no network; a locked Kaban doesn’t show them.

**An open table: where to find things.** There is one row of buttons above the table, in groups from left to right: undo and redo · cut, copy, paste · bold, italic, fill color, text color · align left, center, right · menus. **Format** — the value format, more or fewer decimal places, Restore Plain Look. **Formula** — Sum, Average, Count of numbers, Minimum, Maximum, an *if* condition, plus Fill down and Paste Values Only. **Sort &amp; Filter** — sorting by the column of the selected cell, Only rows like the selected cell, and Show all rows. **Structure** — inserting and deleting rows and columns, First Row Is a Header, freezing rows, fitting column width to content, a new sheet and deleting a sheet. Search is on the right. In a narrow window the clipboard buttons, fill and text color move into **More**; in the narrowest one sorting goes there too. Below the buttons is the formula bar with the cell address. At the bottom are the sheets and “+”, totals for the selection, and under them “Saved in Kaban” and the sheet number (when there is more than one sheet). The right-click menu and the Table menu work as before.

**Filter by column.** Right-click a cell, or use the Table menu → Filter by column C (with the column letter): a list of the column’s values with row counts and checkboxes. Hidden rows take no space, the numbers of the filtered rows are colored, the column letter gets a mark, and the bottom line says “Filter: 12 of 36 rows”. The filter works on one column and isn’t saved to the file. To bring everything back, choose Show all rows.

**Formula errors** are shown as `#DIV/0!`, `#REF!`, `#N/A`, `#NAME?`, `#VALUE!`, `#NUM!` — the same notation that is written to .xlsx and .csv files, so other apps understand them.

**An open text.** There are two rows of buttons above the text. Top: undo and redo · paragraph style · font · size · table, image (from a file on this Mac), link · Print… and search on the right (the same as <kbd>⌘F</kbd>). Bottom: bold, italic, underline, strikethrough (<kbd>⇧⌘X</kbd>), text color, highlighter · alignment · lists, decrease and increase indent · line spacing (1.0 / 1.15 / 1.5 / 2.0) and first-line indent. Both rows fit in a narrow window too. Among the paragraph styles is Title — a large bold centered line; in a Word file it is the real Title style. At the bottom are “Saved in Kaban” and “Words: … · Characters: …”; with a selection — the words and characters of the selection. The header of any document has the back arrow to the list, the name, and on the right Pin to Top, Duplicate and Save As….

[↑ Contents](#guide-index)

---

<a name="guide-mail"></a>

## Email

Hub → Email (under Workspace in the sidebar; on Home there is an Email block, and Add a mailbox under the + button). The section shows messages from your mailboxes next to your profiles: take a confirmation code, open a link from a message in the right profile, save a message. **Read only:** nothing changes on the server — messages are not deleted or marked as read; you can’t write or reply from Kaban. Messages from the last 30 days are loaded from Inbox and Spam; Kaban doesn’t download older ones. On this Mac messages are kept in Kaban’s data folder for 30 days.

**Add a mailbox.** Click Mailbox with the plus sign in the window bar (Add Mailbox in an empty section), enter the address and password, choose a profile — the mailbox will connect through its proxy — or No profile, then click Check and Add. For well-known services (Gmail, Yandex, Mail.ru, iCloud, Yahoo and others) Kaban fills in the server itself. Outlook and Hotmail can’t be connected yet: they need a different sign-in method. For many mailboxes at once use Add Mailboxes from a List… (the “…” button in the window bar): one per line, for example *address:password*; the pasted text isn’t saved anywhere.

**Gmail: you need an app password.** The regular Google account password won’t work: Google doesn’t accept it from mail apps. In the add-mailbox window open How to Get an App Password and follow the steps:

1. Turn on 2-Step Verification in your Google account: app passwords are not available without it.
2. Open the “App passwords” page with the button in the same window and sign in.
3. Enter any name, for example Kaban, and click “Create”.
4. Copy the 16-letter password and paste it into the Password field. Kaban removes the spaces itself.

If the server answers that access for mail apps is off, turn it on in Gmail settings: *See all settings → Forwarding and POP/IMAP → Enable IMAP*.

**Yandex: an app password too.** The regular Yandex password won’t work.

1. Open Yandex Mail settings with the Mail settings button in the add-mailbox window, go to the *Email clients* section and tick *From the imap.yandex.com server via IMAP* and *App passwords*.
2. Open the “App passwords” page with the button in the same window.
3. Click “Create an app password”, choose “Mail” and give it a name, for example Kaban.
4. Copy the password and paste it into the Password field.

**Another mailbox (IMAP).** If Kaban doesn’t know the service, it asks for the mail server — your mail provider’s help lists it as the *IMAP server*. Kaban connects only to port 993, encrypted. If the server doesn’t accept the sign-in, Kaban names the reason: an app password is needed, access for mail apps is off, the server didn’t accept the address or password, the server isn’t responding.

**Network path: through the profile’s proxy.** A mailbox connects through the proxy of its profile. If the profile’s proxy isn’t responding, the mailbox is on hold: it never connects directly. If the profile has no proxy, or the mailbox was added with No profile, the mailbox is saved but also stays on hold until you yourself tick “Allow direct connection from my network address” for it. With that option the mail server sees your real network address, not the proxy’s — turn it on only if this mailbox doesn’t need to be hidden. Images in a message aren’t loaded until you click Show Images; they take the same path as the mailbox. A link from a message opens only in a window of the mailbox’s profile, through its proxy; for a mailbox with no profile Kaban asks which profile to open it in. When you change or remove the profile’s proxy, Kaban drops the connections of its mailboxes at once and reopens them over the new path; mail never keeps going through the old address.

**Confirmation codes.** Kaban finds the code in a message and shows it in the list row, and in the open message as a large “Sign-in code” badge: the digits are grouped for easier reading, with a Copy button next to them. The code is copied without spaces; the <kbd>C</kbd> key does the same. Temporary mail has the same badge. Messages where a number isn’t a code (an order number, a discount, a lottery prize) get no badge. The Codes view collects messages with codes from the last hour — new ones appear as soon as they arrive. The Confirm address button opens the confirmation link.

**Views, checking, saving.** Above the list are the views All Messages, Unread, Important and Codes, and, if a mailbox isn’t working, Mailboxes with errors, with the reason and a Fix… button; next to them are Filters and With attachments; message search is in the window bar (<kbd>⌘F</kbd>), and so is Check. Kaban checks for new messages by itself every 10 minutes; in the mail settings you can choose 5, 10, 15 or 30 minutes or Manually only, and Check Now checks right away. Save… stores the message as an .eml file exactly as it arrived, attachments are saved from their own menu above the message, and several selected messages with Save to a Folder….

**Also worth knowing.** Mailbox passwords are kept in the Keychain. Email is not part of the backup: after restoring from a backup, add the mailboxes again. A locked Kaban doesn’t show email. Deleting a mailbox removes it, its password and the downloaded messages from this Mac; nothing changes on the server.

[↑ Contents](#guide-index)

---

<a name="guide-tempmail"></a>

## Temporary Mail

Hub → Temporary Mail (also under Workspace): an address for sign-ups and confirmation codes when you’d rather not give your own mailbox. The section is optional: until you open it, Kaban doesn’t contact the temporary mail server. If the section says “The Service Hasn’t Started Yet”, there is nothing to do: Kaban checks by itself the next time you open the section.

**Get an address.** At the top of the section you can choose the domain, tick “Own name” and type it (otherwise the server makes one up) and leave a note on what it’s for; then click Address with the plus sign in the window bar (Get Address in an empty section). For an existing address you can pick the profile it is for. New messages appear by themselves: while the section is open, Kaban checks the mail every 15 seconds. A code from a message is copied with one click; a link from a message opens with Open in Profile….

**Terms.** An address is yours for three months (90 days). Thirty days before the end of the term, Extend by 90 Days appears; an address whose term has ended can be brought back for a while with Restore for 90 Days — the days left for that are shown next to the address. An address doesn’t live longer than its domain is paid for: in that case the last day is shown next to the address and it can’t be extended further. A message is kept for up to 30 days and then erased.

**What is kept on the developer’s server (aff.top).** Your temporary addresses and their terms — an address is issued for up to 90 days and can be extended. Messages sent to these addresses — sender, subject and text, for up to 30 days; for a long message the server keeps only the beginning. Of attachments — only their names and sizes: the server doesn’t keep the attachments themselves, so they can’t be opened. When you get an address, the installation key, the domain and the name you asked for go to the server; the server sees that your addresses belong to one installation. It doesn’t ask for your name, an account or another email. The notes and the link between an address and a profile stay on this Mac.

**Network path: direct.** Temporary mail requests go from your network address, not through profile proxies. Our server sees that address — just as any website opened without a proxy does; the websites where you gave the temporary address don’t see it. The section itself and the privacy policy say the same.

**What not to expect.** Websites may refuse such an address or block it later — don’t use it for important accounts.

**Moving and deleting.** Use the Section Settings button. The Transfer Key is how the server recognizes your installation; without it the addresses can’t be moved to another Mac (Move Addresses from Another Mac). Don’t show the key to anyone: with it your messages can be read. Delete Everything and Forget Me erases your addresses and messages on the server, the files on this Mac and the key; this can’t be reversed, and accounts registered with these addresses are left without mail. Removing Kaban from the Mac doesn’t erase the addresses and messages on the server — click this button first; otherwise the messages are erased by themselves after 30 days, and the addresses when their term ends.

[↑ Contents](#guide-index)

---

<a name="guide-bookmarks"></a>

## Bookmarks: shared and per profile

Hub → Bookmarks &amp; History (under Profile Data in the sidebar). At the top you choose whose bookmarks to show: Shared or one profile’s. The section opens on Shared.

**Shared bookmarks and profile bookmarks.** Shared bookmarks are visible in every profile: in a profile window they are the Shared button, first in the favorites bar, and the Shared item at the end of the Bookmarks menu; they are also found in <kbd>⌘K</kbd> and in address bar suggestions. This tells websites nothing. A profile’s bookmarks are visible only in that profile’s windows. <kbd>⌘D</kbd> in a profile window puts the page into the profile’s favorites; the Make shared button on the bar that appears makes the bookmark shared.

**Folders.** The window bar has the Bookmark button with the plus sign (name, address, folder), the arrow next to it for New Folder…, and search; a row has Edit…, Move to Folder. With the mouse: drop a row on a folder to put it inside, or on a bookmark to place it before that bookmark; Move Up and Move Down (<kbd>⌥⌘↑</kbd>, <kbd>⌥⌘↓</kbd>) change the order too. Folders nest up to 8 levels deep, both in shared and in profile bookmarks. Search looks at names and addresses in all folders. A single bookmark is deleted right away, a folder or several rows — after a question; you can bring them back right after deleting: Edit → Undo (<kbd>⌘Z</kbd>).

**Make Shared and Copy to Profile….** Make Shared moves a profile bookmark into the shared ones, a folder together with its contents. Copy to Profile… puts a copy into the chosen profile’s bookmarks; copying again doesn’t create duplicates.

**Opening — only in a profile window.** The hub itself never opens websites. A double-click or <kbd>↩</kbd> opens a bookmark in a profile window, through its proxy: a profile bookmark in that profile, a shared one in the profile chosen in the “Open in:” list (the choice is remembered). Open in Profile… asks for the profile every time. A folder has Open All in Tabs: with more than ten bookmarks Kaban asks first, and it opens no more than 50 at once. If the profile’s proxy isn’t responding, the bookmark doesn’t open until the proxy works again. Website icons aren’t loaded in this section — the tile shows a letter: a request for an icon from the hub would bypass the proxy.

**Import and export.** The More menu in the section (or the File menu): Import Bookmarks from HTML… and Export Bookmarks to HTML… — for the set that is on screen right now. A profile’s file has no shared bookmarks, the shared file has only shared ones; bookmarks from a file imported while Shared is open are seen by every profile. Safari (File → Export → Bookmarks) and Chrome or Arc (Bookmark Manager → Export) produce such a file.

**“Show shared bookmarks in every profile”** is a switch in the More menu of Shared; it is normally on. If you turn it off, shared bookmarks are visible only in the profiles whose card has “Show Shared Bookmarks in This Profile” ticked; the line under Shared then reads “Visible in selected profiles”.

[↑ Contents](#guide-index)

---

<a name="guide-msg"></a>

## Messengers in a profile

WhatsApp, Telegram and other messengers of a profile are ordinary tabs. Kaban almost never puts them to sleep, and wakes a sleeping one by itself to check for new messages — see [What Kaban does on its own](#guide-auto). A website can show notifications, but only while its tab is open — see [Inbox and website notifications](#guide-inbox). In a profile with a proxy or masking, website background services are turned off (so a website can’t learn the real time zone), which means offline use and on-the-fly playback of some videos and files may not work in web messengers.

[↑ Contents](#guide-index)

---

<a name="guide-unread"></a>

## Unread counts

Many websites — messengers, mail, social networks — put the number of new messages in the tab title: “(3) Telegram”, “Inbox (4) — Mail”. Kaban shows that number as a badge on the tab and in the profile’s row in the Kaban Hub table, and the total for all profiles on its Dock icon. Nothing is added to the website: Kaban only reads the title. A sleeping tab shows the last known number. Private windows are not counted in the total. To turn it off: Settings → Notifications → “Show unread counts”.

[↑ Contents](#guide-index)

---

<a name="guide-inbox"></a>

## Inbox and website notifications

Kaban Hub → Inbox is one “what’s new” list for all profiles: profile, website, how many unread items, and when. The newest is on top; a click opens the profile window on the right tab. The list is built from open tabs: from the numbers in their titles and from website notifications. A website that shows no number but sent a notification is listed as “new” until you look at its tab. Private windows never appear in Inbox. The Inbox command is in Quick Open <kbd>⌘K</kbd> too.

A website can show macOS notifications — **only while its tab is open**. When a website asks for permission, Kaban asks in the tab: Allow or Deny. The answer is remembered for that website in that profile; you can change it under the shield in the address bar. After your first Allow, macOS itself asks once whether Kaban may show notifications. Kaban offers the permission only to websites with a protected address (https): a website opened over http can’t show notifications.

A notification shows the profile name and the website: “New message (website)”. The message text isn’t there, so nobody can read it off the Lock Screen. If you want the text, turn on Settings → Notifications → “Show message text in notifications”; it will then be visible in Notification Center and on the Lock Screen. If you’d rather not have the profile name on the Lock Screen either, turn off “Show the profile name in notifications” in the same place — the notification will say “Kaban” instead. Clicking a notification opens the profile window and the website’s tab. If you allowed a website to show notifications, Kaban puts its tab to sleep only when memory is critically low. To turn everything off, use “Show website notifications” in the same place.

What not to expect. Once you close the tab, that website’s notifications stop. Some websites show notifications only through a background service — those won’t come through. Whether your messenger’s notifications arrive depends on the website itself: try it on one profile first. If a website sends them too often, Kaban shows no more than five in ten seconds. The unread count on the tab and Inbox work either way.

[↑ Contents](#guide-index)

---

<a name="guide-quiet"></a>

## Do Not Disturb

Turn it on at the top right of Inbox, in the Window menu or in <kbd>⌘K</kbd>: for one hour, until morning, or every day at set hours (Change hours…). Websites show no notifications and background tabs stay silent, while new items collect in Inbox and unread counts keep updating as usual. It isn’t linked to Focus in macOS.

[↑ Contents](#guide-index)

---

<a name="guide-replies"></a>

## Quick replies and typing

Keep the phrases you use often in Quick Replies, for all profiles or just for one. Click a text field and press <kbd>⌃⌘R</kbd>, or choose a reply by right-clicking or in <kbd>⌘K</kbd>. To add or edit replies, choose Edit Quick Replies… in the same place. In the text, `{Hi|Hello}` gives a random option and `{name}` the profile name. A reply is inserted into the field but not sent.

Type from Clipboard (<kbd>⌃⌥⌘V</kbd>, Edit menu) enters text one character at a time. Press <kbd>Esc</kbd> to stop. Typing stops if the field changes. Use regular paste for text longer than 5,000 characters. Quick replies and this command are unavailable in password fields.

[↑ Contents](#guide-index)

---

<a name="guide-parked"></a>

## Close a profile and its tabs wait for you

Close a profile’s window any way you like — the red button, ■ or Close All Profile Windows — and its tabs come back the next time you open it. One tab loads; the rest sleep until you show them. This also works after you quit Kaban and for archived profiles. A link from another app opens next to the earlier tabs. Private windows are never remembered. If a page has text you typed but haven’t sent, Kaban asks before closing the window or quitting. If you want a clean slate every time, go to Settings → General → Start profiles with a clean window.

[↑ Contents](#guide-index)

---

<a name="guide-tabtools"></a>

## Tabs: one-click shortcuts

- **Paste and Go.** Copied an address? Right-click “+” to open it in a new tab, or the address bar to open it in the current one. If you copied words instead, Kaban searches for them. It never sends a copied password to a search engine.
- **Sound.** Right-click a tab → Mute Website: it goes quiet in every tab of the profile, including new ones. Can’t tell what’s playing? Press <kbd>⌘K</kbd> and choose Where’s the Sound or Mute Everywhere.
- **All tab addresses.** Right-click a tab → Copy All Tab Addresses puts every address in the window on the clipboard, one per line.
- **Clean link.** Copy Page Address (<kbd>⇧⌘C</kbd>), Copy All Tab Addresses, and Open in Profile remove the tag of the person who shared the link (`igsh` on Instagram, `si` on YouTube and Spotify, `fbclid`, and the like): websites use it to connect whoever sent a link with whoever opened it. The list of tags is short and tied to the website; nothing else in the address changes. To copy the address exactly as it is, hold <kbd>⌥</kbd> (<kbd>⌥⇧⌘C</kbd>).
- **Tab name.** Right-click a tab → Name Tab… to show your own name instead of the page title and tell identical dashboards apart. The name stays after a restart; a pinned tab shows the first letter of its name on the icon. Leave the field empty to bring the title back.
- **A pinned tab keeps its website.** Click a link to another website in it, and the link opens in a new tab next to it while the pinned page stays put. Signing in through a shared address (the website sends you to a sign-in page and back) happens in the tab itself.
- **Reload Every…** Right-click a tab → Reload Every…: 1, 5, 15, or 30 minutes; the tab shows ↻ in its name. If you’ve typed text on the page, it won’t reload until you send it. With traffic saving on, the page reloads no more than once every 15 minutes. A sleeping tab doesn’t reload, and a tab that reloads doesn’t go to sleep on its own. After you restart Kaban, choose the interval again.
- **Reopening a closed tab after a restart.** <kbd>⇧⌘T</kbd> and History → Recently Closed remember the last 50 tabs even after you quit Kaban. Private windows never get on this list; when you clear a profile’s history, its closed tabs are forgotten too.
- **Dock icon menu.** Right-click the Kaban icon in the Dock for pinned and recent profiles, Do Not Disturb, and Hide All Windows. When Kaban is locked, the menu lists no profiles; with “Hide profile name in windows” on, it shows no names.
- **Move to another window.** If a profile has several windows, right-click a tab → Move to Window. The page doesn’t reload, and the text you typed stays. You can’t move a tab to another profile’s window, because its sign-ins are different.
- **Pausing a download.** Click the downloads button in the toolbar (<kbd>⌥⌘L</kbd>), then pause and resume. Some websites can’t send a file from the middle; Kaban tells you when a download will start over. Downloads can’t be resumed after you quit, so Kaban asks first.
- **The downloads list after a restart.** The list stays: what was downloaded, in which profile, and where the file is. A download cut off by quitting is shown as interrupted: open the profile and click Retry Download to get the file again. Cancel, Clear List and quitting remove the unfinished part, so no broken file is left in Downloads under the real name; finished files stay. Downloads from private windows are not listed after a restart.
- **Downloads in profile folders.** Settings → General → Sort downloads into profile folders: a file goes to Downloads → Kaban → a folder named after the profile, so reports from different accounts don’t mix. With Hide profile name in windows on, the folder is named with the profile number. Files downloaded earlier stay where they are.

**What goes away with history and website data.** Clear History for the last hour, for today, or for all time also removes the profile’s recently closed tabs and the rows of its downloads list for the same period (the files stay). “Reload Every…” does not touch a page that is the answer to a submitted form — otherwise the form would be sent again; the ↻ mark on such a tab goes out until you move to another page. Stop All Automation also turns off “Reload Every…” in all tabs.

**While a file is downloading.** Downloads holds a “Kaban download …” folder with the unfinished file; when the file is complete it appears under its own name and the folder goes away. If another file took that name meanwhile, the finished one lands next to it as “… 2”: Kaban never overwrites or deletes a file it did not create. Cancel, Clear List and quitting remove only that folder. A finished file is moved only if the folder and the file in it are the very ones Kaban created; otherwise Kaban moves nothing and says so in the list. If the move fails (for example, Downloads is read-only), the downloads list says that the file is downloaded but was not moved and is in the “Kaban download …” folder, and Show in Finder leads to it. After a crash Kaban removes an empty folder itself at the next launch; if a partial file is left in it, the download is shown as interrupted and names the folder: Continue downloads the file again, Delete Partial File removes the partial file and the folder. Kaban deletes only what it created; unfinished data from a private window stays in its folder after a crash — delete it in Finder. A download from a shared side-panel page can be retried after a restart once that page is open. “Clear Data for This Website” also removes the website’s closed tabs from <kbd>⇧⌘T</kbd>.

[↑ Contents](#guide-index)

---

<a name="guide-websites"></a>

## Profile websites, links and the materials folder

Pin a tab (right-click → Pin Tab) and the website will wait for you on the left every time you open the profile. Pinned tabs are asleep when the profile opens and load when you show them. Close Tab in the tab’s menu closes it until the profile is next opened; Unpin Tab removes it from the set.

You can choose the set in advance: the “Profile websites” field in the card (General → Advanced) or in a template, for example `vk.com, web.telegram.org`. A profile file doesn’t carry this set to another Mac.

Links to a website from other apps can have a profile of their own. Check “Always open … in this profile” when Kaban asks for a profile, or add a rule in Settings → Websites, under “Links from other apps”. When a link opens by a rule, the window says so, and you can change the rule right there. Rules appear once you have at least two profiles; they don’t affect links inside pages.

Keep images and texts for your posts in the materials folder: File → Open Materials Folder. There is one for all profiles, in Downloads. When it has something in it, the file picker on websites opens right there.

[↑ Contents](#guide-index)

---

<a name="guide-robot"></a>

## Warm-Up and Window Sync

Warm-Up opens pages in a background profile window. Sites may store cookies. To test your own website, open Warm-Up in Kaban Hub, review the addresses and profiles, then press Start (<kbd>⌘↩</kbd>). Up to three profiles run at once. The button shows an estimated duration below it. See [Traffic saving](#guide-traffic).

Warm Up in the profile menu and in the selection bar starts right away at the normal pace. A “Warming up” line with a Stop button appears above the table. To choose websites and pace, use Warm Up with Options… or hold <kbd>⌥</kbd> while clicking Warm Up. For more than twenty profiles Kaban asks first, and it won’t start a profile that isn’t allowed to connect without a proxy.

In the run queue each profile shows how many websites actually opened: “opened 4 of 6, did not open: …”. If warm-up failed for some profiles, click Retry Failed — in the run queue or in the schedule’s row. A schedule’s result — how many profiles finished, how many failed and why — is kept after you quit and reopen Kaban. If you quit Kaban while a warm-up is running, it asks first. After you open Kaban again, a line about the unfinished warm-up with Continue and Do Not Continue appears above the profile table and in Warm-Up: the warm-up does not start by itself.

Kaban warms up a new profile with a proxy on its own: about half a minute after it is created, the profile visits eight popular websites of its proxy’s country. Progress is shown in the profile card and in the Warm-Up section, where you can also choose Pause or Don’t Warm Up the Rest (changed your mind? click Undo). Warm-up only goes through the profile’s proxy: if the proxy does not respond, the profile waits and tries again later, and never connects directly. A profile without a proxy warms up once it gets one. To turn this off, open Settings → Warm-Up → “Warm up new profiles”. Manual warm-up and schedules work as before.

Window Sync repeats the main window’s actions in the other windows. Select profiles in the Kaban Hub table and choose Sync Windows: Kaban tiles the windows and starts right away. A small panel floats above the windows: change the main window or press Stop there. The main window is marked ◉, repeating windows ◎. <kbd>⌃⇧⌘S</kbd> stops it. Sync pauses on password and payment fields.

In each window Kaban looks for the same button or field by its label, not by its place on the screen. If it isn’t there, nothing is clicked in that window. The panel shows “Repeated: N · missed: M” and names the windows that are out of step with the main one; such a window keeps a yellow frame until you open a new page. Actions inside a page embedded in another page aren’t repeated — the panel says so as soon as you go there.

To write something different in each window, place the cursor in a field of the main window and click Custom Text… in the panel. Paste a list, one line per window, or a single text with options in curly brackets: `{hi|hello}`; `{name}` inserts the profile name and `{number}` the window number. Check what goes where and click Insert in All. Text can’t be inserted into pages embedded in another page — Kaban will tell you so.

Tabs are repeated too: open, close or switch a tab in the main window and the others do the same. The Tabs menu in the panel has Open Address in All… and Close Extra Tabs in All. One by One repeats actions window after window, with a random pause; Interrupt stops what has started, while sync stays on.

A button with a different label, a different amount or in a different state is not pressed: a buy button for 100 and one for 200 are different buttons, and so are the subscribe and unsubscribe buttons. The panel says why an action missed: a different label, a different number in the label or a different state. A counter in brackets (3 or 5 items in the cart) and a page in another language do not stop the repeat. After Stop, a pause or locking Kaban nothing more is done, not even a click that has already started.

[↑ Contents](#guide-index)

---

<a name="guide-scenarios"></a>

## Scenarios: show it once and Kaban repeats it

See how it works in half a minute: Kaban Hub → Scenarios → Try an Example (later — How It Works). The example is a drawing: it doesn’t open or save anything. You’ll also find ready-made scenarios there: check you’re still signed in, sign in yourself in every profile, look through a page, visit several websites.

1. Choose Tools → Record Scenario or click the button in the section. If it isn’t clear which window to record, Kaban asks for a profile and opens its window.
2. Do everything as usual: open pages, click, type, choose from lists, check boxes, scroll. Click Done in the small panel.
3. Kaban Hub → Scenarios: check the steps. You can delete and move them, change text and addresses, and add a pause, Wait Until It Appears… or Stop and wait for a person. The “…” button in a step row has Skip If Missing — for a banner or survey that not every profile gets (the profile carries on, and the result says “steps skipped”) — and Wait Longer, for a slow website or proxy. In text you can use `{hello|hi}`, `{name}` and `{number}`.
4. Click Run…, select profiles (start with one), and click Run in Profiles. They run one at a time, each through its own proxy, with random pauses. At the end you get a result for each profile and a Select the Ones That Failed button; click a profile to see the step where it stopped. An archived or deleted profile stays in the results as “not started”. A scenario holds up to 300 steps.

The result survives restarting Kaban: under the scenario’s name you see when it ran and how many profiles passed, and the “Last run…” line opens the result for each profile. When a run ends, macOS shows a notification; with Do Not Disturb on, Kaban stays quiet and the result remains in the section.

**Stop All Automation** (<kbd>⌃⌘.</kbd>, the Tools menu, <kbd>⌘K</kbd>) stops the scenario, warm-up and window sync at once and tells you what was stopped. Warm-up of new profiles is paused — the message has a Resume New-Profile Warm-Up button; schedules run at their next time.

Kaban doesn’t record passwords, codes or card details: when it reaches them, it brings the window forward and waits for you to enter them yourself and click Continue. **Logins and other text are stored in the scenario as is**, not encrypted, so look through the steps and remove what you don’t need. If a different website opens than the one the step was recorded on, Kaban stops and asks.

What scenarios can’t do: act inside pages embedded in another page, upload files, drag, right-click or run on a schedule. When you reach an embedded page or choose a file while recording, Kaban adds a “Stop and wait for a person” step and says so in the recording panel right away; on replay it waits while you do it yourself. Arrow keys in a field with suggestions, the page’s own shortcuts and scrolling inside a block aren’t recorded — the panel tells you that at the same moment. A menu that a website opens on hover is opened by Kaban itself on replay. Clicks are made inside the page, not with a real mouse, so a website that checks for this may not respond. Scenarios aren’t recorded in a private window.

[↑ Contents](#guide-index)

---

<a name="guide-commands"></a>

## Kaban in the Shortcuts app and Spotlight

Open the Shortcuts app, create a shortcut and find Kaban in the list of apps. There are eleven actions: open a profile (with a website address if you like), open a group, create profiles from a template, find profiles, start warm-up, run a scenario, get a scenario’s result, stop all automation, check proxies, close all profile windows and hide Kaban. You can chain them, give them a keyboard shortcut and run them from Spotlight. Warm-up and scenarios start only for profiles with a proxy. There are no actions that delete anything.

Find Profiles picks them by group, tag and stage and passes the list to the next action — for example, Run Scenario. A scenario runs longer than the system waits for an answer, so the action replies right after it starts, and Scenario Result later tells you how many profiles passed and returns the ones that did not finish.

While Kaban is locked, only Hide Kaban works, and the lists show no profile names. But the Shortcuts app always shows the name of a profile already chosen in a saved shortcut.

[↑ Contents](#guide-index)

---

<a name="guide-fp"></a>

## Device

Open the profile card → Protection → Masking. In automatic mode, time zone and location settings depend on the proxy. The profile menu includes What Websites See. Only some values visible to sites can change. These settings do not guarantee anonymity.

The profile card shows one line: “Device matched automatically: Germany, Europe/Berlin”. If it doesn’t suit you, click Undo: the time zone and location go back, masking becomes Manual, and Kaban stops changing it. Changed your mind? Click Turn On Auto. Kaban never changes profiles with Manual masking or with masking turned off. With Manual masking the card warns you when settings contradict each other: the device screen is smaller than the profile window (then a website sees not the screen you set but one sized to the window), or the device language isn’t the one websites receive in requests.

Kaban doesn’t change a profile’s language: requests still carry your macOS language. The Mac model and screen of a profile stay the same too; you can change them under Advanced. The one exception is a private window opened from a profile with a proxy: there the language for page scripts follows the proxy’s country.

**Device settings and their limits**

- Masking covers the page, embedded pages and the website’s background scripts.
- Website background services (Service Workers) are turned off in profiles with a proxy or masking: values inside a service cannot be masked. Because of this, some websites don’t work offline, and a website shows notifications only while its tab is open.
- On websites with strict security rules (GitHub and YouTube, for example) background scripts see your Mac’s real time zone and language. On such a website the address bar shows an eye icon with a triangle — “Masking is partial on this website”. The proxy and the rest of masking keep working.
- The graphics card, fonts and drawings are the same for every profile on one Mac: masking adds noise to graphics and audio but doesn’t change the device itself.
- When a website asks for your location, Kaban asks in the tab. Once you allow it, the website gets the location from masking, not the real one. To change your decision, click the shield in the address bar → Location.

<a name="guide-strict"></a>

**Strict mode** is for a website you don’t trust (macOS 26.4 and later). Click the shield in the address bar → Extra protection → Strict mode. Calls, the camera, 3D graphics and background services are turned off on that website. Messengers and complex websites don’t work this way. The mode itself is visible to the website: ordinary visitors don’t use it, so Kaban never turns it on by itself. It doesn’t hide the time zone or language.

“Ask not to sell my data” is in the same place (macOS 27 and later): the website gets this request every time it loads something. It doesn’t have to comply, and few people send it, so the profile stands out a little more. It stays off until you turn it on.

[↑ Contents](#guide-index)

---

<a name="guide-proxy"></a>

## Proxies

Kaban Hub → Proxies (<kbd>⌥⌘P</kbd>): paste proxy lines in any format and click Check All. Give a profile its proxy right when you create it (paste the line in New Profile) or later in its card: Change → Add Proxy…. New proxies are checked automatically. Paste lines in any form, even mixed: `host:port:login:password`, `login:password@host:port`, separated by spaces, commas or semicolons, with the type in front (“SOCKS5”) or without it. If the type is not given, the check tries HTTP, SOCKS5 and HTTPS and saves the one that answered — the proxy row then shows “type detected: HTTP”. If you named HTTPS and the secure connection to the proxy failed, Kaban tries HTTP and SOCKS5 once: with these types the login and password travel to the proxy unencrypted. Lines that could not be read are listed separately, with the login and password hidden. You can stop a check with the Stop button next to the progress bar; a deleted proxy stops being checked at once. A long list — hundreds of lines — is added and checked in portions: the window stays responsive and you see progress such as “Adding: 150 of 600”.

One proxy for several profiles. If you give a profile a proxy that another profile already has, Kaban warns you: “This proxy is already used by profile “X” — a shared address can link the accounts”. Next to it is the Use a Free One button: it assigns a working proxy that nobody else has — first one from the same country and with the same Project label. If only a proxy from another country or another project is left, the button itself says so, for example “Use a Free One: 🇩🇪 Germany”. If you gave a taken proxy to several profiles at once, the button is called One for Each — every profile gets its own free proxy. It is a warning, not a ban: you can keep the shared proxy.

A profile with a proxy never connects directly. Before opening a profile, Kaban checks its proxy automatically. If the proxy is not responding or was deleted, pages don’t open: the tab shows the “Proxy isn’t working” page and offers Replace with a Free One, Choose Another…, Check Again or — only if you decide so — Open Without Proxy…. After a replacement the profile card keeps a “Proxy replaced” line with an Undo button. When Kaban starts, windows of profiles whose proxy is not responding stay closed — one line above the profile table tells you about them.

**The “Proxy isn’t working” page.** A profile tab shows it instead of the website when the proxy isn’t responding: the website was not opened directly, because the profile never bypasses its proxy. The tab carries the same title. The page has the buttons Check Again, Replace with a Free One, Choose Another…, Change Address (if the proxy has an address change link), Edit… (when the cause is the proxy’s login, password, type or address) and Open Without Proxy…. The last one is only your decision: Kaban asks once more, because websites will see this Mac’s real address and the profile stays without a proxy until you assign one again. While the proxy is being checked the page says “Checking the proxy…”; if the profile’s proxy was deleted — “The profile has no proxy”; if there is no network — “No internet connection”. As soon as the proxy responds, pages open. A website page loaded before the proxy failed stays on screen, but any navigation from it leads to “Proxy isn’t working”.

A mobile proxy: change its address with one button. Mobile proxy providers give you a link that makes the proxy get a new address. Enter it in the proxy card, in the Address Change Link field. The “Proxy isn’t working” page and the error page then get a Change Address and Retry button, and the bar at the top of the window gets Change Address. Kaban asks the provider for a new address, keeps checking the proxy for up to 45 seconds, shows the result — “Proxy address changed: old → new” — and reloads the page itself. If the provider didn’t change the address or asks you to wait, Kaban says exactly that. You can change the address no more than once every 30 seconds.

The request to that link goes directly, from this Mac’s real address, bypassing the proxy: at that moment the proxy isn’t responding. Ask the provider for a link that starts with https: with an http link, the key in it and your Mac’s address are visible on the network on the way to the provider. Kaban doesn’t open links that point to this Mac or your home network. The provider learns nothing new — it sees this address every time you connect to the proxy anyway; the request carries no cookies, no profile name and no open pages. It is sent only when you click the button: a website can’t trigger an address change. The profile itself still never connects directly.

<a name="guide-direct"></a>

One website without the proxy. If a website doesn’t work through the proxy, click the shield in the address bar → “Open without the proxy”. Kaban asks once more: this website and its subdomains will see **your Mac’s real address** and will be able to link the profile to it. This website’s buttons, images and embeds on other websites’ pages will connect directly too, and its name will be looked up through your Mac’s regular name service. The profile’s other websites still go through the proxy. While such a website is open, there is an orange icon next to the profile badge. To go back, click Use Proxy Again in the profile card, on the Protection tab. Private windows don’t have this.

Latency: up to 1.5 s is green (normal for residential proxies), up to 3 s orange, slower is red.

[↑ Contents](#guide-index)

---

<a name="guide-traffic"></a>

## Traffic saving: no images or video

If you pay for proxy traffic, open the profile card → Protection and turn on Don’t Load Images and Video under the proxy picker. Images and video files are no longer requested from the network, and video doesn’t start by itself. The page’s text and styling and the website’s own features stay as they were. The setting takes effect the next time a page loads. A profile template has it too, so new profiles made from the template get it right away. It doesn’t apply to private windows.

While traffic saving is on, the address bar shows a leaf icon. Click it for Show Images and Video on This Page (until you leave the website), Always Show on (website), or Turn Off Traffic Saving in This Profile.

Sites can tell that images did not load. Some sites deliver video in chunks. In that case Kaban prevents autoplay, but clicking the video still uses data. Visit counters continue to work.

Warm-Up loads images and video by default. To reduce data use, open Settings → Warm-Up → Warm up without images and video.

[↑ Contents](#guide-index)

---

<a name="guide-batch"></a>

## Many profiles at once

1. Kaban Hub → Proxies: paste your proxy list and click Check All.
2. Kaban Hub → Profiles → the arrow next to + → Create Several….
3. Paste your proxy list, one line per profile. Or choose From the Proxy List and select the ones you need: each profile gets its own.
4. Under Advanced you can set how names start, the group and tags.
5. Click Create N. Kaban sets the time zone and location once the proxy is checked, and warms up the new profiles one after another.

You can create up to 5,000 profiles at a time: a large batch is created in portions, and you see the progress in the sheet. You can create them all at once, but Kaban opens [no more than 150 profiles per launch](#guide-limit).

[↑ Contents](#guide-index)

---

<a name="guide-accounts"></a>

## Paste an account list

If your accounts come as a list, add them all in one go. Kaban Hub → Profiles → the arrow next to + → Paste Account List… (the command is in <kbd>⌘K</kbd> too). Copy the list and click Paste from Clipboard — or open a .txt file with From File….

One line is one account, for example `login:password:email:email password`. A line can hold the login, password, email, email password, setup key for sign-in codes, cookies, proxy, phone, website and a note — in any order. The separator is a colon, a semicolon, a vertical bar | or a tab: Kaban detects it on its own. It also makes a first guess at what each column means; you can correct it in the menu above the column. If your passwords contain colons, use a list with a different separator.

Before anything is added you see a table: each line says what will happen to it — “will be added: website, sign-in codes, cookies, proxy” or “skipped” with the reason, for example that the cookies weren’t recognized or it isn’t clear which website the password is for. Duplicates — the same website and login higher up in the list, or already in another profile’s Passwords — are skipped while “Skip duplicates” is on. For cookies, the table says right away whether the sign-in is still valid; a Cookie header line has no lifetime, so it says “lifetime unknown”. Only the email, phone, website and proxy address are shown openly. Passwords, setup keys, the Skip and Note columns, and a login that doesn’t look like an email or a phone number are shown as dots; click a cell to reveal it. With “Hide logins” turned on, emails and logins look like “a•••@mail.com”.

Each line becomes a profile: an entry in Passwords (password, setup key for sign-in codes, email, phone, note), cookies, and the proxy from the line. Set how names start, the group and tags in the same sheet. Up to 5,000 lines and no more than 8 MB of text at a time; a line longer than 512 KB is skipped. If the proxy from a line couldn’t be saved, the profile is created locked — proxy-only with no proxy: it won’t go online until you assign a proxy yourself; the summary lists those lines. After adding, the line “Accounts added: 97” appears with an Undo button: it removes the whole batch, except profiles you have already opened — together with their passwords, setup keys for sign-in codes and cookies, and they can’t be brought back. With <kbd>⌘Z</kbd> Kaban asks first, and after ten minutes this undo leaves <kbd>⌘Z</kbd> — delete unwanted profiles the usual way then. Kaban doesn’t keep the pasted list itself: close the sheet and it is gone.

Cookies from the list are written right away, and every such profile counts as opened since launch. If there are more accounts with cookies than are left before [the limit of 150](#guide-limit), Kaban warns you in advance and adds as many as are left; it doesn’t add the remaining lines with cookies at all and lists their numbers in the summary. Restart Kaban and add those lines again. Kaban keeps cookies that have no expiry for a year — otherwise they would be gone before the profile is first opened.

[↑ Contents](#guide-index)

---

<a name="guide-cookies"></a>

## Cookies: are they still valid?

When you paste cookies in the Cookies section of Kaban Hub, Kaban shows a summary under the field right away, before anything is saved: “34 cookies · facebook.com, instagram.com · valid until 12.03.2027 · expired 3”. For well-known websites — Facebook, Instagram, X, LinkedIn, TikTok, VK, Yandex, Google and a few more — it looks at the sign-in cookies specifically and is more precise: “signed in until …”, “sign-in expired …” or “no sign-in cookies for facebook.com”. That is the lifetime of the cookie itself: a website may end the sign-in sooner. A Cookie header line carries no lifetimes at all, so for it Kaban says “lifetime unknown: a Cookie header line doesn’t carry it” — only the website can tell whether the sign-in still works. Kaban saves such cookies for a year, otherwise they wouldn’t survive quitting Kaban. If every cookie has expired, the Import button is turned off. After saving, the same line shows how many cookies were accepted.

Kaban accepts cookies as JSON, Netscape, a Cookie header line, Set-Cookie lines, and any of these in Base64 — it recognizes the kind on its own. A Cookie header line needs a website: for well-known services Kaban works it out itself — from two or more cookie names, fills in the Website field and asks you to check it; for others it asks in the Website field. Cookies from a Cookie header line are saved with the Secure flag, so they are never sent to an unprotected address. “These Are Not Cookies” means the pasted text doesn’t look like any of the kinds; an example of each is shown below it.

The profile card has a line such as “1,284 cookies from 37 websites” — click it to open that profile’s cookies. The number is updated when you open the profile’s Cookies section or import cookies; a profile whose cookies haven’t been counted yet has no such line.

When you close a profile’s last window, Kaban notes when its sign-ins to well-known websites expire. Three days before that, the profile card says “Facebook sign-in expires in 3 days”; if the sign-in is gone, it says “No longer signed in to Facebook”, and the profile appears under Needs Attention. If you signed out yourself, click the cross next to the line. Kaban doesn’t go online for this and doesn’t keep the cookies, only the website and the date. It doesn’t track the Personal profile or sign-ins that last less than a week.

[↑ Contents](#guide-index)

---

<a name="guide-deal"></a>

## Assign proxies to many profiles at once

### Before applying a batch

Check the list of profiles and the proposed proxy for each row. When an open profile keeps a proxy, another assignment may also be skipped to avoid a conflict. Removing a proxy from an open or waiting profile asks for confirmation before a direct connection. Cancel to keep the entire selection unchanged.

1. Kaban Hub → Proxies → Assign to Profiles…. Select profiles on the left: No proxy selects everyone without one. Select proxies on the right.
2. Choose “How to assign”: In Order, One for Several Profiles or Random. The new proxy is shown in each profile’s row before you click anything.
3. Checkboxes: “Free proxies only”, “Skip profiles that already have a proxy” and “Keep each profile’s country” — a profile that used Germany only gets a German proxy. Who misses out, and which countries are short, is shown before you click.
4. Click Assign. Changed your mind? Click Undo or press <kbd>⌘Z</kbd>.

Open profiles keep their proxy unless you check “Change proxies for open profiles too”: their tabs will reload, and websites will see the address change mid-session.

Faster: copy the proxy lines, select profiles in the table and press <kbd>⌘V</kbd> — Kaban shows who gets what and asks first. You can also paste one proxy line into quick search <kbd>⌘K</kbd>: Add Proxy, or add and assign it to this window’s profile.

Payment date: in Proxies, right-click one or more proxies → Paid Until…. Three days before, profiles using them appear in Needs Attention.

[↑ Contents](#guide-index)

---

<a name="guide-replace"></a>

## Replace proxies that don’t respond

1. Kaban Hub → Proxies → Check All. Proxies that don’t respond have a red dot. If few working ones are free, add fresh proxies with Add Proxy — they are checked automatically.
2. Kaban Hub → Profiles: select the profiles, right-click → Proxies → Replace Proxies That Don’t Respond…. Kaban picks a free working proxy for each profile and shows what will change.
3. Click Replace. Profiles whose proxy responds stay as they are; open profiles will reload.

**If you delete a proxy that profiles use.** Kaban tells you how many profiles will be left without a proxy and offers Assign Free Proxies (each gets its own free working proxy; if there aren’t enough, Kaban assigns as many as it has), Choose Later, or Cancel. Such profiles never connect directly: the table marks them Proxy Missing, and a line above the table says “Profiles without a proxy: N” with the Assign Free Ones and Show buttons. <kbd>⌘Z</kbd> undoes both the deletion and the assignment.

[↑ Contents](#guide-index)

---

<a name="guide-move"></a>

## Move a profile to another Mac

1. In the Kaban Hub table, right-click the profile → Transfer Profile….
2. To have the proxy work right away on the new Mac, check Include proxy passwords. Without it the proxy moves without its password and you’ll need to enter it again.
3. To have your website sign-ins on the new Mac too, check “With website passwords and sign-in codes”. The file then holds whole Passwords entries: website passwords, setup keys for sign-in codes, backup codes, emails, phones and notes. The checkbox works only together with password encryption, and it is off every time. Before saving such a file, Kaban asks for Touch ID or this Mac’s password: without your confirmation the file isn’t written.
4. Leave “Encrypt the file with a password” checked and set a password — at least 8 characters, better 12 or more (the Suggest a Password button makes one up, and Copy Password puts it on the clipboard — on this Mac only). Several profiles are encrypted with one password. The password can’t be recovered: if you forget it, the file won’t open.
5. Save the `.kabanprofile` file and copy it to the other Mac; send the password separately. Without a password the file holds sign-in cookies in the open: uncheck the box only if you understand that.
6. On the other Mac: double-click the file, or Kaban Hub → Profiles → the arrow next to + → Add from File…, then enter the password.

What moves: name, icon, color, stage, reminders, note, tags, device, leak protection, proxy, bookmarks and cookies. Saved website passwords and sign-in codes move only if you check “With website passwords and sign-in codes”. What doesn’t move: history, other website data (besides cookies), the group and the profile log.

In Transfer Profiles… you can also save profiles as a CSV table. Its last column is Accounts: how many sign-ins the profile has and on which websites, for example “3: tiktok.com, instagram.com”. The table holds no user names and no website passwords — except a login that the account list wrote into the profile note for an account that came as “cookies without a password”: the note does go into the table.

[↑ Contents](#guide-index)

---

<a name="guide-import"></a>

## Move from another browser

1. Kaban Hub → Profiles → the arrow next to + → Add from File…. It accepts JSON files with GoLogin, Octo Browser, Vision and MoreLogin profiles, and CSV and Excel (.xlsx) tables, including AdsPower and Dolphin Anty exports. Kaban detects whose file it is.
2. Check the columns: the recognized ones are already chosen, the rest you can set by hand. Below you see how many profiles will be added, which rows are skipped and why.
3. Profiles whose name you already have are skipped. If these are different profiles with the same names, uncheck “Skip profiles that already exist”.
4. Click Add Profiles.

What moves: name, note, tags, group, proxy, cookies and start page. User-Agent, screen size and the rest of the device don’t move — Kaban picks the device itself. A “To Note” column is added to the profile’s note. The stage comes from the Stage column, or from Status in older tables. If a profile had a proxy but the file doesn’t include it, the profile is created locked: it won’t go online until you assign a proxy.

An Octo Browser export file and a Multilogin .zip archive are encrypted, and only those apps can read them: move such profiles with a table. Save an old .xls or a password-protected Excel table as .xlsx or CSV first.

[↑ Contents](#guide-index)

---

<a name="guide-backup"></a>

## Backing up Kaban data and restoring it

To recover one profile, choose Restore from Backup, select the file and find the profile. Confirm to create a new profile with its original appearance, note, device and protection settings. Passwords, cookies, proxies, groups, bookmarks and history are excluded. Configure the connection before opening the profile. Database backups exclude documents, notes and mail.

### Where to find your files

In Finder, press **⇧⌘G**. For a build from this repository, enter `~/Library/Containers/com.github.affpapa.kaban/Data/Library/Application Support/Kaban/`. The original app uses `app.kaban.browser` and the test build uses `app.kaban.browser.dev`. The container depends on the build. Quit the app before copying files.

| Location | Contents |
|---|---|
| `kaban.sqlite` | Profiles, groups, bookmarks, history, settings and proxy metadata |
| `Documents/shared` | Working copies of text documents and spreadsheets |
| `Notes/shared` and `Notes/profiles` | Markdown files and their labels, colors and pin state |
| `Mail` and `TempMail` | Local mail data and cached messages |
| `Backups` | Scheduled database backups |
| macOS Keychain | Site, mailbox and proxy passwords |
| WebKit | Cookies and website data by profile |

**Before changing Macs**, export documents and notes separately. Use the profile transfer command for cookies. Store your encrypted backup outside the Mac and keep its password separately. Temporary addresses and incoming messages also live on the temporary mail service.

A backup is a file with your Kaban profiles and settings. Settings → Backup → Back Up Now… (or <kbd>⌘K</kbd> → Back Up Kaban Data…). Choose where to save the file and set a password. The password can’t be recovered: if you forget it, the backup won’t open. Before saving a backup, Kaban asks for Touch ID or this Mac’s password: a backup holds all website and proxy passwords and setup keys for sign-in codes. The same applies when you set, change or remove the Password for Scheduled Backups. A password made only of digits is not accepted for a backup.

A backup holds profiles, proxies, groups, tags, stages, reminders, templates, Passwords entries, bookmarks, history and settings. A backup you make with the button always has a password, and it also holds website and proxy passwords, setup keys for sign-in codes and backup codes. **Cookies and website data are not part of a backup.** On this Mac they stay where they are; on another Mac, profiles from a backup arrive without their website sign-ins. Sign-ins travel in a profile file — see [Move a profile to another Mac](#guide-move).

Turn on daily or weekly backups. Kaban stores them internally by default. To use a different drive, set a scheduled backup password and choose a folder. Keep the password in a safe place. If a drive is unavailable, reconnect it and check the backup status. Remove old files from the chosen folder manually. Internal backups without a password exclude website and proxy passwords.

Restore from Backup… is in the same settings and in <kbd>⌘K</kbd>. Choose the file and enter the password: Kaban shows what the backup holds and what is in the app now. Before replacing your data, it asks for Touch ID or this Mac’s password. Protection settings are not taken from the backup: Kaban Lock, Touch ID for passwords, “Hide logins”, what notifications show and the backup schedule stay as they are on this Mac now. If Kaban quits in the middle of a replacement, on the next launch it finishes it or puts everything back — and tells you which. If Kaban doesn’t restart within 15 minutes, the replacement is not carried out: restore from the backup again. After Replace and Restart it saves a backup of the current state on its own, quits, replaces the data and opens again; if it doesn’t open by itself, open it. Profiles, proxies, Passwords entries, bookmarks, history and settings become what they were in the backup; cookies and website data aren’t touched. If the password is wrong, the file is damaged or the replacement fails, all your data stays as it was, and Kaban tells you so.

A backup also keeps profiles you deleted after it was made: names, notes, logins, history. To get rid of them for good, delete the old backups.

[↑ Contents](#guide-index)

---

<a name="guide-lock"></a>

## Kaban Lock and Hide All Windows

The lock keeps Kaban closed to someone who happens to be at your Mac. Settings → Protection → Kaban Lock. You can turn it on or off only after confirming it’s you, with Touch ID or this Mac’s password. If the Mac has no login password, the lock can’t be turned on.

Kaban locks when it starts, when you choose Lock Kaban in the Kaban menu (<kbd>⌃⌘L</kbd>), after a period of inactivity — you pick it in the same place, from a minute to an hour, or Never — and also when the screen locks, the screen saver starts, the Mac sleeps or the user is switched. A locked Kaban takes all its windows off the screen — Kaban Hub, profile windows, passwords, messengers — and shows a single “Kaban Is Locked” window with no profile or website names. To unlock, click Unlock or the Kaban icon in the Dock, then use Touch ID or this Mac’s password. The windows come back as they were.

A locked Kaban keeps working: pages load, warm-up and proxy checks go on, websites send notifications — but a notification from a locked Kaban shows neither the profile name nor the message text. A link from another app or a click on a notification opens once you unlock Kaban.

Hide All Windows (Kaban menu, <kbd>⌃⌘H</kbd> or <kbd>⌘K</kbd>) is for the moment someone walks up: the windows vanish at once and tab sound is muted. To bring them back, click the Kaban icon in the Dock. If the lock is on, Hide All Windows locks Kaban as well.

**The lock is a curtain against prying eyes, not encryption.** It doesn’t encrypt Kaban’s data on disk: that is protected by your Mac’s login password and FileVault (System Settings → Privacy &amp; Security). The lock doesn’t hide the profile name in a website notification either — for that, turn off “Show the profile name in notifications”.

[↑ Contents](#guide-index)

---

<a name="guide-auto"></a>

## What Kaban does on its own

- Checks proxies: new ones right away, a profile’s proxy before its window opens.
- Sets the time zone and location from the proxy for profiles with Auto masking.
- Warms up new profiles that have a proxy.
- Makes scheduled backups — if you turned them on — and locks after inactivity if the lock is on.
- Puts background tabs to sleep after 30 minutes, sooner when memory is low. A sleeping tab wakes up when you click it, and the page loads again. These never sleep: pinned tabs (right-click a tab → Pin Tab), tabs playing audio or video or in a call, and tabs with unsent text. Tabs with messengers and with websites you allowed to show notifications go to sleep only if memory is critically low and you haven’t opened them for three hours. There is no switch for sleep — pin the tab you need.
- Wakes sleeping messengers: every 15 minutes it briefly loads such a tab, updates the unread count and puts it back to sleep. With traffic saving on it does so once an hour; with many such tabs, less often. It doesn’t wake them while Kaban is locked, the proxy isn’t responding, the battery is nearly empty or the Mac is saving power.
- Cleans up once a day: website data and passwords left over from deleted profiles, and warm-up logs older than 30 days. Data of existing profiles is never touched. This cleanup can’t be undone; what was removed is shown in Settings → Advanced.
- With + and <kbd>⌘N</kbd> it creates a profile like the previous one: if that one had a proxy, the new profile gets a free working proxy from the same country. The card shows a “Proxy picked automatically” line with an Undo button.

Kaban reports proxy checks, device and proxy matching, and warm-up in one line — in the profile card, in the Warm-Up section or above the profile table. Where the change can be reversed, there is an Undo button next to it; such a line stays for 30 days. Tab sleep has no line: a sleeping tab looks paler in the tab bar. The cleanup line is in Settings → Advanced.

[↑ Contents](#guide-index)

---

<a name="guide-limit"></a>

## The limit: 150 profiles per launch

WebKit, the engine Kaban runs on (the same one as in Safari), reliably serves about 170 different profiles in one launch of the app. Beyond that, new profiles still open, but websites in them may not keep sign-ins, and downloads stop saving in all profiles. So after 150 different profiles have been opened since launch, Kaban shows the line “More than 150 profiles opened since launch…” and pauses warm-up of new profiles. Ahead of time, once a hundred profiles are open, the Kaban Hub sidebar shows the counter “Opened since launch: 120 of 150” (from 120 on, with a warning icon) and a Restart Kaban button: the app quits and opens again, profile windows and tabs come back, and the count starts from zero. Private windows don’t come back. If Kaban doesn’t open by itself, open it — the windows come back. The Quit Kaban button in the line itself only closes the app: open it again yourself — the count starts from zero, and your windows come back if “Open windows and tabs from last session” is on in Settings. Profiles that are already open keep working as usual. Kaban Hub can hold any number of profiles: only those opened or warmed up since launch are counted. Kaban warms up a large batch in portions: with no profile windows open, the count resets by itself in a few minutes and warm-up goes on; with windows open, it continues after you restart Kaban.

[↑ Contents](#guide-index)

---

<a name="guide-video"></a>

## Video in Separate Window

Open a page with a video and choose View → Video in Separate Window (<kbd>⌃⌘V</kbd>) — or right-click the tab or the video itself. The video moves into a small window that stays on top of all windows and on every desktop. You can drag and resize it. Hover over it to see the buttons: close, return to tab, pause. It is the very same page in the same profile: same proxy, same sign-ins, and the video does not start over. While the video is in a separate window, the tab shows a “Return Here” button in its place. Only one video window is open at a time. Closing the tab or the profile window closes the video window too.

[↑ Contents](#guide-index)

---

<a name="guide-faq"></a>

## What to do if…

- **A website is broken or shows old content.** Click the shield in the address bar → Clear Website Cache, Keep Sign-Ins. The page reloads and you stay signed in. For the whole profile, press <kbd>⌘K</kbd> and choose Clear Profile Cache, Keep Sign-Ins. Erase this website’s data only as a last resort: that removes the sign-in too.
- **The proxy is not responding.** Click the red proxy in the table, or the profile badge in the window: you’ll see the reason, what to do, Check Again, Replace with a Free One and Copy for Provider — time, reason and address, without the login or password. The page itself has Replace with a Free One (when there is a free proxy), Choose Another… and Check Again; a mobile proxy with an address change link also has Change Address and Retry. The profile won’t connect directly unless you choose Open Without Proxy… yourself in the bar at the top of the window.
- **A website doesn’t keep you signed in.** Check for the line “More than 150 profiles opened since launch…” — if it is there, quit Kaban and open it again. A private window never keeps sign-ins.
- **A tab went to sleep.** Click it and the page loads again. To keep a tab awake, pin it.
- **A scenario stopped.** The reason is in the results: most often the page didn’t have the right button or a different website opened. See [Scenarios](#guide-scenarios).
- **A messenger in a tab doesn’t fully work.** See Messengers: website background services are off in a profile with a proxy.
- **A website notification didn’t arrive.** Check three things: the website’s tab is open; the website is allowed to show notifications (the shield in the address bar); macOS lets Kaban show notifications (if it doesn’t, Settings → Notifications has a line about it with an Open Settings… button). You can see what’s new in your profiles without notifications as well: Kaban Hub → Inbox.
- **A website shows no images.** The profile has Don’t Load Images and Video turned on: click the leaf icon in the address bar — see [Traffic saving](#guide-traffic).
- **Profiles or settings are gone.** If you have a backup: Settings → Backup → Restore from Backup… — see [Backing up Kaban data](#guide-backup).
- **You want to go back to version 1.0.** Better not. Version 1.0 knows nothing about account details: when it saves a sign-in, it erases the email, phone and note of the Passwords entry, and there is nowhere to get them back from.
- **You changed the wrong profiles.** Click Undo or press <kbd>⌘Z</kbd> in Kaban Hub — see [A mistake across many profiles](#guide-undo).
- **A profile has a yellow or red dot.** Hover over it to read the reason. To fix all such profiles at once, open [Needs Attention](#guide-health) in the Kaban Hub sidebar.

[↑ Contents](#guide-index)
