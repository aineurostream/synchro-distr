Необходимые условия для установки

* Установлен Docker Engine с Docker Compose
* Присутствует GPU с нужным объёмом видеопамяти и установлен драйвер NVIDIA
* По-умолчанию ПО занимает порты 50030 для веб-интерфейса и 50080 для API

Шаги подготовки с нуля для Debian based дистрибутивов

* Обновление ОС
* Установка свежей версии Docker и NVIDIA Container Toolkit
* Добавление пользователя в группу для запуска в root-less окружении
* Установка uv для скачивания моделей LLM - https://docs.astral.sh/uv/getting-started/installation/
* Установка git для получения кода для запуска ПО - https://git-scm.com/downloads
* Клонирование репозитория для запуска ПО

```shell
sudo apt update
sudo apt install docker.io nvidia-container-toolkit
sudo nvidia-ctk runtime configure --runtime=docker
sudo service docker restart
sudo usermod -aG docker $USER
```

Получение кода для запуска ПО

```shell
git clone https://github.com/aineurostream/synchro-distr
cd synchro-distr
```

Создание файла конфигурации

```shell
cp env.example .env
```

Запуск ПО

```shell
make up
```

Остановка ПО

```shell
make down
```

Удаление ПО

```shell
make uninstall
$(DIR=$(pwd); cd ..; echo "rm -Rf $DIR")
```