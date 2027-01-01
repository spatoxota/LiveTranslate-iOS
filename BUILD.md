# Сборка и установка P0

P0 проверяет нативный захват экрана и доступного внутреннего звука, а также обновление диагностического окна «Картинка в картинке». Он ещё не распознаёт речь и не переводит. В облако уходит только код проекта; записи с экрана, звук и ключи не входят в сборку и не отправляются самим приложением.

## GitHub Actions

1. Открой вкладку **Actions**, работу **iPhone P0 package**, затем **Run workflow**. Проверка также запускается автоматически при первом добавлении процесса в `main` и при изменении сборки или кода в PR из этого же публичного репозитория.
2. Дождись завершения задания **build**. В разделе **Artifacts** скачай `LiveTranslateProbe-P0` и распакуй внешний ZIP. Внутри находятся `LiveTranslateProbe-P0.ipa` и `SHA256SUMS.txt`. Сам IPA распаковывать для AltStore не нужно.
3. На Windows из папки с двумя файлами проверь хеш в PowerShell:

   ```powershell
   $expected = ((Get-Content .\SHA256SUMS.txt -Raw).Trim() -split '\s+')[0]
   $actual = (Get-FileHash .\LiveTranslateProbe-P0.ipa -Algorithm SHA256).Hash
   if ($expected -notmatch '^[0-9a-fA-F]{64}$' -or $actual -ine $expected) {
       throw 'Файл не совпадает с контрольной суммой сборки'
   }
   ```

GitHub использует стандартный раннер `macos-15` (бесплатный для публичного репозитория), Xcode 16.4, SDK iPhoneOS 18.5, архитектуру arm64 и минимальную iOS 18.0 для приложения и расширения. Приватный репозиторий не запускает это задание. Проверяются наличие единственного встраиваемого `.appex`, его идентификатор ReplayKit и одинаковые права App Group в обеих подписях. Workflow не использует учётную запись Apple, сертификаты или приватные ключи. Он не запускает приложение на телефоне.

## Windows и личный iPhone

1. Установи [AltStore Classic для Windows](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows) по инструкции разработчика. Если понадобится включить режим разработчика на iPhone, следуй [инструкции Apple](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device), а не меняй другие настройки безопасности.
2. В AltStore выбери свой `.ipa` из «Файлов». Если будет вопрос о расширении, **сохрани его**. Расширение нужно для системной трансляции. Apple Account вводится только локально в AltServer/AltStore, не в GitHub, чате или журнале.
3. Проверь, что приложение **LiveTranslate Probe** открывается и в системном меню трансляции видно расширение **LiveTranslate Broadcast**. Не принимай неподвижное окно за успех: скачанные через CI файлы не подтверждают, что iOS запустила расширение или что App Group работает после переподписи.

У IPA только технические ad-hoc подписи, без профилей. Они нужны, чтобы AltStore смог прочитать запрошенные права; **это ещё не устанавливаемая Apple-подпись**. Подготовку профиля и переподпись выполняет AltStore на стороне пользователя. [Профили бесплатной Personal Team Apple действуют 7 дней](https://developer.apple.com/help/account/basics/about-your-developer-account/). Если подпись или расширение не проходят, сохрани текст ошибки без Apple ID и других персональных данных. Этот этап не требует покупать подписку.

## Сборка на Mac

С Xcode 16.4 и установленным SDK iPhoneOS:

```bash
DEVELOPER_DIR=/Applications/Xcode_16.4.app/Contents/Developer \
  bash scripts/build-test-ipa.sh ./out
```

Команда откажется перезаписывать предыдущие файлы. Для отладки Xcode открывай `LiveTranslateProbe.xcodeproj`: предварительно выбери свою команду подписи в обоих таргетах и доступную ей общую App Group. Не добавляй локальные настройки команды, ключи или профили в репозиторий.

### Источники

- [GitHub: стандартные облачные раннеры](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) и [конфигурация macos-15](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-arm64-Readme.md#xcode).
- [Apple: формат подписей и порядок подписи вложенных компонентов](https://developer.apple.com/documentation/xcode/using-the-latest-code-signature-format), [права в подписи](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles).
- [AltStore: определение App Groups по правам приложения](https://github.com/altstoreio/AltStore/blob/56854e66fef2eac32dad88dcbad1dc131d430e60/AltStore/Operations/FetchProvisioningProfilesOperation.swift#L385-L481) и [обработка идентификаторов при переподписи](https://github.com/altstoreio/AltStore/blob/56854e66fef2eac32dad88dcbad1dc131d430e60/AltStore/Operations/ResignAppOperation.swift#L112-L139).
