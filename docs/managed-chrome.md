# Установка в управляемый Chrome и выпуск обновлений

Chrome проверяет подпись CRX и периодически запрашивает [updates.xml](https://github.com/AlxVoropaev/batya-addon/releases/latest/download/updates.xml) из последнего GitHub Release. Манифест указывает на подписанный пакет конкретной версии в том же репозитории. GitHub выдаёт оба файла по HTTPS без авторизации. Журнал семьи хранится отдельно в Firebase Realtime Database. [Формат обновлений Chrome](https://developer.chrome.com/docs/extensions/how-to/distribute/host-on-linux) · [Постоянная ссылка на файл последнего релиза](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases)

## Выпуск новой версии

Для сборок используется один постоянный RSA-ключ. Его закрытая часть хранится в секрете GitHub Actions `CRX_SIGNING_KEY`. Сохраните резервную копию ключа вне репозитория. Замена ключа меняет ID расширения, и Chrome перестаёт принимать такие пакеты как обновления установленного расширения.

Для выпуска измените `version` в `extension/manifest.json`, зафиксируйте изменения и отправьте тег с той же версией, например `v0.1.0`. В релизе появятся `batya-0.1.0.crx` и `updates.xml`. Workflow проверяет ID и номер версии по предыдущему релизу, публикует оба файла и проверяет их доступность без авторизации. Chrome устанавливает только более новые версии. При откате к прежнему коду выпустите его с увеличенной версией. [Релизы GitHub](https://cli.github.com/manual/gh_release_create)

Для локальной проверки упаковки без публикации выполните из корня проекта (на Linux укажите путь к своему Chrome).

```sh
python3 scripts/release.py --key /path/to/chrome-signing.pem --tag v0.1.0 \
  --chrome '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' \
  --repository-url 'https://github.com/AlxVoropaev/batya-addon' --out /tmp/batya-release
```

## Установка в детском профиле

Для принудительной установки вне Chrome Web Store на macOS нужен браузер, зарегистрированный в Chrome Enterprise Core, управление через MDM или домен MCX. На Windows поддерживается Chrome Enterprise Core либо членство устройства в домене Active Directory или Microsoft Entra ID. На Linux администратор может задать обязательную политику через управляемую конфигурацию Chrome. Настраивайте политику для детского браузера, которым управляете, и используйте обычную учётную запись без прав администратора. [Документация политики установки](https://chromeenterprise.google/policies/#ExtensionInstallForcelist)

Добавьте следующую запись в значение политики **ExtensionSettings** детского браузера. ID подписанного пакета можно сверить с атрибутом `appid` опубликованного `updates.xml`. Сохраните существующие записи для остальных расширений. [Справочник ExtensionSettings](https://support.google.com/chrome/a/answer/9867568?hl=en)

```json
{
  "hgpiacmkaegkfmoaefjampeehbplcooa": {
    "installation_mode": "force_installed",
    "update_url": "https://github.com/AlxVoropaev/batya-addon/releases/latest/download/updates.xml",
    "override_update_url": true
  }
}
```

На детском устройстве откройте `chrome://policy`, перезагрузите политики и проверьте, что Chrome применил `ExtensionSettings` без ошибок. В `chrome://extensions` сверьте ID и версию, проверьте пометку администратора и недоступность удаления. Привяжите устройство из интерфейса расширения. После следующего релиза проверьте переход на новую версию с сохранением привязки.

## Удаление после одобрения

Ребёнок отправляет запрос в расширении. Родитель открывает его в приложении macOS и подтверждает удаление для выбранного устройства. Затем администратор снимает принудительную установку **для этого устройства** в той же системе управления Chrome. При общей групповой политике сначала выделите устройство в отдельную группу. Перезагрузите политики на устройстве и проверьте результат в `chrome://extensions`. Если расширение осталось в списке и кнопка удаления уже доступна, удалите его вручную. Приложение записывает решение в Firebase, а изменение политики в первой версии выполняет администратор. В режиме разработки распакованное расширение можно удалить обычной кнопкой Chrome.
