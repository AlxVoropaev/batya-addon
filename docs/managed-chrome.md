# Установка в управляемый Chrome и выпуск обновлений

Chrome проверяет подпись CRX и периодически запрашивает `updates.xml`. GitHub Actions создаёт релиз в закрытом репозитории, затем скачивает его вложения и размещает точные копии в отдельном публичном бакете Google Cloud Storage. Браузеру доступны только опубликованный код расширения и манифест обновления. Журнал семьи хранится в отдельной Firebase Realtime Database. [Формат обновлений Chrome](https://developer.chrome.com/docs/extensions/how-to/distribute/host-on-linux)

## Первичная настройка публикации

1. Создайте отдельный бакет для публичных сборок. Выдайте `allUsers` роль `roles/storage.objectViewer` только на этом бакете. Для этой настройки нужен проект, в котором разрешён публичный доступ к бакету. [Публичное чтение объектов](https://cloud.google.com/storage/docs/access-control/making-data-public)
2. Настройте GitHub OIDC через Google Cloud Workload Identity Federation с прямым доступом. Ограничьте поставщика точными идентификаторами владельца и репозитория и тегами релизов. Выдайте principal репозитория роль `roles/storage.objectAdmin` только на бакете сборок. В GitHub Actions задайте переменные репозитория `GCP_PROJECT_ID`, `GCP_WORKLOAD_IDENTITY_PROVIDER` (полное имя ресурса) и `CHROME_RELEASE_BUCKET` (имя без префикса и пути). [Настройка GitHub OIDC для Google Cloud](https://github.com/google-github-actions/auth#preferred-direct-workload-identity-federation)
3. Один раз создайте постоянный RSA-ключ подписи в защищённом каталоге за пределами репозитория и загрузите его в Actions secret. Сохраните резервную копию ключа. Из его публичной части Chrome выводит ID расширения. Ограничьте создание тегов релиза доверенными участниками репозитория.

```sh
umask 077
openssl genrsa -out chrome-signing.pem 2048
gh secret set CRX_SIGNING_KEY < chrome-signing.pem
```

Для выпуска измените `version` в `extension/manifest.json`, зафиксируйте изменения и отправьте тег с той же версией, например `v0.1.0`. В релизе появятся `batya-0.1.0.crx` и `updates.xml`. Задача `distribute` сначала загружает и проверяет CRX, затем публикует XML. После ошибки публикации повторите в GitHub Actions только упавшие задачи. При откате к прежнему коду выпустите его с увеличенной версией. [Релизы GitHub](https://cli.github.com/manual/gh_release_create)

Для локальной проверки упаковки без публикации выполните из корня проекта (на Linux укажите путь к своему Chrome).

```sh
python3 scripts/release.py --key /path/to/chrome-signing.pem --tag v0.1.0 \
  --chrome '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' \
  --base-url 'https://storage.googleapis.com/BUCKET/chrome' --out /tmp/batya-release
```

## Установка в детском профиле

Для принудительной установки вне Chrome Web Store на macOS нужен браузер, зарегистрированный в Chrome Enterprise Core, управление через MDM или домен MCX. На Windows поддерживается Chrome Enterprise Core либо членство устройства в домене Active Directory или Microsoft Entra ID. На Linux администратор может задать обязательную политику через управляемую конфигурацию Chrome. Настраивайте политику для детского браузера, которым управляете, и используйте обычную учётную запись без прав администратора. [Документация политики установки](https://chromeenterprise.google/policies/#ExtensionInstallForcelist)

Получите ID из атрибута `appid` опубликованного `updates.xml`. Добавьте следующую запись в значение политики **ExtensionSettings** детского браузера, подставив этот ID и имя бакета. Сохраните существующие записи для остальных расширений. [Справочник ExtensionSettings](https://support.google.com/chrome/a/answer/9867568?hl=en)

```json
{
  "EXTENSION_ID": {
    "installation_mode": "force_installed",
    "update_url": "https://storage.googleapis.com/BUCKET/chrome/updates.xml",
    "override_update_url": true
  }
}
```

На детском устройстве откройте `chrome://policy`, перезагрузите политики и проверьте, что Chrome применил `ExtensionSettings` без ошибок. В `chrome://extensions` сверьте ID и версию, проверьте пометку администратора и недоступность удаления. Привяжите устройство из интерфейса расширения. После следующего релиза проверьте переход на новую версию с сохранением привязки.

## Удаление после одобрения

Ребёнок отправляет запрос в расширении. Родитель открывает его в приложении macOS и подтверждает удаление для выбранного устройства. Затем администратор снимает принудительную установку **для этого устройства** в той же системе управления Chrome. При общей групповой политике сначала выделите устройство в отдельную группу. Перезагрузите политики на устройстве и проверьте результат в `chrome://extensions`. Если расширение осталось в списке и кнопка удаления уже доступна, удалите его вручную. Приложение записывает решение в Firebase, а изменение политики в первой версии выполняет администратор. В режиме разработки распакованное расширение можно удалить обычной кнопкой Chrome.
