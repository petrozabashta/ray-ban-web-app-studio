# Архитектура iOS pipeline

## Реализовано сейчас

- `FrameLoopCore` содержит независимые от DAT primitives для bounded mailbox, сериализации отправки, pacing, геометрии и frame-rate metrics.
- `GlassesSource` выдаёт `SourceEvent` с `CVPixelBuffer` или сообщением об ошибке. `VideoFileSource` читает локальный файл через `AVAssetReader`, учитывает transform видеодорожки и воспроизводит кадры по временным меткам. `DATCameraSource` читает read-only `CVPixelBuffer` из `VideoFrame.sampleBuffer`.
- Источник использует `AsyncStream.bufferingNewest(1)`: пока обработка занята, остаётся только самый новый ожидающий кадр. Пропуски определяются по sequence number.
- `FramePipeline` выполняет enhancer и display adapter вне главного actor. UI и metrics обновляются через `MainActor`.
- `DisplayFrameSender` сериализует вызовы sink через `LatestSendGate`; во время `send()` хранится только один ожидающий результат, заменяемый более новым. `SendPacer` ограничивает частоту отправки и адаптируется к измеренной длительности успешного `send()`.
- `CoreImageFrameEnhancer` использует Metal-backed `CIContext` (с Core Image fallback при отсутствии Metal), сначала ограничивает обработку ROI, затем применяет лёгкий unsharp mask; режим Balanced дополнительно включает `CINoiseReduction`.
- `CoreImageDisplayAdapter` использует Lanczos для подготовки `600×600` результата, тоновую коррекцию и чёрный фон. `SimulatorDisplaySink` отображает последний результат локально; `DATDisplaySink` передаёт изображение через документированный `Display.send()`.
- Режимы обработки и вывода, zoom, яркость/контраст и минимальный интервал отправки можно менять во время работы. PiP содержит уменьшенную карту исходного кадра с текущей ROI.
- `AdaptiveModePolicy` переводит запрос в Live при thermal serious/critical, заряде ≤20% или processing FPS ниже 12; Auto при штатной нагрузке использует Balanced.
- `FrameLoopViewModel` управляет DAT `DeviceSession`, запросом permission через Meta AI и готовностью display; pipeline запускается только после состояния display `.started`. `testN` подпись существует только в Debug build.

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

- Цифровой zoom и sharpening выполняют crop/interpolation уже имеющихся пикселей: новые сенсорные детали не создаются. Stabilisation, multi-frame super-resolution и Core ML модель ещё не реализованы; Quality пока использует доступный Core Image путь.
- Quality пока не загружает Core ML SR-модель и сообщает о Core Image fallback. Balanced ограничен пространственным шумоподавлением; стабилизация и multi-frame SR ещё не реализованы.
- На DAT-пути метрики измеряют длительность `Display.send()` до завершения вызова, но не подтверждают фактический момент показа. Реальные FPS/latency нужно измерить на устройстве.
- Проверка компиляции и запуск на iPhone невозможны в Windows-среде без Swift/Xcode.

## Безопасность очередей и остановка

Входная stream-очередь ограничена одним новым кадром. Выходная send-очередь хранит один текущий и один заменяемый pending-результат. Остановка отменяет чтение источника, завершает stream и очищает pending-send; естественный EOF дожидается завершения последнего `send()`.
