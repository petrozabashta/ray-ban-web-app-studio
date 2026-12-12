# Feasibility: iPhone camera processing and Meta Ray-Ban Display

Проверено 2026-12-12 по актуальной публичной документации Meta Wearables Device Access Toolkit (DAT) v1.1 и официальному репозиторию iOS SDK. Последний опубликованный iOS SDK tag — 1.1.1 (2026-12-09). Это разведка, не измерение на iPhone или очках. Документация не задаёт ряд характеристик live-передачи; такие пробелы отмечены явно.

## Краткий вывод

- Получать видеокадры очков на iPhone и обрабатывать их локально — поддерживаемый DAT сценарий.
- Получить `UIImage` из камеры и отправить её как локальное изображение в DAT Display API — документированные операции.
- DAT Display API не документирует видеовход из приложения и частоту обновления изображений. Каждый `display.send()` заменяет весь экран; скорость передачи и подтверждение фактического показа кадра не гарантированы опубликованным контрактом. Поэтому режим live с end-to-end задержкой `< 200 мс` пока **не подтверждён**.
- Приоритет приватности совместим с локальной обработкой, но телеметрия DAT включена по умолчанию. Для отказа от неё документация задаёт `MWDAT.Analytics.OptOut = true` в `Info.plist`. В опубликованных категориях перечислены эксплуатационные метаданные; кадры изображения среди примеров не указаны.
- Исходный видеопоток максимум `720×1280` (до автоматического снижения); квадратное окно `600×600` не увеличивает детализацию. При high-разрешении идеальный геометрический запас для квадратного ROI — около `1.2×` по ширине (`720/600`), до учёта компрессии, оптики и стабилизации. Дальнейший zoom — интерполяция/SR, а не новые измеренные детали.

## A. SDK, iOS, регистрация и Developer Mode

- Последний опубликованный DAT iOS tag — `1.1.1` от 2026-12-09; документация API имеет версию `v1.1`. Пакет подключается через Swift Package Manager из [`meta/meta-wearables-dat-ios`](https://github.com/meta/meta-wearables-dat-ios). Поддерживаются iOS 17.2+ и Xcode 26.4+.
- Последняя таблица version dependencies содержит запись DAT `1.1.0`: Meta AI iOS V292 и firmware очков V130 или новее. Отдельной строки для SDK `1.1.1` на странице нет; точную матрицу 1.1.1 нужно подтвердить у Meta/на целевых устройствах. Возможности также могут быть включены поэтапно на стороне Meta, поэтому версии сами по себе не гарантируют доступность каждой capability.
- Нужны зарегистрированный bundle ID, проект в Wearables Developer Center и настройки `MWDAT` (`AppLinkURLScheme`, `MetaAppID`, `ClientToken`, `TeamID`). В Developer Mode используется custom URL scheme; значения идентификаторов должны соответствовать конфигурации приложения.
- Очки нужно сопрячь с Meta AI, обновить, затем в Meta AI открыть **Settings → App Info**, нажать номер версии приложения пять раз и включить **Developer Mode**. Для Display также требуется установить DAT на очки через Meta AI; документация сообщает о Wi‑Fi-приглашении на iOS и установке примерно за 5–10 секунд.
- С 2026-12-09 Developer Mode требует верификацию developer account (business verification или identity verification) и designated test account. Для выдачи приглашений в частный release channel нужна верификация организации.
- Для соединения с приложением iOS требуется callback, Bluetooth usage description и background mode из инструкции Meta. Разрешение на камеру очков выдаётся отдельно через Meta AI (`Allow once` / `Allow always`). `NSCameraUsageDescription` относится к камере самого iPhone, если она используется как mock feed, а не к камере очков.
- Важное для этого репозитория: здесь сейчас Web App, не обнаружен нативный iOS/Xcode target. DAT native iOS app и Web App — отдельные клиенты и API. Текущая рабочая машина Windows не позволяет проверить Xcode-сборку или Metal/Core ML на устройстве.

## B. Camera streaming

- Документированные iOS профили: `low` — `360×640`, `medium` — `504×896`, `high` — `720×1280`; допустимые запрашиваемые частоты — 2, 7, 15, 24 и 30 FPS. При ограничении канала SDK может понизить разрешение/частоту; для каждого кадра следует читать фактический размер из sample buffer.
- Кадры `.raw` — декодированные YUV 4:2:0 (`420v`) в `CMSampleBuffer` с доступным `CVPixelBuffer`. `.hvc1` отдаёт сжатые HEVC `CMSampleBuffer`. Raw-кадры прекращают поступать, когда приложение в фоне; HEVC может поступать и в фоне, но для обработки его придётся декодировать.
- До передачи приложение получает поток уже обрезанным к 9:16, скорректированным от дисторсии, стабилизированным и сжатым HEVC. Это сужает поле зрения относительно отдельного фото; оптические параметры камеры SDK не предоставляет.
- Для камеры требуются DAT camera permission и активная сессия. Сессии могут прерываться системой; в API есть ошибки разрешения, перегрева, низкого заряда и предела пиковой мощности. Численного ограничения длительности сессии, измеренной задержки и оценки расхода батареи в проверенных страницах нет.
- В changelog SDK 1.1.1 отмечено исправление, устраняющее ограничение camera stream до 500 kbps даже при более ёмком канале. Это не задаёт гарантированную или максимальную пропускную способность после исправления.
- **Расхождение в официальной документации о транспорте:** руководство iOS integration говорит, что камера передаёт поток по Wi‑Fi: телефон присоединяется к Wi‑Fi, который создают очки; нужны Local Network, Bonjour `_bonjour._tcp` и Hotspot Configuration capability. Страница Streaming одновременно описывает разрешение/FPS как ограниченные Bluetooth Classic. До проверки на реальных устройствах считать точный camera transport и его гарантии установленными нельзя.

## C. Display API и обратный вывод

- Display разрешение — `600×600`. Документированы `FlexBox`, `Text`, `Image`, `Button`, `Icon` и `Video`; список можно собрать из компонентов, отдельного list-компонента в перечне нет.
- Swift API содержит `Image(image: UIImage, sizePreset: .fill, ...)`, поэтому обработанный кадр можно передать как локальное bitmap-изображение без собственного облачного URL. `Image(uri:)` — другой вариант, использующий URL.
- Каждый `display.send(view)` заменяет всё представление: частичного обновления нет. Документы не задают максимум FPS, payload/bitrate для image, минимальный интервал, гарантированную задержку или acknowledgement фактического показа. Ожидание завершения `send()` позволяет сериализовать вызовы, но само по себе не доказывает, что кадр уже отображён.
- Display session идёт по Bluetooth. Передача большого изображения может добавить задержку; используйте изображение размера дисплея. Экран тускнеет после 20 секунд бездействия и переходит в sleep через 25 секунд, не завершая DAT-сессию.
- `VideoPlayer` — не произвольный frame stream: документированы MP4 по HTTPS, максимум 400 пикселей на сторону и 70 000 пикселей суммарно, один video на display session. Максимальная частота кадров и задержка не указаны. HTTPS-источник сам по себе потребовал бы доступного URL; размещение кадров во внешнем облаке противоречит требованию приватности.

## D. Транспорт и пропускная способность

- Документация описывает Bluetooth LE для обнаружения устройства, старта сессии и управления; Display content передаётся по Bluetooth. Для camera streaming есть указанное выше противоречие между страницами о Wi‑Fi и Bluetooth Classic.
- Wi‑Fi Direct как отдельный гарантированный DAT transport и численная доступная пропускная способность не подтверждены просмотренными документами. Meta не публикует здесь sustained throughput или измеренные end-to-end latency values. Не следует выводить их из теоретических характеристик Bluetooth/Wi‑Fi.
- Получить фактические throughput, задержку, bitrate и FPS можно только измерением на целевых очках/iPhone и версиях firmware/Meta AI; результата таких измерений сейчас нет.

## E. Ввод и управление

- DAT Display поддерживает интеракции с компонентами и touchpad. Отдельная DAT Inputs capability даёт семантические события `nav`, `select`, `back`, `button`, `capture`, `drag`; источники включают Neural Band, touchpad и аппаратные кнопки.
- Inputs на дату проверки — **beta**, доступна только в development/beta release channels, API может меняться. Это не raw EMG/датчик; координаты drag не имеют документированного экранного диапазона. Реальные очки пока не доставляют `back` в указанной capability. Некоторые однопальцевые действия touchpad зарезервированы системой для pause/stop сессии.
- В Chrome Display Simulator есть виртуальные directional/select controls; они не доказывают наличие физического D-pad на устройстве. Для zoom можно использовать документированные `nav`/Neural Band события только после проверки нужной beta capability на реальном комплекте.

## F. Preview, публикация и лимит тестеров

- Meta прямо предупреждает: публикация iOS DAT integration в App Store сейчас не поддерживается; причина в использовании `ExternalAccessory` и требованиях Apple MFi/privacy manifest. Документация не предлагает TestFlight как обходной официальный путь. Для предварительного доступа предусмотрен частный invite-only release channel Meta; у integration один такой канал.
- Фактический предел тестеров отображается в разделе **Users** канала в Developer Center; публичная документация не фиксирует постоянное число. Приглашённые пользователи принимают email-приглашение с Meta account. Для назначения версии в канал требуется verified organization.

## G. Симуляция и тестирование без очков

- Предпосылка, что Mock Device Kit не поддерживает Display, устарела для актуальной документации: iOS API позволяет создать mock glasses модели `.metaRayBanDisplay` и тестировать Display capability. Есть встроенный preview view и Chrome preview с поверхностью `600×600`.
- Chrome preview запускается из iOS Simulator через локальный Mock Device Kit test server. Документация отдельно предупреждает, что Chrome preview недоступен, если приложение запущено на физическом iPhone. Расширение Chrome полезно для UI/D-pad-подобного ввода, но не заменяет тест на очках.
- Mock Device Kit поддерживает видеофайл как camera mock feed; в инструкции для файлов указан H.265. Это подходит для будущих детерминированных тестов `VideoFileSimulator → FramePipeline` без разрешения камеры телефона.
- Для Web App есть официальный Meta Ray-Ban Display Simulator Chrome extension с `600×600` viewport. Он проверяет web UI, но не даёт нативному Web App доступа к DAT camera frames и сам по себе не реализует доставку кадров с iPhone.

## Потолок качества и производительности

1. Самая высокая документированная camera stream — `720×1280`, уже с crop к 9:16 и компрессией. Для квадратного экрана естественный ROI при high — около `720×720`; это 518 400 пикселей против 360 000 пикселей экрана. Без потери исходной пространственной выборки геометрический zoom от полного кадра ограничен приблизительно `1.2×`; сверх него придётся растягивать меньший crop.
2. При medium ширина кадра `504` меньше 600 пикселей экрана, так что система уже должна увеличить изображение; реального запаса для детализационного zoom нет. При автоматическом снижении разрешения запас также уменьшается.
3. Оптика, движение, встроенная стабилизация, JPEG/HEVC-компрессия и качество реальной передачи уменьшают полезную детализацию сверх арифметического предела. Multi-frame SR может использовать субпиксельное движение только при удачной регистрации кадров и добавляет задержку; Core ML SR восстанавливает правдоподобные детали, а не неизвестную информацию сенсора.
4. Поэтому Live/Metal zoom и локальный crop реалистичны; требование «максимальный zoom с сохранением детализации» ограничивается исходным кадром и ROI. SR стоит оценивать как визуальное улучшение на целевых сценах, а не обещать истинное разрешение выше source.
5. Ни `<200 мс`, ни FPS дисплея, ни энергопотребление, ни сравнение двух SR-моделей здесь не измерялись. Они требуют завершённого прототипа, физического iPhone/очков и заранее заданного набора клипов/ROI; симулятор не даст достоверного результата для Neural Engine, radio latency и thermal throttling.

## Варианты вывода, требующие выбора

| Вариант | Что подтверждено | Неизвестное / компромисс |
|---|---|---|
| **A. DAT image updates** | Передавать локальный `UIImage` в `Image`, отправляя новый полный view для очередного кадра; облачный URL не нужен. | Не опубликованы частота, задержка и максимальный устойчивый bitrate. Самый близкий путь к privacy-first native приложению, но live-качество нужно доказать на железе. |
| **B. Короткие MP4 через `VideoPlayer`** | MP4 playback поддержан в установленных ограничениях. | Источник — HTTPS URL; локальная HTTPS-раздача и доступ очков к iPhone-hosted URL не описаны. Внешний сервер нарушит no-cloud. Это playback, не документированный интерактивный поток кадров. |
| **C. Web App принимает поток с iPhone** | Web App и 600×600 Chrome Simulator документированы как отдельная платформа. | Meta не документирует DAT-мост camera-to-Web-App или прямой live-transport с iPhone в Web App. Понадобится собственный канал и проверка сетевой достижимости/задержки на устройстве; это уже не нативный DAT Display путь. |

**Рекомендация для продолжения:** начать с варианта A как локального native proof-of-concept, с последовательной отправкой `Image(UIImage)` и измерением интервала/задержки на очках. До этих измерений не обещать live-режим `<200 мс`; не внедрять B/C без подтверждения локального транспорта и приватности.

## Приватность

- Кадры можно обрабатывать в памяти iPhone и не сохранять в файл; сама передача обработанного кадра в очки ожидаемо покидает iPhone только по локальному каналу DAT.
- DAT по умолчанию собирает operational/diagnostic telemetry, включая app/device identifiers, firmware, session duration, разрешения, конфигурацию camera stream и display events. Для требования «без телеметрии» необходимо включить официальный `MWDAT.Analytics.OptOut = true`; не включать собственную телеметрию и проверить конфигурацию в итоговом target.
- Документация telemetry перечисляет диагностические метаданные, а не содержимое camera frames. Это не является независимым сетевым аудитом SDK и не доказывает отсутствие иных системных сетевых соединений Meta AI; privacy statement нужно ограничивать проверенным поведением.
- До съёмки людей в Германии/ЕС нужно отдельно оценить законное основание, прозрачность, минимизацию и хранение по GDPR и применимому германскому праву; не считать факт «обработки на устройстве» автоматическим разрешением на запись. В README потребуется явное предупреждение, выключенная по умолчанию запись/сохранение и юридическая оговорка.

## Источники

- [DAT Getting Started / Developer Mode / требования iOS](https://wearables.developer.meta.com/docs/develop/dat/getting-started-toolkit/)
- [DAT version dependencies](https://wearables.developer.meta.com/docs/develop/dat/version-dependencies/)
- [DAT iOS integration, Info.plist и App Store warning](https://wearables.developer.meta.com/docs/develop/dat/build-integration-ios/)
- [DAT iOS streaming](https://wearables.developer.meta.com/docs/develop/dat/streaming/)
- [DAT camera stream processing](https://wearables.developer.meta.com/docs/develop/dat/camera-stream-processing/)
- [DAT Display overview](https://wearables.developer.meta.com/docs/develop/dat/display-overview/)
- [DAT iOS Display API и VideoPlayer](https://wearables.developer.meta.com/docs/develop/dat/display-ios/)
- [DAT Inputs](https://wearables.developer.meta.com/docs/develop/dat/inputs/)
- [DAT telemetry collection and opt-out](https://wearables.developer.meta.com/docs/develop/dat/telemetry/)
- [DAT iOS SDK repository and current tag](https://github.com/meta/meta-wearables-dat-ios)
- [DAT iOS SDK changelog](https://github.com/meta/meta-wearables-dat-ios/blob/main/CHANGELOG.md)
- [DAT release channels](https://wearables.developer.meta.com/docs/develop/dat/set-up-release-channels/)
- [DAT Mock Device Kit](https://wearables.developer.meta.com/docs/develop/dat/mock-device-kit/)
- [DAT Display simulation](https://wearables.developer.meta.com/docs/develop/dat/display-simulation/)
- [Meta Web Apps Display Simulator](https://wearables.developer.meta.com/docs/develop/webapps/test/)
- [GDPR, Regulation (EU) 2016/679](https://eur-lex.europa.eu/eli/reg/2016/679/oj?locale=DE)
