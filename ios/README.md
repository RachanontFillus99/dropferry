# Dropferry for iPhone and iPad

A SwiftUI app for iOS 17 and later. XcodeGen makes the Xcode project from `project.yml`: `brew install xcodegen && cd ios && xcodegen`.
The project, the targets and the bundle id still carry the first name of the app, PocketDrop.

| Folder | What it does |
|---|---|
| `Core/` | Addresses, pairing, requests to the PC and the transfer queue. Only Foundation, so its tests also run on Linux |
| `App/` | The screens |
| `ShareExtension/` | Dropferry in the share sheet of other apps |
| `Shared/` | What the app and the share extension have in common |

`swift test --package-path Core` runs the tests. The workflow "iOS" also tests the app in simulators against a real PC server (`ci_pc.py`).

## TestFlight

Only for the owner of the app. The workflow needs the repository secrets `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` and `APPLE_TEAM_ID`.
To build your own copy, change `APP_BUNDLE_ID` in `project.yml`.
