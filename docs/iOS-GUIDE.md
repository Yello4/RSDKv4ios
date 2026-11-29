# Playing RSDKv4 on iPhone or iPad (no Mac needed)

This guide shows how to put the **RSDKv4** app (the Sonic 1 & 2 (2013) decompilation, with its built-in mod loader) on your iPhone or iPad and play **your own copy** of Sonic 1 or Sonic 2 with it.

> **No game files come with this app.** You need the `Data.rsdk` file from a copy of the game that you own. This project doesn't give out game files, and you shouldn't download them from websites.

> **Status:** this iOS port is new and hasn't been tested on a real iPhone yet. If something goes wrong, `log.txt` (see Troubleshooting) says what happened.

---

## 1. What you need

- **An iPhone or iPad** (iOS 13 or newer) and its USB cable.
- **A Windows PC or a Mac.** You only need it for installing (and for refreshing the app every 7 days, see step 8).
- **A free Apple ID.** The one you already use for the App Store is fine.
- **Your own `Data.rsdk`** from the **mobile** version of **Sonic 1** or **Sonic 2** (the newer "Sega Forever" versions work best).
  - ❌ **A Sonic Origins `Data.rsdk` does NOT work.** Origins packs its files in a newer format (RSDKv5).
  - The [RSDKv4 decompilation README](https://github.com/RSDKModding/RSDKv4-Decompilation) explains where `Data.rsdk` comes from.

## 2. Download the app file (`RSDKv4.ipa`)

1. On your computer, open the **Releases** page: <https://github.com/Yello4/RSDKv4ios/releases>
2. Find the newest release that starts with **`ios-v`**.
3. Under **Assets**, click **`RSDKv4.ipa`** to download it.

The `.ipa` is "unsigned". That's normal: Sideloadly, AltStore or SideStore signs it with your Apple ID while it installs.

## 3. Install it with Sideloadly (easiest on Windows)

1. **Windows only:** install **iTunes** and **iCloud** from Apple's website (the *non*-Microsoft Store versions). Sideloadly's website links to the right ones.
2. Download and install **Sideloadly** from <https://sideloadly.io>
3. Plug your iPhone into the computer. If it asks **"Trust This Computer?"**, tap **Trust** and enter your passcode.
4. Open Sideloadly. Your iPhone shows up in the device box.
5. Drag **`RSDKv4.ipa`** into the Sideloadly window.
6. Type your **Apple ID** email into the Apple account box and click **Start**.
7. Type your Apple ID **password** when asked (and the **two-factor code** if one pops up on your phone).
8. Wait until Sideloadly says **Done**. The **RSDKv4** app is now on your Home Screen.

### Or: AltStore / SideStore

- **AltStore:** install **AltServer** from <https://altstore.io>, use it to put AltStore on your iPhone, then in AltStore go to **My Apps**, tap **+** and choose `RSDKv4.ipa`.
- **SideStore** (<https://sidestore.io>) can refresh apps without a computer after the first setup. Add `RSDKv4.ipa` the same way.

## 4. Let your iPhone open the app

**a) Trust your Apple ID:** **Settings > General > VPN & Device Management**, tap your Apple ID under **Developer App**, then **Trust**.

**b) Developer Mode (iOS 16 or newer):** **Settings > Privacy & Security > Developer Mode**, switch it **on**, tap **Restart**, then **Turn On** after the restart.

## 5. Open the app once (this makes its folders)

Open **RSDKv4**. There's no game data yet, so it shows a message telling you where to put `Data.rsdk`. Tap **OK**.

That first launch creates, in **Files > On My iPhone > RSDKv4**:

- `mods/` (with a `README.txt` that explains mods)
- `settings.ini`
- `log.txt` (and `log-previous.txt` from the run before)

## 6. Put `Data.rsdk` in the app's folder

The file goes in **Files > On My iPhone > RSDKv4** (on iPad: **On My iPad > RSDKv4**), right next to the `mods` folder.

- **From a Windows PC with iTunes:** plug in the iPhone, open iTunes, click the phone icon, then **File Sharing**. Click **RSDKv4** and drag `Data.rsdk` into its documents box. (On a Mac, use **Finder** > your iPhone > **Files** tab.)
- **With iCloud Drive:** upload `Data.rsdk` to iCloud Drive. In the **Files** app, press and hold it, tap **Copy**, go to **On My iPhone > RSDKv4**, press and hold an empty spot, and tap **Paste**.

The name should be **`Data.rsdk`**. Upper/lower case doesn't matter (`data.rsdk` works too), but there must be nothing extra like `.zip`. If you have a `.zip`, tap it in Files to unzip it first.

## 7. Play!

Close the app all the way (swipe up and swipe RSDKv4 away), then open it again.

- **Touch controls** show up on the screen. A Bluetooth controller (Xbox, PlayStation or MFi) also works.
- The game runs in **landscape**.
- **Saves** and **settings** are kept in the same RSDKv4 folder.

## 8. The 7-day limit (free Apple ID)

Apps installed with a free Apple ID **stop opening after 7 days**. Reinstall `RSDKv4.ipa` with Sideloadly using the **same Apple ID**, or tap **Refresh All** in AltStore/SideStore. Your files are normally kept, but copy your saves somewhere safe now and then.

---

## 9. Mods

This app keeps the decompilation's own **mod loader**. Mods go in **Files > On My iPhone > RSDKv4 > mods**.

1. Unzip the mod on your computer (or in the Files app).
2. Copy the mod's folder into `mods`. The folder you copy must have **`mod.ini` directly inside it**:
   ```
   RSDKv4/
     Data.rsdk
     mods/
       README.txt
       modconfig.ini      (the app makes this)
       My Cool Mod/
         mod.ini
         Data/...
   ```
   If the zip gives you `My Cool Mod/My Cool Mod/mod.ini`, copy the **inner** folder.
3. Close the app completely and open it again.

**A new mod is switched ON automatically** the next time the app starts, and it's added to `mods/modconfig.ini`. To switch a mod off, open `modconfig.ini` and change `My Cool Mod=true` to `My Cool Mod=false`, then restart the app. (You can also set `DevMenu=true` in `settings.ini` and use **Pause > Dev Menu > Mods**.)

Ignore Windows files in a mod's zip (`.exe`, `.dll`); they don't run on iPhone. Mods made for the RSDKv4 decompilation work here; mods made only for RSDKv4+ may not. If a mod breaks the game, switch it off (or delete its folder) and send `log.txt`.

---

## Troubleshooting

**"No game data found"**
`Data.rsdk` isn't in the right place. Make sure it's directly inside **On My iPhone > RSDKv4** (not inside `mods` or another folder).

**"RSDKv5 data pack"**
That's Sonic Origins (or Sonic Mania) data. You need the `Data.rsdk` from the mobile game.

**"isn't a Retro Engine v4 data pack"**
The file is damaged, didn't finish copying, or is still zipped. Copy it again.

**The title screen shows, but stages are black or show a script error**
Your `Data.rsdk` may come from a very early 2013 release, which uses an older script format than this build (it's built for the newer mobile versions). The newest mobile version's data usually fixes this.

**The app closes right away**
Did you trust your Apple ID and turn on Developer Mode (step 4)? If it's been 7 days, refresh the app (step 8). Then check `log.txt`: a `*** CRASH ***` line shows where it stopped.

**`log.txt`: send this if something goes wrong**
Every launch writes **`log.txt`** in **On My iPhone > RSDKv4** (the run before is kept as `log-previous.txt`). It lists the files the app found, whether `Data.rsdk` loaded, which mods are on, and any errors. Press and hold it, tap **Share**, and attach it when you ask for help.

**The RSDKv4 folder isn't in the Files app**
Open the app once first (step 5), then close and reopen the Files app.

---

*Based on the [RSDKv4 decompilation](https://github.com/RSDKModding/RSDKv4-Decompilation) by RSDKModding (see LICENSE.md). Sonic the Hedgehog is owned by SEGA. Please only use game files you own.*
