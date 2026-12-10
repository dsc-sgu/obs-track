# OBS Tracking Person 0.8.3 для Windows x64


**Зависимости док-панели (с 0.8.0):** для панели требуются также `obs-frontend-api.lib`, заголовок `obs-frontend-api.h` и Qt6 Widgets из того же OBS SDK. `Setup.cmd` теперь собирает целевой frontend API, а `Build.cmd` ищет его и `Qt6_DIR` в OBS build tree. При необходимости задайте `-FrontendInclude`, `-FrontendLibrary`, `-Qt6Dir` (папка с `Qt6Config.cmake`). Qt DLL отдельно не устанавливаются в плагин: используются библиотеки OBS. Повторите Setup при переходе с 0.7.0. После установки см. [DOCK.md](DOCK.md).

Для обычной установки OBS Studio 30+ x64. Разработчику нужны шаги 1–5. Пользователю готового дистрибутива достаточно шага 6.

## 1. Подготовить компьютер

Включите режим разработчика Windows. Установите Visual Studio 2026 с компонентами «Разработка классических приложений на C++», MSVC x64 и Windows SDK. В установщик Visual Studio можно импортировать файл `.vsconfig` из проекта.

Установите [Git for Windows](https://git-scm.com/download/win) и [Python 3.12 x64](https://www.python.org/downloads/windows/). Для Visual Studio 2026 нужен [генератор, добавленный в CMake 4.2](https://cmake.org/cmake/help/latest/generator/Visual%20Studio%2018%202026.html). Устанавливать CMake отдельно необязательно.

Распакуйте [OpenCV 3.4.10 для Windows](https://github.com/opencv/opencv/releases/tag/3.4.10) в `C:\`. После распаковки проверьте наличие `C:\opencv\build\x64\vc15\bin\opencv_world3410.dll` и `C:\opencv\build\x64\vc15\lib\opencv_world3410.lib`. Для сборки также нужны заголовки из `C:\opencv\build\include`.

Распакуйте исходный ZIP в `C:\dev`. Откройте 64-разрядный PowerShell от имени администратора и выполните команды ниже. Все дальнейшие команды разработчика запускаются из каталога проекта.

```powershell
cd C:\dev\TrackingPerson-dock-0.8.3-qt-fix
.\scripts\windows\Setup.cmd
```

Скрипт проверит комплект, найдёт Bazelisk или Bazel 7.4.1 и при необходимости загрузит Bazel 7.4.1 с проверкой SHA-256. По умолчанию он подготовит SDK из исходников OBS 30.0.0 в `C:\dev\obs-studio-30.0.0`. Для другой версии OBS укажите её тег, например `.\scripts\windows\Setup.cmd -ObsTag 30.2.3`. Для первого запуска нужен интернет.

Если SDK уже собран, вместо обычного `scripts/windows/Setup.cmd` укажите каталог, в котором находятся `libobsConfig.cmake` и подкаталог конфигурации с `obs.lib`.

```powershell
.\scripts\windows\Setup.cmd -ObsCMakePrefixPath "C:\dev\obs-studio-30.0.0\build_x64\libobs"
```

Пути сохраняются в `.deps\windows-settings.json`. После смены SDK или переноса проекта повторите подготовку.

### Как выбирается CMake

`scripts/windows/Setup.cmd` проверяет `CMAKE_EXE`, локальную копию в проекте, стандартную папку CMake, каталог Visual Studio и все найденные через `PATH` версии. У каждой копии он запрашивает список генераторов и проверяет наличие `ctest.exe`. Если подходящей копии нет, скрипт загрузит CMake 4.2.3 x64, сверит SHA-256 и распакует его в `.deps\tools`. Системный `PATH` не меняется. Строка `CMake … [Visual Studio 18 2026]` показывает выбранный файл. После успешной подготовки сборка и пересборка используют сохранённый путь.

Если загрузка заблокирована, выберите один из вариантов.

- Скачайте [официальный ZIP CMake 4.2.3 x64](https://github.com/Kitware/CMake/releases/download/v4.2.3/cmake-4.2.3-windows-x86_64.zip), положите его без распаковки в `.deps\tools` под исходным именем `cmake-4.2.3-windows-x86_64.zip` и повторите `.\scripts\windows\Setup.cmd`.
- Укажите полный путь к уже установленному CMake 4.2+ командой `.\scripts\windows\Setup.cmd -CMakePath "C:\Program Files\CMake\bin\cmake.exe"`. При явном пути скрипт проверяет только эту копию. Чтобы вернуться к автоматическому поиску, запустите `.\scripts\windows\Setup.cmd` без этого параметра.

## 2. Собрать плагин

```powershell
.\scripts\windows\Build.cmd
```

Bazel создаёт рабочую папку `C:\dev\bazel`. При переходе с прежнего пути `C:\bazel` дождитесь завершения текущей сборки и выполните `.\scripts\windows\Build.cmd`. Повторный запуск `scripts/windows/Setup.cmd` для смены пути не нужен. Первый запуск с новым путём может занять больше времени, поскольку Bazel заново подготовит кэш. Скрипт не перемещает и не удаляет прежнюю папку.

Скрипт соберёт мост MediaPipe Tasks v0.10.35 через Bazel, загрузит Pose Landmarker Lite и соберёт модуль OBS. Затем запустит шесть тестов CTest и обработку одного кадра через собранный мост на CPU. Дождитесь сообщения `Ready to install`.

Готовая папка находится в `stage\obs-track-filter`. Рядом лежит `stage\obs-track-filter-windows-x64.zip` для локальной установки. Внутри папки должны быть семь файлов.

| Каталог | Файлы |
|---|---|
| `bin\64bit` | `obs-track-filter.dll`, `track_mediapipe.dll`, `opencv_world3410.dll` |
| `data\mediapipe` | `pose_landmarker_lite.task` |
| `data\effects` | `track_crop.effect` |
| `data\locale` | `ru-RU.ini`, `en-US.ini` |

## 3. Пересобрать после изменений C++

```powershell
.\scripts\windows\Rebuild.cmd
```

Обычная пересборка учитывает изменения в фильтре, мосте и общем заголовке. Bazel и Visual Studio повторно используют результаты предыдущей сборки.

Если изменились только файлы в `src\`, шейдер или локализация, можно пропустить Bazel.

```powershell
.\scripts\windows\Rebuild.cmd -PluginOnly
```

Этот режим проверяет контрольные суммы моста, его исходников и OpenCV. Если проверка покажет изменения, выполните обычную пересборку. После успешной сборки повторите установку.

## 4. Установить, обновить или удалить локально

Закройте OBS. Для установки или обновления из `stage` запустите `.\scripts\windows\Install.cmd`. Откройте OBS, добавьте к видеоисточнику фильтр эффекта **Отслеживание человека**. На кадре с несколькими людьми проверьте список **Отслеживаемый человек**. CPU выбран по умолчанию. GPU в Windows недоступен.

Для удаления закройте OBS и запустите `.\scripts\windows\Uninstall.cmd`. Удаляется только папка `%ProgramData%\obs-studio\plugins\obs-track-filter` вместе с содержимым. [Структура каталога плагинов OBS](https://obsproject.com/kb/plugins-guide)

## 5. Выпустить дистрибутив

```powershell
.\scripts\windows\Package.cmd -Revision 1
```

Передайте пользователям один файл `dist\obs-track-filter_0.8.3-1_win64.zip`. Для следующего выпуска пересоберите проект и увеличьте номер, например `.\scripts\windows\Package.cmd -Revision 2`.

Внешний архив содержит `scripts/windows/Install.cmd`, `scripts/windows/Uninstall.cmd`, служебные файлы в `scripts/windows` и внутренний архив `obs-track-filter-windows-x64.zip` с плагином, OpenCV и моделью.

## 6. Установить или удалить у пользователя

1. Полностью распакуйте архив выпуска в произвольную папку и закройте OBS.
2. Запустите `scripts/windows/Install.cmd` и подтвердите запрос Windows. Установщик проверит внутренний ZIP и развернёт плагин в `%ProgramData%\obs-studio\plugins\obs-track-filter`. OpenCV 3.4.10 x64 уже входит в комплект.
3. Откройте OBS и добавьте фильтр **Отслеживание человека**. Для обновления повторите установку из нового выпуска.
4. Для удаления закройте OBS и запустите `scripts/windows/Uninstall.cmd`. Если дистрибутив удалён, откройте `%ProgramData%\obs-studio\plugins` в проводнике и удалите папку `obs-track-filter`.

## Запуск из PowerShell

Каждому CMD-файлу соответствует отдельный скрипт. CMD-файлы задают политику запуска только для своего процесса. Для прямого запуска PS1 при необходимости один раз выполните `Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force` в текущем окне.

| Команда | Скрипт |
|---|---|
| `scripts/windows/Setup.cmd` | `scripts\windows\setup.ps1` |
| `scripts/windows/Build.cmd` | `scripts\windows\build.ps1` |
| `scripts/windows/Rebuild.cmd` | `scripts\windows\rebuild.ps1` |
| `scripts/windows/Install.cmd` | `scripts\windows\install.ps1` |
| `scripts/windows/Uninstall.cmd` | `scripts\windows\uninstall.ps1` |
| `scripts/windows/Package.cmd` | `scripts\windows\package.ps1` |

Для ручной сборки моста сохранён `scripts\windows\bootstrap-mediapipe.ps1`. Если пути к зависимостям нужно задать явно, после подготовки можно выполнить оба этапа отдельно.

```powershell
.\scripts\windows\bootstrap-mediapipe.ps1 `
    -OpenCvRuntimeDll "C:\opencv\build\x64\vc15\bin\opencv_world3410.dll"

.\scripts\windows\build.ps1 `
    -ObsCMakePrefixPath "C:\dev\obs-studio-30.0.0\build_x64\libobs" `
    -CMakePath "C:\Program Files\CMake\bin\cmake.exe" `
    -W32PthreadsDir "C:\dev\obs-studio-30.0.0\build_x64\deps\w32-pthreads" `
    -SkipMediaPipe
```
