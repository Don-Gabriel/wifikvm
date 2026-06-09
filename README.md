# WiFi KVM

WiFi KVM shares a desktop mouse and keyboard with an Android device over the local network. The Android app connects to the desktop agent, shows a cursor overlay, and uses an Accessibility Service to translate commands into taps, long presses, scrolls, and text updates.

## Current MVP

- UDP desktop discovery on port `8766`
- WebSocket command channel on port `8765`
- One-tap pairing prompt on Android
- Trusted-device storage on the desktop in `desktop/trusted_devices.json`
- Mouse edge entry and exit from the right side of the desktop screen
- Android cursor overlay through `TYPE_ACCESSIBILITY_OVERLAY`
- Tap, double tap, long press, scroll, printable text, space, enter, backspace, back, and home commands
- Drag gestures from desktop click-hold-move-release paths

## Desktop Agent

Install dependencies:

```powershell
pip install -r desktop\requirements.txt
```

Run the agent:

```powershell
python desktop\server.py
```

Optional arguments:

```powershell
python desktop\server.py --host 0.0.0.0 --port 8765 --name "Laptop"
```

When the agent starts, it prints desktop IP candidates:

```text
Desktop IP candidates for Android manual connect:
  192.168.43.123:8765
```

Use one of those addresses in the Android app's **Desktop IP** field if auto-discovery does not fill it.

## Windows Desktop App

The Flutter Windows build provides a native desktop GUI for the same agent. It
shows every private IPv4 address the laptop can use, starts and stops the
desktop agent, and streams the agent log.

Install the Python dependencies once:

```powershell
python -m pip install -r desktop\requirements.txt
```

Run the desktop app during development:

```powershell
flutter run -d windows
```

Build the Windows exe:

```powershell
flutter build windows
```

The exe is created at:

```text
build\windows\x64\runner\Release\wifikvm.exe
```

Open the exe, press **Start**, then open the Android app. The desktop app shows
the available IP addresses if the phone still needs manual entry.

## Recommended Hotspot Mode

For the most direct local connection:

1. Turn on hotspot on the Android phone.
2. Connect the Windows laptop to that phone hotspot.
3. Start the desktop agent on Windows:

```powershell
python desktop\server.py --name "Laptop"
```

4. Open WiFi KVM on Android.
5. If the desktop appears automatically, select it and connect.
6. If it does not appear, enter one of the IP addresses printed by the desktop agent and keep port `8765`.

Hotspot mode removes the home router from the path, so it can reduce jitter on crowded or weak WiFi networks. The control protocol is the same as normal WiFi mode.

## Android App

Build or run the Flutter app on the Android device:

```powershell
flutter run
```

Enable the `WiFi KVM input bridge` Accessibility Service from Android settings. The app listens for desktop discovery beacons, fills the desktop IP when it sees one, and can also connect manually. The Android app also announces itself periodically, so the desktop can reply directly with its WebSocket address when normal broadcast discovery is missed.

On Android, use the app's **Settings** button and look for:

```text
Accessibility > WiFi KVM input bridge
```

After it is enabled, return to WiFi KVM and tap **Start** to send the phone to the launcher. The cursor overlay then stays above the launcher and other apps, so taps can open apps and interact with normal Android UI instead of staying inside WiFi KVM.

On Android 13 or newer, sideloaded debug builds can show a restricted accessibility warning. If that happens, open Android app info for WiFi KVM, use the top-right menu, choose **Allow restricted settings**, then enable `WiFi KVM input bridge` again.

## Protocol

Messages are JSON objects. Common desktop-to-Android commands:

```json
{"type":"move","x":120,"y":300}
{"type":"click"}
{"type":"double_click"}
{"type":"long_press","duration":800}
{"type":"drag","points":[{"x":120,"y":300},{"x":160,"y":350}],"duration":500,"hold":60}
{"type":"scroll","delta":-1}
{"type":"text","value":"A"}
{"type":"key","value":"backspace"}
```

The Android client announces itself with:

```json
{
  "type": "hello",
  "deviceId": "android-id",
  "deviceName": "Pixel",
  "screenWidth": 1080,
  "screenHeight": 2400,
  "pixelRatio": 3
}
```

## Notes

Accessibility can set text on focused editable controls, but Android does not grant normal apps full hardware key injection. Keyboard forwarding is implemented with accessibility text replacement and supported global actions where possible.

The Windows desktop cursor is hidden and parked away from the screen edge while control is on the phone. A small capture loop reads relative mouse movement from that parked point, forwards it to Android, and re-centers the hidden cursor. Control returns to Windows when the phone cursor exits from the left edge, the Android connection closes, or `F12` is pressed on the desktop keyboard.

This is a simulated extended-screen handoff. The exact Windows **Project > Extend** behavior would require a real second display in Windows' desktop coordinate space, which means a virtual display driver such as a Windows Indirect Display Driver. The MVP avoids that driver and instead captures relative mouse movement while the cursor is hidden.
