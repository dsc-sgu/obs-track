# OBS Tracking Person


**Зависимости док-панели (с 0.8.0):** панель использует Qt6 Widgets и frontend API OBS. `Setup.command` скачивает Qt SDK из зависимостей OBS 30.0.0 (релиз 2023-11-03, SHA-256 проверяется). Для другой версии OBS укажите `TRACK_QT6_DIR` — каталог `Qt6Config.cmake` от совместимого Qt SDK. В `.plugin` Qt не копируется, используются frameworks приложения OBS; сборщик проверяет пути и архитектуру. Повторите `Setup.command` после обновления. После установки см. [DOCK.md](DOCK.md).

Плагин для OBS Studio на macOS, который удерживает выбранного человека в кадре.
Он обрезает изображение до заданного размера и плавно перемещает область
кадрирования вслед за человеком. Подходит для камеры и готовых видеозаписей.

Плагин распознаёт позу с помощью MediaPipe Pose Landmarker Lite. Если в кадре
несколько людей, можно выбрать, за кем следить. Обработка выполняется локально
на CPU (по умолчанию) или GPU через Metal. В интерфейсе второй режим называется `GPU (Linux, macOS)`. В исходном комплекте отмечены сбои Metal на реальном 4K-видео; см. INSTALL-MACOS.txt.

## Требования

Для работы:

- macOS 13 или новее;
- OBS Studio 30 или новее;
- плагин той же архитектуры, что и OBS: `arm64` для Apple Silicon или `x86_64`
  для Intel.

Для сборки дополнительно нужны Command Line Tools, CMake 3.28+, Ninja,
Python 3.12 и доступ к интернету для загрузки зависимостей. Полный Xcode не нужен.

## Сборка

Установите OBS Studio в `/Applications/OBS.app`.

Установите Command Line Tools и дождитесь завершения установки:

```bash
xcode-select --install
```

Если инструменты уже установлены, повторно устанавливать их не нужно.
Остальные зависимости можно установить через Homebrew:

```bash
brew install cmake ninja python@3.12
```

Откройте Terminal и перейдите в каталог исходников. На Apple Silicon запускайте
Terminal без Rosetta. Путь к проекту не должен содержать пробелы или двоеточия.

```bash
cd /path/to/TrackingPerson-dock-0.8.3-qt-fix
export DEVELOPER_DIR=/Library/Developer/CommandLineTools

TRACK_JOBS=2 ./scripts/macos/Setup.command --bazel-root "$PWD/.deps/bazel"
TRACK_JOBS=2 ./scripts/macos/Build.command --check-gpu
```

`scripts/macos/Setup.command` загружает зависимости и модель, затем собирает OpenCV.
`scripts/macos/Build.command` собирает плагин, запускает тесты и проверяет обработку кадров
на CPU и Metal. Первая сборка может занять несколько десятков минут.
`TRACK_JOBS` задаёт число параллельных заданий сборки.

Если OBS установлен в другом месте, передайте его путь при подготовке:

```bash
TRACK_JOBS=2 ./scripts/macos/Setup.command \
  --obs "/путь/к/OBS.app" \
  --bazel-root "$PWD/.deps/bazel"
```

После успешной сборки архив плагина находится в
`stage/arm64/obs-track-filter-arm64.zip` или
`stage/x86_64/obs-track-filter-x86_64.zip`.

## Установка и удаление

Закройте OBS через **⌘Q** и запустите из каталога проекта:

```bash
./scripts/macos/Install.command
```

Если вы получили готовый дистрибутив, распакуйте его целиком и запустите
`scripts/macos/Install.command` из распакованной папки. Для установки готового пакета
инструменты сборки не нужны: модель и библиотеки уже включены в него.

Плагин устанавливается для текущего пользователя:

```text
~/Library/Application Support/obs-studio/plugins/obs-track-filter.plugin
```

Для обновления закройте OBS и повторите установку из нового пакета.
Для удаления закройте OBS и выполните:

```bash
./scripts/macos/Uninstall.command
```

## Пересборка после изменений

Обычная пересборка использует существующий кэш зависимостей:

```bash
TRACK_JOBS=2 ./scripts/macos/Rebuild.command --check-gpu
```

Если менялись только файлы в `src/`, тесты, шейдер или перевод, можно
пропустить сборку моста MediaPipe:

```bash
TRACK_JOBS=2 ./scripts/macos/Rebuild.command --plugin-only --check-gpu
```

После изменения параметров сборки OpenCV повторите `scripts/macos/Setup.command`
с прежними путями OBS и кэша, затем запустите сборку.
Если переместили каталог проекта, также повторите подготовку.

После пересборки закройте OBS и запустите `scripts/macos/Install.command`.

## Создание дистрибутива

После сборки выполните:

```bash
./scripts/macos/Package.command --revision 1
```

Архив для передачи пользователям появится в `dist/`. Он содержит установщик,
команду удаления, инструкцию и пакет плагина. Для следующего выпуска укажите
новый номер ревизии.

По умолчанию используется локальная подпись ad hoc без нотарификации Apple.
Для подписи Developer ID и отправки на нотарификацию:

```bash
./scripts/macos/Package.command --revision 1 \
  --identity "Developer ID Application: NAME (TEAMID)" \
  --notary-profile "PROFILE"
```

Сертификат подписи и профиль `notarytool` должны быть настроены заранее.