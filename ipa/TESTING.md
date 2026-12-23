# Testing the iOS build

The IPA can't run on Windows, so testing has two layers.

## 1. Static check (any machine, seconds)

```
python ipa/tools/verify_ipa.py "C:/Users/pierr/Downloads/Roblox-Aetheric.ipa"
```

It confirms the bundle id, the `aetheric://` URL scheme, that `ModMenu.dylib` is bundled and arm64, that the main executable has a load command for it, and that the new Discord sign-in code is in the dylib.

## 2. On a real iPhone

The injected IPA is unsigned. Sideload it with Sideloadly (Windows) or AltStore using a free Apple ID.

1. Plug in the iPhone, trust the computer, and turn on Developer Mode (Settings, Privacy and Security).
2. Open Sideloadly, drop in `Roblox-Aetheric.ipa`, pick your Apple ID and press Start.
3. On the phone: Settings, General, VPN and Device Management, trust your Apple ID.
4. Free accounts expire after 7 days. Re-sign then.

What to check:

- Open the app, the Aetheric menu loads, and the sign-in card has one button, Continue with Discord.
- Tap it, Safari opens, approve on Discord, the page says "You're in" and returns to the app.
- If it does not return on its own, switch back manually. The app polls every 2 seconds and signs in by itself.
- Logs tab: pick Warn, press copy, and paste somewhere. Only warning lines should come through.

## 3. UI only, no phone

`ipa/preview/aetheric-preview.html` is the same UI the Android build uses. Open it in a browser to check layout and the log filter. The native sign-in only runs inside the app.
