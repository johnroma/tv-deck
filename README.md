# TV Deck

TV Deck is a SwiftUI remote for controlling a compatible Apple TV from a Mac. It uses pyatv's Companion client for PIN pairing and commands over the local network. The Mac app requires macOS 14 or newer.

## Run on this Mac

Open the built TV Deck.app, or open TVDeck.xcodeproj in Xcode, select the TV Deck scheme and My Mac, and press Command-R. The project is set to sign locally. An Apple Developer team is optional for local use.

On a fresh checkout, run `./setup.sh` from this folder before building. It uses Python 3 and installs the pinned pyatv version in `.venv`. The app uses that environment at the path recorded at build time. Keep the project folder in place, or rebuild after moving it. This build is intended for local use. A distributable version would need a bundled helper and a signing and packaging setup.

## Pair and control

1. Put the Apple TV and the Mac on the same local network and wake the Apple TV.
2. Allow Local Network access if macOS asks. You can also check System Settings → Privacy & Security → Local Network.
3. Choose the Apple TV from **Devices** and enter the four-digit code shown on the TV. If it is not listed, scan again or use **Find by IP address**. Find the address in the Apple TV network settings.
4. Use the buttons, or focus the navigation pad to use the arrow keys, Return, Escape and Space. Open a text field on the TV before sending text. Use **Apps** to launch an installed tvOS app.

Credentials are stored under `~/Library/Application Support/TV Deck/`. If a saved pairing stops working, select **Pair again** from Devices. Volume and power behavior depend on the Apple TV and audio equipment. This build covers navigation, playback, volume, power, text entry and installed apps. Siri, Password AutoFill and physical remote finding are outside its scope.

[pyatv documentation](https://pyatv.dev/documentation/supported_features/)
