# OpenJournal

A private journal for two people, for Mac. Every entry is a plain Markdown file in a
folder you choose, so your journal is readable without the app.

[Download for Mac](https://www.open-journal.app) (macOS 14 or later, Apple silicon and Intel)

iOS coming soon, currently testing.

## How it works

- **Your folder, your files.** Entries are `.md` files with YAML front matter, stored in
  dated folders with their photos, videos and audio beside them. Deleting the app loses nothing.
- **Shared by syncing the folder.** Put it in a shared iCloud Drive folder (or use
  Syncthing) and you both see each other's entries.
- **Private.** No accounts, analytics or servers. The app never uploads anything. The Mac
  app's only network use is checking open-journal.app for updates.

```
Journal/
  2026/11/25/2026-11-25-sam.md
  2026/11/25/IMG_1234.jpg
  Archive/                      ← archived entries
```

```yaml
---
title: Thanksgiving prep
author: Sam
created: 2026-11-25T22:29:00-05:00
updated: 2026-11-25T22:41:00-05:00
tags: [family, food]
status: published
---

Body in Markdown. Images: ![](IMG_1234.jpg)
```

## Building

Open `OpenJournal.xcodeproj` in a current version of Xcode and run the `OpenJournal` (Mac) or
`OpenJournal iOS` scheme. Swift packages download on the first build. The Mac app and the
iOS Simulator need no Apple developer account; to run on a device, set your own team and
bundle identifier.

| Folder | Contents |
| --- | --- |
| `Shared/` | Entries, front matter, file storage, Markdown rendering |
| `OpenJournal Mac/` | Mac interface and updates |
| `OpenJournal iOS/` | iOS interface (in testing) |
| `Scripts/` | Signing, notarizing and releasing the Mac app |

## License

The code is released under the [MIT License](LICENSE). It uses
[swift-markdown](https://github.com/apple/swift-markdown) and
[Sparkle](https://github.com/sparkle-project/Sparkle).

### Name and identity

The OpenJournal name, app icon and visual identity are not included in the MIT License.
You're welcome to use, change and share the code, but if you publish your own version,
give it a different name and icon, and don't suggest that it's made or endorsed by
OpenJournal. You can still say that your project is based on OpenJournal.
