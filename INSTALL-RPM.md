# Установка OBS Tracking Person из RPM

Для Fedora с нативным OBS Studio 30+ и DNF. Выберите пакет под свою версию Fedora и архитектуру. Ниже приведены команды для Fedora 44 x86_64, версии плагина 0.8.3 и ревизии 1. Выполняйте их из каталога скачанного файла.

## Установка

1. Закройте OBS. Если фильтр уже установлен вручную в `~/.config/obs-studio/plugins/obs-track-filter/`, перенесите эту копию за пределы каталога `plugins`.
2. Установите локальный RPM.

   ```bash
   sudo dnf install ./obs-track-filter-0.8.3-1.fc44.x86_64.rpm
   ```

   Если вам передали архив со скриптами, вместо предыдущей команды выполните:

   ```bash
   tar -xzf obs-track-filter-0.8.3-1.fc44.x86_64.tar.gz
   cd obs-track-filter-0.8.3-1.fc44.x86_64
   bash scripts/install-rpm.sh
   ```

3. Откройте OBS, добавьте к видеоисточнику фильтр **Отслеживание человека** и откройте одноимённую док-панель. Разверните источник и выберите одного из распознанных людей.

DNF проверяет обязательный ABI OpenCV и остальные зависимости, включая libobs и Qt. Например, штатная Fedora 44 предоставляет `libopencv_core.so.413`. Если RPM требует `.so.406`, установке потребуется совместимый поставщик этого ABI. В таком случае используйте выпуск под вашу систему или репозиторий с совместимыми библиотеками. [OpenCV в Fedora 44](https://packages.fedoraproject.org/pkgs/opencv/opencv-core/fedora-44.html)

Посмотреть требования и предварительно проверить установку можно так:

```bash
rpm -qp --requires ./obs-track-filter-0.8.3-1.fc44.x86_64.rpm
sudo dnf --assumeno install ./obs-track-filter-0.8.3-1.fc44.x86_64.rpm
```

## Обновление и удаление

Закройте OBS. Для обновления повторите установку с файлом новой ревизии. Для удаления выполните:

```bash
sudo dnf --setopt=clean_requirements_on_remove=False remove obs-track-filter
```

В распакованном дистрибутиве ту же операцию выполняет `bash scripts/uninstall-rpm.sh`. Установленные файлы показывает команда `rpm -ql obs-track-filter`.
