<p align="center">
  <img src="Assets/icon.png" alt="Disbar App Icon" width="128" height="128">
</p>

# Disbar

A tiny, native macOS 27.3+ utility to hide the persistent **System & App Protection Override** Live Activity and fallback menu bar icon, without disabling SIP or leaving an icon in your Dock or menu bar. This fork adds an **allowlist / blocklist** so you choose exactly which menu bar items stay.

Website: https://tapariapurv.github.io/disbar/

## What's new

- **Blocklist or Allowlist mode.** Blocklist: everything shows except what you hide. Allowlist: only what you mark Show stays.
- **Per-item Show / Hide** for every menu bar app and system item, plus **Add App…** for apps that aren't running.
- **AirDrop and other system alerts stay visible.** AirDrop requests, Now Playing, timers and AirPlay come from system services that earlier versions didn't recognise, so they were hidden. They now show unless you hide them. macOS removes every Live Activity whenever anything is hidden, so while one you haven't hidden is showing, Disbar pauses that and keeps only the Protection Override icon hidden, through Control Center's own menu bar list. Click **Allow Access...** in Disbar once for this; other items you've hidden return until the activity ends.
- **Show the icon when a new app takes control.** Approve the apps you trust; if any other app starts using System & App Protection Override, the icon comes back so you notice.
- **Warning for apps outside `/Applications`.** macOS only honours the keep list for apps in `/Applications`; apps in `~/Applications` are hidden regardless. Disbar flags these so you know to move them.


## Download & Install

**[Download the latest release (`Disbar.app`)](https://github.com/tapariapurv/disbar/releases/latest)** (macOS 27.3+, Apple Silicon).

1. **Unzip & install:** Unzip the download and drag `Disbar.app` into your **`/Applications`** folder.
   - *Important:* macOS 27 requires the app to live in `/Applications` so it can match app bundle IDs reliably.
2. **Open Disbar:** Launch `/Applications/Disbar.app`.
3. **Turn on the two switches:**
   - **Hide Live Activity (All Detected Apps):** Immediately hides the Dynamic Island / Live Activity pill for all detected apps without per-app admin prompts.
   - **Hide Fallback Menu Bar Icon:** Natively hides the persistent Protection Override menu bar icon across all displays and reflows your menu bar cleanly.
   - *(Optional)* Turn on **Start Invisibly at Login** so Disbar starts automatically after rebooting.
4. **Optional Permission (System & App Protection Override):**
   - Disbar does **not** need Screen Recording or administrator privileges, and hiding both the Live Activity and menu bar icon works with **zero permissions**. Keeping the icon hidden while a Live Activity is showing needs both access to Control Center's preferences folder (**Allow Access...**) and the permission below.
   - However, because macOS 27's native menu bar visibility API temporarily makes macOS ignore clicks on the menu bar clock, we recommend granting Disbar **System & App Protection Override** so clicking the clock still opens Notification Center:
     1. Click **Grant Access...** in Disbar (or open **System Settings → Privacy & Security → System & App Protection Override**).
     2. Toggle **Disbar** on (you can also turn off Disbar's own Live Activity switch if prompted, as Disbar will hide it automatically).
5. **Close the window:** Disbar keeps running completely invisibly with no Dock icon and no menu bar icon. Re-open `/Applications/Disbar.app` anytime to change settings.

---

## Why?

In macOS 27.3, apps granted **System & App Protection Override** (formerly *Accessibility* in earlier macOS versions) trigger a persistent Live Activity (and Dynamic Island pill on supported MacBook Pros). Even after turning off the per-app Live Activity switch in System Settings, macOS replaces it with a permanent fallback menu bar icon owned by `AXVisualSupportAgent` that cannot be hidden through normal macOS settings.

### How Disbar Works
- **Hide Live Activity:** Calls `_AXAPIUsageSetLiveActivityHiddenForClient` in `/usr/lib/libAccessibility.dylib` to suppress the Live Activity for all detected apps immediately.
- **Hide Fallback Menu Bar Icon:** Uses macOS 27's private `MenuBarClientCore` (`MBAssessmentModeAssertion`) to natively hide `AXVisualSupportAgent`'s menu bar extra across all connected displays and reflow the menu bar, with no overlay windows, no screen capture, and zero idle CPU usage. Dynamically keeps every other running app's menu bar icon visible.
- **Clock → Notification Center:** When **System & App Protection Override** is granted to Disbar, it detects clicks on the menu bar clock (`com.apple.menuextra.clock`), lifts the assertion for ~80 ms to replay the click so Notification Center opens normally, and immediately restores hiding.
- **SIP stays enabled:** Disbar never modifies system files or requires disabling System Integrity Protection.

---

## Building from Source (Developers)

### Requirements
- **macOS 27.3+** (Apple Silicon)
- **Xcode Command Line Tools** (`xcode-select --install`) for `swiftc` and `clang`
  - *Note:* If full Xcode is installed, `build.sh` compiles the native macOS 27 Icon Composer bundle (`Assets/AppIcon.icon`) via `actool` into `Assets.car` + `AppIcon.icns`. On CLT-only machines, it falls back to the prebuilt `Assets/AppIcon.icns`.

### Build & Run Locally
```bash
git clone https://github.com/tapariapurv/disbar.git
cd disbar
chmod +x build.sh
./build.sh
```

Copy the built app to `/Applications` and launch it:
```bash
rm -rf /Applications/Disbar.app
ditto build/Disbar.app /Applications/Disbar.app
open /Applications/Disbar.app
```

### Code Signing & Persistent Permissions
`build.sh` automatically looks for a signing identity in your keychain in this order (or you can override with `SIGN_IDENTITY="Your Cert" ./build.sh`):
1. `Developer ID Application:` signs with `--options runtime --timestamp` (ready for notarization).
2. `Apple Development:` keeps **System & App Protection Override** permission intact across local rebuilds.
3. Ad-hoc (`-`): fallback if no certificate is installed (macOS will require re-granting permission after each rebuild).

### Notarizing a Release Build
If you have a `Developer ID Application` certificate and a `notarytool` keychain profile configured:
```bash
./build.sh
ditto -c -k --sequesterRsrc --keepParent build/Disbar.app /tmp/Disbar-notary.zip
xcrun notarytool submit /tmp/Disbar-notary.zip --keychain-profile "YOUR_PROFILE" --wait
xcrun stapler staple build/Disbar.app
spctl --assess --type execute --verbose=4 build/Disbar.app
```

---

## Credits

- Original app by [stuible/disbar](https://github.com/stuible/disbar) (MIT). This fork adds the allowlist / blocklist and the AirDrop fix.

- Native macOS 27 `MenuBarClientCore` visibility & clock-click passthrough technique inspired by [Hidden Bar (`consolelabs/hidden`)](https://github.com/consolelabs/hidden).

## License

MIT
