-- Local GGUF models served by llama.cpp. The manager container owns the
-- model volume. One llama-server container loads one model at a time.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local crypto = require("crypto")
local regex = require("regex")
local encoding = require("encoding")
local text = require("text")
local time = require("time")
local t = ui.t

local SHARD_OF_PATTERN = regex.compile("^(.+)-([0-9]+)-of-([0-9]+)\\.gguf$", { case_insensitive = true })
local TRAILING_PART_PATTERN = regex.compile("^(.+)-([0-9]{3,})\\.gguf$", { case_insensitive = true })
local MODEL_ID_PATTERN = regex.compile("^[a-z0-9][a-z0-9._-]{0,80}$")
local REPO_PATTERN = regex.compile("^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9._-]+$")
local COMMIT_PATTERN = regex.compile("^[0-9a-fA-F]{40}$")
local HOST_PATTERN = regex.compile("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$")
local JOB_ID_PATTERN = regex.compile("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")

local HOSTS = { "*" }

plugin.manifest {
  id = "theslopmachine/llama-cpp",
  name = "llama.cpp",
  version = "1.0.9",
  api = "3.0",
  description = "Self-hosted GGUF models through llama.cpp.",
  license = "MIT",
  homepage = "https://github.com/TheSlopMachine/llm-router-store",
  icon = "https://llama.app/favicon.ico",
  hosts = HOSTS,
  docker = {
    images = {
      manager = "ghcr.io/theslopmachine/llama-cpp-manager:v1.0.2@sha256:ef89f73749c3ed14a0548ff25d9cc5d862a3635c8d6a94318cea03ee3571ee12",
      server = "ghcr.io/ggml-org/llama.cpp@sha256:f4f011fbe563d864a1cac994d9f12962c58ce6b2cc62eaf75da758a85e2fb6b2",
      server_cuda = "ghcr.io/ggml-org/llama.cpp@sha256:10d74142ccd8580406e68b1da47d449abec619627e80fb1cce10fc75734fdc3a",
    },
    limits = {
      memory = "8GiB", cpu = 4, configurable = true, containers = 2, gpus = 1, pids = 512,
    },
    allocation = {
      manager = { memory = { minimum = "256MiB" }, cpu = { minimum = 0.1 } },
      server = { memory = { minimum = "2GiB", share = "100%" }, cpu = { minimum = 1, share = "100%" } },
    },
  },
}

plugin.locales {
  en = {
    ["llama.token"] = "Hugging Face token",
    ["llama.device"] = "Device",
    ["llama.device.cpu"] = "CPU",
    ["llama.device.gpu"] = "GPU",
    ["llama.device.cpu.hint"] = "Run llama.cpp on the allocated CPU cores.",
    ["llama.device.nvidia"] = "NVIDIA",
    ["llama.device.nvidia.hint"] = "Accelerate inference on the host NVIDIA GPU.",
    ["llama.device.nvidia.unavailable"] = "No NVIDIA GPU detected on this Docker host.",
    ["llama.runtime"] = "Running",
    ["llama.library"] = "Installed",
    ["llama.catalog"] = "Hugging Face",
    ["llama.settings"] = "Settings",
    ["llama.settings.saved"] = "Settings saved",
    ["llama.stop"] = "Stop",
    ["llama.runtime.settings.title"] = "Runtime settings",
    ["llama.runtime.settings.subtitle"] = "Compute device",
    ["llama.hf.settings.title"] = "Hugging Face",
    ["llama.hf.settings.subtitle"] = "Authentication",
    ["llama.hf.hint"] = "Used for gated models and higher rate limits.",
    ["llama.hf.saved"] = "A token is saved. Enter a new value to replace it.",
    ["llama.search.runtime"] = "Search models",
    ["llama.upload"] = "Upload",
    ["llama.upload.title"] = "Add model",
    ["llama.upload.step.source"] = "Choose source",
    ["llama.upload.step.file"] = "Upload file",
    ["llama.upload.step.url"] = "Import from URL",
    ["llama.upload.source.file"] = "Upload a file",
    ["llama.upload.source.file.hint"] = "Choose one or more .gguf files from your computer.",
    ["llama.upload.source.url"] = "Import from URL",
    ["llama.upload.source.url.hint"] = "Download a .gguf file over HTTPS from any public host.",
    ["llama.upload.drop"] = "Drop .gguf files here or click to browse",
    ["llama.upload.file.hint"] = "Up to 128 GiB per file.",
    ["llama.upload.url.hint"] = "Must use HTTPS from any public host. Localhost and private networks are blocked.",
    ["llama.status.uploaded"] = "Model uploaded",
    ["llama.cancel"] = "Cancel",
    ["llama.next"] = "Next",
    ["llama.back"] = "Back",
    ["llama.context"] = "Context",
    ["llama.modalities"] = "Modalities",
    ["llama.capabilities"] = "Capabilities",
    ["llama.install"] = "Install",
    ["llama.install.title"] = "Install model",
    ["llama.install.step.variant"] = "Select variant",
    ["llama.install.step.confirm"] = "Confirm",
    ["llama.install.search"] = "Filter variants",
    ["llama.install.empty"] = "No matching GGUF variants.",
    ["llama.install.none"] = "No GGUF models found in this repository.",
    ["llama.install.parts"] = "{size} · {count} parts",
    ["llama.install.single"] = "{size} · 1 file",
    ["llama.install.incomplete"] = "Incomplete ({found} of {total} parts)",
    ["llama.install.variant"] = "Variant",
    ["llama.install.files_count"] = "Files",
    ["llama.install.total_size"] = "Total size",
    ["llama.install.mmproj"] = "Vision projector",
    ["llama.install.mmproj.none"] = "None",
    ["llama.install.started"] = "Download started",
    ["llama.cap.tools"] = "Tools",
    ["llama.cap.vision"] = "Vision",
    ["llama.cap.audio"] = "Audio",
    ["llama.cap.reasoning"] = "Reasoning",
    ["llama.search.library"] = "Search library",
    ["llama.search.catalog"] = "Search Hugging Face",
    ["llama.empty"] = "No models in the library",
    ["llama.load"] = "Load",
    ["llama.configure"] = "Configure",
    ["llama.configure.subtitle"] = "Runtime settings",
    ["llama.configure.tab.general"] = "General",
    ["llama.configure.tab.performance"] = "Performance",
    ["llama.configure.tab.memory"] = "Memory",
    ["llama.configure.tab.sampling"] = "Sampling",
    ["llama.configure.tab.advanced"] = "Advanced",
    ["llama.configure.ram_est"] = "Estimated RAM",
    ["llama.configure.limit"] = "Server limit",
    ["llama.configure.reset"] = "Reset defaults",
    ["llama.configure.save_reload"] = "Save and reload",
    ["llama.configure.auto"] = "Auto",
    ["llama.configure.on"] = "On",
    ["llama.configure.off"] = "Off",
    ["llama.configure.none"] = "None",
    ["llama.configure.deepseek"] = "DeepSeek",
    ["llama.configure.linear"] = "Linear",
    ["llama.configure.yarn"] = "YaRN",
    ["llama.configure.custom"] = "Custom",
    ["llama.configure.cpu_hint"] = "Running on CPU. Switch to NVIDIA in Running -> Settings to offload layers to a GPU.",
    ["llama.configure.sampling_hint"] = "Defaults applied when a request omits sampling parameters.",
    ["llama.configure.kv_hint"] = "Lower precision reduces KV cache memory (~2x for q8_0, ~4x for q4_0) and updates Estimated RAM above.",
    ["llama.remove"] = "Remove",
    ["llama.remove.confirm"] = "Remove this model from the library?",
    ["llama.import"] = "Import",
    ["llama.url"] = "Import from URL",
    ["llama.save"] = "Save",
    ["llama.ctx"] = "Context size",
    ["llama.ctx.preset"] = "Context preset",
    ["llama.ctx.hint"] = "Model maximum: {max} tokens.",
    ["llama.ngl"] = "GPU layers",
    ["llama.ngl.mode"] = "GPU layer offloading",
    ["llama.ngl.hint"] = "Number of transformer layers kept on the GPU (1 to 999).",
    ["llama.threads"] = "Threads",
    ["llama.threads.hint"] = "1 to {max} allocated CPUs.",
    ["llama.threads_batch"] = "Batch threads",
    ["llama.threads_batch.hint"] = "0 uses the same count as Threads.",
    ["llama.batch"] = "Batch size",
    ["llama.batch.hint"] = "Logical prompt batch (1 to 8192).",
    ["llama.ubatch"] = "Micro-batch size",
    ["llama.ubatch.hint"] = "Physical batch (up to Batch size).",
    ["llama.parallel"] = "Parallel slots",
    ["llama.parallel.hint"] = "Concurrent request slots sharing context.",
    ["llama.seed"] = "Seed",
    ["llama.seed.hint"] = "-1 for a random seed.",
    ["llama.reasoning"] = "Reasoning",
    ["llama.reasoning.hint"] = "Enable or disable thinking tokens when the template supports them.",
    ["llama.reasoning_format"] = "Reasoning format",
    ["llama.reasoning_budget"] = "Reasoning budget",
    ["llama.reasoning_budget.hint"] = "-1 unlimited, 0 disabled.",
    ["llama.flash"] = "Flash attention",
    ["llama.flash.hint"] = "Speeds up attention and lowers memory when supported.",
    ["llama.cache.k"] = "Cache type K",
    ["llama.cache.v"] = "Cache type V",
    ["llama.mmap"] = "Memory map",
    ["llama.mlock"] = "Lock in memory",
    ["llama.kv_offload"] = "Offload KV cache to GPU",
    ["llama.cache_prompt"] = "Prompt caching",
    ["llama.cache_reuse"] = "Cache reuse chunk",
    ["llama.cache_reuse.hint"] = "Min chunk size to reuse via KV shifting (0 disables).",
    ["llama.context_shift"] = "Context shift",
    ["llama.jinja"] = "Jinja templates",
    ["llama.rope_scaling"] = "RoPE scaling",
    ["llama.rope_scaling.hint"] = "Leave at None unless extending context beyond training length.",
    ["llama.temperature"] = "Temperature",
    ["llama.top_p"] = "Top P",
    ["llama.top_k"] = "Top K",
    ["llama.top_k.hint"] = "0 disables.",
    ["llama.min_p"] = "Min P",
    ["llama.min_p.hint"] = "0 disables.",
    ["llama.repeat_penalty"] = "Repeat penalty",
    ["llama.repeat_penalty.hint"] = "1.0 disables.",
    ["llama.template"] = "Chat template",
    ["llama.template.placeholder"] = "chatml, llama3, or custom Jinja template...",
    ["llama.template.hint"] = "Leave empty to use the template embedded in the model.",
    ["llama.loaded"] = "Loaded",
    ["llama.idle"] = "Idle",
    ["llama.loading"] = "Loading",
    ["llama.disk"] = "{used} used, {free} free",
    ["llama.gated"] = "This repository is gated. Add a Hugging Face token.",
    ["llama.over"] = "Estimated RAM is above the server allocation.",
    ["llama.recreate"] = "This model is loaded. Saving recreates the server.",
    ["llama.status.download"] = "Downloading model",
    ["llama.status.load"] = "Loading model",
    ["llama.name"] = "Name",
    ["llama.quantization"] = "Quantization",
    ["llama.size"] = "Size",
    ["llama.ram"] = "RAM",
    ["llama.state"] = "State",
    ["llama.downloads"] = "Downloads",
    ["llama.error.repo"] = "Repository could not be loaded.",
    ["llama.error.ctx"] = "Context size is out of range.",
    ["llama.error.threads"] = "Threads exceed the allocated CPU.",
    ["llama.error.threads_batch"] = "Batch threads are out of range.",
    ["llama.error.ngl"] = "GPU layers are invalid for this device.",
    ["llama.error.batch"] = "Batch size is out of range.",
    ["llama.error.ubatch"] = "Micro-batch size is out of range.",
    ["llama.error.parallel"] = "Parallel slots are out of range.",
    ["llama.error.flash"] = "Flash attention must be auto, on, or off.",
    ["llama.error.cache"] = "Cache type is invalid.",
    ["llama.error.cache_reuse"] = "Cache reuse chunk is out of range.",
    ["llama.error.reasoning"] = "Reasoning mode is invalid.",
    ["llama.error.reasoning_format"] = "Reasoning format is invalid.",
    ["llama.error.reasoning_budget"] = "Reasoning budget is out of range.",
    ["llama.error.rope_scaling"] = "RoPE scaling mode is invalid.",
    ["llama.error.seed"] = "Seed is out of range.",
    ["llama.error.sampling"] = "One or more sampling parameters are out of range.",
    ["llama.error.template"] = "Chat template is too long.",
    ["llama.error.url"] = "URL must use https.",
    ["llama.error.host"] = "URL host is not allowed.",
    ["llama.error.shard"] = "The shard set is incomplete.",
    ["llama.error.load"] = "The model failed to load.",
    ["llama.error.commit"] = "The repository commit is missing.",
  },
  ru = {
    ["llama.token"] = "Токен Hugging Face",
    ["llama.device"] = "Устройство",
    ["llama.device.cpu"] = "CPU",
    ["llama.device.gpu"] = "GPU",
    ["llama.device.cpu.hint"] = "Запуск llama.cpp на выделенных ядрах CPU.",
    ["llama.device.nvidia"] = "NVIDIA",
    ["llama.device.nvidia.hint"] = "Ускорение на GPU NVIDIA хоста.",
    ["llama.device.nvidia.unavailable"] = "На этом хосте Docker не найден GPU NVIDIA.",
    ["llama.runtime"] = "Запущенные",
    ["llama.library"] = "Установленные",
    ["llama.catalog"] = "Hugging Face",
    ["llama.settings"] = "Настройки",
    ["llama.settings.saved"] = "Настройки сохранены",
    ["llama.stop"] = "Остановить",
    ["llama.runtime.settings.title"] = "Настройки среды",
    ["llama.runtime.settings.subtitle"] = "Вычислительное устройство",
    ["llama.hf.settings.title"] = "Hugging Face",
    ["llama.hf.settings.subtitle"] = "Аутентификация",
    ["llama.hf.hint"] = "Используется для закрытых моделей и повышенных лимитов.",
    ["llama.hf.saved"] = "Токен сохранён. Введите новое значение, чтобы заменить его.",
    ["llama.search.runtime"] = "Поиск моделей",
    ["llama.upload"] = "Загрузить",
    ["llama.upload.title"] = "Добавить модель",
    ["llama.upload.step.source"] = "Выбор источника",
    ["llama.upload.step.file"] = "Загрузка файла",
    ["llama.upload.step.url"] = "Импорт по URL",
    ["llama.upload.source.file"] = "Загрузить файл",
    ["llama.upload.source.file.hint"] = "Выберите один или несколько файлов .gguf с компьютера.",
    ["llama.upload.source.url"] = "Импортировать по URL",
    ["llama.upload.source.url.hint"] = "Скачать файл .gguf по HTTPS с любого публичного хоста.",
    ["llama.upload.drop"] = "Перетащите файлы .gguf сюда или нажмите для выбора",
    ["llama.upload.file.hint"] = "До 128 GiB на файл.",
    ["llama.upload.url.hint"] = "Только HTTPS с любого публичного хоста. Localhost и приватные сети заблокированы.",
    ["llama.status.uploaded"] = "Модель загружена",
    ["llama.cancel"] = "Отмена",
    ["llama.next"] = "Далее",
    ["llama.back"] = "Назад",
    ["llama.context"] = "Контекст",
    ["llama.modalities"] = "Модальности",
    ["llama.capabilities"] = "Возможности",
    ["llama.install"] = "Установить",
    ["llama.install.title"] = "Установка модели",
    ["llama.install.step.variant"] = "Выбор варианта",
    ["llama.install.step.confirm"] = "Подтверждение",
    ["llama.install.search"] = "Фильтр вариантов",
    ["llama.install.empty"] = "Подходящие варианты GGUF не найдены.",
    ["llama.install.none"] = "В этом репозитории нет моделей GGUF.",
    ["llama.install.parts"] = "{size} · {count} ч.",
    ["llama.install.single"] = "{size} · 1 файл",
    ["llama.install.incomplete"] = "Неполный ({found} из {total} ч.)",
    ["llama.install.variant"] = "Вариант",
    ["llama.install.files_count"] = "Файлы",
    ["llama.install.total_size"] = "Общий размер",
    ["llama.install.mmproj"] = "Проектор зрения",
    ["llama.install.mmproj.none"] = "Нет",
    ["llama.install.started"] = "Загрузка начата",
    ["llama.cap.tools"] = "Инструменты",
    ["llama.cap.vision"] = "Зрение",
    ["llama.cap.audio"] = "Аудио",
    ["llama.cap.reasoning"] = "Рассуждение",
    ["llama.search.library"] = "Поиск в библиотеке",
    ["llama.search.catalog"] = "Поиск на Hugging Face",
    ["llama.empty"] = "В библиотеке нет моделей",
    ["llama.load"] = "Загрузить",
    ["llama.configure"] = "Настроить",
    ["llama.configure.subtitle"] = "Параметры запуска",
    ["llama.configure.tab.general"] = "Основные",
    ["llama.configure.tab.performance"] = "Скорость",
    ["llama.configure.tab.memory"] = "Память",
    ["llama.configure.tab.sampling"] = "Сэмплинг",
    ["llama.configure.tab.advanced"] = "Дополнительно",
    ["llama.configure.ram_est"] = "Оценка RAM",
    ["llama.configure.limit"] = "Лимит сервера",
    ["llama.configure.reset"] = "Сбросить",
    ["llama.configure.save_reload"] = "Сохранить и перезапустить",
    ["llama.configure.auto"] = "Авто",
    ["llama.configure.on"] = "Вкл",
    ["llama.configure.off"] = "Выкл",
    ["llama.configure.none"] = "Нет",
    ["llama.configure.deepseek"] = "DeepSeek",
    ["llama.configure.linear"] = "Линейное",
    ["llama.configure.yarn"] = "YaRN",
    ["llama.configure.custom"] = "Вручную",
    ["llama.configure.cpu_hint"] = "Выбран CPU. Переключитесь на NVIDIA в Запущенные -> Настройки для переноса слоёв на GPU.",
    ["llama.configure.sampling_hint"] = "Значения по умолчанию, если запрос не задаёт параметры сэмплинга.",
    ["llama.configure.kv_hint"] = "Пониженная точность уменьшает объём KV-кэша (~2x для q8_0, ~4x для q4_0) и сразу обновляет оценку RAM.",
    ["llama.remove"] = "Удалить",
    ["llama.remove.confirm"] = "Удалить эту модель из библиотеки?",
    ["llama.import"] = "Импортировать",
    ["llama.url"] = "Импорт по URL",
    ["llama.save"] = "Сохранить",
    ["llama.ctx"] = "Размер контекста",
    ["llama.ctx.preset"] = "Пресет контекста",
    ["llama.ctx.hint"] = "Максимум модели: {max} токенов.",
    ["llama.ngl"] = "Слои GPU",
    ["llama.ngl.mode"] = "Перенос слоёв на GPU",
    ["llama.ngl.hint"] = "Число слоёв на GPU (от 1 до 999).",
    ["llama.threads"] = "Потоки",
    ["llama.threads.hint"] = "От 1 до {max} выделенных CPU.",
    ["llama.threads_batch"] = "Потоки пакета",
    ["llama.threads_batch.hint"] = "0 использует значение Потоки.",
    ["llama.batch"] = "Размер пакета",
    ["llama.batch.hint"] = "Логический пакет (1–8192).",
    ["llama.ubatch"] = "Размер микропакета",
    ["llama.ubatch.hint"] = "Физический пакет (не больше пакета).",
    ["llama.parallel"] = "Параллельные слоты",
    ["llama.parallel.hint"] = "Одновременные запросы в общем контексте.",
    ["llama.seed"] = "Сид",
    ["llama.seed.hint"] = "-1 для случайного значения.",
    ["llama.reasoning"] = "Рассуждения",
    ["llama.reasoning.hint"] = "Управляет токенами рассуждения, если шаблон их поддерживает.",
    ["llama.reasoning_format"] = "Формат рассуждений",
    ["llama.reasoning_budget"] = "Бюджет рассуждений",
    ["llama.reasoning_budget.hint"] = "-1 без лимита, 0 отключено.",
    ["llama.flash"] = "Flash attention",
    ["llama.flash.hint"] = "Ускоряет внимание и экономит память при поддержке.",
    ["llama.cache.k"] = "Тип кэша K",
    ["llama.cache.v"] = "Тип кэша V",
    ["llama.mmap"] = "Отображение в память",
    ["llama.mlock"] = "Закрепить в RAM",
    ["llama.kv_offload"] = "KV-кэш на GPU",
    ["llama.cache_prompt"] = "Кэширование промптов",
    ["llama.cache_reuse"] = "Чанк повтора кэша",
    ["llama.cache_reuse.hint"] = "Мин. чанк для повтора через сдвиг KV (0 отключает).",
    ["llama.context_shift"] = "Сдвиг контекста",
    ["llama.jinja"] = "Шаблоны Jinja",
    ["llama.rope_scaling"] = "Масштаб RoPE",
    ["llama.rope_scaling.hint"] = "Оставьте none, если не расширяете контекст.",
    ["llama.temperature"] = "Температура",
    ["llama.top_p"] = "Top P",
    ["llama.top_k"] = "Top K",
    ["llama.top_k.hint"] = "0 отключает.",
    ["llama.min_p"] = "Min P",
    ["llama.min_p.hint"] = "0 отключает.",
    ["llama.repeat_penalty"] = "Штраф за повтор",
    ["llama.repeat_penalty.hint"] = "1.0 отключает.",
    ["llama.template"] = "Шаблон чата",
    ["llama.template.placeholder"] = "chatml, llama3 или свой шаблон Jinja...",
    ["llama.template.hint"] = "Оставьте пустым для шаблона из файла модели.",
    ["llama.loaded"] = "Загружена",
    ["llama.idle"] = "Ожидание",
    ["llama.loading"] = "Загрузка",
    ["llama.disk"] = "Занято {used}, свободно {free}",
    ["llama.gated"] = "Этот репозиторий закрыт. Добавьте токен Hugging Face.",
    ["llama.over"] = "Оценка RAM выше выделенного серверу объёма.",
    ["llama.recreate"] = "Модель загружена. Сохранение пересоздаст сервер.",
    ["llama.status.download"] = "Скачивание модели",
    ["llama.status.load"] = "Загрузка модели",
    ["llama.name"] = "Имя",
    ["llama.quantization"] = "Квантование",
    ["llama.size"] = "Размер",
    ["llama.ram"] = "RAM",
    ["llama.state"] = "Состояние",
    ["llama.downloads"] = "Загрузки",
    ["llama.error.repo"] = "Не удалось загрузить репозиторий.",
    ["llama.error.ctx"] = "Размер контекста вне диапазона.",
    ["llama.error.threads"] = "Число потоков больше выделенного CPU.",
    ["llama.error.threads_batch"] = "Число потоков пакета вне диапазона.",
    ["llama.error.ngl"] = "Слои GPU недопустимы для этого устройства.",
    ["llama.error.batch"] = "Размер пакета вне диапазона.",
    ["llama.error.ubatch"] = "Размер микропакета вне диапазона.",
    ["llama.error.parallel"] = "Число слотов вне диапазона.",
    ["llama.error.flash"] = "Flash attention: auto, on или off.",
    ["llama.error.cache"] = "Недопустимый тип кэша.",
    ["llama.error.cache_reuse"] = "Чанк повтора кэша вне диапазона.",
    ["llama.error.reasoning"] = "Недопустимый режим рассуждений.",
    ["llama.error.reasoning_format"] = "Недопустимый формат рассуждений.",
    ["llama.error.reasoning_budget"] = "Бюджет рассуждений вне диапазона.",
    ["llama.error.rope_scaling"] = "Недопустимый режим RoPE.",
    ["llama.error.seed"] = "Сид вне диапазона.",
    ["llama.error.sampling"] = "Один или несколько параметров сэмплинга вне диапазона.",
    ["llama.error.template"] = "Шаблон чата слишком длинный.",
    ["llama.error.url"] = "URL должен использовать https.",
    ["llama.error.host"] = "Хост URL не разрешён.",
    ["llama.error.shard"] = "Набор шардов неполный.",
    ["llama.error.load"] = "Не удалось загрузить модель.",
    ["llama.error.commit"] = "У репозитория нет commit SHA.",
  },
}

local MANAGER_PORT = 8090
local SERVER_PORT = 8080
local MANAGER_TIMEOUT = "20s"
local MAX_CTX_LIMIT = 1048576
local MAX_ERROR_BYTES = 500
local CACHE_TYPES = { f16 = true, q8_0 = true, q4_0 = true }
local CACHE_BYTES = { f16 = 2, q8_0 = 1, q4_0 = 0.5 }
local FLASH_MODES = { auto = true, on = true, off = true }
local REASONING_MODES = { auto = true, on = true, off = true }
local REASONING_FORMATS = { auto = true, deepseek = true, none = true }
local ROPE_SCALING_MODES = { none = true, linear = true, yarn = true }
local CTX_PRESETS = { 2048, 4096, 8192, 16384, 32768 }

local function finite(value)
  local number = tonumber(value)
  if not number or number ~= number or number == math.huge or number == -math.huge then return nil end
  return number
end

local function whole(value)
  local number = finite(value)
  if not number or number ~= math.floor(number) then return nil end
  return number
end

local function nonnegative_number(value)
  local number = finite(value)
  if not number or number < 0 then return 0 end
  return number
end

local function nonempty(value)
  return type(value) == "string" and value ~= ""
end

local function search_text(query, fallback)
  if query and nonempty(query.search) then return query.search end
  if nonempty(fallback) then return fallback end
  return ""
end

local function slice_rows(rows, query)
  local total = #rows
  local offset = query and math.max(0, whole(query.offset) or 0) or 0
  local limit = query and whole(query.limit) or nil
  if not limit or limit <= 0 or limit > 200 then limit = 200 end
  if offset == 0 and total <= limit then return { total = total, rows = rows } end
  local page = {}
  local last = math.min(total, offset + limit)
  for index = offset + 1, last do
    page[#page + 1] = rows[index]
  end
  return { total = total, rows = page }
end

local function format_bytes(value)
  local amount = nonnegative_number(value)
  local units = { "B", "KiB", "MiB", "GiB", "TiB" }
  local index = 1
  while amount >= 1024 and index < #units do
    amount = amount / 1024
    index = index + 1
  end
  if index == 1 then return string.format("%d %s", math.floor(amount), units[index]) end
  return string.format("%.1f %s", amount, units[index])
end

local function format_count(value)
  local number = finite(value)
  if not number then return "0" end
  number = math.floor(number)
  local sign = number < 0 and "-" or ""
  local digits = string.format("%.0f", math.abs(number))
  local formatted = digits:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
  return sign .. formatted
end

local function basename(path)
  path = string.gsub(path or "", "\\", "/")
  return string.match(path, "([^/]+)$") or path
end

local function dirname(path)
  path = string.gsub(path or "", "\\", "/")
  return string.match(path, "^(.*)/[^/]+$") or ""
end

local function is_gguf(path)
  return type(path) == "string" and text.ends_with(string.lower(path), ".gguf")
end

local function strip_gguf_ext(name)
  if is_gguf(name) then return string.sub(name, 1, #name - 5) end
  return name or ""
end

local function slug(path)
  local name = strip_gguf_ext(basename(path or "model"))
  name = string.lower(name)
  name = string.gsub(name, "[^a-z0-9._-]", "-")
  name = string.gsub(name, "^[-._]+", "")
  if name == "" then name = "model" end
  if #name > 80 then name = string.sub(name, 1, 80) end
  return name
end

local function valid_model_id(id)
  return type(id) == "string" and MODEL_ID_PATTERN:test(id)
end

local function valid_repo(repo)
  if type(repo) ~= "string" or not REPO_PATTERN:test(repo) then return false end
  if string.find(repo, "..", 1, true) then return false end
  local owner, name = string.match(repo, "^([^/]+)/([^/]+)$")
  if not owner or not name then return false end
  if owner == "." or name == "." then return false end
  return true
end

local function valid_commit(commit)
  return type(commit) == "string" and COMMIT_PATTERN:test(commit)
end

local function valid_job_id(id)
  return type(id) == "string" and JOB_ID_PATTERN:test(id)
end

local function safe_filename(name)
  if not nonempty(name) or name == "." or name == ".." then return false end
  if string.find(name, "[/\\]") or string.find(name, "%c") then return false end
  return true
end

local function safe_repo_path(path)
  if not nonempty(path) or text.starts_with(path, "/") then return false end
  if string.find(path, "\\", 1, true) or string.find(path, "%c") then return false end
  for _, part in ipairs(text.split(path, "/", { plain = true })) do
    if part == "" or part == "." or part == ".." then return false end
  end
  return true
end

local function shard_parts(path)
  local prefix, index, total = SHARD_OF_PATTERN:match(basename(path))
  if not prefix then return nil end
  return string.lower(prefix), tonumber(index), tonumber(total)
end

local function model_label(model)
  if type(model) ~= "table" then return "" end
  local id = model.id or ""
  local name = model.display_name
  if not nonempty(name) or string.lower(name) == "llama" or name == id then
    return id
  end
  return name .. " (" .. id .. ")"
end

local function is_private_ipv4(host)
  local a, b, c, d = string.match(host, "^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return false end
  a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
  if a > 255 or b > 255 or c > 255 or d > 255 then return true end
  if a == 0 or a == 10 or a == 127 or a >= 224 then return true end
  if a == 100 and b >= 64 and b <= 127 then return true end
  if a == 169 and b == 254 then return true end
  if a == 172 and b >= 16 and b <= 31 then return true end
  if a == 192 and (b == 0 and c == 0 or b == 0 and c == 2 or b == 168) then return true end
  if a == 198 and (b == 18 or b == 19 or b == 51 and c == 100) then return true end
  if a == 203 and b == 0 and c == 113 then return true end
  return false
end

local function is_local_hostname(host)
  if host == "localhost" then return true end
  for _, suffix in ipairs({ ".localhost", ".local", ".internal", ".lan", ".home.arpa" }) do
    if text.ends_with(host, suffix) then return true end
  end
  return false
end

local function host_allowed(host)
  host = string.lower(host or "")
  if not HOST_PATTERN:test(host) then return false end
  if is_local_hostname(host) or is_private_ipv4(host) then return false end
  return true
end

local function url_host(raw)
  if type(raw) ~= "string" or raw == "" then return nil end
  if string.find(raw, "[\\ \t\r\n%c]") then return nil end
  if not text.starts_with(string.lower(raw), "https://") then return nil end
  local parsed = errors.try(encoding.url.parse, raw)
  if type(parsed) ~= "table" or parsed.scheme ~= "https" then return nil end
  if parsed.user ~= nil or parsed.password ~= nil then return nil end
  if parsed.port ~= nil and parsed.port ~= 443 then return nil end
  local host = parsed.host
  if not nonempty(host) then return nil end
  return string.lower(host)
end

local function replace_plain(value, needle, replacement)
  if not nonempty(value) or not nonempty(needle) then return value end
  return table.concat(text.split(value, needle, { plain = true }), replacement)
end

local function redact_secrets(value, ctx)
  local message = tostring(value or "")
  if not ctx or message == "" then return message end
  local secrets = {}
  if ctx.provider and ctx.provider.settings and nonempty(ctx.provider.settings.hf_token) then
    secrets[#secrets + 1] = ctx.provider.settings.hf_token
  end
  if ctx.storage then
    local stored_manager = errors.try(function() return ctx.storage("manager"):get("token") end)
    if nonempty(stored_manager) then secrets[#secrets + 1] = stored_manager end
    local stored_key = errors.try(function() return ctx.storage("server"):get("api_key") end)
    if nonempty(stored_key) then secrets[#secrets + 1] = stored_key end
  end
  for _, secret in ipairs(secrets) do
    message = replace_plain(message, secret, "[redacted]")
  end
  return message
end

local function truncate_error(message, limit)
  local text_value = tostring(message or "")
  local max_bytes = limit or MAX_ERROR_BYTES
  if #text_value <= max_bytes then return text_value end
  return text.truncate(text_value, max_bytes)
end

local function error_message(failure, ctx)
  local message = failure
  if type(failure) == "table" then message = failure.message or failure.error end
  if not nonempty(message) then message = "request failed" end
  return truncate_error(redact_secrets(message, ctx))
end

local function copy_table(source)
  local target = {}
  if type(source) == "table" then
    for key, value in pairs(source) do target[key] = value end
  end
  return target
end

local function api_key(ctx)
  local store = ctx.storage("server")
  local key = store:get("api_key")
  if nonempty(key) then return key end
  key = crypto.random(24, "hex")
  store:set("api_key", key)
  return key
end

local function manager_token(ctx)
  local store = ctx.storage("manager")
  local token = store:get("token")
  if nonempty(token) then return token end
  token = crypto.random(24, "hex")
  store:set("token", token)
  return token
end

local function manager(ctx)
  return ctx.docker:container("manager", {
    image = "manager",
    ports = { MANAGER_PORT },
    volumes = { models = "/models" },
    environment = {
      LLAMA_MANAGER_TOKEN = manager_token(ctx),
      LLAMA_MANAGER_USE_PROXY = "1",
      LLAMA_MANAGER_ALLOW_ANY_HOST = "1",
    },
    restart = "on_failure",
    health = { command = { "llama-cpp-manager", "health" }, interval = "5s", timeout = "3s", retries = 6 },
  })
end

local function manager_up(ctx, timeout)
  local container = manager(ctx)
  container:up { port = MANAGER_PORT, timeout = timeout or MANAGER_TIMEOUT }
  return container
end

local function manager_request(ctx, method, path, options)
  local container = manager_up(ctx)
  local request_options = copy_table(options)
  request_options.bearer = manager_token(ctx)
  return container:http(MANAGER_PORT):request(method, path, request_options)
end

local function manager_error_message(ctx, response)
  local message = response.body
  local decoded = errors.try(function() return response:json() end)
  if type(decoded) == "table" and nonempty(decoded.error) then message = decoded.error end
  if not nonempty(message) then message = "manager request failed" end
  return truncate_error(redact_secrets(message, ctx))
end

local function manager_json(ctx, method, path, options)
  local response = manager_request(ctx, method, path, options)
  if not response.ok then
    error(errors.unavailable(manager_error_message(ctx, response)))
  end
  if response.body == "" then return {} end
  local decoded, failure = errors.try(function() return response:json() end)
  if failure or type(decoded) ~= "table" then
    error(errors.unavailable("invalid manager response"))
  end
  return decoded
end

local function fetch_download_job(ctx, job_id)
  local response = manager_request(ctx, "GET", "/downloads/" .. job_id)
  if response.status == 404 then return nil, "not_found" end
  if not response.ok then
    error(errors.unavailable(manager_error_message(ctx, response)))
  end
  local decoded, failure = errors.try(function() return response:json() end)
  if failure or type(decoded) ~= "table" then
    error(errors.unavailable("invalid manager response"))
  end
  return decoded, nil
end

local function listing_models(ctx)
  local listing = manager_json(ctx, "GET", "/models")
  if type(listing) ~= "table" or type(listing.models) ~= "table" then
    error(errors.unavailable("manager listing is missing"))
  end
  return listing.models
end

local function allocation(ctx)
  return ctx.docker:allocation()
end

local function server_cpu(ctx)
  local alloc = allocation(ctx)
  local row = type(alloc) == "table" and alloc.containers and alloc.containers.server
  local cpu = row and finite(row.cpu)
  if cpu then return math.max(1, math.floor(cpu)) end
  return 1
end

local function server_memory(ctx)
  local alloc = allocation(ctx)
  local row = type(alloc) == "table" and alloc.containers and alloc.containers.server
  local memory = row and finite(row.memory_bytes)
  if memory and memory > 0 then return memory end
  return 2 * 1024 * 1024 * 1024
end

local health_ok

local function server_handle(ctx)
  return ctx.docker:container("server", { image = "server" })
end

local function server_state(ctx)
  local status, failure = errors.try(function()
    return server_handle(ctx):status()
  end)
  if failure or type(status) ~= "table" then return "missing" end
  return status.state or "missing"
end

local function stored_loaded_id(ctx)
  local id = ctx.storage("server"):get("loaded")
  if nonempty(id) then return id end
  return nil
end

local function stored_loading_id(ctx)
  local id = ctx.storage("server"):get("loading")
  if nonempty(id) then return id end
  return nil
end

local function loaded_id(ctx)
  local id = stored_loaded_id(ctx)
  if not id then return nil end
  if server_state(ctx) ~= "running" then return nil end
  if not health_ok(server_handle(ctx)) then return nil end
  return id
end

local function loading_id(ctx)
  local id = stored_loading_id(ctx)
  if not id then return nil end
  local state = server_state(ctx)
  if state == "exited" or state == "missing" then return nil end
  return id
end

local function hub_options(ctx)
  local options = { timeout = "30s" }
  local token = ctx.provider.settings.hf_token
  if nonempty(token) then options.bearer = token end
  return options
end

local function runtime_of(model)
  model = type(model) == "table" and model or {}
  local runtime = type(model.runtime) == "table" and model.runtime or {}
  local context = finite(model.context_length) or 0
  if context <= 0 or context > 8192 then context = 8192 end
  local ctx_value = finite(runtime.ctx)
  if not ctx_value or ctx_value <= 0 then ctx_value = context end
  return {
    ctx = ctx_value,
    ngl = runtime.ngl ~= nil and runtime.ngl or "auto",
    threads = runtime.threads,
    threads_batch = runtime.threads_batch or 0,
    batch = runtime.batch or 2048,
    ubatch = runtime.ubatch or 512,
    parallel = runtime.parallel or 1,
    flash = runtime.flash or "auto",
    cache_k = runtime.cache_k or "f16",
    cache_v = runtime.cache_v or "f16",
    mmap = runtime.mmap ~= false,
    mlock = runtime.mlock == true,
    kv_offload = runtime.kv_offload ~= false,
    cache_prompt = runtime.cache_prompt ~= false,
    cache_reuse = runtime.cache_reuse or 0,
    context_shift = runtime.context_shift ~= false,
    jinja = runtime.jinja ~= false,
    reasoning = runtime.reasoning or "auto",
    reasoning_format = runtime.reasoning_format or "auto",
    reasoning_budget = runtime.reasoning_budget ~= nil and runtime.reasoning_budget or -1,
    rope_scaling = runtime.rope_scaling or "none",
    seed = runtime.seed ~= nil and runtime.seed or -1,
    temperature = runtime.temperature ~= nil and runtime.temperature or 0.8,
    top_p = runtime.top_p ~= nil and runtime.top_p or 0.95,
    top_k = runtime.top_k ~= nil and runtime.top_k or 40,
    min_p = runtime.min_p ~= nil and runtime.min_p or 0.05,
    repeat_penalty = runtime.repeat_penalty ~= nil and runtime.repeat_penalty or 1.0,
    template = type(runtime.template) == "string" and runtime.template or "",
  }
end

local function is_mmproj(path)
  local name = string.lower(basename(path))
  return text.starts_with(name, "mmproj") and is_gguf(path)
end

local function weight_file(model)
  if type(model) ~= "table" or not valid_model_id(model.id) then return nil end
  for _, name in ipairs(model.files or {}) do
    if safe_filename(name) and is_gguf(name) and not is_mmproj(name) then
      return "/models/" .. model.id .. "/" .. name
    end
  end
  return nil
end

local function server_command(ctx, model)
  local weight = weight_file(model)
  if not weight then error(errors.unavailable("model weights are missing")) end
  local runtime = runtime_of(model)
  local threads = whole(runtime.threads) or server_cpu(ctx)
  if threads < 1 then threads = 1 end
  local command = {
    "-m", weight,
    "--port", tostring(SERVER_PORT),
    "--host", "0.0.0.0",
    "-c", tostring(runtime.ctx),
    "-t", tostring(threads),
    "-b", tostring(runtime.batch),
    "-ub", tostring(runtime.ubatch),
    "-np", tostring(runtime.parallel),
    "-fa", runtime.flash,
    "-ctk", runtime.cache_k,
    "-ctv", runtime.cache_v,
  }
  local device = ctx.provider.settings.device or "cpu"
  table.insert(command, "-ngl")
  if device == "nvidia" then
    table.insert(command, (runtime.ngl == nil or runtime.ngl == "0" or runtime.ngl == 0) and "auto" or tostring(runtime.ngl))
    if runtime.kv_offload == false then table.insert(command, "--no-kv-offload") end
  else
    table.insert(command, "0")
  end
  if runtime.threads_batch and runtime.threads_batch > 0 then
    table.insert(command, "-tb")
    table.insert(command, tostring(runtime.threads_batch))
  end
  if runtime.mmap == false then table.insert(command, "--no-mmap") end
  if runtime.mlock == true then table.insert(command, "--mlock") end
  if runtime.cache_prompt == false then table.insert(command, "--no-cache-prompt") end
  if runtime.cache_reuse and runtime.cache_reuse > 0 then
    table.insert(command, "--cache-reuse")
    table.insert(command, tostring(runtime.cache_reuse))
  end
  if runtime.context_shift == false then table.insert(command, "--no-context-shift") end
  if runtime.jinja == false then table.insert(command, "--no-jinja") end
  if runtime.reasoning and runtime.reasoning ~= "auto" then
    table.insert(command, "--reasoning")
    table.insert(command, runtime.reasoning)
  end
  if runtime.reasoning_format and runtime.reasoning_format ~= "auto" then
    table.insert(command, "--reasoning-format")
    table.insert(command, runtime.reasoning_format)
  end
  if runtime.reasoning_budget ~= nil and runtime.reasoning_budget ~= -1 then
    table.insert(command, "--reasoning-budget")
    table.insert(command, tostring(runtime.reasoning_budget))
  end
  if runtime.rope_scaling and runtime.rope_scaling ~= "none" then
    table.insert(command, "--rope-scaling")
    table.insert(command, runtime.rope_scaling)
  end
  if runtime.seed ~= nil and runtime.seed ~= -1 then
    table.insert(command, "-s")
    table.insert(command, tostring(runtime.seed))
  end
  if runtime.temperature ~= nil and runtime.temperature ~= 0.8 then
    table.insert(command, "--temp")
    table.insert(command, tostring(runtime.temperature))
  end
  if runtime.top_p ~= nil and runtime.top_p ~= 0.95 then
    table.insert(command, "--top-p")
    table.insert(command, tostring(runtime.top_p))
  end
  if runtime.top_k ~= nil and runtime.top_k ~= 40 then
    table.insert(command, "--top-k")
    table.insert(command, tostring(runtime.top_k))
  end
  if runtime.min_p ~= nil and runtime.min_p ~= 0.05 then
    table.insert(command, "--min-p")
    table.insert(command, tostring(runtime.min_p))
  end
  if runtime.repeat_penalty ~= nil and runtime.repeat_penalty ~= 1.0 then
    table.insert(command, "--repeat-penalty")
    table.insert(command, tostring(runtime.repeat_penalty))
  end
  if runtime.template ~= "" then
    table.insert(command, "--chat-template")
    table.insert(command, runtime.template)
  end
  if model.embedding then table.insert(command, "--embeddings") end
  if model.vision then
    for _, name in ipairs(model.files or {}) do
      if safe_filename(name) and is_mmproj(name) then
        table.insert(command, "--mmproj")
        table.insert(command, "/models/" .. model.id .. "/" .. name)
        break
      end
    end
  end
  return command
end

local function server(ctx, model)
  local device = ctx.provider.settings.device or "cpu"
  local spec = {
    image = device == "nvidia" and "server_cuda" or "server",
    command = server_command(ctx, model),
    environment = { LLAMA_API_KEY = api_key(ctx) },
    ports = { SERVER_PORT },
    volumes = { models = { path = "/models", read_only = true } },
    restart = "on_failure",
    health = {
      command = { "curl", "-f", "http://127.0.0.1:8080/health" },
      interval = "5s", timeout = "3s", start_period = "10m", retries = 12,
    },
  }
  if device == "nvidia" then spec.gpus = 1 end
  return ctx.docker:container("server", spec)
end

local function find_model(ctx, id)
  for _, model in ipairs(listing_models(ctx)) do
    if model.id == id then return model end
  end
  return nil
end

local function log_excerpt(container, ctx)
  local logs = errors.try(function() return container:logs { tail = 40 } end)
  if type(logs) ~= "string" then return "" end
  logs = redact_secrets(logs, ctx)
  if #logs > 800 then logs = string.sub(logs, -800) end
  return logs
end

local function load_failure(container, message, ctx)
  local excerpt = log_excerpt(container, ctx)
  local text_message = redact_secrets(message or "model failed to load", ctx)
  if excerpt ~= "" then text_message = text_message .. ": " .. excerpt end
  error(errors.unavailable(text_message, { detail = excerpt }))
end

health_ok = function(container)
  local response = errors.try(function()
    return container:http(SERVER_PORT):get("/health", { timeout = "5s" })
  end)
  return response and response.ok
end

local function wait_health(ctx, container, timeout)
  local deadline = time.now() + timeout
  while time.now() < deadline do
    if ctx:cancelled() then error(errors.cancelled) end
    local status = container:status()
    if status.state == "exited" or status.state == "missing" then
      load_failure(container, "model failed to load", ctx)
    end
    if health_ok(container) then return end
    time.sleep("1s")
  end
  load_failure(container, "model load timed out", ctx)
end

local function stop_server(ctx)
  server_handle(ctx):stop {}
  ctx.storage("server"):delete("loaded")
  ctx.storage("server"):delete("loading")
end

local function start_server(ctx, model)
  local container = server(ctx, model)
  container:ensure()
  container:start()
  return container
end

local function load_model(ctx, id)
  local model = find_model(ctx, id)
  if not model then error(errors.model_not_found("model not found")) end
  ctx:status { text = t"llama.status.load", tint = "info", detail = model_label(model) }
  ctx.storage("server"):set("loading", id)
  local container = server(ctx, model)
  local _, failure = errors.try(function()
    container:up { port = SERVER_PORT, timeout = "10m" }
    wait_health(ctx, container, 600)
  end)
  if failure then
    ctx.storage("server"):delete("loading")
    ctx:status(nil)
    if errors.is(failure, "unavailable") or errors.is(failure, "docker") or errors.is(failure, "timeout") then
      load_failure(container, failure.message, ctx)
    end
    error(failure)
  end
  ctx.storage("server"):set("loaded", id)
  ctx.storage("server"):delete("loading")
  ctx:status(nil)
  return container, model
end

local function ensure_loaded(ctx, id)
  return ctx:lock("llama-load", "10m", function()
    if loaded_id(ctx) == id then
      local model = find_model(ctx, id)
      if not model then error(errors.model_not_found("model not found")) end
      local container = server(ctx, model)
      local status = container:status()
      if status.state == "running" and health_ok(container) then return container, model end
    end
    return load_model(ctx, id)
  end)
end

local function server_request(ctx, model_id, method, path, options)
  local container = ensure_loaded(ctx, model_id)
  options = options or {}
  options.bearer = api_key(ctx)
  local response, failure = errors.try(function()
    return container:http(SERVER_PORT):request(method, path, options)
  end)
  if failure then
    if errors.is(failure, "docker") then
      ctx:lock("llama-load", "10m", function()
        container:up { port = SERVER_PORT, timeout = "10m" }
        wait_health(ctx, container, 600)
      end)
      response = container:http(SERVER_PORT):request(method, path, options)
    else
      error(failure)
    end
  end
  return response
end

local function clear_error(view)
  view.state.error = nil
  view.state.error_tab = nil
end

local function set_error(view, message, tab)
  view.state.error = tostring(message or "request failed")
  view.state.error_tab = tab
end

local function fail_view(view, failure, tab, ctx)
  set_error(view, error_message(failure, ctx), tab)
end

local function visible_error(state)
  if not state.error then return nil end
  if state.error_tab and state.error_tab ~= state.tab then return nil end
  return state.error
end

local function refresh_library_meta(view, ctx)
  local disk = manager_json(ctx, "GET", "/disk")
  local alloc = allocation(ctx)
  view.state.gpu = type(alloc) == "table" and alloc.gpu == true
  view.state.disk_used = disk.used_bytes
  view.state.disk_free = disk.free_bytes
  view.state.loading = loading_id(ctx)
end

local function format_context(tokens)
  local value = finite(tokens)
  if not value or value <= 0 then return "—" end
  if value >= 1024 and value % 1024 == 0 then return tostring(math.floor(value / 1024)) .. "k" end
  if value >= 1000 then return tostring(math.floor(value / 1000 + 0.5)) .. "k" end
  return tostring(math.floor(value))
end

local function has_tag(tags, target)
  if type(tags) ~= "table" then return false end
  for _, tag in ipairs(tags) do
    if string.lower(tostring(tag)) == target then return true end
  end
  return false
end

local function add_unique(list, seen, value)
  if not seen[value] then
    seen[value] = true
    list[#list + 1] = value
  end
end

local function hub_metadata(item)
  if type(item) ~= "table" then return { input = {}, output = {}, capabilities = {} } end
  local pipeline = string.lower(tostring(item.pipeline_tag or ""))
  local tags = item.tags
  local gguf = type(item.gguf) == "table" and item.gguf or {}
  local template = string.lower(tostring(gguf.chat_template or ""))
  local input, input_seen = {}, {}
  local output, output_seen = {}, {}
  local capabilities, cap_seen = {}, {}

  local has_vision = pipeline == "image-to-text"
    or pipeline == "image-text-to-text"
    or has_tag(tags, "image-text-to-text")
    or has_tag(tags, "vision")
    or string.find(template, "image_url", 1, true) ~= nil
    or string.find(template, "vision_start", 1, true) ~= nil
    or string.find(template, "<image>", 1, true) ~= nil
  local has_audio_input = pipeline == "audio-text-to-text"
    or pipeline == "automatic-speech-recognition"
    or has_tag(tags, "automatic-speech-recognition")
    or string.find(template, "audio_url", 1, true) ~= nil
    or string.find(template, "audio_start", 1, true) ~= nil
    or string.find(template, "<audio>", 1, true) ~= nil
  local has_video_input = string.find(template, "video_url", 1, true) ~= nil
    or string.find(template, "video_start", 1, true) ~= nil
    or string.find(template, "<video>", 1, true) ~= nil

  if pipeline == "text-to-speech" or has_tag(tags, "text-to-speech") then
    add_unique(input, input_seen, "text")
    add_unique(output, output_seen, "audio")
    add_unique(capabilities, cap_seen, "audio")
  elseif pipeline == "automatic-speech-recognition" then
    add_unique(input, input_seen, "audio")
    add_unique(output, output_seen, "text")
    add_unique(capabilities, cap_seen, "audio")
  elseif pipeline == "feature-extraction" or has_tag(tags, "feature-extraction") then
    add_unique(input, input_seen, "text")
    add_unique(output, output_seen, "embedding")
  else
    if pipeline == "text-generation" or has_vision or has_audio_input or has_video_input or nonempty(gguf.architecture) then
      add_unique(input, input_seen, "text")
      if has_vision then add_unique(input, input_seen, "image") end
      if has_audio_input then add_unique(input, input_seen, "audio") end
      if has_video_input then add_unique(input, input_seen, "video") end
      add_unique(output, output_seen, "text")
    end
  end

  if string.find(template, "tool_call", 1, true) ~= nil
    or string.find(template, "tools", 1, true) ~= nil
    or has_tag(tags, "tool-calling")
    or has_tag(tags, "function-calling") then
    add_unique(capabilities, cap_seen, "tools")
  end
  if has_vision then add_unique(capabilities, cap_seen, "vision") end
  if has_audio_input then add_unique(capabilities, cap_seen, "audio") end
  if string.find(template, "<think>", 1, true) ~= nil
    or string.find(template, "enable_thinking", 1, true) ~= nil
    or string.find(template, "reasoning_content", 1, true) ~= nil
    or has_tag(tags, "reasoning") then
    add_unique(capabilities, cap_seen, "reasoning")
  end

  return { input = input, output = output, capabilities = capabilities }
end

local CAPABILITY_STYLES = {
  tools = { icon = "build", tint = "info", label = "llama.cap.tools" },
  vision = { icon = "image", tint = "purple", label = "llama.cap.vision" },
  audio = { icon = "graphic_eq", tint = "teal", label = "llama.cap.audio" },
  reasoning = { icon = "psychology", tint = "orange", label = "llama.cap.reasoning" },
}

local function capability_badges(view, key_prefix, capabilities)
  if not capabilities or #capabilities == 0 then
    return ui.text { "—", tint = "neutral" }
  end
  local items = { key = "caps-" .. key_prefix, gap = "tight", align = "center", wrap = true }
  for _, cap in ipairs(capabilities) do
    local style = CAPABILITY_STYLES[cap]
    if style then
      items[#items + 1] = ui.badge {
        key = "cap-" .. key_prefix .. "-" .. cap,
        icon = style.icon,
        tint = style.tint,
        tooltip = view:t(style.label),
      }
    end
  end
  return ui.hstack(items)
end

local function library_metadata(model)
  if type(model) ~= "table" then return { input = {}, output = {}, capabilities = {} } end
  local input, input_seen = {}, {}
  local output, output_seen = {}, {}
  local capabilities, cap_seen = {}, {}

  local has_vision = model.vision == true
  if not has_vision then
    for _, name in ipairs(model.files or {}) do
      if is_mmproj(name) then has_vision = true end
    end
  end
  local has_audio = model.audio == true

  if model.embedding then
    add_unique(input, input_seen, "text")
    add_unique(output, output_seen, "embedding")
  else
    add_unique(input, input_seen, "text")
    if has_vision then add_unique(input, input_seen, "image") end
    if has_audio then add_unique(input, input_seen, "audio") end
    add_unique(output, output_seen, "text")
  end

  local template = string.lower(tostring((model.runtime and model.runtime.template) or model.chat_template or ""))
  if model.tools == true or string.find(template, "tool_call", 1, true) ~= nil or string.find(template, "tools", 1, true) ~= nil then
    add_unique(capabilities, cap_seen, "tools")
  end
  if has_vision then add_unique(capabilities, cap_seen, "vision") end
  if has_audio then add_unique(capabilities, cap_seen, "audio") end
  if model.reasoning == true
    or string.find(template, "<think>", 1, true) ~= nil
    or string.find(template, "enable_thinking", 1, true) ~= nil
    or string.find(template, "reasoning_content", 1, true) ~= nil then
    add_unique(capabilities, cap_seen, "reasoning")
  end

  return { input = input, output = output, capabilities = capabilities }
end

local function is_aux_file(path)
  local lower = string.lower(string.gsub(path or "", "\\", "/"))
  local name = string.lower(basename(lower))
  return text.starts_with(lower, "mtp/") or text.starts_with(name, "dflash-") or text.starts_with(name, "mtp-")
end

local function trailing_part(path)
  local prefix, index = TRAILING_PART_PATTERN:match(basename(path))
  if not prefix then return nil end
  return prefix, tonumber(index)
end

local function sort_by_path(files)
  table.sort(files, function(a, b) return (a.path or "") < (b.path or "") end)
end

-- Groups split GGUF files into one selectable variant per model/quantization.
-- Handles both `<base>-00001-of-00003.gguf` and `<base>-0001.gguf` (when 2+
-- files share the same folder and prefix). Separates mmproj and auxiliary weights.
local function group_repo_files(files)
  local mmprojs = {}
  local of_groups = {}
  local seq_candidates = {}
  local plain_files = {}

  for _, file in ipairs(files or {}) do
    if type(file) == "table" and safe_repo_path(file.path) then
      local file_size = nonnegative_number(file.size)
      if is_mmproj(file.path) then
        mmprojs[#mmprojs + 1] = file
      elseif is_aux_file(file.path) then
        -- Auxiliary draft/MTP weights are not standalone models.
      else
        local prefix, index, total = shard_parts(file.path)
        local folder = dirname(file.path)
        if prefix then
          local key = "of:" .. folder .. "/" .. prefix .. ":" .. tostring(total)
          local group = of_groups[key]
          if not group then
            local stem = SHARD_OF_PATTERN:match(basename(file.path)) or basename(file.path)
            group = {
              key = key, folder = folder, stem = stem, prefix = prefix,
              total = total, files = {}, seen = {}, size = 0, invalid = false,
            }
            of_groups[key] = group
          end
          if not index or not total or total < 1 or index < 1 or index > total or group.seen[index] then
            group.invalid = true
          else
            group.seen[index] = true
            group.files[#group.files + 1] = file
            group.size = group.size + file_size
          end
        else
          local seq_prefix, seq_index = trailing_part(file.path)
          if seq_prefix and seq_index then
            local key = "seq:" .. folder .. "/" .. string.lower(seq_prefix)
            local bucket = seq_candidates[key]
            if not bucket then
              bucket = {
                key = key, folder = folder, stem = seq_prefix,
                prefix = string.lower(seq_prefix), files = {}, entries = {}, seen = {}, invalid = false,
              }
              seq_candidates[key] = bucket
            end
            if bucket.seen[seq_index] then
              bucket.invalid = true
            else
              bucket.seen[seq_index] = true
              bucket.entries[#bucket.entries + 1] = { index = seq_index, file = file, size = file_size }
              bucket.files[#bucket.files + 1] = file
            end
          else
            plain_files[#plain_files + 1] = file
          end
        end
      end
    end
  end

  local variants = {}
  for _, group in pairs(of_groups) do
    sort_by_path(group.files)
    local found = 0
    for index = 1, group.total do
      if group.seen[index] then found = found + 1 end
    end
    group.count = #group.files
    group.found = found
    group.complete = (not group.invalid) and group.total >= 1 and found == group.total and group.count == group.total
    variants[#variants + 1] = group
  end

  for _, bucket in pairs(seq_candidates) do
    if #bucket.entries >= 2 then
      table.sort(bucket.entries, function(a, b) return a.index < b.index end)
      local sorted_files = {}
      local total_size = 0
      local contiguous = not bucket.invalid
      for pos, entry in ipairs(bucket.entries) do
        sorted_files[pos] = entry.file
        total_size = total_size + entry.size
        if pos > 1 and entry.index ~= bucket.entries[pos - 1].index + 1 then
          contiguous = false
        end
      end
      local expected = bucket.entries[#bucket.entries].index - bucket.entries[1].index + 1
      variants[#variants + 1] = {
        key = bucket.key, folder = bucket.folder, stem = bucket.stem, prefix = bucket.prefix,
        count = #sorted_files, total = math.max(#sorted_files, expected), found = #sorted_files,
        complete = contiguous, size = total_size, files = sorted_files,
      }
    elseif #bucket.entries == 1 then
      if bucket.invalid then
        local entry = bucket.entries[1]
        variants[#variants + 1] = {
          key = bucket.key, folder = bucket.folder, stem = bucket.stem, prefix = bucket.prefix,
          count = 1, total = 1, found = 1, complete = false, size = entry.size, files = { entry.file },
        }
      else
        plain_files[#plain_files + 1] = bucket.entries[1].file
      end
    end
  end

  for _, file in ipairs(plain_files) do
    local folder = dirname(file.path)
    local stem = strip_gguf_ext(basename(file.path))
    variants[#variants + 1] = {
      key = "file:" .. file.path, folder = folder, stem = stem, prefix = string.lower(stem),
      count = 1, total = 1, found = 1, complete = true,
      size = nonnegative_number(file.size), files = { file },
    }
  end

  local per_folder = {}
  for _, variant in ipairs(variants) do
    if variant.folder ~= "" then
      per_folder[variant.folder] = (per_folder[variant.folder] or 0) + 1
    end
  end
  for _, variant in ipairs(variants) do
    if variant.folder ~= "" and per_folder[variant.folder] == 1 then
      variant.label = variant.folder
    else
      variant.label = variant.stem
    end
  end

  table.sort(variants, function(a, b)
    if a.size ~= b.size then return a.size < b.size end
    return a.label < b.label
  end)
  sort_by_path(mmprojs)
  return variants, mmprojs
end

local function first_complete_variant(variants)
  for _, variant in ipairs(variants) do
    if variant.complete then return variant end
  end
  return nil
end

local function find_variant(variants, key)
  for _, variant in ipairs(variants) do
    if variant.key == key then return variant end
  end
  return nil
end

local function mmproj_candidates(mmprojs, variant)
  if #mmprojs == 0 then return {} end
  local in_folder, at_root = {}, {}
  for _, file in ipairs(mmprojs) do
    local folder = dirname(file.path)
    if variant and folder == variant.folder then
      in_folder[#in_folder + 1] = file
    elseif folder == "" then
      at_root[#at_root + 1] = file
    end
  end
  if #in_folder > 0 then return in_folder end
  if #at_root > 0 then return at_root end
  return mmprojs
end

local function default_mmproj(candidates)
  for _, file in ipairs(candidates) do
    if string.find(string.lower(basename(file.path)), "f16", 1, true)
      and not string.find(string.lower(basename(file.path)), "bf16", 1, true) then
      return file.path
    end
  end
  for _, file in ipairs(candidates) do
    if string.find(string.lower(basename(file.path)), "bf16", 1, true) then
      return file.path
    end
  end
  return candidates[1] and candidates[1].path or ""
end

local function find_file(files, path)
  if not nonempty(path) then return nil end
  for _, file in ipairs(files or {}) do
    if file.path == path then return file end
  end
  return nil
end

local function context_bounds(model)
  local max_ctx = finite(model and model.context_length) or 0
  if max_ctx <= 0 then max_ctx = 131072 end
  if max_ctx > MAX_CTX_LIMIT then max_ctx = MAX_CTX_LIMIT end
  max_ctx = math.floor(max_ctx)
  local min_ctx = 256
  if max_ctx < min_ctx then min_ctx = math.max(1, max_ctx) end
  return min_ctx, max_ctx
end

local function ctx_preset_options(view, max_ctx)
  local options = {}
  for _, value in ipairs(CTX_PRESETS) do
    if value <= max_ctx then
      options[#options + 1] = { value = tostring(value), label = tostring(math.floor(value / 1024)) .. "k" }
    end
  end
  if #options < 2 then return nil end
  options[#options + 1] = { value = "custom", label = view:t("llama.configure.custom") }
  return options
end

local function ctx_preset_for(ctx_value, max_ctx)
  local numeric = whole(ctx_value)
  if numeric then
    for _, value in ipairs(CTX_PRESETS) do
      if value <= max_ctx and value == numeric then return tostring(value) end
    end
  end
  return "custom"
end

-- Mirrors llama-cpp-manager's estimateRAM, scaled by the selected K/V cache types.
local function estimate_runtime_ram(model, state)
  local size = nonnegative_number(model and model.size_bytes)
  local ctx_len = finite(state and state.ctx) or 0
  if ctx_len <= 0 then
    ctx_len = finite(model and model.context_length) or 0
    if ctx_len <= 0 or ctx_len > 8192 then ctx_len = 8192 end
  end
  local layers = finite(model and model.block_count) or 0
  if layers <= 0 then layers = 32 end
  local embed = finite(model and model.embedding_length) or 0
  if embed <= 0 then embed = 4096 end
  local kb = CACHE_BYTES[state and state.cache_k] or 2
  local vb = CACHE_BYTES[state and state.cache_v] or 2
  local kv = math.floor(layers * ctx_len * embed * (kb + vb))
  return size + kv + 256 * 1024 * 1024
end

local function model_estimated_ram(model)
  local runtime = type(model and model.runtime) == "table" and model.runtime or nil
  local has_ram_override = runtime ~= nil and (runtime.ctx ~= nil or runtime.cache_k ~= nil or runtime.cache_v ~= nil)
  if has_ram_override or not finite(model and model.estimated_ram_bytes) then
    return estimate_runtime_ram(model, runtime_of(model))
  end
  return nonnegative_number(model.estimated_ram_bytes)
end

local function validate_runtime(view, ctx)
  local state = view.state
  if not valid_model_id(state.configure_id) then return "llama.error.load" end
  local min_ctx, max_ctx = context_bounds(state.model)
  local context = whole(state.ctx)
  if not context or context < min_ctx or context > max_ctx then
    return "llama.error.ctx"
  end
  local cpu_limit = server_cpu(ctx)
  local threads = whole(state.threads)
  if not threads or threads < 1 or threads > cpu_limit then
    return "llama.error.threads"
  end
  local threads_batch = whole(state.threads_batch ~= nil and state.threads_batch or 0)
  if not threads_batch or threads_batch < 0 or threads_batch > 1024 then
    return "llama.error.threads_batch"
  end
  local batch = whole(state.batch)
  if not batch or batch < 1 or batch > 8192 then
    return "llama.error.batch"
  end
  local ubatch = whole(state.ubatch)
  if not ubatch or ubatch < 1 or ubatch > batch then
    return "llama.error.ubatch"
  end
  local parallel = whole(state.parallel)
  if not parallel or parallel < 1 or parallel > 64 then
    return "llama.error.parallel"
  end
  local cache_reuse = whole(state.cache_reuse ~= nil and state.cache_reuse or 0)
  if not cache_reuse or cache_reuse < 0 or cache_reuse > 1048576 then
    return "llama.error.cache_reuse"
  end
  local seed = whole(state.seed ~= nil and state.seed or -1)
  if not seed or seed < -1 or seed > 2147483647 then
    return "llama.error.seed"
  end
  local reasoning_budget = whole(state.reasoning_budget ~= nil and state.reasoning_budget or -1)
  if not reasoning_budget or reasoning_budget < -1 or reasoning_budget > 1048576 then
    return "llama.error.reasoning_budget"
  end
  local top_k = whole(state.top_k ~= nil and state.top_k or 40)
  if not top_k or top_k < 0 or top_k > 500 then
    return "llama.error.sampling"
  end
  local temperature = finite(state.temperature)
  local top_p = finite(state.top_p)
  local min_p = finite(state.min_p)
  local repeat_penalty = finite(state.repeat_penalty)
  if not temperature or temperature < 0 or temperature > 2
    or not top_p or top_p < 0 or top_p > 1
    or not min_p or min_p < 0 or min_p > 1
    or not repeat_penalty or repeat_penalty < 0.5 or repeat_penalty > 2 then
    return "llama.error.sampling"
  end
  if not FLASH_MODES[state.flash] then return "llama.error.flash" end
  if not CACHE_TYPES[state.cache_k] or not CACHE_TYPES[state.cache_v] then
    return "llama.error.cache"
  end
  if not REASONING_MODES[state.reasoning] then return "llama.error.reasoning" end
  if not REASONING_FORMATS[state.reasoning_format] then return "llama.error.reasoning_format" end
  if not ROPE_SCALING_MODES[state.rope_scaling] then return "llama.error.rope_scaling" end
  if type(state.template) == "string" then
    if #state.template > 65536 or string.find(state.template, "\0", 1, true) or not encoding.utf8.valid(state.template) then
      return "llama.error.template"
    end
  end
  local device = state.device or ctx.provider.settings.device or "cpu"
  if device ~= "nvidia" then
    if not nonempty(state.ngl) then state.ngl = "auto" end
  elseif state.ngl_mode == "auto" then
    state.ngl = "auto"
  else
    local layers = whole(state.ngl_num)
    if not layers or layers < 1 or layers > 999 then return "llama.error.ngl" end
    state.ngl = tostring(layers)
  end
  state.ctx = context
  state.threads = threads
  state.threads_batch = threads_batch
  state.batch = batch
  state.ubatch = ubatch
  state.parallel = parallel
  state.cache_reuse = cache_reuse
  state.seed = seed
  state.reasoning_budget = reasoning_budget
  state.top_k = top_k
  state.temperature = temperature
  state.top_p = top_p
  state.min_p = min_p
  state.repeat_penalty = repeat_penalty
  return nil
end

local function apply_runtime_fields(state, runtime, max_ctx, model)
  state.ctx = runtime.ctx
  state.ctx_preset = ctx_preset_for(runtime.ctx, max_ctx)
  state.ngl = tostring(runtime.ngl)
  local default_layers = math.min(999, math.max(1, whole(model and model.block_count) or 32))
  if state.ngl == "auto" or state.ngl == "0" then
    state.ngl_mode = "auto"
    state.ngl_num = default_layers
  else
    state.ngl_mode = "custom"
    state.ngl_num = whole(state.ngl) or default_layers
  end
  state.threads = runtime.threads
  state.threads_batch = runtime.threads_batch
  state.batch = runtime.batch
  state.ubatch = runtime.ubatch
  state.parallel = runtime.parallel
  state.flash = runtime.flash
  state.cache_k = runtime.cache_k
  state.cache_v = runtime.cache_v
  state.mmap = runtime.mmap
  state.mlock = runtime.mlock
  state.kv_offload = runtime.kv_offload
  state.cache_prompt = runtime.cache_prompt
  state.cache_reuse = runtime.cache_reuse
  state.context_shift = runtime.context_shift
  state.jinja = runtime.jinja
  state.reasoning = runtime.reasoning
  state.reasoning_format = runtime.reasoning_format
  state.reasoning_budget = runtime.reasoning_budget
  state.rope_scaling = runtime.rope_scaling
  state.seed = runtime.seed
  state.temperature = runtime.temperature
  state.top_p = runtime.top_p
  state.top_k = runtime.top_k
  state.min_p = runtime.min_p
  state.repeat_penalty = runtime.repeat_penalty
  state.template = runtime.template
end

local function fill_configure(state, ctx, id)
  local model = find_model(ctx, id)
  if not model then return false end
  local runtime = runtime_of(model)
  local max_cpu = server_cpu(ctx)
  runtime.threads = runtime.threads or max_cpu
  local _, max_ctx = context_bounds(model)
  state.configure_id = id
  state.configure_tab = "general"
  state.configure_error = nil
  state.configure_max_cpu = max_cpu
  state.configure_memory = server_memory(ctx)
  state.model = model
  state.loaded = loaded_id(ctx) == id
  apply_runtime_fields(state, runtime, max_ctx, model)
  return true
end

local function configure_modal(view)
  local state = view.state
  if not state.configure_id then return false end
  local model = state.model or {}
  local min_ctx, max_ctx = context_bounds(model)
  local max_cpu = state.configure_max_cpu or 1
  local limit_bytes = state.configure_memory or (2 * 1024 * 1024 * 1024)
  local est_bytes = estimate_runtime_ram(model, state)
  local over = est_bytes > limit_bytes
  local is_gpu = state.device == "nvidia"
  local device_label = view:t(is_gpu and "llama.device.gpu" or "llama.device.cpu")
  local status_label = view:t(state.loaded and "llama.loaded" or "llama.idle")
  local subtitle_parts = { view:t("llama.configure.subtitle") }
  if nonempty(model.quantization) then subtitle_parts[#subtitle_parts + 1] = model.quantization end
  if tonumber(model.size_bytes) and tonumber(model.size_bytes) > 0 then
    subtitle_parts[#subtitle_parts + 1] = format_bytes(model.size_bytes)
  end
  local preset_options = ctx_preset_options(view, max_ctx)

  return ui.modal {
    key = "configure",
    title = model_label(model),
    subtitle = table.concat(subtitle_parts, " · "),
    size = "lg",
    on_close = "close_configure",
    ui.grid { key = "cfg-stats", columns = 3,
      ui.stat { label = t"llama.configure.ram_est", value = format_bytes(est_bytes) },
      ui.stat { label = t"llama.configure.limit", value = format_bytes(limit_bytes) },
      ui.stat { label = t"llama.device", value = device_label .. " · " .. status_label },
    },
    ui.when(over, ui.banner { t"llama.over", tint = "warning" }),
    ui.when(state.loaded, ui.banner { t"llama.recreate", tint = "info" }),
    ui.when(state.configure_error, ui.banner { state.configure_error, tint = "danger" }),
    ui.tabs { key = "cfg-tabs", bind = "configure_tab",
      ui.tab { key = "general", title = t"llama.configure.tab.general",
        ui.form {
          ui.when(preset_options, ui.segmented {
            bind = "ctx_preset", label = t"llama.ctx.preset",
            options = preset_options or {}, on_change = "apply_ctx_preset",
          }),
          ui.number {
            bind = "ctx", label = t"llama.ctx", min = min_ctx, max = max_ctx, unit = "tok",
            hint = view:t("llama.ctx.hint", { max = tostring(max_ctx) }),
            on_change = "sync_ctx_preset",
          },
          ui.grid { key = "cfg-general-grid", columns = 2,
            ui.number { bind = "parallel", label = t"llama.parallel", min = 1, max = 64, hint = t"llama.parallel.hint" },
            ui.number { bind = "seed", label = t"llama.seed", min = -1, max = 2147483647, hint = t"llama.seed.hint" },
          },
          ui.segmented {
            bind = "reasoning", label = t"llama.reasoning", hint = t"llama.reasoning.hint",
            options = {
              { value = "auto", label = view:t("llama.configure.auto") },
              { value = "on", label = view:t("llama.configure.on") },
              { value = "off", label = view:t("llama.configure.off") },
            },
          },
          ui.grid { key = "cfg-reasoning-grid", columns = 2,
            ui.segmented {
              bind = "reasoning_format", label = t"llama.reasoning_format",
              options = {
                { value = "auto", label = view:t("llama.configure.auto") },
                { value = "deepseek", label = view:t("llama.configure.deepseek") },
                { value = "none", label = view:t("llama.configure.none") },
              },
            },
            ui.number {
              bind = "reasoning_budget", label = t"llama.reasoning_budget",
              min = -1, max = 1048576, unit = "tok", hint = t"llama.reasoning_budget.hint",
            },
          },
        },
      },
      ui.tab { key = "performance", title = t"llama.configure.tab.performance",
        ui.form {
          ui.when(not is_gpu, ui.banner { t"llama.configure.cpu_hint", tint = "info" }),
          ui.when(is_gpu, ui.segmented {
            bind = "ngl_mode", label = t"llama.ngl.mode",
            options = {
              { value = "auto", label = view:t("llama.configure.auto") },
              { value = "custom", label = view:t("llama.configure.custom") },
            },
          }),
          ui.when(is_gpu and state.ngl_mode == "custom", ui.number {
            bind = "ngl_num", label = t"llama.ngl", min = 1, max = 999, hint = t"llama.ngl.hint",
          }),
          ui.grid { key = "cfg-perf-threads", columns = 2,
            ui.number {
              bind = "threads", label = t"llama.threads", min = 1, max = max_cpu,
              hint = view:t("llama.threads.hint", { max = tostring(max_cpu) }),
            },
            ui.number {
              bind = "threads_batch", label = t"llama.threads_batch", min = 0, max = 1024,
              hint = t"llama.threads_batch.hint",
            },
          },
          ui.grid { key = "cfg-perf-batch", columns = 2,
            ui.number { bind = "batch", label = t"llama.batch", min = 1, max = 8192, hint = t"llama.batch.hint" },
            ui.number { bind = "ubatch", label = t"llama.ubatch", min = 1, max = 8192, hint = t"llama.ubatch.hint" },
          },
          ui.segmented {
            bind = "flash", label = t"llama.flash", hint = t"llama.flash.hint",
            options = {
              { value = "auto", label = view:t("llama.configure.auto") },
              { value = "on", label = view:t("llama.configure.on") },
              { value = "off", label = view:t("llama.configure.off") },
            },
          },
        },
      },
      ui.tab { key = "memory", title = t"llama.configure.tab.memory",
        ui.form {
          ui.grid { key = "cfg-kv-grid", columns = 2,
            ui.segmented { bind = "cache_k", label = t"llama.cache.k", options = { "f16", "q8_0", "q4_0" } },
            ui.segmented { bind = "cache_v", label = t"llama.cache.v", options = { "f16", "q8_0", "q4_0" } },
          },
          ui.text { t"llama.configure.kv_hint", style = "caption", tint = "neutral" },
          ui.grid { key = "cfg-mem-flags", columns = 2,
            ui.switch { bind = "cache_prompt", label = t"llama.cache_prompt" },
            ui.switch { bind = "mmap", label = t"llama.mmap" },
            ui.switch { bind = "mlock", label = t"llama.mlock" },
            ui.when(is_gpu, ui.switch { bind = "kv_offload", label = t"llama.kv_offload" }),
          },
          ui.number {
            bind = "cache_reuse", label = t"llama.cache_reuse",
            min = 0, max = 1048576, unit = "tok", hint = t"llama.cache_reuse.hint",
          },
        },
      },
      ui.tab { key = "sampling", title = t"llama.configure.tab.sampling",
        ui.form {
          ui.text { t"llama.configure.sampling_hint", style = "caption", tint = "neutral" },
          ui.grid { key = "cfg-sampling-grid", columns = 2,
            ui.number { bind = "temperature", label = t"llama.temperature", min = 0, max = 2 },
            ui.number { bind = "top_p", label = t"llama.top_p", min = 0, max = 1 },
            ui.number { bind = "top_k", label = t"llama.top_k", min = 0, max = 500, hint = t"llama.top_k.hint" },
            ui.number { bind = "min_p", label = t"llama.min_p", min = 0, max = 1, hint = t"llama.min_p.hint" },
            ui.number { bind = "repeat_penalty", label = t"llama.repeat_penalty", min = 0.5, max = 2, hint = t"llama.repeat_penalty.hint" },
          },
        },
      },
      ui.tab { key = "advanced", title = t"llama.configure.tab.advanced",
        ui.form {
          ui.grid { key = "cfg-adv-flags", columns = 2,
            ui.switch { bind = "jinja", label = t"llama.jinja" },
            ui.switch { bind = "context_shift", label = t"llama.context_shift" },
          },
          ui.segmented {
            bind = "rope_scaling", label = t"llama.rope_scaling", hint = t"llama.rope_scaling.hint",
            options = {
              { value = "none", label = view:t("llama.configure.none") },
              { value = "linear", label = view:t("llama.configure.linear") },
              { value = "yarn", label = view:t("llama.configure.yarn") },
            },
          },
          ui.input {
            bind = "template", label = t"llama.template", multiline = true, rows = 5,
            max_length = 65536, placeholder = t"llama.template.placeholder", hint = t"llama.template.hint",
          },
        },
      },
    },
    ui.button { t"llama.configure.reset", style = "plain", on_click = "reset_configure" },
    ui.button { t"llama.cancel", on_click = "close_configure" },
    ui.button {
      state.loaded and t"llama.configure.save_reload" or t"llama.save",
      style = "primary", on_click = "save", busy = true,
    },
  }
end

local function save_configure(view, ctx)
  local problem = validate_runtime(view, ctx)
  if problem then
    view.state.configure_error = view:t(problem)
    return
  end
  local state = view.state
  local target_id = state.configure_id
  local reloaded = false
  local _, failure = errors.try(function()
    manager_json(ctx, "PUT", "/models/" .. target_id .. "/runtime", { json = {
      ctx = state.ctx, ngl = state.ngl, threads = state.threads, threads_batch = state.threads_batch,
      batch = state.batch, ubatch = state.ubatch, parallel = state.parallel, flash = state.flash,
      cache_k = state.cache_k, cache_v = state.cache_v, mmap = state.mmap, mlock = state.mlock,
      kv_offload = state.kv_offload, cache_prompt = state.cache_prompt, cache_reuse = state.cache_reuse,
      context_shift = state.context_shift, jinja = state.jinja,
      reasoning = state.reasoning, reasoning_format = state.reasoning_format,
      reasoning_budget = state.reasoning_budget, rope_scaling = state.rope_scaling,
      seed = state.seed, temperature = state.temperature, top_p = state.top_p,
      top_k = state.top_k, min_p = state.min_p, repeat_penalty = state.repeat_penalty,
      template = state.template,
    } })
    ctx:lock("llama-load", "30s", function()
      if stored_loaded_id(ctx) == target_id or stored_loading_id(ctx) == target_id then
        local model = find_model(ctx, target_id)
        if not model then error(errors.model_not_found("model not found")) end
        start_server(ctx, model)
        ctx.storage("server"):set("loading", target_id)
        ctx.storage("server"):delete("loaded")
        ctx:status { text = t"llama.status.load", tint = "info", detail = model_label(model) }
        reloaded = true
      end
    end)
  end)
  if failure then
    view.state.configure_error = error_message(failure, ctx)
    return
  end
  if reloaded then view.state.loading = target_id end
  view.state.configure_error = nil
  view.state.configure_id = nil
  view.state.model = nil
  view:reload("runtime")
  view:reload("library")
end

local function upload_modal(view)
  local state = view.state
  local source = state.upload_source == "url" and "url" or "file"
  local step = state.upload_step == "details" and 2 or 1
  local second_label = source == "url" and t"llama.upload.step.url" or t"llama.upload.step.file"
  local subtitle = step == 1 and t"llama.upload.step.source" or second_label
  local stepper = { current = step, labels = { t"llama.upload.step.source", second_label } }
  if step == 1 then
    return ui.when(state.upload_open, ui.modal {
      key = "upload",
      title = t"llama.upload.title",
      subtitle = subtitle,
      size = "md",
      stepper = stepper,
      on_close = "close_upload",
      ui.radio {
        bind = "upload_source",
        options = {
          { value = "file", label = t"llama.upload.source.file", hint = t"llama.upload.source.file.hint" },
          { value = "url", label = t"llama.upload.source.url", hint = t"llama.upload.source.url.hint" },
        },
      },
      ui.button { t"llama.cancel", on_click = "close_upload" },
      ui.button { t"llama.next", style = "primary", on_click = "upload_next" },
    })
  end
  if source == "url" then
    return ui.when(state.upload_open, ui.modal {
      key = "upload",
      title = t"llama.upload.title",
      subtitle = subtitle,
      size = "md",
      stepper = stepper,
      on_close = "close_upload",
      ui.when(state.upload_error, ui.banner { state.upload_error, tint = "danger" }),
      ui.form {
        ui.input {
          bind = "url", label = t"llama.url", kind = "url",
          placeholder = "https://huggingface.co/.../model.gguf",
          hint = t"llama.upload.url.hint",
        },
      },
      ui.button { t"llama.back", on_click = "upload_back" },
      ui.button { t"llama.import", style = "primary", on_click = "import_url", busy = true },
    })
  end
  return ui.when(state.upload_open, ui.modal {
    key = "upload",
    title = t"llama.upload.title",
    subtitle = subtitle,
    size = "md",
    stepper = stepper,
    on_close = "close_upload",
    ui.when(state.upload_error, ui.banner { state.upload_error, tint = "danger" }),
    ui.upload {
      key = "upload-file", bind = "model_file",
      style = "dropzone", placeholder = t"llama.upload.drop",
      hint = t"llama.upload.file.hint", accept = ".gguf",
      max_size = "128GiB", multiple = true,
      target = {
        container = "manager", port = MANAGER_PORT, path = "/uploads",
        authorization = { env = "LLAMA_MANAGER_TOKEN" },
      },
      on_complete = "uploaded",
    },
    ui.button { t"llama.back", on_click = "upload_back" },
  })
end

local function install_modal(view)
  local state = view.state
  if not state.install_open then return false end
  local variants, mmprojs = group_repo_files(state.install_files or {})
  local step = state.install_step == "confirm" and 2 or 1
  local stepper = { current = step, labels = { t"llama.install.step.variant", t"llama.install.step.confirm" } }
  local subtitle = step == 1 and t"llama.install.step.variant" or t"llama.install.step.confirm"
  local blocked = state.install_gated and not state.install_has_token
  local selected = find_variant(variants, state.install_variant)

  if step == 1 then
    local needle = string.lower(text.trim(state.install_query or ""))
    local options = {}
    local selected_visible = false
    for _, variant in ipairs(variants) do
      local hay = string.lower(variant.label .. " " .. variant.stem .. " " .. variant.folder)
      if needle == "" or string.find(hay, needle, 1, true) then
        if selected and variant.key == selected.key then selected_visible = true end
        local hint
        if not variant.complete then
          hint = view:t("llama.install.incomplete", { found = variant.found, total = variant.total })
        elseif variant.count > 1 then
          hint = view:t("llama.install.parts", { size = format_bytes(variant.size), count = variant.count })
        else
          hint = view:t("llama.install.single", { size = format_bytes(variant.size) })
        end
        options[#options + 1] = {
          value = variant.key,
          label = variant.label,
          hint = hint,
          disabled = not variant.complete,
        }
      end
    end
    local can_next = not blocked and selected ~= nil and selected.complete == true and selected_visible
    return ui.modal {
      key = "install",
      title = state.install_repo or t"llama.install.title",
      subtitle = subtitle,
      size = "lg",
      stepper = stepper,
      on_close = "close_install",
      ui.when(blocked, ui.banner { t"llama.gated", tint = "warning" }),
      ui.when(state.install_error, ui.banner { state.install_error, tint = "danger" }),
      ui.when(#variants == 0 and not state.install_error and not blocked, ui.banner { t"llama.install.none", tint = "warning" }),
      ui.when(#variants > 0, ui.search { bind = "install_query", placeholder = t"llama.install.search" }),
      ui.when(#variants > 0 and #options == 0, ui.banner { t"llama.install.empty", tint = "info" }),
      ui.when(#options > 0, ui.scroll { height = "22rem",
        ui.radio { bind = "install_variant", options = options },
      }),
      ui.button { t"llama.cancel", on_click = "close_install" },
      ui.button { t"llama.next", style = "primary", on_click = "install_next", disabled = not can_next },
    }
  end

  local candidates = mmproj_candidates(mmprojs, selected)
  local chosen_mmproj = find_file(candidates, state.install_mmproj)
  local total_size = (selected and selected.size or 0) + (chosen_mmproj and (tonumber(chosen_mmproj.size) or 0) or 0)
  local file_count = (selected and selected.count or 0) + (chosen_mmproj and 1 or 0)
  local mmproj_options = { { value = "", label = view:t("llama.install.mmproj.none") } }
  for _, file in ipairs(candidates) do
    mmproj_options[#mmproj_options + 1] = {
      value = file.path,
      label = basename(file.path) .. " (" .. format_bytes(file.size) .. ")",
    }
  end

  return ui.modal {
    key = "install",
    title = state.install_repo or t"llama.install.title",
    subtitle = subtitle,
    size = "lg",
    stepper = stepper,
    on_close = "close_install",
    ui.when(blocked, ui.banner { t"llama.gated", tint = "warning" }),
    ui.when(state.install_error, ui.banner { state.install_error, tint = "danger" }),
    ui.grid { key = "install-stats", columns = 3,
      ui.stat { label = t"llama.install.variant", value = selected and selected.label or "—" },
      ui.stat { label = t"llama.install.files_count", value = tostring(file_count) },
      ui.stat { label = t"llama.install.total_size", value = format_bytes(total_size) },
    },
    ui.when(#candidates > 0, ui.form {
      ui.select { bind = "install_mmproj", label = t"llama.install.mmproj", options = mmproj_options },
    }),
    ui.button { t"llama.back", on_click = "install_back" },
    ui.button { t"llama.install", style = "primary", on_click = "install_download", busy = true, disabled = blocked or not selected },
  }
end

local function reset_install_state(state)
  state.install_open = nil
  state.install_repo = ""
  state.install_step = "variant"
  state.install_query = ""
  state.install_error = nil
  state.install_files = {}
  state.install_gated = false
  state.install_commit = ""
  state.install_variant = ""
  state.install_mmproj = ""
end

local function reset_upload_state(state)
  state.upload_open = nil
  state.upload_source = "file"
  state.upload_step = "source"
  state.upload_error = nil
  state.url = ""
end

local function close_modals(state)
  state.configure_id = nil
  state.configure_error = nil
  state.model = nil
  reset_upload_state(state)
  reset_install_state(state)
  state.hf_open = nil
  state.hf_token = nil
  state.runtime_open = nil
  state.runtime_error = nil
end

local function hf_modal(view)
  local state = view.state
  if not state.hf_open then return false end
  return ui.modal {
    key = "hf-settings",
    title = t"llama.hf.settings.title",
    subtitle = t"llama.hf.settings.subtitle",
    size = "md",
    on_close = "close_hf",
    ui.form {
      ui.secret {
        bind = "hf_token",
        label = t"llama.token",
        placeholder = "hf_...",
        hint = state.has_token and t"llama.hf.saved" or t"llama.hf.hint",
      },
    },
    ui.button { t"llama.cancel", on_click = "close_hf" },
    ui.button { t"llama.save", style = "primary", on_click = "save_token", busy = true },
  }
end

local function runtime_settings_modal(view)
  local state = view.state
  if not state.runtime_open then return false end
  local nvidia_hint = state.gpu and t"llama.device.nvidia.hint" or t"llama.device.nvidia.unavailable"
  return ui.modal {
    key = "runtime-settings",
    title = t"llama.runtime.settings.title",
    subtitle = t"llama.runtime.settings.subtitle",
    size = "md",
    on_close = "close_runtime_settings",
    ui.when(state.runtime_error, ui.banner { state.runtime_error, tint = "danger" }),
    ui.radio {
      bind = "device_draft",
      options = {
        { value = "cpu", label = t"llama.device.cpu", hint = t"llama.device.cpu.hint" },
        { value = "nvidia", label = t"llama.device.nvidia", hint = nvidia_hint, disabled = not state.gpu },
      },
    },
    ui.button { t"llama.cancel", on_click = "close_runtime_settings" },
    ui.button { t"llama.save", style = "primary", on_click = "save_device", busy = true },
  }
end

local function active_modal(view)
  local state = view.state
  if state.configure_id then return configure_modal(view) end
  if state.upload_open then return upload_modal(view) end
  if state.install_open then return install_modal(view) end
  if state.hf_open then return hf_modal(view) end
  if state.runtime_open then return runtime_settings_modal(view) end
  return false
end

local store_view

store_view = ui.view("store", {
  init = function(ctx, props)
    local alloc = allocation(ctx)
    local state = {
      tab = "runtime", runtime_query = "", query = "", catalog_query = "",
      device = props.settings and props.settings.device or "cpu",
      device_draft = props.settings and props.settings.device or "cpu",
      download = nil, error = nil, job = ctx.storage("downloads"):get("job"),
      gpu = alloc.gpu == true, loading = loading_id(ctx),
      has_token = nonempty(props.settings and props.settings.hf_token),
      upload_open = nil, upload_source = "file", upload_step = "source", upload_error = nil, url = "",
      install_open = nil, install_repo = "", install_step = "variant", install_query = "",
      install_error = nil, install_files = {}, install_gated = false, install_commit = "",
      install_variant = "", install_mmproj = "", install_has_token = false,
      hf_open = nil, runtime_open = nil, runtime_error = nil,
    }
    local _, failure = errors.try(function()
      local disk = manager_json(ctx, "GET", "/disk")
      state.disk_used = disk.used_bytes
      state.disk_free = disk.free_bytes
    end)
    if failure then state.error = error_message(failure, ctx) end
    return state
  end,
  secrets = { "hf_token" },
  render = function(view)
    local state = view.state
    local busy = state.job or state.loading
    return ui.vstack { key = "store",
      ui.when(visible_error(state), ui.banner { state.error, tint = "danger" }),
      ui.tabs { key = "tabs", bind = "tab",
        ui.tab { key = "runtime", title = t("llama.runtime"),
          ui.hstack { key = "runtime-bar",
            ui.search { bind = "runtime_query", placeholder = t"llama.search.runtime", on_change = "search_runtime", grow = true },
            ui.button { t"llama.settings", icon = "settings", on_click = "open_runtime_settings" },
          },
          ui.table {
            key = "runtime", rows = "runtime", row_key = "id", grow = true,
            columns = {
              { key = "name", title = t"llama.name", width = "2.6fr", min_width = "10rem", priority = 1 },
              { key = "device", title = t"llama.device", width = "0.8fr", min_width = "4.5rem", priority = 2 },
              { key = "quantization", title = t"llama.quantization", width = "0.9fr", min_width = "6.5rem", priority = 3 },
              { key = "ram", title = t"llama.ram", width = "0.9fr", min_width = "5.5rem", priority = 1 },
              { key = "state", title = t"llama.state", width = "0.9fr", min_width = "5rem", priority = 1 },
              { key = "actions", title = "", align = "end", width = "0.9fr", min_width = "4.5rem", priority = 1 },
            },
            empty = t"llama.empty",
          },
        },
        ui.tab { key = "library", title = t("llama.library"),
          ui.hstack { key = "library-bar",
            ui.search { bind = "query", placeholder = t"llama.search.library", on_change = "search_library", grow = true },
            ui.button { t"llama.upload", icon = "upload_file", on_click = "open_upload" },
          },
          ui.when(state.download, ui.progress { value = state.download_pct or 0, max = 100, label = state.download }),
          ui.table {
            key = "library", rows = "library", row_key = "id", grow = true,
            columns = {
              { key = "name", title = t"llama.name", width = "2.8fr", min_width = "10rem", priority = 1 },
              { key = "context", title = t"llama.context", width = "0.7fr", min_width = "4.5rem", priority = 2 },
              { key = "modalities", title = t"llama.modalities", width = "1.2fr", min_width = "7rem", align = "center", priority = 2 },
              { key = "capabilities", title = t"llama.capabilities", width = "1.1fr", min_width = "7rem", priority = 3 },
              { key = "size", title = t"llama.size", width = "0.9fr", min_width = "5rem", priority = 1 },
              { key = "actions", title = "", align = "end", width = "0.9fr", min_width = "4.5rem", priority = 1 },
            },
            empty = t"llama.empty",
          },
          ui.when(state.disk_used or state.disk_free, ui.text {
            view:t("llama.disk", { used = format_bytes(state.disk_used), free = format_bytes(state.disk_free) }),
            style = "caption", tint = "neutral",
          }),
        },
        ui.tab { key = "catalog", title = t("llama.catalog"),
          ui.hstack { key = "catalog-bar",
            ui.search { bind = "catalog_query", placeholder = t"llama.search.catalog", on_change = "search", grow = true },
            ui.button { t"llama.settings", icon = "settings", on_click = "open_hf" },
          },
          ui.table {
            key = "catalog", rows = "catalog", row_key = "repo", grow = true,
            columns = {
              { key = "name", title = t"llama.name", width = "2.8fr", min_width = "11rem", priority = 1 },
              { key = "context", title = t"llama.context", width = "0.7fr", min_width = "4.5rem", priority = 2 },
              { key = "modalities", title = t"llama.modalities", width = "1.2fr", min_width = "7rem", align = "center", priority = 2 },
              { key = "capabilities", title = t"llama.capabilities", width = "1.1fr", min_width = "7rem", priority = 3 },
              { key = "downloads", title = t"llama.downloads", width = "0.9fr", min_width = "6rem", priority = 1 },
              { key = "actions", title = "", align = "end", width = "0.9fr", min_width = "6.5rem", priority = 1 },
            },
          },
        },
      },
      active_modal(view),
      ui.when(busy, ui.interval { every = "2s", on_tick = "refresh" }),
    }
  end,
  data = {
    runtime = function(view, ctx, query)
      local loaded = loaded_id(ctx)
      local loading = loading_id(ctx)
      local rows = {}
      local needle = string.lower(search_text(query, view.state.runtime_query))
      local memory = server_memory(ctx)
      local device_label = view:t((view.state.device or ctx.provider.settings.device) == "nvidia" and "llama.device.gpu" or "llama.device.cpu")
      for _, model in ipairs(listing_models(ctx)) do
        if type(model) == "table" and nonempty(model.id) then
          local name = model_label(model)
          if needle == "" or string.find(string.lower(name .. " " .. model.id), needle, 1, true) then
            local est_ram = model_estimated_ram(model)
            local over = est_ram > memory
            local ram = format_bytes(est_ram)
            if over then ram = ram .. " !" end
            local status_value = "idle"
            local state_label = view:t("llama.idle")
            if loaded == model.id then
              status_value = "healthy"
              state_label = view:t("llama.loaded")
            elseif loading == model.id then
              status_value = "busy"
              state_label = view:t("llama.loading")
            end
            local is_active = loaded == model.id or loading == model.id
            rows[#rows + 1] = {
              id = model.id,
              name = name,
              device = device_label,
              quantization = model.quantization or "—",
              ram = ram,
              state = ui.status { key = "status-" .. model.id, value = status_value, state_label },
              actions = ui.hstack { key = "rt-actions-" .. model.id,
                is_active
                  and ui.button { icon = "stop", filled = true, tooltip = view:t("llama.stop"), style = "plain", on_click = "stop" }
                  or ui.button { icon = "play_arrow", filled = true, tooltip = view:t("llama.load"), style = "plain", confirm = over and view:t("llama.over") or nil, on_click = { "load", id = model.id } },
                ui.button { icon = "tune", tooltip = view:t("llama.configure"), style = "plain", on_click = { "configure", id = model.id } },
              },
            }
          end
        end
      end
      return slice_rows(rows, query)
    end,
    library = function(view, ctx, query)
      local loaded = loaded_id(ctx)
      local loading = loading_id(ctx)
      local rows = {}
      local needle = string.lower(search_text(query, view.state.query))
      for _, model in ipairs(listing_models(ctx)) do
        if type(model) == "table" and nonempty(model.id) then
          local name = model_label(model)
          if needle == "" or string.find(string.lower(name .. " " .. model.id), needle, 1, true) then
            local meta = library_metadata(model)
            local context_tokens = (model.runtime and model.runtime.ctx) or model.context_length
            local state_label = view:t("llama.idle")
            if loaded == model.id then state_label = view:t("llama.loaded") end
            if loading == model.id then state_label = view:t("llama.loading") end
            rows[#rows + 1] = {
              id = model.id,
              name = name,
              context = format_context(context_tokens),
              modalities = ui.modalities { key = "lib-mods-" .. model.id, input = meta.input, output = meta.output },
              capabilities = capability_badges(view, "lib-" .. model.id, meta.capabilities),
              size = format_bytes(model.size_bytes),
              state = state_label,
              actions = ui.hstack { key = "actions-" .. model.id,
                ui.button { icon = "tune", tooltip = view:t("llama.configure"), style = "plain", on_click = { "configure", id = model.id } },
                ui.button { icon = "delete", tooltip = view:t("llama.remove"), style = "plain", tint = "danger", confirm = view:t("llama.remove.confirm"), on_click = { "remove", id = model.id } },
              },
            }
          end
        end
      end
      return slice_rows(rows, query)
    end,
    catalog = function(view, ctx, query)
      local search = search_text(query, view.state.catalog_query)
      local options = hub_options(ctx)
      options.query = {
        search = search, filter = "gguf", sort = "downloads", direction = "-1", limit = 30,
        ["expand[]"] = { "pipeline_tag", "tags", "gguf", "downloads", "likes" },
      }
      local response = ctx.http:get("https://huggingface.co/api/models", options)
      if response.status == 401 or response.status == 403 then
        error(errors.unavailable("Hugging Face refused the search"))
      end
      if not response.ok then error(errors.unavailable("Hugging Face search failed")) end
      local items, decode_failure = errors.try(function() return response:json() end)
      if decode_failure or type(items) ~= "table" then
        error(errors.unavailable("Hugging Face search failed"))
      end
      local rows = {}
      for _, item in ipairs(items) do
        if type(item) == "table" and valid_repo(item.id) then
          local meta = hub_metadata(item)
          local context_tokens = type(item.gguf) == "table" and tonumber(item.gguf.context_length) or nil
          rows[#rows + 1] = {
            repo = item.id,
            name = item.id,
            context = format_context(context_tokens),
            modalities = ui.modalities { key = "mods-" .. item.id, input = meta.input, output = meta.output },
            capabilities = capability_badges(view, item.id, meta.capabilities),
            downloads = format_count(item.downloads),
            actions = ui.button {
              view:t("llama.install"), icon = "download", busy = true,
              on_click = { "open_install", repo = item.id },
            },
          }
        end
      end
      return { total = #rows, rows = rows }
    end,
  },
  actions = {
    refresh = function(view, ctx)
      local _, failure = errors.try(function() refresh_library_meta(view, ctx) end)
      if failure then fail_view(view, failure, nil, ctx) return end
      if view.state.job then
        if not valid_job_id(view.state.job) then
          view.state.job = nil
          view.state.download = nil
          view.state.download_pct = nil
          ctx.storage("downloads"):delete("job")
          ctx:status(nil)
        else
          local job, job_state = nil, nil
          local _, job_failure = errors.try(function()
            job, job_state = fetch_download_job(ctx, view.state.job)
          end)
          if job_failure then fail_view(view, job_failure, nil, ctx) return end
          if job_state == "not_found" then
            view.state.job = nil
            view.state.download = nil
            view.state.download_pct = nil
            ctx.storage("downloads"):delete("job")
            ctx:status(nil)
            view:reload("library")
            view:reload("runtime")
          elseif type(job) == "table" then
            local total = finite(job.total) or 0
            local done = nonnegative_number(job.done)
            if total > 0 then
              view.state.download_pct = math.max(0, math.min(100, math.floor(done * 100 / total)))
            end
            view.state.download = job.file_name or job.state
            if job.state == "done" or job.state == "error" then
              view.state.job = nil
              view.state.download = nil
              view.state.download_pct = nil
              ctx.storage("downloads"):delete("job")
              if job.state == "error" then set_error(view, error_message(job.error, ctx)) end
              ctx:status(nil)
              view:reload("library")
              view:reload("runtime")
            end
          end
        end
      end
      if view.state.loading then
        local model, find_failure = errors.try(function() return find_model(ctx, view.state.loading) end)
        if not find_failure then
          if not model then
            ctx.storage("server"):delete("loading")
            view.state.loading = nil
            ctx:status(nil)
            view:reload("runtime")
          else
            local status, status_failure = errors.try(function()
              return server(ctx, model):status()
            end)
            if not status_failure and type(status) == "table" then
              local container = server(ctx, model)
              if status.state == "exited" or status.state == "missing" then
                set_error(view, view:t("llama.error.load") .. " " .. log_excerpt(container, ctx))
                ctx.storage("server"):delete("loading")
                view.state.loading = nil
                ctx:status(nil)
                view:reload("runtime")
              elseif health_ok(container) then
                ctx.storage("server"):set("loaded", view.state.loading)
                ctx.storage("server"):delete("loading")
                view.state.loading = nil
                ctx:status(nil)
                view:reload("library")
                view:reload("runtime")
              end
            end
          end
        end
      end
    end,
    search_runtime = function(view) view:reload("runtime") end,
    search_library = function(view) view:reload("library") end,
    search = function(view) view:reload("catalog") end,
    open_hf = function(view)
      close_modals(view.state)
      view.state.hf_open = true
    end,
    close_hf = function(view)
      view.state.hf_open = nil
      view.state.hf_token = nil
    end,
    open_runtime_settings = function(view, ctx)
      close_modals(view.state)
      local alloc = allocation(ctx)
      view.state.gpu = type(alloc) == "table" and alloc.gpu == true
      view.state.device_draft = view.state.device or "cpu"
      view.state.runtime_open = true
    end,
    close_runtime_settings = function(view)
      view.state.runtime_open = nil
      view.state.runtime_error = nil
    end,
    save_token = function(view, ctx)
      local token = view.state.hf_token
      if type(token) == "string" then
        token = text.trim(token)
      else
        token = ctx.provider.settings.hf_token or ""
      end
      view:save_settings { hf_token = token, device = view.state.device or ctx.provider.settings.device or "cpu" }
      view.state.has_token = nonempty(token)
      view.state.hf_token = nil
      view.state.hf_open = nil
      view:reload("catalog")
      view:toast(view:t("llama.settings.saved"), "success")
    end,
    save_device = function(view, ctx)
      local device = view.state.device_draft or view.state.device or "cpu"
      if device ~= "cpu" and device ~= "nvidia" then
        view.state.runtime_error = "unknown device"
        return
      end
      local alloc = allocation(ctx)
      view.state.gpu = type(alloc) == "table" and alloc.gpu == true
      if device == "nvidia" and not view.state.gpu then
        view.state.runtime_error = view:t("llama.device.nvidia.unavailable")
        return
      end
      view:save_settings { device = device, hf_token = ctx.provider.settings.hf_token or "" }
      view.state.device = device
      view.state.runtime_error = nil
      view.state.runtime_open = nil
      view:reload("runtime")
      local active = stored_loaded_id(ctx) or stored_loading_id(ctx)
      if active then
        local _, failure = errors.try(function()
          ctx:lock("llama-load", "30s", function()
            local model = find_model(ctx, active)
            if not model then
              ctx.storage("server"):delete("loaded")
              ctx.storage("server"):delete("loading")
              view.state.loading = nil
              ctx:status(nil)
              return
            end
            start_server(ctx, model)
            ctx.storage("server"):set("loading", active)
            ctx.storage("server"):delete("loaded")
            view.state.loading = active
            ctx:status { text = t"llama.status.load", tint = "info", detail = model_label(model) }
          end)
        end)
        if failure then fail_view(view, failure, nil, ctx) return end
        view:reload("runtime")
      end
      view:toast(view:t("llama.settings.saved"), "success")
    end,
    open_install = function(view, ctx, args)
      local repo = args and (args.repo or args.key)
      if not nonempty(repo) then return end
      close_modals(view.state)
      view.state.install_open = true
      view.state.install_repo = repo
      view.state.install_has_token = nonempty(ctx.provider.settings.hf_token)
      if not valid_repo(repo) then
        view.state.install_error = view:t("llama.error.repo")
        return
      end

      local options = hub_options(ctx)
      local info, info_failure = errors.try(function()
        return ctx.http:get("https://huggingface.co/api/models/" .. repo, options)
      end)
      if info_failure or not info then
        view.state.install_error = view:t("llama.error.repo")
        return
      end
      if info.status == 401 or info.status == 403 then
        view.state.install_gated = true
        return
      end
      if not info.ok then
        view.state.install_error = view:t("llama.error.repo")
        return
      end
      local body, body_failure = errors.try(function() return info:json() end)
      if body_failure or type(body) ~= "table" then
        view.state.install_error = view:t("llama.error.repo")
        return
      end
      local commit = body.sha or ""
      local gated = body.gated and true or false
      view.state.install_gated = gated
      view.state.install_commit = commit
      if gated and not view.state.install_has_token then return end
      if not valid_commit(commit) then
        view.state.install_error = view:t("llama.error.commit")
        return
      end
      local tree, tree_failure = errors.try(function()
        return ctx.http:get("https://huggingface.co/api/models/" .. repo .. "/tree/" .. commit, {
          query = { recursive = "true" }, timeout = "30s",
          bearer = options.bearer,
        })
      end)
      if tree_failure or not tree then
        view.state.install_error = view:t("llama.error.repo")
        return
      end
      if tree.status == 401 or tree.status == 403 then
        view.state.install_gated = true
        return
      end
      if not tree.ok then
        view.state.install_error = view:t("llama.error.repo")
        return
      end
      local tree_items, tree_decode_failure = errors.try(function() return tree:json() end)
      if tree_decode_failure or type(tree_items) ~= "table" then
        view.state.install_error = view:t("llama.error.repo")
        return
      end
      local files = {}
      for _, item in ipairs(tree_items) do
        if type(item) == "table" and item.type == "file" and is_gguf(item.path) and safe_repo_path(item.path) then
          files[#files + 1] = { path = item.path, size = nonnegative_number(item.size), sha256 = item.lfs and item.lfs.oid or nil }
        end
      end
      view.state.install_files = files
      local variants, mmprojs = group_repo_files(files)
      local chosen = first_complete_variant(variants)
      if chosen then
        view.state.install_variant = chosen.key
        view.state.install_mmproj = default_mmproj(mmproj_candidates(mmprojs, chosen))
      end
    end,
    close_install = function(view)
      reset_install_state(view.state)
    end,
    install_next = function(view)
      local variants, mmprojs = group_repo_files(view.state.install_files or {})
      local selected = find_variant(variants, view.state.install_variant)
      if not selected or not selected.complete then return end
      local candidates = mmproj_candidates(mmprojs, selected)
      if not find_file(candidates, view.state.install_mmproj) then
        view.state.install_mmproj = default_mmproj(candidates)
      end
      view.state.install_step = "confirm"
      view.state.install_error = nil
    end,
    install_back = function(view)
      view.state.install_step = "variant"
      view.state.install_error = nil
    end,
    install_download = function(view, ctx)
      local state = view.state
      if state.install_gated and not nonempty(ctx.provider.settings.hf_token) then
        state.install_error = view:t("llama.gated")
        return
      end
      if not valid_repo(state.install_repo) then
        state.install_error = view:t("llama.error.repo")
        return
      end
      if not valid_commit(state.install_commit) then
        state.install_error = view:t("llama.error.commit")
        return
      end
      local variants, mmprojs = group_repo_files(state.install_files or {})
      local selected = find_variant(variants, state.install_variant)
      if not selected then
        state.install_error = view:t("llama.install.none")
        return
      end
      if not selected.complete then
        state.install_error = view:t("llama.error.shard")
        return
      end
      local files = {}
      for _, file in ipairs(selected.files) do
        if not safe_repo_path(file.path) then
          state.install_error = view:t("llama.error.repo")
          return
        end
        files[#files + 1] = { path = file.path, sha256 = file.sha256 }
      end
      local chosen_mmproj = find_file(mmproj_candidates(mmprojs, selected), state.install_mmproj)
      if chosen_mmproj then
        if not safe_repo_path(chosen_mmproj.path) then
          state.install_error = view:t("llama.error.repo")
          return
        end
        files[#files + 1] = { path = chosen_mmproj.path, sha256 = chosen_mmproj.sha256 }
      end
      local model_id = slug(selected.prefix ~= "" and selected.prefix or selected.files[1].path)
      local job, failure = errors.try(function()
        return manager_json(ctx, "POST", "/downloads", { json = {
          source = "huggingface", repo = state.install_repo, commit = state.install_commit,
          token = ctx.provider.settings.hf_token, files = files, model_id = model_id,
        } })
      end)
      if failure then
        state.install_error = error_message(failure, ctx)
        return
      end
      if type(job) ~= "table" or not valid_job_id(job.id) then
        state.install_error = "invalid manager response"
        return
      end
      reset_install_state(state)
      state.tab = "library"
      state.job = job.id
      state.download_pct = 0
      ctx.storage("downloads"):set("job", job.id)
      ctx:status { text = t"llama.status.download", tint = "info" }
      view:toast(view:t("llama.install.started"), "success")
    end,
    load = function(view, ctx, args)
      if not args or not valid_model_id(args.id) then
        fail_view(view, "model not found", nil, ctx)
        return
      end
      local _, failure = errors.try(function()
        ctx:lock("llama-load", "30s", function()
          local current = find_model(ctx, args.id)
          if not current then error(errors.model_not_found("model not found")) end
          start_server(ctx, current)
          ctx.storage("server"):set("loading", args.id)
          ctx.storage("server"):delete("loaded")
          view.state.loading = args.id
          clear_error(view)
          ctx:status { text = t"llama.status.load", tint = "info", detail = model_label(current) }
        end)
      end)
      if failure then fail_view(view, failure, nil, ctx) return end
      view:reload("library")
      view:reload("runtime")
    end,
    stop = function(view, ctx)
      local _, failure = errors.try(function()
        ctx:lock("llama-load", "30s", function()
          stop_server(ctx)
          view.state.loading = nil
          ctx:status(nil)
        end)
      end)
      if failure then fail_view(view, failure, nil, ctx) return end
      view:reload("runtime")
      view:reload("library")
    end,
    configure = function(view, ctx, args)
      if not args or not valid_model_id(args.id) then
        fail_view(view, "model not found", nil, ctx)
        return
      end
      close_modals(view.state)
      local found, failure = errors.try(function()
        return fill_configure(view.state, ctx, args.id)
      end)
      if failure then
        fail_view(view, failure, nil, ctx)
        return
      end
      if not found then
        fail_view(view, "model not found", nil, ctx)
        view:reload("runtime")
        view:reload("library")
      end
    end,
    close_configure = function(view)
      view.state.configure_id = nil
      view.state.configure_error = nil
      view.state.model = nil
    end,
    sync_ctx_preset = function(view)
      local _, max_ctx = context_bounds(view.state.model)
      view.state.ctx_preset = ctx_preset_for(view.state.ctx, max_ctx)
    end,
    apply_ctx_preset = function(view)
      local preset = whole(view.state.ctx_preset)
      if preset then view.state.ctx = preset end
    end,
    reset_configure = function(view)
      local state = view.state
      local model = state.model or {}
      local _, max_ctx = context_bounds(model)
      local defaults = runtime_of({ context_length = model.context_length })
      defaults.threads = state.configure_max_cpu or 1
      apply_runtime_fields(state, defaults, max_ctx, model)
      state.configure_error = nil
    end,
    open_upload = function(view)
      close_modals(view.state)
      view.state.upload_open = true
      view.state.upload_source = "file"
      view.state.upload_step = "source"
      view.state.upload_error = nil
      view.state.url = ""
    end,
    close_upload = function(view)
      reset_upload_state(view.state)
    end,
    upload_next = function(view)
      view.state.upload_step = "details"
      view.state.upload_error = nil
    end,
    upload_back = function(view)
      view.state.upload_step = "source"
      view.state.upload_error = nil
    end,
    save = function(view, ctx) save_configure(view, ctx) end,
    remove = function(view, ctx, args)
      if not args or not valid_model_id(args.id) then
        fail_view(view, "model not found", nil, ctx)
        return
      end
      local _, failure = errors.try(function()
        ctx:lock("llama-load", "30s", function()
          if stored_loaded_id(ctx) == args.id or stored_loading_id(ctx) == args.id then
            stop_server(ctx)
            view.state.loading = nil
            ctx:status(nil)
          end
          manager_json(ctx, "DELETE", "/models/" .. args.id)
        end)
      end)
      if failure then fail_view(view, failure, nil, ctx) return end
      view:reload("library")
      view:reload("runtime")
    end,
    uploaded = function(view, _, args)
      if type(args) == "table" and args.pending == true then return end
      reset_upload_state(view.state)
      view:reload("library")
      view:reload("runtime")
      view:toast(view:t("llama.status.uploaded"), "success")
    end,
    import_url = function(view, ctx)
      local url = text.trim(view.state.url or "")
      if not text.starts_with(string.lower(url), "https://") then
        view.state.upload_error = view:t("llama.error.url")
        return
      end
      local host = url_host(url)
      if not host or not host_allowed(host) then
        view.state.upload_error = view:t("llama.error.host")
        return
      end
      local job, failure = errors.try(function()
        return manager_json(ctx, "POST", "/downloads", { json = { source = "url", url = url } })
      end)
      if failure then
        view.state.upload_error = error_message(failure, ctx)
        return
      end
      if type(job) ~= "table" or not valid_job_id(job.id) then
        view.state.upload_error = "invalid manager response"
        return
      end
      reset_upload_state(view.state)
      view.state.tab = "library"
      view.state.job = job.id
      view.state.download_pct = 0
      ctx.storage("downloads"):set("job", job.id)
      ctx:status { text = t"llama.status.download", tint = "info" }
      view:toast(view:t("llama.install.started"), "success")
    end,
  },
})

plugin.provider("llama-cpp", {
  billing = "free",
  settings = {
    view = store_view,
    defaults = { hf_token = "", device = "cpu" },
    validate = function(_, values)
      if values.device ~= "cpu" and values.device ~= "nvidia" then
        error(errors.invalid_request("unknown device", { param = "device" }))
      end
      return values
    end,
  },
  models = function(ctx)
    local cards = {}
    for _, model in ipairs(listing_models(ctx)) do
      if type(model) == "table" and valid_model_id(model.id) then
        local card = {
          name = model.id,
          display_name = model_label(model),
          serves = model.embedding and { "embeddings" } or { "chat" },
          context_window = (model.runtime and model.runtime.ctx) or model.context_length,
          pricing = { input = 0, output = 0 },
        }
        if model.vision then card.input_modalities = { "text", "image" } end
        cards[#cards + 1] = card
      end
    end
    return cards
  end,
  chat = function(ctx, request, reply)
    local response = server_request(ctx, request.model, "POST", "/v1/chat/completions", {
      json = {
        model = request.model, messages = request.messages, tools = request.tools,
        tool_choice = request.tool_choice, max_tokens = request.max_tokens,
        temperature = request.temperature, top_p = request.top_p, stop = request.stop,
        stream = request.stream or nil,
      },
      stream = request.stream == true, timeout = "15m",
    })
    if not response.ok then error(errors.from_response(response)) end
    if not request.stream then
      reply:response(response:json())
      return
    end
    for event in response:events("sse") do
      if event.data == "[DONE]" then break end
      if event.data ~= "" then reply:chunk(event:json()) end
    end
  end,
  embeddings = function(ctx, request)
    local response = server_request(ctx, request.model, "POST", "/v1/embeddings", { json = request, timeout = "2m" })
    if not response.ok then error(errors.from_response(response)) end
    local body, decode_failure = errors.try(function() return response:json() end)
    if decode_failure or type(body) ~= "table" then
      error(errors.upstream("invalid embeddings response"))
    end
    local vectors = {}
    for index, item in ipairs(type(body.data) == "table" and body.data or {}) do vectors[index] = item.embedding end
    return { vectors = vectors, usage = { input_tokens = type(body.usage) == "table" and body.usage.prompt_tokens or 0 } }
  end,
  test_model = function(ctx, model)
    if model.family == "embeddings" then
      local response, failure = errors.try(function()
        return server_request(ctx, model.name, "POST", "/v1/embeddings", {
          json = { model = model.name, input = { "hi" } }, timeout = "2m",
        })
      end)
      if failure then return "unhealthy", error_message(failure, ctx) end
      if not response.ok then return "unhealthy", truncate_error(redact_secrets(response.body, ctx)) end
      local body = errors.try(function() return response:json() end)
      local vector = type(body) == "table" and body.data and body.data[1] and body.data[1].embedding
      return "healthy", nil, vector and tostring(#vector) or ""
    end
    local response, failure = errors.try(function()
      return server_request(ctx, model.name, "POST", "/v1/chat/completions", {
        json = { model = model.name, messages = { { role = "user", content = "hi" } }, max_tokens = 8 },
        timeout = "2m",
      })
    end)
    if failure then return "unhealthy", error_message(failure, ctx) end
    if not response.ok then return "unhealthy", truncate_error(redact_secrets(response.body, ctx)) end
    local body = errors.try(function() return response:json() end)
    local choice = type(body) == "table" and body.choices and body.choices[1]
    return "healthy", nil, choice and choice.message and choice.message.content or ""
  end,
  lifecycle = {
    start = function(ctx) manager_up(ctx, "20s") end,
  },
})
