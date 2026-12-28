# Running on a plugged-in iPhone

Uses `QA` and `build` from section 1 of [SKILL.md](SKILL.md).

Pick a physical iPhone whose state is `connected`. If there are several, ask which one to use. Installing replaces the
Example app that is on it, so tell the user first. Their saved settings stay.

```bash
xcrun devicectl list devices | grep physical
PHONE=<udid>
build "$PHONE"
xcrun devicectl device install app --device "$PHONE" "$QA/dd/Build/Products/Debug-iphoneos/Example.app"
xcrun devicectl device process launch --console --terminate-existing -e '{"OS_ACTIVITY_DT_MODE":"enable"}' \
  --device "$PHONE" -- io.radar.iosexample -settings.environment staging > "$QA/phone.log" 2>&1 &
```

- The phone must be unlocked. `Locked` in the output means it was not: ask the user, then launch again.
- `phone.log` gets the SDK's logs while that command runs, and stopping it closes the app. The log can hold the key and the
  phone's location, so never paste it.
- `-settings.environment staging` applies to that launch only. The `radar-env` line must say `env = Staging`. If it says
  `key = (none)`, ask the user to save a staging test key in the Tests tab's gear, under Environment.
- If signing fails, the user must add an Apple account for the project's team in Xcode. Do not change the team.
- Most device tools cannot tap a physical iPhone. Then ask the user to tap, one short list at a time, and read the log.
- The fake API listens on this Mac only, so the phone cannot use it. Do not change the Mac's firewall to get around that.
