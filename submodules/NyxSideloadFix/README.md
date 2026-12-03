# NyxSideloadFix

Фикс для запуска NyxGram после переподписи любым сертификатом и с любым bundle id
(Scarlet, ESign, AltStore, бесплатный аккаунт разработчика).

При загрузке подменяет:

1. `containerURLForSecurityApplicationGroupIdentifier:` → `Library/NyxAppGroups/<group id>` внутри приложения;
2. `SecItemAdd/CopyMatching/Update/Delete`, `SecKeyCreateRandomKey` → без `kSecAttrAccessGroup`
   (группа keychain по умолчанию);
3. `UserDefaults(suiteName: "group.*")` → стандартные настройки приложения.

Два способа сборки из одного исходника:

- dylib для вшивания в готовую IPA: `build.sh` или workflow `.github/workflows/sideloadfix.yml`;
- внутри приложения: зависимость `//submodules/NyxSideloadFix` у TelegramUI (`alwayslink`).

Если есть оба варианта, срабатывает только первый загруженный (`NYX_SIDELOADFIX_INSTALLED`).

`Sources/fishhook.*` — https://github.com/facebook/fishhook (MIT, `LICENSE-fishhook`).
