# DAT и iOS-проект: аудит перед расширением

Проверено 2026-12-12 по локальному проекту и публичным материалам Meta DAT iOS SDK `1.1.1`. Это аудит API и структуры, не результат сборки или проверки на iPhone/очках.

## Репозиторий и состояние проекта

- Репозиторий содержит Web App на TypeScript/React и отдельный нативный iOS target в [`ios/FrameLoop`](../ios/FrameLoop/), локальный пакет `FrameLoopCore` и XCTest target приложения.
- Проект закрепляет Meta package `1.1.1`, Swift `6.0`, iOS deployment target `17.2`; опубликованные интерфейсы SDK собраны Swift `6.4` для iOS `17.2`.
- DAT закреплён версией `1.1.1` в `project.pbxproj`; Xcode workflow разрешает Swift Package Manager dependencies.
- `FrameLoopCore` содержит mailbox, pacing, геометрию, reconnect и rate-meter логику с отдельными Swift Package тестами. Приложение использует файловый simulator и общий ограниченный frame pipeline.
- GitHub Actions включают Swift Package tests, iOS Simulator build/test, проверку локализации и сборку неподписанного IPA с проверкой его структуры и транспортного Info.plist.

## Получение кадров и управление сессией сейчас

1. `FrameLoopViewModel.init()` вызывает `Wearables.configure()`. Регистрация запускается отдельной кнопкой через `startRegistration()`, callback обрабатывается `handleUrl(_:)`.
2. По явному нажатию Start создаётся `DeviceSession` с `AutoDeviceSelector`, фильтрующим устройства через `supportsDisplay()`. После `.started` приложение проверяет/запрашивает разрешение камеры очков через Meta AI.
3. К сессии добавляются DAT Display и Camera. Для Camera по умолчанию запрашиваются `.raw`, `.medium`, `15` FPS; до старта доступны перечисленные Meta разрешения/FPS. Затем слушаются `statePublisher`, `errorPublisher` и `videoFramePublisher`.
4. Остановка выполняется кнопкой через `DeviceSession.stop()`. Слушатели удерживаются в `ListenerTokenBag` и очищаются при `.stopped`.

`DATCameraSource` извлекает `CVPixelBuffer` из `VideoFrame.sampleBuffer` и передаёт его в bounded `FramePipeline`; приложение отдельно создаёт `UIImage` для превью/адаптера дисплея. Фактический размер читается из pixel buffer, а входящий FPS измеряется по временным меткам получения кадров. `.raw` соответствует декодированным YUV 4:2:0 (`420v`).

Запрошенный размер не является гарантированным: Meta указывает, что текущий поток может автоматически снизить качество. Фактические размеры нужно считывать из каждого `VideoFrame.sampleBuffer`.

## Текущая обработка и Display API

- DAT camera/display и файловый simulator используют общий bounded `FramePipeline`, который готовит выходной кадр `600×600`. В Release DEBUG-подпись `testN` отсутствует.
- Для каждого кадра строится полный `FlexBox` с изображением. `Display.send(_:)` сериализован; пока вызов не завершился, приложение заменяет один pending-кадр более новым.
- Ошибка `send()` или camera stream показывает локализованное сообщение. При неожиданном обрыве сессии выполняются ограниченные reconnect-попытки с backoff; при уходе в фон сессия останавливается и запускается вручную после возврата.
- Каждый `send()` заменяет полный display view. API не обещает частичную перерисовку, максимальный FPS или подтверждение того, что изображение физически показано. Поэтому длительность `send()` можно измерить, но считать её частотой реального обновления дисплея нельзя.
- Локальный `Image(image:)` подтверждён интерфейсом SDK. iOS `VideoPlayer` в интерфейсе SDK принимает только `Provider.uri(String)`; документация описывает HTTPS MP4, не входной live-frame buffer. Он не подходит как локальный realtime-транспорт без отдельного URL-сервера и противоречил бы политике «без сети».
- Локальный файл можно передать через `VideoFileSource`: AVFoundation декодирует выбранное iOS видео на iPhone, общий bounded pipeline преобразует кадры в изображения `600×600`, затем DAT Display получает последовательные `Image`-обновления. Маршрут не использует DAT `VideoPlayer` или сервер, не запрашивает доступ к камере и не загружает файл.
- Если у файла есть доступная iOS аудиодорожка, она отдельно воспроизводится локальным `AVPlayer` через iOS Bluetooth A2DP. Перед запуском проверяется, что активный аудиовыход — Bluetooth A2DP; без этого звук не запускается. Это стандартный системный аудиомаршрут, не передача аудио компонентом DAT Display. Видео и звук идут разными путями, поэтому синхронизация не гарантируется. При потере A2DP воспроизведение приостанавливается.
- Защищённые DRM-файлы и кодеки, которые iOS не декодирует, не поддерживаются. По умолчанию между `send()` задан минимум `100 ms`, pending queue ограничена latest-frame политикой; реальная частота обновлений, плавность и задержка зависят от устройства/транспорта и не гарантируются SDK.
- Актуальная [Meta audio guide](https://wearables.developer.meta.com/docs/develop/dat/microphones-and-speakers/) описывает для iOS A2DP как профиль вывода и рекомендует проверить `AVAudioSession.currentRoute`. DAT `VideoPlayer` отдельно документирует URL-источник `https` и ограничения MP4; он не является механизмом передачи локального файла с iPhone.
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
- В [`Info.plist`](../ios/FrameLoop/Info.plist) включён `MWDAT.Analytics.OptOut = true`; callback `glassesframeloop`, Bluetooth usage description и настройки External Accessory описаны ниже. Wi-Fi ключи удалены в Classic-only конфигурации. Ключей камеры самого iPhone нет, и кадры не записываются приложением на диск.
- В приложении доступны метрики входного/обработанного/send FPS, стадийной latency, размера входного кадра, dropped frames, thermal state и батареи. `send()` timing означает завершение вызова API, не подтверждение физического обновления дисплея.
- Оптические параметры, гарантированный bitrate, частота фактического показа изображения, end-to-end latency, энергопотребление и численный лимит длительности сессии в проверенных материалах не заданы. Измерить их можно только на целевом комплекте.
- Meta iOS integration guide описывает BLE для control/display и Wi‑Fi как стандартный camera path; для этого default setup без Wi‑Fi-конфигурации она сообщает `StreamError.deviceNotConnected`. Отдельные [maintainer notes Meta](https://github.com/meta/meta-wearables-dat-ios/blob/main/AGENTS.md#step-2-configure-infoplist) указывают, что `external-accessory` и `com.meta.ar.wearable` включают optional Bluetooth Classic путь; streaming guide сообщает о bandwidth-ограничениях Classic. Документы не объясняют, применяется ли `deviceNotConnected` без Wi‑Fi и при включённом Classic path, и не подтверждают camera → Display для Ray-Ban Display на теге `1.1.1`; это остаётся непроверенным.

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

Рабочая среда — Windows и не содержит `xcodebuild`/Swift compiler. iOS build/test и unsigned IPA проверяются GitHub Actions после push в рабочую ветку; CI не проверяет Bluetooth, входящую камеру или реальное изображение на дисплее. Работа на физических очках требует отдельной проверки владельцем.

## Добавление после аудита: локальный simulator pipeline

В последующем этапе добавлены `GlassesSource`, `FrameEnhancer`, `DisplayAdapter` и `GlassesDisplaySink`, `VideoFileSource` и `SimulatorDisplaySink`. Входной `AsyncStream` ограничен политикой `bufferingNewest(1)`, результат готовится в размер `600×600`, а sender сохраняет сериализацию и один заменяемый pending frame. На телефоне доступны FPS, времена стадий, задержка до завершения `send()`, thermal state, батарея и число dropped frames.

Этот simulator работает без DAT и явно помечен `DEMO / MOCK`. DAT camera/display используют `DATCameraSource` и `DATDisplaySink` поверх того же pipeline; camera stream запускается после готовности display. Добавлены zoom ROI, Metal-backed Core Image sharpening, Lanczos scaling, пространственное шумоподавление Balanced, режимы вывода/обработки, pacing и adaptive mode; PiP использует мини-карту ROI. Стабилизация, multi-frame SR и Core ML-модель ещё не реализованы. Сборка и тесты по-прежнему не запускались: доступного Swift/Xcode в рабочей Windows-среде нет, а GitHub Actions можно проверить только после публикации коммитов пользователем.

## Бесплатная подпись и unsigned IPA

- Единый Bundle ID приложения вынесен в `ios/FrameLoop/App.xcconfig`: `com.petrozabashta.glasseszoom`. Это значение выбрано для проекта, но не подтверждено в Apple Developer или Meta Wearables Developer Center. Перед использованием нужно зарегистрировать/согласовать именно его в проекте Meta; доступность и поведение регистрации с бесплатным Apple ID требуют проверки пользователем.
- Для Developer Mode используется custom callback scheme `glassesframeloop://` в `MWDAT.AppLinkURLScheme` и `glassesframeloop` в `CFBundleURLTypes`. Meta описывает custom scheme как Developer Mode callback, а для production — HTTPS Universal Link с Associated Domains и AASA. Production-настройки в этот проект не добавлялись.
- Аудит до Classic-перехода обнаружил в `FrameLoop.entitlements` только `com.apple.developer.networking.HotspotConfiguration`; `wifi-info` отсутствовал. В проекте не было App Groups, Associated Domains, Push, Keychain Access Groups или других capabilities; системных `SystemCapabilities` в `project.pbxproj` нет. Теперь файл entitlements удалён, а `CODE_SIGN_ENTITLEMENTS` убран из app target. CI дополнительно проверяет, что в archive entitlement metadata не вернулись Hotspot Configuration или Wi-Fi Information.
- `Info.plist` задаёт `UISupportedExternalAccessoryProtocols = [com.meta.ar.wearable]`, `UIBackgroundModes = [bluetooth-central, bluetooth-peripheral, external-accessory]`, `NSBluetoothAlwaysUsageDescription`, `LSApplicationQueriesSchemes = [fb-viewapp]`, `MWDAT.MetaAppID = 0` и callback `glassesframeloop://`. `NSLocalNetworkUsageDescription` и `NSBonjourServices` удалены как настройки Wi-Fi-пути. В `UIBackgroundModes` не добавлен `processing`: проверенные руководства не показывают, что он нужен этому foreground-only приложению.
- DAT соединение/управление и Display настроены на Bluetooth LE, камера — на optional Bluetooth Classic External Accessory path. SDK 1.1.1 публично сообщает `LinkState` и состояние потока, но не идентификатор активного транспорта. Поэтому диагностика показывает настроенную конфигурацию, связь/состояние потока, размер фактически полученного `CVPixelBuffer` и измеренный входящий FPS; она не выдаёт конфигурацию за аппаратно подтверждённый канал.
- `MWDAT.MetaAppID` равен строке `0` для Developer Mode; `ClientToken` оставлен пустым, `TeamID` берётся из `DEVELOPMENT_TEAM`. Meta указывает, что Developer Mode пропускает attestation; production credentials/capabilities не добавлялись. `fb-viewapp` включён в `LSApplicationQueriesSchemes` для открытия Meta AI во время registration flow.
- CI архивирует приложение с `CODE_SIGNING_ALLOWED=NO`, поэтому архив не содержит подписи или provisioning profile; `MWDAT.TeamID` будет пустым, если он не был задан через Xcode build settings. Meta указывает, что Developer Mode пропускает attestation; при попытке использовать production-аттестацию требуются верные MetaAppID, ClientToken и Apple Team ID. В CI ни один из этих секретов/идентификаторов не добавляется.
- При необходимости локально можно подготовить отдельный IPA скриптом `ios/tools/configure_unsigned_ipa.py`: он сохраняет исходный архив, синхронизирует Info.plist с Bundle ID из xcconfig и предлагает необязательно указать Team ID. Вводить туда Apple ID, пароль, provisioning profile, certificate или Meta token нельзя и не требуется; для Developer Mode Team ID следует оставлять пустым, если Meta не сообщает обратное.
- Текущий workflow собирает unsigned IPA, проверяет единственный `Payload/GlassesZoom.app`, required Bluetooth Classic Info.plist keys, callback, Bundle ID, executable, отсутствие `embedded.mobileprovision` и запрещённых Wi-Fi entitlements в archive metadata, затем выводит SHA-256. Отдельно запускаются Swift Package tests, iOS Simulator build/test и Windows-тесты IPA-конфигуратора. CI не доказывает, что DAT 1.1.1 выберет Bluetooth Classic или что приложение подключится к физическим очкам.
- Источники ограничений Personal Team: [Apple Developer account overview](https://developer.apple.com/help/account/basics/about-your-developer-account) указывает до 10 App IDs, 3 устройств, 3 установленных приложения на устройстве и истечение профиля через 7 дней. [Sideloadly FAQ](https://sideloadly.io/faq.html) подтверждает повторную подпись тем же Apple ID и Bundle ID для замены установленного приложения; App-specific password у Sideloadly доступен только для платного Apple Developer ID.
- API для чтения оставшегося срока provisioning profile не используется. Экран About показывает только marketing version, build number и фактический Bundle ID; onboarding напоминает о 7-дневном сроке и переустановке поверх существующей версии.
- Для диагностики исходников приложения не найдено `URLSession`, HTTP-клиента или сетевой загрузки изображений; кадры проходят локальный pipeline и не записываются приложением в файл. В DAT включён `MWDAT.Analytics.OptOut = true`. С текущей Classic-only конфигурацией приложение не запрашивает Wi-Fi/Local Network permissions. Поведение стороннего SDK и фактический транспорт нужно оценивать отдельно.

## Дополнение: Bluetooth Classic transport configuration

- Текущая официальная [iOS integration guide](https://wearables.developer.meta.com/docs/develop/dat/build-integration-ios/) перечисляет Hotspot Configuration, `NSLocalNetworkUsageDescription` и `_bonjour._tcp` для Wi-Fi camera path и говорит, что Wi-Fi — default. Отдельная актуальная [инструкция репозитория Meta](https://github.com/meta/meta-wearables-dat-ios/blob/main/AGENTS.md#step-2-configure-infoplist) описывает `external-accessory` + `com.meta.ar.wearable` как optional Bluetooth Classic path. Это актуальные материалы Meta, а не version-locked инструкция тега 1.1.1; тег SDK содержит только бинарные frameworks и не включает публичный полноценный camera sample.
- Запрошенные iOS resolution/FPS теперь настраиваются до запуска. Значения по умолчанию — `medium` (`504×896`) и `15 FPS`; документированные варианты — `high`/`medium`/`low` (`720×1280`, `504×896`, `360×640`) и `2`/`7`/`15`/`24`/`30 FPS`. Метрики используют реальные размеры входного pixel buffer и измеренное поступление кадров. Автоматическая адаптация DAT всё ещё может менять доставляемое качество/FPS.
- В диагностике `Transport` означает настроенную конфигурацию (`Bluetooth Classic` для камеры; `Bluetooth LE` для control/display), не runtime telemetry. `LinkState` — только connected/disconnected состояние, не тип транспорта.
- `Device unavailable`, `deviceNotConnected`, `deviceNotFound`, `noEligibleDevice` и соответствующие ошибки разрешений показывают локализованную подсказку проверить Developer Mode, доступность DAT/совместимость очков и Bluetooth. Наличие текста подсказки не доказывает, что конфигурация Classic устраняет исходную ошибку.
- Meta сейчас не поддерживает App Store submission для DAT и предупреждает, что использование `ExternalAccessory` может привести к отказу из-за MFi/Privacy Manifest требований; maintainer notes отдельно упоминают возможный запрос MFi PPID для optional Classic path. Здесь IPA предназначен для личного sideloading, но это не подтверждает совместимость или работу транспорта.
- Результаты CI после этих изменений относятся только к source/IPA metadata и simulator compilation/tests. Реальное установление транспорта, входящие кадры, показ на дисплее, разрешение/FPS, задержка и пропускная способность требуют iPhone и Meta Ray-Ban Display.

Официальные источники по сборке и настройке: [Meta iOS integration guide](https://wearables.developer.meta.com/docs/develop/dat/build-integration-ios/), [Meta repository transport notes](https://github.com/meta/meta-wearables-dat-ios/blob/main/AGENTS.md#step-2-configure-infoplist), [Meta setup and Developer Mode guide](https://wearables.developer.meta.com/docs/develop/dat/getting-started-toolkit/), [DAT SDK 1.1.1 README](https://github.com/meta/meta-wearables-dat-ios/blob/1.1.1/README.md), [Meta SDK discussion mentioning `fb-viewapp`](https://github.com/meta/meta-wearables-dat-ios/discussions/98), [Apple Personal Team limits](https://developer.apple.com/help/account/basics/about-your-developer-account) и [Sideloadly FAQ](https://sideloadly.io/faq.html).
