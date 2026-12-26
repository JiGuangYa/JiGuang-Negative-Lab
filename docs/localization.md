# Localization

JNL ships four interface languages in one macOS and Windows build. The source
language is Simplified Chinese (`zh-Hans`); the other tables are English (`en`),
Traditional Chinese (`zh-Hant`) and Japanese (`ja`). Keep the photographer's
terms consistent across menus, the develop panel, exports and settings.

## Glossary

| English | 繁體中文 | 日本語 |
| --- | --- | --- |
| negative | 底片 | ネガ |
| develop (a picture) | 顯影 | 現像 |
| process (film) | 沖片 | 現像 |
| contact sheet | 接觸印樣 | コンタクトシート |
| dodge and burn | 減光與加光 | 覆い焼き・焼き込み |

## Add a language

1. Add its identifier to `scripts/lib/localization.mjs` and add matching
   `Support/Localization/<id>.lproj` tables for `Localizable.strings`,
   `InfoPlist.strings` and `Source.strings`.
2. Add the language to `InterfaceLanguage`, the Windows native language list,
   the web `messages.json` build, and the settings choices on both platforms.
3. Translate every source key and preserve each `%@`, `%lld` or numbered
   placeholder. Run `node scripts/check-localization.mjs` and
   `node scripts/generate-bridge.mjs --check`.
4. Add the language to the package resources and installer, then run the parity
   gate and the web layout test in every language.
