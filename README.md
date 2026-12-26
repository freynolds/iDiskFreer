# iDiskFreer

iDiskFreer is a native iPhone and iPad app that helps you see where storage is going in Photos and in files you choose from the Files app, including iCloud Drive folders. It lists items, sorts and filters them by size, type, date, and name, shows a low-quality preview, and can delete items you select.

## What this version does

- Asks for Photos access and inventories the photos and videos the system allows the app to see.
- Lets you choose a folder in Files, then inventories that folder and its subfolders.
- Compares the file names of files that sit directly in the chosen folder with Photos, and lists those files whose names are missing from Photos, plus a count of matches. Files in subfolders are left out. The check uses the names already in the inventories and does not download iCloud originals or start a new scan of nested files. Open it from the Files tab with Check names against Photos, or from Overview with Check folder names against Photos.
- Shows device capacity and free space for the iPhone itself.
- Sorts and filters by size, type, date, name, and recording device. The device comes from the file name. A name that starts with DJI, such as `DJI_0001.MP4` or `DJI Mini 4 Pro_0001.MP4`, is grouped as that device. The app does not read camera metadata for this filter.
- Summarizes known size by type, lists the largest items, and lists the top 5 recording devices.
- Opens a low-quality preview of a photo or video without asking Photos for the original file.
- Selects one or more items and deletes them after confirmation.
- Compresses Photos videos and videos in the chosen Files folder. The user picks quality, output size, and audio handling. After compression finishes, a review screen plays the original and the compressed result together. The user can replace the video, save both, or discard the compressed result. Selecting Compress, and opening that review screen, pauses and stops any preview playback the app owns.
- Before compression downloads a video, the app checks free space for the download, the estimated compressed copy, and a safety margin. If space is too tight, it asks the user to remove items and does not start the download.
- While compressing, the screen stays up and shows download or open progress in megabytes and percent, then encoding steps with a percent. Cancel stops the current download or encode and keeps the original. A queue runs one compression at a time. Cancel on a waiting compression leaves the one already running alone. In a batch, Cancel stops the batch. iOS may continue a user-started compression in the background and show one system progress card, but it can still stop the job.
- Shows the app cache size and clears the app’s temporary preview and compression files each time the app starts. It does not delete the system URL cache database, because that file can still be open and removing it can close the app. A file that disappears while the cache is being cleared is not reported as a failure.

Photos deletions go to Recently Deleted. iOS does not let a third-party app empty Recently Deleted, so the space is fully freed only after that album is emptied.

## What iOS allows

### Photos

A third-party app can read the Photos library only after the user grants access. iOS can grant full access or limited access to selected items. iDiskFreer uses PhotoKit for that grant.

On iOS 27, PhotoKit can report a resource size through the public `PHAssetResource.dataSize` property. That size can be unknown for some items. On iOS 26, Photos sizes stay unknown. iDiskFreer does not download iCloud originals just to measure them, and it does not use private file-size APIs.

For preview, PhotoKit is asked first for a smaller image or a fast video representation, such as a 360p stream, when the original is only in iCloud. If that representation is unavailable, the app asks for an opportunistic preview instead of the original file. If a higher-quality copy is already on the device, Photos may show that instead.

The app cannot:

- Read the iCloud storage quota
- See photos the user did not grant, including items outside a limited-library selection
- Empty Recently Deleted

PhotoKit asks for read/write library authorization because this version can delete items the user confirms and can save or replace a compressed video.

Compression does not download a full iCloud original until the user starts compression. The preferred codec is HEVC when this device can encode it. H.264 is the fallback. The iOS 27 SDK used by this app does not expose an AV1 video codec that `AVAssetWriter` can write, so the app does not offer AV1.

Typical iPhone videos already store audio as AAC around 128 kbps, about 1 MB per minute. A minute of 4K HEVC is often around 170 to 190 MB, so audio is usually under 1% of the file. Re-encoding that audio saves little. Audio compression is still useful when the source audio is uncompressed or above about 160 kbps. Automatic keeps efficient AAC and re-encodes the rest to AAC 128 kbps. The user can also keep the original audio or choose AAC 64 kbps.

### iCloud Drive

A third-party iOS app **cannot browse all of iCloud Drive**. Apple’s sandbox only lets the app read:

- Folders and files the user picks in the system Files picker
- Files in the app’s own iCloud container, which iDiskFreer does not use for this inventory

After you choose a folder, iDiskFreer keeps a security-scoped bookmark so it can scan that folder again. It lists the folder with a coordinated read, then reads each item’s metadata without downloading the iCloud original. Preview uses a thumbnail when the full file is only in iCloud, so the original is not downloaded just to look at it. Video preview includes a scrubber and a 15-second fast forward.

The app still cannot:

- List the whole iCloud Drive without a folder grant
- See other apps’ private containers unless you pick them
- Read the iCloud storage quota or the Settings storage breakdown

On My iPhone folders can be chosen the same way. The Files tab is a folder inventory, not a full-disk scan.

If Files fails, the Files tab shows a copyable error and a debug log. Copy that log when reporting a problem.

## Compression choices

- Quality: Higher, High, or Balanced. These change the HEVC bitrate. Higher uses a higher bitrate and a higher bitrate cap than High. The last quality the user picks is restored the next time compression is opened.
- Size: Original, 1080p, 720p, or 480p. The long side is limited to that size, and a smaller original is not enlarged. When the video is long enough, encoding splits it across the available processor cores and then joins the pieces. A video whose frames are stored sideways, such as some screen recordings, keeps the orientation you see. The encoder uses the stored frame size and applies the rotation once.
- Before compression starts, the screen shows an estimate of the result size and savings from the original bitrate, frames per second, video length, and the chosen quality, size, and audio settings. The estimate updates when those choices change. Metadata is read without downloading a full iCloud original when the file is already local. If some figures are unknown until the file is local, the screen says so and still shows the best estimate it can.
- After compression, the app shows the original size and the compressed size, plus the original video codec and bitrate, the target video bitrate, and an estimated video savings. Audio shows the same codec, bitrate, target, and savings figures.
- Estimated result size is `(target video bitrate + target audio bitrate) × duration ÷ 8`. Estimated savings are the original size minus that result, and never below zero. If the original bitrate is unknown, it is estimated from file size and duration. If frames per second are unknown, the estimate assumes 30 fps.
- After compression, the review screen plays the original and the compressed video together so the result can be checked. If the original file is already local from compression, that copy is used. Otherwise the original preview stays low-quality and does not download the full iCloud original again when iOS allows it.
- Save both keeps the original and saves the compressed copy.
- While saving or replacing, the review screen shows a progress bar and percent so the app does not look stuck. File copies run off the main thread and report megabytes copied. Saving or replacing a Photos video updates that item in the list and does not rescan the whole library before the save finishes. A full Photos scan runs off the main thread and keeps the app responsive.
- The compressed file keeps the original GPS location, creation date and time, camera make and model, and other metadata AVFoundation can carry. A Photos save or replace also sets the library item’s location and creation date from the original. A Files save or replace keeps the original file dates.
- Replace on a Photos video saves the compressed video as a new Photos item, then asks Photos to delete the original. The original goes to Recently Deleted. Space is fully freed after Recently Deleted is emptied. If the delete dialog is cancelled, the compressed copy stays and the original stays, and the review screen can try the delete again. Replace on a file still replaces that file in the chosen folder. After a successful replace, a single video returns to the main screen.
- Select several videos in Photos or Files and tap Compress to run them one after another. The batch screen stays open through the download and encode, then shows the review for that video. The batch does not open a second progress screen, so closing that screen cannot skip the review. The same quality, size, and audio settings are used for the batch. The next video starts downloading while the current one is on the review screen, including while Photos is asking to delete the previous original. The download does not wait for the current encode to finish, and only one video is encoded at a time. After a video is finished, the batch deletes that video’s downloaded cache file and leaves the next video’s download alone if it has already started. If free space is too low for the next original, that download waits until its own turn.
- Discard removes the temporary compressed file and keeps the original.
- Compression first checks free space. For a Photos video or a file that is not already on the iPhone, it reserves the original size for the download, the estimated compressed size for the compressed copy, and a margin of at least 200 MB or 10% of the original, whichever is larger. For a file already on the iPhone, it reserves the estimated compressed size and that margin. The estimate uses the video length, dimensions, and the chosen quality, size, and audio settings. If the compressed size cannot be estimated, the compressed-copy reserve uses half the original size, and the space message says so. If free space is below that total, compression does not start and the user is told to remove items from the phone.
- During download or open, the screen shows megabytes transferred and the total percent. Photos downloads use the original resource writer and the growing local file size so the percent can move. iCloud Drive downloads use the ubiquitous percent-downloaded metadata when it is available. During encoding, it shows the current step and that step’s percent.
- The compression screen stays in front, and the idle timer is turned off, so the work can finish while the user stays in the app. Cancel on that screen stops the download or encode. Compressions started while another is running wait in an on-device queue.
- iOS 26 can continue a user-started compression after the app is backgrounded through a continued processing task. That task shows one system progress card with the current download or encode text, a progress bar, and a stop control. That background run is not guaranteed: the system can expire it, and closing the app from the app switcher cancels it. The app does not also start its own Live Activity while that system card is available. If background continuation is not granted, the app can still show its own Live Activity for progress.

## Requirements

- macOS with Xcode 27 or later
- iOS 26 or later. Public Photos resource sizes (`dataSize`) start at iOS 27; on iOS 26 those sizes stay unknown.
- An Apple development team if you run on a physical device
- An App ID for the Live Activity widget, `com.freynolds.iDiskFreer.widgets`, on the same team as `com.freynolds.iDiskFreer`. Xcode Cloud export needs a provisioning profile for that widget as well as the app.

## Open and run

1. Clone this repository.
2. Open `iDiskFreer.xcodeproj` in Xcode.
3. Select the **iDiskFreer** scheme.
4. Choose an iPhone or iPad simulator, or a connected device.
5. If you use a device, set your team under Signing & Capabilities for both **iDiskFreer** and **iDiskFreerWidgets**.
6. Run the app.

On first launch:

1. Open the **Photos** tab and allow access. Full access gives a complete library inventory. Limited access inventories only the items you select.
2. Open the **Files** tab and choose a folder. Pick an iCloud Drive folder if you want that part of iCloud inventoried.
3. Use the **Overview** tab to see Photos and Files first, including analysis progress, then size by type and the largest items. Open Photos or Open Files from those Overview sections. To see which chosen-folder files are missing from Photos, open **Check names against Photos** on the Files tab, or **Check folder names against Photos** on Overview.
4. Open an item to preview it, or tap **Select** to delete several items at once.
5. Open a video to compress it. Choose quality and size, stay on the compression screen until it finishes, then review the original and compressed videos together. Replace the video, save both, or discard the compressed result.
6. Use **Overview** to see the app cache at the end of the list. The app clears its temporary preview and compression files on launch. Previewing or compressing videos can add temporary files again, and Clear cache removes them.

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

The unit tests cover sorting, filtering, recording-device summaries, and size summaries. They do not need Photos or iCloud access.

## Project layout

- `iDiskFreer/` — SwiftUI app, PhotoKit inventory, Files-folder inventory
- `iDiskFreerWidgets/` — fallback Live Activity used only when the system continued-processing card is not available
- `iDiskFreerTests/` — sort and filter tests
- `project.yml` — XcodeGen spec used to generate `iDiskFreer.xcodeproj`

If you change `project.yml` or add files, regenerate the project with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
xcodegen generate
```
