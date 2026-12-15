# LocalLink — Offline Hotspot Intercom, Live Call, Chat & GPS Radar

A 100% offline **Android + iOS** Flutter app that lets phones communicate over either phone's Wi-Fi hotspot with **no laptop, no internet, and zero mobile data**.

## Features
- **No Laptop Required:** Either phone taps **Host Room** to run an embedded local WebSocket server (`:8765`), while the other phone taps **Auto-Find** (3-layer discovery: Hotspot Gateway auto-probe → UDP LAN beacon → QR / manual IP).
- **Live Two-Way Phone Calls:** Offline LAN WebRTC (`iceServers: []`) with hardware Echo Cancellation & Noise Suppression, full-screen incoming ringtone + **Accept / Decline**, Mute sync, and Speaker / Earpiece / Bluetooth switching.
- **Bidirectional Offline Chat:** Real-time text messaging with `Delivered ✓✓` receipts, automatic offline queuing when walking out of range, and local SQLite persistence.
- **Offline Satellite GPS Radar:** Shares live GPS coordinates without cellular data to show real-time distance, compass direction arrow, and one-tap location pins in chat.
- **Active-Session Standby:** Low-power dimmed screen mode so calls & messages keep arriving smoothly during activities.

---

## How to Get Installable Files for Free (\$0, Windows Only)

You do **not** need a Mac or Android Studio on your PC to generate both installers:

1. Create a free repository on **GitHub** and push this `locallink` folder to `main`:
   ```powershell
   cd C:\Users\salau_\.gemini\antigravity\scratch\locallink
   git init
   git add .
   git commit -m "Initial LocalLink app"
   git branch -M main
   git remote add origin https://github.com/<your-username>/locallink.git
   git push -u origin main
   ```
2. Open the **Actions** tab on your GitHub repository — the included `.github/workflows/build.yml` workflow automatically builds both:
   - **`LocalLink-android-apk`** (`app-release.apk`)
   - **`LocalLink-ios-ipa`** (`LocalLink-ios-unsigned.ipa`)
3. Download both artifacts from the completed workflow run:
   - **Android:** Copy `app-release.apk` to your Android phone and tap it to install (never expires).
   - **iPhone:** Install `LocalLink-ios-unsigned.ipa` from Windows using **Sideloadly** or **AltStore** with your free Apple ID (AltStore refreshes automatically over Wi-Fi every 7 days).

---

## How to Pair Both Phones Offline
1. Turn **OFF Mobile Data** on both phones (optional, proves 0 KB data usage).
2. Turn **ON Wi-Fi Hotspot** on **either** phone (Android or iPhone).
3. Connect the other phone to that Wi-Fi hotspot.
4. Open **LocalLink** on both phones:
   - Tap **Host Room** on the hotspot phone.
   - Tap **Auto-Find** on the joining phone (or scan the Host's QR code).
5. Start chatting, tap **Call** for a live phone call, or open **GPS** to track live distance & direction!
