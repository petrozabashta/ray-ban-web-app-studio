# Архитектура iOS pipeline

## Реализовано сейчас

- `FrameLoopCore` содержит независимые от DAT primitives для bounded mailbox, сериализации отправки, pacing, геометрии и frame-rate metrics.
- `GlassesSource` выдаёт `SourceEvent` с `CVPixelBuffer` или сообщением об ошибке. `VideoFileSource` читает локальный файл через `AVAssetReader`, учитывает transform видеодорожки и воспроизводит кадры по временным меткам. `DATCameraSource` читает read-only `CVPixelBuffer` из `VideoFrame.sampleBuffer`.
- Источник использует `AsyncStream.bufferingNewest(1)`: пока обработка занята, остаётся только самый новый ожидающий кадр. Пропуски определяются по sequence number.
- `FramePipeline` выполняет enhancer и display adapter вне главного actor. UI и metrics обновляются через `MainActor`.
- `DisplayFrameSender` сериализует вызовы sink через `LatestSendGate`; во время `send()` хранится только один ожидающий результат, заменяемый более новым. `SendPacer` ограничивает частоту отправки и адаптируется к измеренной длительности успешного `send()`.
- `CoreMLSuperResolutionEnhancer` использует FP16 Core ML image-to-image модель из bundle только для режима Quality. Он обрабатывает ROI тайлами с overlap; если модель отсутствует, некорректна или завершает inference ошибкой, выбирается Balanced Core Image fallback. Core Image использует Metal-backed `CIContext` с fallback при отсутствии Metal, ROI crop, unsharp mask и `CINoiseReduction` в Balanced.
- `BalancedFrameEnhancer` выполняет translational registration через Vision, ограничивает компенсацию сдвига 32 пикселями и усредняет максимум три выровненных резких кадра. Кадр с edge-energy менее 55% от лучшего в текущем окне не попадает в temporal fusion. Это temporal denoising/stabilization, а не sub-pixel super-resolution: новых деталей или разрешения оно не обещает.
- `CoreImageDisplayAdapter` использует Lanczos для подготовки `600×600` результата, профили помещения/улицы/высокого контраста, монохром, `CIUnsharpMask` edge boost и опциональный `CIEdges` белых контуров на чёрном фоне. `SimulatorDisplaySink` отображает последний результат локально; `DATDisplaySink` передаёт изображение через документированный `Display.send()`.
- Режимы обработки и вывода, zoom, профиль, яркость/контраст, edge boost, layout и минимальный интервал отправки можно менять во время работы. PiP содержит уменьшенную карту исходного кадра с текущей ROI.
- В `DisplayFrameSender` сравнивается 16×16 grayscale подпись с последним успешно отправленным кадром. При включённой настройке кадр пропускается, если нормированная MSE ≤0.0025; база обновляется только после успешного `send()`. Счётчик таких пропусков виден в debug-метриках. Это эвристика, не подтверждение perceptual equivalence.
- До enhancer `StaticSceneProcessingThrottle` анализирует ориентированный входной кадр на той же сетке 16×16; при стабильной сцене дорого обрабатывается каждый пятый кадр, а заметное изменение обрабатывается сразу. Настройки сбрасывают baseline, поэтому обновление режима/профиля не ждёт движения сцены. Это снижает частоту обработки, но не меняет FPS запрошенного DAT-источника.
- `ContentView` обновляет thermal/battery показатели каждые три секунды. При батарее ≤20% отображается предупреждение; существующая `AdaptiveModePolicy` временно снижает enhancer до Live при низком заряде, серьёзном перегреве или processing FPS ниже 12.
- Auto ROI запускает локальные Vision face-rectangle и text-recognition requests только после нажатия кнопки; центр наиболее уверенного/крупного найденного лица или текстовой области переносится в crop pipeline. Исходный последний кадр хранится только в памяти.
- Reading mode запускает Vision text recognition локально для каждого обрабатываемого кадра; поддерживаемые языки фильтруются по возможностям iOS из en/de/ru. CoreText формирует контрастное белое изображение текста на чёрном фоне размером `600×600`; распознанный текст не сохраняется.
- Freeze сохраняет максимум три последних `CapturedFrame` в памяти, выбирает кадр с наибольшей edge-energy по команде пользователя, останавливает источник и один раз запускает Quality enhancer. Без модели или при ошибке Core ML результат явно переходит на Balanced fallback; возобновление выполняется новым стартом источника.
- `AdaptiveModePolicy` переводит запрос в Live при thermal serious/critical, заряде ≤20% или processing FPS ниже 12; Auto при штатной нагрузке использует Balanced. Quality без модели также становится Balanced.
- `FrameLoopViewModel` управляет DAT `DeviceSession`, запросом permission через Meta AI и готовностью display; pipeline запускается только после состояния display `.started`. `testN` подпись существует только в Debug build.
- На DAT-сессию отдельно добавляется beta capability Inputs с источниками `.neuralBand` и `.captouch`; `.nav` up/down управляет zoom, left/right циклически меняет режим, `.select` запускает freeze. Ошибки capability переводят UI на телефонное управление; отдельный permission prompt не запрашивается. В SDK Inputs доступен только для development/beta release channels.
- После неожиданной остановки уже работающего DAT-потока используется ограниченный backoff на 1/2/4/8/16 секунд (до пяти попыток). Фоновый переход отменяет reconnect; после возврата пользователь запускает новую сессию вручную. Ошибки первоначальной настройки не запускают повторный запрос разрешений.
- Diagnostics хранит только последние 200 периодических числовых snapshot-метрик в памяти. JSON формируется только по явной команде пользователя и исключает изображения, имена видео, ошибки с произвольным текстом и идентификаторы пользователя.

## Поток данных

```text
VideoFileSource | DATCameraSource
  -> AsyncStream(bufferingNewest: 1)
  -> FramePipeline
  -> FrameEnhancer
  -> DisplayAdapter (600×600)
  -> DisplayFrameSender (one active + one replaceable pending)
  -> SimulatorDisplaySink | DATDisplaySink
```

`CapturedFrame` удерживает исходный pixel buffer только пока он используется pipeline. Кадры не записываются на диск и не отправляются по сети. Видео выбирает пользователь через системный file importer.

## Ограничения текущего шага

- Цифровой zoom и sharpening выполняют crop/interpolation уже имеющихся пикселей: новые сенсорные детали не создаются. Balanced стабилизирует только translational motion; rotation, parallax, rolling shutter и полноценный multi-frame super-resolution не реализованы.
- Загрузчик и tiled inference для Core ML реализованы, но веса модели не включены. Конвертация и inference реальной модели не проверены; см. [coreml-model.md](./coreml-model.md).
- На DAT-пути метрики измеряют длительность `Display.send()` до завершения вызова, но не подтверждают фактический момент показа. Реальные FPS/latency нужно измерить на устройстве.
- Проверка компиляции и запуск на iPhone невозможны в Windows-среде без Swift/Xcode.

## Безопасность очередей и остановка

Входная stream-очередь ограничена одним новым кадром. Выходная send-очередь хранит один текущий и один заменяемый pending-результат. Остановка отменяет чтение источника, завершает stream и очищает pending-send; естественный EOF дожидается завершения последнего `send()`.
