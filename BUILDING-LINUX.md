# Сборка OBS Tracking Person 0.8.3 на Linux

Для нативного OBS Studio 30+ из пакетов дистрибутива. Модуль и док-панель используют libobs, OBS frontend API и Qt6 Widgets. Мост MediaPipe Tasks v0.10.35 поддерживает CPU и GPU через EGL/OpenGL. Одна модель распознаёт до шести человек.

Готовый пакет устанавливается по отдельной инструкции для [DEB](INSTALL-DEB.md) или [RPM](INSTALL-RPM.md). Команды ниже предназначены для разработчика. Запускайте их обычным пользователем из корня проекта, где лежит `CMakeLists.txt`.

## 1. Подготовить окружение и собрать

Для DEB используйте Ubuntu 24.04, для RPM — целевую Fedora. Каталоги сборки для разных систем держите раздельно. На обеих системах выполните:

```bash
bash scripts/linux/setup.sh
bash scripts/linux/build.sh
```

Первый скрипт устанавливает инструменты сборки, SDK OBS и Qt, заголовки и библиотеки OpenCV. Второй собирает мост через Bazel, модуль и док-панель через CMake/Ninja, запускает шесть тестов и обрабатывает один кадр на CPU. Дождитесь строки `Ready to install`. В `build/linux/stage/usr/` будут библиотеки и ресурсы, а в `build/linux/stage/obs-track-build.json` — версия проекта, версия OpenCV, имя библиотеки и контрольные суммы бинарников.

По умолчанию используется одно задание сборки. Число заданий задаёт `TRACK_JOBS`. Для существующего дерева MediaPipe используйте `TRACK_MEDIAPIPE_ROOT`, для готовой модели — `TRACK_POSE_MODEL`. Общий кэш прежних версий в `~/build/obs-tracking-person-0.7.0/` можно использовать повторно.

Для проверки GPU на машине с рабочим EGL/OpenGL выполните `TRACK_CHECK_GPU=1 bash scripts/linux/build.sh`. Для сравнения CPU и GPU на видео см. `python3 scripts/linux/check-gpu.py --help`. Если OBS SDK установлен отдельно, задайте `libobs_DIR`, а для док-панели — `TRACK_FRONTEND_INCLUDE`, `TRACK_FRONTEND_LIBRARY` и при необходимости `CMAKE_PREFIX_PATH` для Qt.

## 2. Пересобрать после изменений

```bash
bash scripts/linux/rebuild.sh
```

Если менялись только `src/`, тесты, шейдер или локализация, можно использовать `bash scripts/linux/rebuild.sh --plugin-only`. Для изменений моста, его общего заголовка или правил Bazel используйте полную инкрементальную пересборку. Обе команды обновляют `stage` после успешных проверок.

### Локальная установка после пересборки

Закройте OBS. Для установки из последнего успешного `stage` выполните `python3 scripts/linux/install.py --revision 1`. Скрипт определит формат по системе и вызовет APT или DNF. После следующих изменений увеличьте номер ревизии. Для удаления используйте `python3 scripts/linux/uninstall.py`.

В Ubuntu при замене прежней ручной системной установки пакет сохраняет затронутые файлы в `/var/backups/obs-track-filter/`. Чтобы вернуть конкретный снимок, сначала удалите пакет, затем выполните `python3 scripts/linux/uninstall.py --restore /var/backups/obs-track-filter/before-XXXXXXXX` с путём, напечатанным установщиком.

## 3. Сформировать пакеты

При уже готовом `stage` начинайте с этого шага. Для переноса на другую машину скопируйте **весь** каталог `build/linux/stage/` вместе с метаданными. Путь к другой копии задаётся параметром `--stage /путь/к/stage`. Эта папка должна содержать `usr/`.

```bash
python3 scripts/linux/package.py --check
```

**DEB.** На Ubuntu с SDK и пакетами OpenCV, использованными для этой сборки:

```bash
python3 scripts/linux/package.py --format deb --revision 1
```

**RPM.** На целевой Fedora для упаковки готового плагина достаточно установить инструменты и собрать пакет:

```bash
sudo dnf install rpm-build redhat-rpm-config binutils python3 tar gzip
python3 scripts/linux/package.py --format rpm --revision 1
```

| Формат | Результат в `dist/` | Скрипты в архиве выпуска |
|---|---|---|
| DEB, Ubuntu amd64 | `obs-track-filter_0.8.3-1_amd64.deb` и одноимённый `.tar.gz` | `scripts/install.sh`, `scripts/uninstall.py`, `INSTALL-DEB.md` |
| RPM, Fedora 44 x86_64 | `obs-track-filter-0.8.3-1.fc44.x86_64.rpm` и одноимённый `.tar.gz` | `scripts/install-rpm.sh`, `scripts/uninstall-rpm.sh`, `INSTALL-RPM.md` |

Передайте пользователю пакет или соответствующий архив целиком. После изменений увеличивайте `--revision`. Для другого каталога результата укажите `--out`. Для RPM, предназначенного к публикации, укажите действительное выражение лицензии через `--license`. В исходниках лицензия самого плагина не объявлена, и значение по умолчанию — `LicenseRef-Unspecified`.

## 4. Проверить зависимости и установку

Оба пакета требуют OpenCV с ABI исходной сборки. В свежем `stage` также сохранена полная версия OpenCV из SDK. Для старого `stage` RPM читает требуемые имена библиотек из ELF. Если мост связан с OpenCV косвенно и метаданных нет, укажите версию с исходной машины, например `--opencv-version 4.6.0`. Упаковщик отклонит версию, не совпадающую с ABI в бинарниках.

ABI у дистрибутивов может различаться. У Ubuntu 24.04 штатная OpenCV 4.6 использует `.so.406`, у Fedora 44 OpenCV 4.13 использует `.so.413`. Если упаковать в RPM готовые библиотеки из Ubuntu, они по-прежнему потребуют `.so.406`. Подготовьте отдельный `stage` на целевой Fedora или предоставьте совместимые пакеты зависимостей. [Ubuntu](https://packages.ubuntu.com/noble/libopencv-core406t64) · [Fedora](https://packages.fedoraproject.org/pkgs/opencv/opencv-core/fedora-44.html)

На чистой целевой системе проверьте установку командой симуляции из [инструкции DEB](INSTALL-DEB.md) или [инструкции RPM](INSTALL-RPM.md). После установки проверьте фильтр и [док-панель](DOCK.md) на видео с двумя людьми. Мост устанавливается в подкаталог `obs-track-filter-runtime/` рядом с модулем. Модель и переводы находятся в `/usr/share/obs/obs-plugins/obs-track-filter/`.
