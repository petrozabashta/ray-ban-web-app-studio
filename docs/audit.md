# DAT и iOS-проект: аудит перед расширением

Проверено 2026-12-12 по локальному проекту и публичным материалам Meta DAT iOS SDK `1.1.1`. Это аудит API и структуры, не результат сборки или проверки на iPhone/очках.

## Репозиторий и состояние проекта

- Репозиторий содержит Web App на TypeScript/React и отдельный нативный iOS target в [`ios/FrameLoop`](../ios/FrameLoop/). Нативный target — небольшой вручную созданный Xcode project с одним приложением, тремя Swift-файлами и без test target.
- Проект закрепляет Meta package `1.1.1`, Swift `6.0`, iOS deployment target `17.2`; опубликованные интерфейсы SDK собраны Swift `6.4` для iOS `17.2`.
- `Package.resolved` в репозитории отсутствует. DAT закреплён точной версией в `project.pbxproj`, но фактически разрешённый граф зависимостей пока не зафиксирован lock-файлом.
- Локального Swift Package `FrameLoopCore`, интерфейсов источника/приёмника, видеофайлового симулятора и Swift-тестов нет.
- Существующие Actions проверяют Web App на Linux; iOS build/test workflow отсутствует.
- Рабочее дерево содержит посторонние незакоммиченные изменения Web/PHP-файлов. Они не относятся к этому аудиту и не должны попадать в коммиты iOS-работ.

## Получение кадров и управление сессией сейчас

1. `FrameLoopViewModel.init()` вызывает `Wearables.configure()`. Регистрация запускается отдельной кнопкой через `startRegistration()`, callback обрабатывается `handleUrl(_:)`.
2. По явному нажатию Start создаётся `DeviceSession` с `AutoDeviceSelector`, фильтрующим устройства через `supportsDisplay()`. После `.started` приложение проверяет/запрашивает разрешение камеры очков через Meta AI.
3. К сессии добавляются DAT Display и Camera. Для Camera запрашиваются `.raw`, `.high`, `15` FPS; затем слушаются `statePublisher`, `errorPublisher` и `videoFramePublisher`.
4. Остановка выполняется кнопкой через `DeviceSession.stop()`. Слушатели удерживаются в `ListenerTokenBag` и очищаются при `.stopped`.

Кадры не являются готовым `CMSampleBuffer` в модели приложения: текущий обработчик сразу вызывает `VideoFrame.makeUIImage()` и хранит `UIImage`. Сам DAT `VideoFrame` в SDK 1.1.1 предоставляет `sampleBuffer: CMSampleBuffer`; для `.raw` официальный guide извлекает `CVPixelBuffer` из этого sample buffer и читает фактические размеры через `CVPixelBufferGetWidth/Height`. `.raw` соответствует декодированным YUV 4:2:0 (`420v`). Для максимального контроля над памятью, ROI и Metal следующий этап должен передавать именно pixel buffer в bounded pipeline, не создавать промежуточный `UIImage` на каждом входном кадре.

Запрошенный размер не является гарантированным: Meta указывает, что текущий поток может автоматически снизить качество. Фактические размеры нужно считывать из каждого `VideoFrame.sampleBuffer`.

## Текущая обработка и Display API

- Сейчас обработки изображения нет: последний `UIImage` одновременно служит превью на телефоне и payload для DAT Display.
- Для каждого кадра строится полный `FlexBox` с `Image(image: UIImage, ...)` и подписью `testN`. `Display.send(_:)` вызван асинхронно; пока вызов не завершился, приложение заменяет один pending-кадр более новым.
- Ошибка `send()` показывает alert и отключает повторные попытки до перезапуска сессии. Ошибки сессии и camera stream также показываются; автоматического переподключения нет.
- Каждый `send()` заменяет полный display view. API не обещает частичную перерисовку, максимальный FPS или подтверждение того, что изображение физически показано. Поэтому длительность `send()` можно измерить, но считать её частотой реального обновления дисплея нельзя.
- Локальный `Image(image:)` подтверждён интерфейсом SDK. iOS `VideoPlayer` в интерфейсе SDK принимает только `Provider.uri(String)`; документация описывает HTTPS MP4, не входной live-frame buffer. Он не подходит как локальный realtime-транспорт без отдельного URL-сервера и противоречил бы политике «без сети».
- Документация задаёт для дисплея `600×600`. Для изображения разумно готовить payload этого размера; передача более крупного локального bitmap не создаёт деталей на дисплее и может увеличить задержку.

## Документированные профили камеры

| `StreamingResolution` | Размер по документации |
|---|---:|
| `.high` | `720×1280` |
| `.medium` | `504×896` |
| `.low` | `360×640` |

Документация перечисляет запрашиваемые значения FPS `2`, `7`, `15`, `24`, `30`. Описанная автоматическая лестница при ограниченном Bluetooth Classic сначала снижает разрешение, затем FPS, но не ниже `15`; точное поведение при явном запросе `2`/`7` следует уточнить экспериментом, поскольку эти два описания не полностью согласованы. Поток сжимается адаптивно, поэтому номинальное разрешение не гарантирует качество исходного сенсора.

Camera raw-frame delivery прекращается в фоне; `.hvc1` может продолжаться, но требует обработки сжатого HEVC. Для интерактивного zoom по умолчанию безопаснее оставаться в foreground и остановить поток при уходе приложения в фон.

## Физический предел zoom

Портретный high-кадр `720×1280` даёт около `720×720` исходных пикселей для квадратного ROI. На дисплее `600×600` это около `1.2×` геометрического запаса до увеличения исходных пикселей. Уже выше этого масштаба интерполяция не добавляет измеренных деталей; `8–10×` потребует увеличивать примерно `72–90` исходных пикселей до `600`. Super-resolution может улучшить воспринимаемую резкость, но не восстановить гарантированно потерянную оптикой/компрессией информацию.

Поток может фактически быть меньше `720×1280`, а crop/стабилизация уже применены на стороне устройства. Поэтому максимальный качественный zoom нужно вычислять по реальному размеру каждого кадра и выбранному ROI, а не только по настройке `.high`.

## Ошибки, приватность и недостающие механизмы

- Текущий код обрабатывает state/error events сессии, display и stream, но не реализует восстановление потерянного соединения, повторное создание остановленного Camera capability или восстановление UI после background/foreground.
- Входящий FPS, FPS обработки/отправки, времена стадий, задержка до завершения `send()`, thermal state и число сбросов пока не измеряются.
- В [`Info.plist`](../ios/FrameLoop/Info.plist) включён `MWDAT.Analytics.OptOut = true`; определены callback, Bluetooth и Local Network/Bonjour ключи. Ключей камеры самого iPhone нет, и кадры не записываются приложением на диск.
- Оптические параметры, гарантированный bitrate, частота фактического показа изображения, end-to-end latency, энергопотребление и численный лимит длительности сессии в проверенных материалах не заданы. Измерить их можно только на целевом комплекте.
- Документация о транспорте камеры неоднозначна: страница streaming описывает Bluetooth Classic как ограничение пропускной способности, а iOS integration также описывает Wi‑Fi/Local Network/Hotspot Configuration. Не следует закладывать собственный транспорт или обещать bitrate до проверки на устройстве.

## Inputs и тестирование без физических очков

- В `1.1.1` есть `MWDATInputs`: `InputEvent` содержит `.nav`, `.select`, `.back`, `.button`, `.capture`, `.drag`; источники включают `.neuralBand` и `.neuralBandDrag`. Это семантические события, не сырой сигнал датчика. Capability обозначена Meta как beta и поддерживается только в development/beta release channels; для обычного канала публикации её доступность не гарантирована.
- DAT 1.1.1 включает `MWDATMockDevice`; официальная документация умеет симулировать `.metaRayBanDisplay`, подавать bundled video feed в MockCameraKit и показывать display content через Chrome Simulator из iOS Simulator. Chrome preview доступен на компьютере-хосте, не в приложении на физическом iPhone.
- Дополнительно нужен локальный `VideoFileSource` и окно `600×600`: это позволит независимо проверять pipeline/ROI и не требовать DAT или камеры iPhone. MockDeviceKit остаётся полезным интеграционным тестом DAT и display adapter.
- Публичный тег SDK распространяет binary `.xcframework` с `.swiftinterface`, `Package.swift`, `README` и changelog. Исходники реализации framework в теге не опубликованы; API проверяется по официальным документационным reference и интерфейсам. Полноценный CameraAccess sample не содержится в опубликованном наборе файлов тега `1.1.1`.

## Источники

- [DAT streaming guide](https://wearables.developer.meta.com/docs/develop/dat/streaming), [camera stream processing](https://wearables.developer.meta.com/docs/develop/dat/camera-stream-processing/) и [iOS `VideoFrame` reference](https://wearables.developer.meta.com/docs/reference/ios_swift/dat/1.1/mwdatcamera_videoframe).
- [iOS `StreamConfiguration` reference](https://wearables.developer.meta.com/docs/reference/ios_swift/dat/1.1/mwdatcamera_streamconfiguration) и [iOS Display guide](https://wearables.developer.meta.com/docs/develop/dat/display-ios/).
- [Display simulation](https://wearables.developer.meta.com/docs/develop/dat/display-simulation/) и [Inputs guide](https://wearables.developer.meta.com/docs/develop/dat/inputs/).
- [SDK tag `1.1.1`](https://github.com/meta/meta-wearables-dat-ios/tree/1.1.1), [`Package.swift`](https://github.com/meta/meta-wearables-dat-ios/blob/1.1.1/Package.swift), [`README`](https://github.com/meta/meta-wearables-dat-ios/blob/1.1.1/README.md), [`CHANGELOG`](https://github.com/meta/meta-wearables-dat-ios/blob/1.1.1/CHANGELOG.md) и опубликованные `MWDATCamera`, `MWDATCore`, `MWDATDisplay`, `MWDATInputs` Swift interfaces в binary XCFrameworks.

## Окружение и ограничения аудита

Рабочая среда — Windows и не содержит `xcodebuild`/Swift compiler. iOS build/test workflow уже добавлен в `.github/workflows/ios-build.yml`, но не запускался: локальные коммиты сами по себе не запускают GitHub Actions. Сборка приложения, тесты на симуляторе и работа на физических очках остаются непроверенными.

## Добавление после аудита: локальный simulator pipeline

В последующем этапе добавлены `GlassesSource`, `FrameEnhancer`, `DisplayAdapter` и `GlassesDisplaySink`, `VideoFileSource` и `SimulatorDisplaySink`. Входной `AsyncStream` ограничен политикой `bufferingNewest(1)`, результат готовится в размер `600×600`, а sender сохраняет сериализацию и один заменяемый pending frame. На телефоне доступны FPS, времена стадий, задержка до завершения `send()`, thermal state, батарея и число dropped frames.

Этот simulator работает без DAT и явно помечен `DEMO / MOCK`. DAT camera/display используют `DATCameraSource` и `DATDisplaySink` поверх того же pipeline; camera stream запускается после готовности display. Добавлены zoom ROI, Metal-backed Core Image sharpening, Lanczos scaling, пространственное шумоподавление Balanced, режимы вывода/обработки, pacing и adaptive mode; PiP использует мини-карту ROI. Стабилизация, multi-frame SR и Core ML-модель ещё не реализованы. Сборка и тесты по-прежнему не запускались: доступного Swift/Xcode в рабочей Windows-среде нет, а GitHub Actions можно проверить только после публикации коммитов пользователем.

## Бесплатная подпись и unsigned IPA

- Единый Bundle ID приложения вынесен в `ios/FrameLoop/App.xcconfig`: `com.petrozabashta.glasseszoom`. Это значение выбрано для проекта, но не подтверждено в Apple Developer или Meta Wearables Developer Center. Перед использованием нужно зарегистрировать/согласовать именно его в проекте Meta; доступность и поведение регистрации с бесплатным Apple ID требуют проверки пользователем.
- Для Developer Mode используется custom callback scheme `glassesframeloop://` в `MWDAT.AppLinkURLScheme` и `glassesframeloop` в `CFBundleURLTypes`. Meta описывает custom scheme как Developer Mode callback, а для production — HTTPS Universal Link с Associated Domains и AASA. Production-настройки в этот проект не добавлялись.
- В `FrameLoop.entitlements` оставлен только `com.apple.developer.networking.HotspotConfiguration`: текущий Meta iOS integration guide требует его для подключения телефона к Wi-Fi сети, используемой видеопотоком очков. Документация не подтверждает, что Personal Team обязательно позволяет подписывать это entitlement; unsigned archive и CI не могут установить это. Если Sideloadly отклонит entitlement, удалять его нельзя без потери требуемого Wi-Fi camera path.
- В приложении нет App Groups, Associated Domains, Push, Keychain Access Groups или дополнительных entitlement. `bluetooth-central` — background mode из Info.plist, а не entitlement; Meta указывает его для Bluetooth LE control/session. Camera, Local Network и Bluetooth permission prompts инициируются не при запуске приложения.
- CI архивирует приложение с `CODE_SIGNING_ALLOWED=NO`, поэтому архив не содержит подписи или provisioning profile; `MWDAT.TeamID` будет пустым, если он не был задан через Xcode build settings. Meta указывает, что Developer Mode пропускает attestation; при попытке использовать production-аттестацию требуются верные MetaAppID, ClientToken и Apple Team ID. В CI ни один из этих секретов/идентификаторов не добавляется.
- При необходимости локально можно подготовить отдельный IPA скриптом `ios/tools/configure_unsigned_ipa.py`: он сохраняет исходный архив, синхронизирует Info.plist с Bundle ID из xcconfig и предлагает необязательно указать Team ID. Вводить туда Apple ID, пароль, provisioning profile, certificate или Meta token нельзя и не требуется; для Developer Mode Team ID следует оставлять пустым, если Meta не сообщает обратное.
- Текущий workflow собирает именно unsigned IPA, проверяет наличие одного `Payload/GlassesZoom.app`, Info.plist и исполняемого файла, отсутствие `embedded.mobileprovision`, и выводит SHA-256. Отдельно запускаются Swift Package tests, iOS Simulator build/test и Windows-тесты локального IPA-конфигуратора. Ни одна из этих проверок не доказывает, что бесплатная подпись пропустит Hotspot Configuration или что приложение подключится к физическим очкам.
- Источники ограничений Personal Team: [Apple Developer account overview](https://developer.apple.com/help/account/basics/about-your-developer-account) указывает до 10 App IDs, 3 устройств, 3 установленных приложения на устройстве и истечение профиля через 7 дней. [Sideloadly FAQ](https://sideloadly.io/faq.html) подтверждает повторную подпись тем же Apple ID и Bundle ID для замены установленного приложения; App-specific password у Sideloadly доступен только для платного Apple Developer ID.
- API для чтения оставшегося срока provisioning profile не используется. Экран About показывает только marketing version, build number и фактический Bundle ID; onboarding напоминает о 7-дневном сроке и переустановке поверх существующей версии.
- Для диагностики исходников приложения не найдено `URLSession`, HTTP-клиента или сетевой загрузки изображений; кадры проходят локальный pipeline и не записываются приложением в файл. В DAT включён `MWDAT.Analytics.OptOut = true`. DAT всё равно использует локальные Bluetooth/Wi-Fi и Meta AI flows; поведение стороннего SDK и реального транспорта нужно оценивать отдельно.

Официальные источники по сборке и настройке: [Meta iOS integration guide](https://wearables.developer.meta.com/docs/develop/dat/build-integration-ios/), [Meta setup and Developer Mode guide](https://wearables.developer.meta.com/docs/develop/dat/getting-started-toolkit/), [DAT SDK 1.1.1 README](https://github.com/meta/meta-wearables-dat-ios/blob/1.1.1/README.md), [Apple Personal Team limits](https://developer.apple.com/help/account/basics/about-your-developer-account) и [Sideloadly FAQ](https://sideloadly.io/faq.html).
