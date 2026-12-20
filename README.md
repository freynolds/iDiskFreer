# iDiskFreer

iDiskFreer is a native iPhone and iPad app that helps you see where storage is going in Photos and in files you choose from the Files app, including iCloud Drive folders. The first version is a **read-only inventory**. It lists items and lets you sort and filter by size, type, date, and name so the largest savings are easy to spot.

This version does **not** delete, move, edit, or recompress anything.

## What this version does

- Asks for Photos access and inventories the photos and videos the system allows the app to see.
- Lets you choose a folder in Files, then inventories that folder and its subfolders.
- Shows device capacity and free space for the iPhone itself.
- Sorts and filters by size, type, date, and name.
- Summarizes known size by type and lists the largest items.

## What iOS allows

### Photos

A third-party app can read the Photos library only after the user grants access. iOS can grant full access or limited access to selected items. iDiskFreer uses PhotoKit for that grant.

On iOS 27, PhotoKit can report a resource size through the public `PHAssetResource.dataSize` property. That size can be unknown for some items. iDiskFreer does not download iCloud originals just to measure them, and it does not use private file-size APIs.

The app cannot:

- Read the iCloud storage quota
- See photos the user did not grant, including items outside a limited-library selection
- Empty Recently Deleted or change the library

PhotoKit asks for read/write library authorization even though this version only reads. iOS does not offer a read-only Photos grant for a full library inventory.

### iCloud Drive

A third-party iOS app **cannot browse all of iCloud Drive**. Apple’s sandbox only lets the app read:

- Folders and files the user picks in the system Files picker
- Files in the app’s own iCloud container, which iDiskFreer does not use for this inventory

After you choose a folder, iDiskFreer keeps a security-scoped bookmark so it can scan that folder again. It can read file metadata such as name, type, dates, and size, including many iCloud items that are not downloaded. It still cannot:

- List the whole iCloud Drive without a folder grant
- See other apps’ private containers unless you pick them
- Read the iCloud storage quota or the Settings storage breakdown
- Delete or change files

On My iPhone folders can be chosen the same way. The Files tab is a folder inventory, not a full-disk scan.

## Later feature

Recompressing a large video and replacing the original is out of scope for this first version. Example of the later work: a 4K 60 fps video of about 2 GB reduced to a good-quality 1080p file of about 500 MB, freeing space on the phone and in iCloud.

## Requirements

- macOS with Xcode 27 or later
- iOS 27 or later, because public Photos resource sizes (`dataSize`) start there
- An Apple development team if you run on a physical device

## Open and run

1. Clone this repository.
2. Open `iDiskFreer.xcodeproj` in Xcode.
3. Select the **iDiskFreer** scheme.
4. Choose an iPhone or iPad simulator, or a connected device.
5. If you use a device, set your team under Signing & Capabilities.
6. Run the app.

On first launch:

1. Open the **Photos** tab and allow access. Full access gives a complete library inventory. Limited access inventories only the items you select.
2. Open the **Files** tab and choose a folder. Pick an iCloud Drive folder if you want that part of iCloud inventoried.
3. Use the **Overview** tab to see size by type and the largest items.

The simulator often has a small sample photo library and may not be signed into iCloud. Use a device signed into iCloud to check a real Photos library and iCloud Drive folders.

### Command-line build

```bash
xcodebuild -scheme iDiskFreer -destination 'platform=iOS Simulator,name=iPhone 17' -configuration Debug build
```

Replace the simulator name with one installed on your Mac (`xcrun simctl list devices available`).

### Tests

```bash
xcodebuild -scheme iDiskFreer -destination 'platform=iOS Simulator,name=iPhone 17' -configuration Debug test
```

The unit tests cover sorting, filtering, and size summaries. They do not need Photos or iCloud access.

## Project layout

- `iDiskFreer/` — SwiftUI app, PhotoKit inventory, Files-folder inventory
- `iDiskFreerTests/` — sort and filter tests
- `project.yml` — XcodeGen spec used to generate `iDiskFreer.xcodeproj`

If you change `project.yml` or add files, regenerate the project with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
xcodegen generate
```
