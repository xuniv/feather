Unsigned iPhoneOS build. Sign `Feather-unsigned.ipa` with your own certificate and provisioning profile before installing.

- In **Tools → Install Original IPA**, choose **Install with iDevice** for a licensed IPA from your own Apple Account. Import this device’s pairing file and connect LocalDevVPN. The Library installation preference stays unchanged.
- The native installer sends the original IPA in 1 MiB chunks. It uses Install for a new app and Upgrade for an existing copy, including the same build previously installed via a web manifest. It never uninstalls the app or silently retries via a server.
- Feather preserves embedded store and license files. For older exports it can map existing purchase fields into a local iOS installation option. It does not obtain licenses or sign in to Apple.
- Check the installed build and purchase record after installation, or view available store IDs in Tools. A purchase record alone cannot guarantee future updates. Apple controls eligibility, account checks and delivery. Use the purchasing account and enable automatic app updates in iOS Settings.
- Includes upstream 2.10.1, Catalyst import fixes, translation updates and Korean and English copy for the new screens.

Native installation design informed by [iPadn](https://github.com/mengangs/ipadn/tree/4df8790/iPadn-iOS/NativeInstall) and the paired-device flow in Asspp.
