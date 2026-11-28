# Fototo

Fototo is a native batch photo editor for macOS 14 and later.

## Edit photos

Open a folder from the sidebar or press ⌘O. Select photos in the filmstrip. Command-click adds or removes individual photos, Shift-click selects a range, and ⌘A selects all. Use the arrow keys to switch photos. Backspace moves the selected files to the macOS Trash.

In single-photo view, pinch on the trackpad or press `+` or `−` to zoom around the point under the pointer. At its smallest size, the photo fits the full width or height of the preview. Drag or scroll to pan a magnified photo. Hold the mouse button on the photo or hold Space to see the original. Release to return to the edited preview. Double-click a slider in the adjustments panel to reset that setting.

With multiple photos selected, the adjustments panel sets shared values for those photos. Single-photo sliders show the sum of shared and individual adjustments. For example, a shared brightness of +5 and an individual offset of −1 give +4. The HDR checkbox shows a dash when only some selected photos have HDR on. Toggling HDR for a group sets it for all selected photos. Each section has its own Reset for the selected photos. The preview and export both use the current edits.

Open **Crop and Resize** to rotate the selection in 90° steps or set an output width and height in pixels. Editing either dimension recalculates the other from the original aspect ratio. The crop is limited to the resized image. On a single photo, enable **Crop** to start with a centered frame. Drag inside the frame to move it, or drag an edge or corner to resize it. The area outside the crop is dimmed. The crop is applied in previews, file exports, and shares. Saving over the source applies its edits to the file and clears them from the panel.

Fototo automatically writes a hidden `.fototo.json` file containing the folder’s edits. Copy the whole folder, including that file, to continue editing elsewhere. Entries are matched by filename within the folder, so renaming a photo outside Fototo can disconnect it from its edits.

Select **Process** to set the filename prefix and suffix, pick **JPG**, **PNG**, or **HEIC**, and set the compression quality for JPG and HEIC. Use **Choose Folder** to save the files or **Share** to open the macOS sharing menu. Sharing is available when **Overwrite Existing Files** is off and uses the export settings you selected. A modal progress window shows the save count and offers **Cancel**. Cancellation leaves files that already finished saving in place. Fototo exports full-resolution images and adds a number when a filename already exists. The prefix and suffix are blank by default. Enable and confirm **Overwrite Existing Files** to keep each source name and format and replace any matching file in the output folder. Unsupported or multi-image files report a per-file error in this mode. **Automatic** chooses JPEG or PNG from the source format, or HEIC when HDR is enabled. With HDR enabled, HEIC uses Adaptive HDR on macOS 15 and later. Its SDR base matches the preview and its gain map carries the HDR highlights. On macOS 14, HDR HEIC uses 10-bit PQ. JPG and PNG export in SDR and retain the HDR color adjustments when enabled. Regular exports use the first frame of animated images.

The interface follows the preferred macOS language. Fototo supports English, Russian, Turkish, Arabic, Japanese, Spanish, and French, with English as the fallback.

## Build and test

Install Xcode and Node.js.

| Command | Result |
| --- | --- |
| `npm start` | Builds, signs, and opens Fototo |
| `npm run build:app` | Builds and signs `build/Release/Fototo.app` |
| `npm run build:icons` | Generates the macOS icon catalog |
| `npm test` | Checks selection, zoom, localization, preview, and export |
| `npm run release:local` | Creates a signed `build/Fototo.dmg` |
| `npm run release` | Creates a signed DMG, submits it for notarization, and staples the ticket |
| `npm run clean` | Removes the local build outputs |

Developer ID builds select a valid Developer ID Application certificate from your macOS keychain. If multiple certificates match, set `FOTOTO_DEVELOPER_IDENTITY` in your local shell to the certificate name or fingerprint. If you have no certificate, set `FOTOTO_ALLOW_ADHOC=1` for a local ad-hoc build. To notarize a release, set `NOTARY_PROFILE` to your local notarytool keychain profile.

## Mac App Store

Install XcodeGen. Store screenshots and listing copy are in [AppStore](AppStore/Listing.md). The [privacy policy](Resources/Fototo-Privacy.txt) is also available from the app’s Help menu.

- `npm run build:appstore:local` builds a universal app for local App Sandbox testing.
- `npm run build:appstore` archives and exports a signed installer to `dist/appstore/Fototo.pkg`. Install a Mac App Store Connect profile for `enotix.Fototo` in Xcode and set `FOTOTO_STORE_PROFILE` to its local path. The default path is `~/Library/MobileDevice/Provisioning Profiles/Fototo_App_Store.provisionprofile`.
- Store signing reads the team from the profile and finds the matching Apple Distribution and Mac Installer Distribution certificates in your keychain. Use `FOTOTO_STORE_IDENTITY` and `FOTOTO_INSTALLER_IDENTITY` to select a certificate by name or fingerprint when needed.
- Set `FOTOTO_BUILD_NUMBER` to the build number for your upload. It defaults to `1`. Increase it for each new upload.

Validate the signed package in Transporter or App Store Connect. Publish the privacy policy at a public HTTPS URL and complete the provider and release fields in your developer account. Keep signing assets and local environment values outside version control.
