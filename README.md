# Dropferry

Files straight between an iPhone or iPad and a Windows PC, over your own network. No account, no cloud, no history.

![Dropferry on a PC](pc/store/pictures/1-main.png)

- **[Website and download](https://dropferry.fillus.no/)**, [support](https://dropferry.fillus.no/support.html), [privacy](https://dropferry.fillus.no/privacy.html)
- [How it protects you, and how to report a security problem](SECURITY.md)
- [What is new](CHANGELOG.md)

The iPhone and iPad app is not in the App Store yet.

## What is where

| Folder | What it is |
|---|---|
| `ios/` | The app for iPhone and iPad (SwiftUI), [more](ios/README.md) |
| `pc/` | The program for Windows (Python, with its window in Edge), the installer and the Microsoft Store package |
| `store/` | Texts and pictures for the App Store |
| the files next to this one | The website |

## Try the PC program from source

```
cd pc
python -m venv .venv
.venv\Scripts\pip install -r requirements.txt
.venv\Scripts\python app.py
```

Tests: `python -m unittest test_app test_lan` in `pc/`. On Windows they use the clipboard.

The installer is `Dropferry-Setup.exe` under [Releases](https://github.com/fillus-dev/dropferry/releases), version 1.1.0. SHA-256: `bc5288618edc9c4e1d439074decd04739bc51ded319010dda7a139c333433c5b`

## License

[Apache 2.0](LICENSE). You may use, change and share the code. The name Dropferry and the ferry icon are not part of that, so please give your own version another name.
