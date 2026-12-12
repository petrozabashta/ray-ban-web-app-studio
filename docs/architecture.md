# Архитектура iOS pipeline

## Реализовано сейчас

- `FrameLoopCore` содержит независимые от DAT primitives для bounded mailbox, сериализации отправки, pacing, геометрии и frame-rate metrics.
- `GlassesSource` выдаёт `SourceEvent` с `CVPixelBuffer` или сообщением об ошибке. `VideoFileSource` читает локальный файл через `AVAssetReader`, учитывает transform видеодорожки и поддерживает воспроизведение по временным меткам.
- Источник использует `AsyncStream.bufferingNewest(1)`: пока обработка занята, остаётся только самый новый ожидающий кадр. Пропуски определяются по sequence number.
- `FramePipeline` выполняет enhancer и display adapter вне главного actor. UI и metrics обновляются через `MainActor`.
- `DisplayFrameSender` сериализует вызовы sink через `LatestSendGate`; во время `send()` хранится только один ожидающий результат, заменяемый более новым. `SendPacer` ограничивает частоту отправки и адаптируется к измеренной длительности успешного `send()`.
- `CoreImageDisplayAdapter` формирует `600×600` результат с ориентацией, full-frame или квадратным ROI и тоновой коррекцией. `SimulatorDisplaySink` отображает последний результат в локальном окне-предпросмотре.

## Поток данных

```text
VideoFileSource
  -> AsyncStream(bufferingNewest: 1)
  -> FramePipeline
  -> FrameEnhancer
  -> DisplayAdapter (600×600)
  -> DisplayFrameSender (one active + one replaceable pending)
  -> SimulatorDisplaySink
```

`CapturedFrame` удерживает исходный pixel buffer только пока он используется pipeline. Кадры не записываются на диск и не отправляются по сети. Видео выбирает пользователь через системный file importer.

## Ограничения текущего шага

- DAT camera/display adapters пока остаются в исходном `FrameLoopViewModel` PoC и не подключены к новому pipeline.
- `PassthroughFrameEnhancer` не увеличивает детализацию; цифровой crop/resize выполняется display adapter. Metal sharpening, стабилизация, multi-frame processing и Core ML модель ещё не реализованы.
- `pictureInPicture` пока использует тот же ROI-путь, что и `roi`; мини-карта будет добавлена отдельно.
- Метрики относятся к локальному симулятору. Длительность DAT `send()` и физическое обновление дисплея пока не измеряются.
- Проверка компиляции и запуск на iPhone невозможны в Windows-среде без Swift/Xcode.

## Безопасность очередей и остановка

Входная stream-очередь ограничена одним новым кадром. Выходная send-очередь хранит один текущий и один заменяемый pending-результат. Остановка отменяет чтение источника, завершает stream и очищает pending-send; естественный EOF дожидается завершения последнего `send()`.
