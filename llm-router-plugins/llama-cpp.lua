-- Local GGUF models served by llama.cpp. The manager container owns the
-- model volume. One llama-server container loads one model at a time.
local plugin = require("plugin")
local ui = require("ui")
local errors = require("errors")
local crypto = require("crypto")
local text = require("text")
local time = require("time")
local t = ui.t

local HOSTS = {
  "huggingface.co", "*.huggingface.co", "hf.co", "*.hf.co",
  "s3.us-east-1.amazonaws.com", "s3.eu-west-3.amazonaws.com",
}

plugin.manifest {
  id = "theslopmachine/llama-cpp",
  name = "llama.cpp",
  version = "1.0.5",
  api = "3.0",
  description = "Self-hosted GGUF models through llama.cpp.",
  license = "MIT",
  homepage = "https://github.com/TheSlopMachine/llm-router-store",
  hosts = HOSTS,
  docker = {
    images = {
      manager = "llama-cpp-manager:dev",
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
    ["llama.token.save"] = "Save token",
    ["llama.device"] = "Device",
    ["llama.device.cpu"] = "CPU",
    ["llama.device.nvidia"] = "NVIDIA",
    ["llama.library"] = "Library",
    ["llama.catalog"] = "Catalog",
    ["llama.upload"] = "Upload",
    ["llama.search.library"] = "Search library",
    ["llama.search.catalog"] = "Search Hugging Face",
    ["llama.empty"] = "No models in the library",
    ["llama.browse"] = "Search catalog",
    ["llama.load"] = "Load",
    ["llama.configure"] = "Configure",
    ["llama.remove"] = "Remove",
    ["llama.remove.confirm"] = "Remove this model from the library?",
    ["llama.download"] = "Download",
    ["llama.import"] = "Import",
    ["llama.url"] = "Import from URL",
    ["llama.files"] = "Model files",
    ["llama.back.library"] = "Library",
    ["llama.back.catalog"] = "Catalog",
    ["llama.back.model"] = "Model",
    ["llama.save"] = "Save",
    ["llama.advanced"] = "Advanced",
    ["llama.ctx"] = "Context size",
    ["llama.ngl"] = "GPU layers",
    ["llama.threads"] = "Threads",
    ["llama.batch"] = "Batch size",
    ["llama.ubatch"] = "Micro-batch size",
    ["llama.parallel"] = "Parallel slots",
    ["llama.flash"] = "Flash attention",
    ["llama.cache.k"] = "Cache type K",
    ["llama.cache.v"] = "Cache type V",
    ["llama.mmap"] = "Memory map",
    ["llama.template"] = "Chat template",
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
    ["llama.architecture"] = "Architecture",
    ["llama.quantization"] = "Quantization",
    ["llama.size"] = "Size",
    ["llama.ram"] = "RAM",
    ["llama.state"] = "State",
    ["llama.downloads"] = "Downloads",
    ["llama.likes"] = "Likes",
    ["llama.open"] = "Open",
    ["llama.error.ctx"] = "Context size is out of range.",
    ["llama.error.threads"] = "Threads exceed the allocated CPU.",
    ["llama.error.ngl"] = "GPU layers are invalid for this device.",
    ["llama.error.batch"] = "Batch size is out of range.",
    ["llama.error.ubatch"] = "Micro-batch size is out of range.",
    ["llama.error.parallel"] = "Parallel slots are out of range.",
    ["llama.error.flash"] = "Flash attention must be auto, on, or off.",
    ["llama.error.cache"] = "Cache type is invalid.",
    ["llama.error.template"] = "Chat template is too long.",
    ["llama.error.url"] = "URL must use https.",
    ["llama.error.host"] = "URL host is not allowed.",
    ["llama.error.shard"] = "The shard set is incomplete.",
    ["llama.error.load"] = "The model failed to load.",
    ["llama.error.commit"] = "The repository commit is missing.",
  },
  ru = {
    ["llama.token"] = "Токен Hugging Face",
    ["llama.token.save"] = "Сохранить токен",
    ["llama.device"] = "Устройство",
    ["llama.device.cpu"] = "CPU",
    ["llama.device.nvidia"] = "NVIDIA",
    ["llama.library"] = "Библиотека",
    ["llama.catalog"] = "Каталог",
    ["llama.upload"] = "Загрузка",
    ["llama.search.library"] = "Поиск в библиотеке",
    ["llama.search.catalog"] = "Поиск на Hugging Face",
    ["llama.empty"] = "В библиотеке нет моделей",
    ["llama.browse"] = "Искать в каталоге",
    ["llama.load"] = "Загрузить",
    ["llama.configure"] = "Настроить",
    ["llama.remove"] = "Удалить",
    ["llama.remove.confirm"] = "Удалить эту модель из библиотеки?",
    ["llama.download"] = "Скачать",
    ["llama.import"] = "Импортировать",
    ["llama.url"] = "Импорт по URL",
    ["llama.files"] = "Файлы модели",
    ["llama.back.library"] = "Библиотека",
    ["llama.back.catalog"] = "Каталог",
    ["llama.back.model"] = "Модель",
    ["llama.save"] = "Сохранить",
    ["llama.advanced"] = "Дополнительно",
    ["llama.ctx"] = "Размер контекста",
    ["llama.ngl"] = "Слои GPU",
    ["llama.threads"] = "Потоки",
    ["llama.batch"] = "Размер пакета",
    ["llama.ubatch"] = "Размер микропакета",
    ["llama.parallel"] = "Параллельные слоты",
    ["llama.flash"] = "Flash attention",
    ["llama.cache.k"] = "Тип кэша K",
    ["llama.cache.v"] = "Тип кэша V",
    ["llama.mmap"] = "Отображение в память",
    ["llama.template"] = "Шаблон чата",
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
    ["llama.architecture"] = "Архитектура",
    ["llama.quantization"] = "Квантование",
    ["llama.size"] = "Размер",
    ["llama.ram"] = "RAM",
    ["llama.state"] = "Состояние",
    ["llama.downloads"] = "Загрузки",
    ["llama.likes"] = "Отметки",
    ["llama.open"] = "Открыть",
    ["llama.error.ctx"] = "Размер контекста вне диапазона.",
    ["llama.error.threads"] = "Число потоков больше выделенного CPU.",
    ["llama.error.ngl"] = "Слои GPU недопустимы для этого устройства.",
    ["llama.error.batch"] = "Размер пакета вне диапазона.",
    ["llama.error.ubatch"] = "Размер микропакета вне диапазона.",
    ["llama.error.parallel"] = "Число слотов вне диапазона.",
    ["llama.error.flash"] = "Flash attention: auto, on или off.",
    ["llama.error.cache"] = "Недопустимый тип кэша.",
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
local CACHE_TYPES = { f16 = true, q8_0 = true, q4_0 = true }
local FLASH_MODES = { auto = true, on = true, off = true }

local function whole(value)
  local number = tonumber(value)
  if not number or number ~= math.floor(number) then return nil end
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

local function format_bytes(value)
  local amount = tonumber(value) or 0
  local units = { "B", "KiB", "MiB", "GiB", "TiB" }
  local index = 1
  while amount >= 1024 and index < #units do
    amount = amount / 1024
    index = index + 1
  end
  if index == 1 then return string.format("%d %s", amount, units[index]) end
  return string.format("%.1f %s", amount, units[index])
end

local function format_count(value)
  local number = math.floor(tonumber(value) or 0)
  local sign = number < 0 and "-" or ""
  local digits = tostring(math.abs(number))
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

local function slug(path)
  local name = basename(path or "model")
  name = string.lower(string.gsub(name, "%.gguf$", ""))
  name = string.gsub(name, "[^a-z0-9._-]", "-")
  name = string.gsub(name, "^[-.]+", "")
  if name == "" then name = "model" end
  if #name > 80 then name = string.sub(name, 1, 80) end
  return name
end

local function is_gguf(path)
  return text.ends_with(string.lower(path or ""), ".gguf")
end

local function shard_parts(path)
  local name = string.lower(basename(path))
  local prefix, index, total = string.match(name, "^(.*)-(%d+)-of-(%d+)%.gguf$")
  if not prefix then return nil end
  return prefix, tonumber(index), tonumber(total)
end

local function model_label(model)
  local id = model.id or ""
  local name = model.display_name
  if not nonempty(name) or string.lower(name) == "llama" or name == id then
    return id
  end
  return name .. " (" .. id .. ")"
end

local function host_allowed(host)
  host = string.lower(host or "")
  for _, pattern in ipairs(HOSTS) do
    if pattern == host then return true end
    if text.starts_with(pattern, "*.") then
      local suffix = string.sub(pattern, 2)
      if text.ends_with(host, suffix) and host ~= string.sub(pattern, 3) then
        return true
      end
    end
  end
  return false
end

local function url_host(raw)
  if not text.starts_with(raw or "", "https://") then return nil end
  local rest = string.match(raw, "^https://([^/?#]+)")
  if not rest then return nil end
  rest = string.match(rest, "@(.+)$") or rest
  local host = string.match(rest, "^%[([^%]]+)%]") or string.match(rest, "^([^:]+)")
  if not host or host == "" then return nil end
  return string.lower(host)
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
    environment = { LLAMA_MANAGER_TOKEN = manager_token(ctx) },
    restart = "on_failure",
    health = { command = { "llama-cpp-manager", "health" }, interval = "5s", timeout = "3s", retries = 6 },
  })
end

local function manager_up(ctx, timeout)
  local container = manager(ctx)
  container:up { port = MANAGER_PORT, timeout = timeout or MANAGER_TIMEOUT }
  return container
end

local function manager_json(ctx, method, path, options)
  local container = manager_up(ctx)
  options = options or {}
  options.bearer = manager_token(ctx)
  local response = container:http(MANAGER_PORT):request(method, path, options)
  if not response.ok then
    local message = response.body
    local decoded = errors.try(function() return response:json() end)
    if decoded and decoded.error then message = decoded.error end
    error(errors.unavailable(message ~= "" and message or "manager request failed"))
  end
  if response.body == "" then return {} end
  return response:json()
end

local function listing_models(ctx)
  local listing = manager_json(ctx, "GET", "/models")
  if type(listing.models) ~= "table" then
    error(errors.unavailable("manager listing is missing"))
  end
  return listing.models
end

local function allocation(ctx)
  return ctx.docker:allocation()
end

local function server_cpu(ctx)
  local alloc = allocation(ctx)
  local row = alloc.containers and alloc.containers.server
  if row and row.cpu then return math.max(1, math.floor(row.cpu)) end
  return 1
end

local function server_memory(ctx)
  local alloc = allocation(ctx)
  local row = alloc.containers and alloc.containers.server
  if row and row.memory_bytes then return row.memory_bytes end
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
  local runtime = model.runtime or {}
  local context = model.context_length or 8192
  if context > 8192 then context = 8192 end
  return {
    ctx = runtime.ctx or context,
    ngl = runtime.ngl or "0",
    threads = runtime.threads,
    batch = runtime.batch or 2048,
    ubatch = runtime.ubatch or 512,
    parallel = runtime.parallel or 1,
    flash = runtime.flash or "auto",
    cache_k = runtime.cache_k or "f16",
    cache_v = runtime.cache_v or "f16",
    mmap = runtime.mmap ~= false,
    template = runtime.template or "",
  }
end

local function weight_file(model)
  for _, name in ipairs(model.files or {}) do
    local lower = string.lower(name)
    if text.ends_with(lower, ".gguf") and not text.starts_with(lower, "mmproj") then
      return "/models/" .. model.id .. "/" .. name
    end
  end
  return nil
end

local function server_command(ctx, model)
  local runtime = runtime_of(model)
  local threads = runtime.threads or server_cpu(ctx)
  local command = {
    "-m", weight_file(model),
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
    table.insert(command, runtime.ngl == "0" and "auto" or tostring(runtime.ngl))
  else
    table.insert(command, "0")
  end
  if runtime.mmap == false then table.insert(command, "--no-mmap") end
  if runtime.template ~= "" then
    table.insert(command, "--chat-template")
    table.insert(command, runtime.template)
  end
  if model.embedding then table.insert(command, "--embeddings") end
  if model.vision then
    for _, name in ipairs(model.files or {}) do
      if text.starts_with(string.lower(name), "mmproj") then
        table.insert(command, "--mmproj")
        table.insert(command, "/models/" .. model.id .. "/" .. name)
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

local function log_excerpt(container)
  local logs = errors.try(function() return container:logs { tail = 40 } end)
  if type(logs) ~= "string" then return "" end
  if #logs > 800 then logs = string.sub(logs, -800) end
  return logs
end

local function load_failure(container, message)
  local excerpt = log_excerpt(container)
  local text_message = message or "model failed to load"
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
      load_failure(container, "model failed to load")
    end
    if health_ok(container) then return end
    time.sleep("1s")
  end
  load_failure(container, "model load timed out")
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
      load_failure(container, failure.message)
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

local function fail_view(view, failure, tab)
  local message = failure
  if type(failure) == "table" then message = failure.message or failure.error or "request failed" end
  set_error(view, message, tab)
end

local function visible_error(state)
  if not state.error then return nil end
  if state.error_tab and state.error_tab ~= state.tab then return nil end
  return state.error
end

local function disk_text(view, disk)
  return view:t("llama.disk", {
    used = format_bytes(disk.used_bytes),
    free = format_bytes(disk.free_bytes),
  })
end

local function refresh_library_meta(view, ctx)
  manager_up(ctx)
  local alloc = allocation(ctx)
  view.state.gpu = alloc.gpu == true
  local disk = manager_json(ctx, "GET", "/disk")
  view.state.disk = disk_text(view, disk)
  view.state.loading = loading_id(ctx)
end

local function download_selection(files, selected)
  local chosen = {}
  local prefix, _, total = shard_parts(selected)
  if prefix then
    local seen = {}
    for _, file in ipairs(files) do
      local file_prefix, index, file_total = shard_parts(file.path)
      if file_prefix == prefix and file_total == total then
        chosen[#chosen + 1] = { path = file.path, sha256 = file.sha256 }
        seen[index] = true
      end
    end
    for index = 1, total do
      if not seen[index] then return nil, "llama.error.shard" end
    end
  else
    for _, file in ipairs(files) do
      if file.path == selected then
        chosen[#chosen + 1] = { path = file.path, sha256 = file.sha256 }
      end
    end
  end
  local folder = dirname(selected)
  for _, file in ipairs(files) do
    local name = string.lower(basename(file.path))
    if text.starts_with(name, "mmproj") and is_gguf(file.path) and dirname(file.path) == folder then
      chosen[#chosen + 1] = { path = file.path, sha256 = file.sha256 }
    end
  end
  return chosen
end

local function context_bounds(model)
  local max_ctx = (model and model.context_length) or 131072
  local min_ctx = 256
  if max_ctx < min_ctx then min_ctx = math.max(1, max_ctx) end
  return min_ctx, max_ctx
end

local function validate_runtime(view, ctx)
  local state = view.state
  local min_ctx, max_ctx = context_bounds(state.model)
  local context = whole(state.ctx)
  if not context or context < min_ctx or context > max_ctx then
    return "llama.error.ctx"
  end
  local threads = whole(state.threads)
  if not threads or threads < 1 or threads > server_cpu(ctx) then
    return "llama.error.threads"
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
  if not FLASH_MODES[state.flash] then return "llama.error.flash" end
  if not CACHE_TYPES[state.cache_k] or not CACHE_TYPES[state.cache_v] then
    return "llama.error.cache"
  end
  if type(state.template) == "string" and #state.template > 4096 then
    return "llama.error.template"
  end
  local device = ctx.provider.settings.device or "cpu"
  local ngl = tostring(state.ngl or "0")
  if device ~= "nvidia" then
    state.ngl = "0"
  elseif ngl ~= "auto" then
    local layers = whole(ngl)
    if not layers or layers < 0 or layers > 999 then return "llama.error.ngl" end
    state.ngl = tostring(layers)
  end
  state.ctx = context
  state.threads = threads
  state.batch = batch
  state.ubatch = ubatch
  state.parallel = parallel
  return nil
end

local store_view, detail_view, configure_view, repo_view

store_view = ui.view("store", {
  init = function(ctx, props)
    local alloc = allocation(ctx)
    local state = {
      tab = ctx:t("llama.library"), query = "", catalog_query = "",
      device = props.settings and props.settings.device or "cpu",
      download = nil, error = nil, job = ctx.storage("downloads"):get("job"),
      gpu = alloc.gpu == true, loading = loading_id(ctx),
      has_token = nonempty(props.settings and props.settings.hf_token),
    }
    local _, failure = errors.try(function()
      manager_up(ctx)
      local disk = manager_json(ctx, "GET", "/disk")
      state.disk_used = disk.used_bytes
      state.disk_free = disk.free_bytes
    end)
    if failure then state.error = failure.message end
    return state
  end,
  secrets = { "hf_token" },
  render = function(view)
    local state = view.state
    local disk = ""
    if state.disk_used or state.disk_free then
      disk = view:t("llama.disk", {
        used = format_bytes(state.disk_used),
        free = format_bytes(state.disk_free),
      })
    elseif state.disk then
      disk = state.disk
    end
    local busy = state.job or state.loading
    return ui.vstack {
      ui.secret { bind = "hf_token", label = t"llama.token" },
      ui.button { t"llama.token.save", on_click = "save_token" },
      ui.select {
        bind = "device", label = t"llama.device", on_change = "save_device",
        options = state.gpu and {
          { "cpu", t"llama.device.cpu" }, { "nvidia", t"llama.device.nvidia" },
        } or { { "cpu", t"llama.device.cpu" } },
      },
      ui.text { disk, style = "caption" },
      ui.when(visible_error(state), ui.banner { state.error, tint = "danger" }),
      ui.when(state.loading, ui.banner { t"llama.status.load", tint = "info" }),
      ui.tabs { bind = "tab",
        ui.tab { title = t("llama.library"),
          ui.search { bind = "query", placeholder = t"llama.search.library", on_change = "search_library" },
          ui.when(state.download, ui.progress { value = state.download_pct or 0, max = 100, label = state.download }),
          ui.table {
            key = "library", rows = "library", row_key = "id",
            columns = {
              { key = "name", title = t"llama.name" },
              { key = "architecture", title = t"llama.architecture" },
              { key = "quantization", title = t"llama.quantization" },
              { key = "size", title = t"llama.size" },
              { key = "ram", title = t"llama.ram" },
              { key = "state", title = t"llama.state" },
              { key = "actions", title = "" },
            },
            empty = t"llama.empty",
            on_select = "open_model",
          },
        },
        ui.tab { title = t("llama.catalog"),
          ui.search { bind = "catalog_query", placeholder = t"llama.search.catalog", on_change = "search" },
          ui.button { t"llama.browse", on_click = "search" },
          ui.table {
            key = "catalog", rows = "catalog", row_key = "repo",
            columns = {
              { key = "repo", title = t"llama.catalog" },
              { key = "downloads", title = t"llama.downloads" },
              { key = "likes", title = t"llama.likes" },
              { key = "actions", title = "" },
            },
            on_select = "open_repo",
          },
        },
        ui.tab { title = t("llama.upload"),
          ui.upload {
            bind = "model_file", label = t"llama.files", accept = ".gguf",
            max_size = "128GiB", multiple = true,
            target = {
              container = "manager", port = MANAGER_PORT, path = "/uploads",
              authorization = { env = "LLAMA_MANAGER_TOKEN" },
            },
            on_complete = "uploaded",
          },
          ui.input { bind = "url", label = t"llama.url", kind = "url" },
          ui.button { t"llama.import", on_click = "import_url" },
        },
      },
      ui.when(busy, ui.interval { every = "2s", on_tick = "refresh" }),
    }
  end,
  data = {
    library = function(view, ctx, query)
      local loaded = loaded_id(ctx)
      local loading = loading_id(ctx)
      local rows = {}
      local needle = string.lower(search_text(query, view.state.query))
      local memory = server_memory(ctx)
      for _, model in ipairs(listing_models(ctx)) do
        local name = model_label(model)
        if needle == "" or string.find(string.lower(name .. " " .. (model.id or "")), needle, 1, true) then
          local over = (tonumber(model.estimated_ram_bytes) or 0) > memory
          local ram = format_bytes(model.estimated_ram_bytes)
          if over then ram = ram .. " !" end
          local state_label = view:t("llama.idle")
          if loaded == model.id then state_label = view:t("llama.loaded") end
          if loading == model.id then state_label = view:t("llama.loading") end
          rows[#rows + 1] = {
            id = model.id, name = name, architecture = model.architecture or "",
            quantization = model.quantization or "", size = format_bytes(model.size_bytes),
            ram = ram,
            state = state_label,
            actions = ui.menu { icon = "more_vert",
              { view:t("llama.load"), on_click = { "load", id = model.id } },
              { view:t("llama.configure"), on_click = { "configure", id = model.id } },
              { view:t("llama.remove"), on_click = { "remove", id = model.id }, tint = "danger" },
            },
          }
        end
      end
      return { total = #rows, rows = rows }
    end,
    catalog = function(view, ctx, query)
      local search = search_text(query, view.state.catalog_query)
      local options = hub_options(ctx)
      options.query = { search = search, filter = "gguf", sort = "downloads", direction = "-1", limit = 30 }
      local response = ctx.http:get("https://huggingface.co/api/models", options)
      if response.status == 401 or response.status == 403 then
        error(errors.unavailable("Hugging Face refused the search"))
      end
      if not response.ok then error(errors.unavailable("Hugging Face search failed")) end
      local rows = {}
      for _, item in ipairs(response:json()) do
        rows[#rows + 1] = {
          repo = item.id,
          downloads = format_count(item.downloads),
          likes = format_count(item.likes),
          actions = ui.button { view:t("llama.open"), on_click = { "open_repo", repo = item.id } },
        }
      end
      return { total = #rows, rows = rows }
    end,
  },
  actions = {
    refresh = function(view, ctx)
      local _, failure = errors.try(function() refresh_library_meta(view, ctx) end)
      if failure then fail_view(view, failure) return end
      if view.state.job then
        local job, job_failure = errors.try(function()
          return manager_json(ctx, "GET", "/downloads/" .. view.state.job)
        end)
        if job_failure then fail_view(view, job_failure) return end
        if job.total and job.total > 0 then view.state.download_pct = math.floor((job.done or 0) * 100 / job.total) end
        view.state.download = job.file_name or job.state
        if job.state == "done" or job.state == "error" then
          view.state.job = nil
          view.state.download = nil
          ctx.storage("downloads"):delete("job")
          if job.state == "error" then set_error(view, job.error) end
          ctx:status(nil)
          view:reload("library")
        end
      end
      if view.state.loading then
        local model = errors.try(function() return find_model(ctx, view.state.loading) end)
        if model then
          local container = server(ctx, model)
          local status = container:status()
          if status.state == "exited" or status.state == "missing" then
            set_error(view, view:t("llama.error.load") .. " " .. log_excerpt(container))
            ctx.storage("server"):delete("loading")
            view.state.loading = nil
            ctx:status(nil)
          elseif health_ok(container) then
            ctx.storage("server"):set("loaded", view.state.loading)
            ctx.storage("server"):delete("loading")
            view.state.loading = nil
            ctx:status(nil)
            view:reload("library")
          end
        end
      end
    end,
    search_library = function(view) view:reload("library") end,
    search = function(view) view:reload("catalog") end,
    save_token = function(view, ctx)
      local token = view.state.hf_token
      if type(token) ~= "string" then token = ctx.provider.settings.hf_token or "" end
      view:save_settings { hf_token = token, device = view.state.device or ctx.provider.settings.device or "cpu" }
      view.state.has_token = nonempty(token)
      view.state.hf_token = nil
    end,
    save_device = function(view, ctx)
      local device = view.state.device or "cpu"
      if device ~= "cpu" and device ~= "nvidia" then
        set_error(view, "unknown device")
        return
      end
      view:save_settings { device = device, hf_token = ctx.provider.settings.hf_token or "" }
      local loaded = stored_loaded_id(ctx)
      if not loaded then return end
      local _, failure = errors.try(function()
        ctx:lock("llama-load", "30s", function()
          local model = find_model(ctx, loaded)
          if not model then return end
          start_server(ctx, model)
          ctx.storage("server"):set("loading", loaded)
          ctx.storage("server"):delete("loaded")
          view.state.loading = loaded
          ctx:status { text = t"llama.status.load", tint = "info", detail = model_label(model) }
        end)
      end)
      if failure then fail_view(view, failure) end
    end,
    open_model = function(view, ctx, args) view:go(detail_view, { id = args.key }) end,
    open_repo = function(view, ctx, args) view:go(repo_view, { repo = args.repo or args.key }) end,
    load = function(view, ctx, args)
      local model = find_model(ctx, args.id)
      if model and (tonumber(model.estimated_ram_bytes) or 0) > server_memory(ctx) then
        view:go(detail_view, { id = args.id })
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
      if failure then fail_view(view, failure) return end
      view:reload("library")
    end,
    configure = function(view, ctx, args) view:go(configure_view, { id = args.id }) end,
    remove = function(view, ctx, args)
      local _, failure = errors.try(function()
        ctx:lock("llama-load", "30s", function()
          if stored_loaded_id(ctx) == args.id or stored_loading_id(ctx) == args.id then
            stop_server(ctx)
          end
          manager_json(ctx, "DELETE", "/models/" .. args.id)
        end)
      end)
      if failure then fail_view(view, failure) return end
      view:reload("library")
    end,
    uploaded = function(view) view:reload("library") end,
    import_url = function(view, ctx)
      local url = view.state.url or ""
      if not text.starts_with(url, "https://") then
        set_error(view, view:t("llama.error.url"), view.state.tab)
        return
      end
      local host = url_host(url)
      if not host or not host_allowed(host) then
        set_error(view, view:t("llama.error.host"), view.state.tab)
        return
      end
      local job, failure = errors.try(function()
        return manager_json(ctx, "POST", "/downloads", { json = { source = "url", url = url } })
      end)
      if failure then fail_view(view, failure, view.state.tab) return end
      clear_error(view)
      view.state.job = job.id
      ctx.storage("downloads"):set("job", job.id)
      ctx:status { text = t"llama.status.download", tint = "info" }
    end,
  },
})

detail_view = ui.view("detail", {
  init = function(ctx, props)
    local model = find_model(ctx, props.id)
    return {
      id = props.id, model = model or {}, error = nil,
      loaded = loaded_id(ctx) == props.id, loading = loading_id(ctx) == props.id,
      over = model and (tonumber(model.estimated_ram_bytes) or 0) > server_memory(ctx) or false,
    }
  end,
  render = function(view)
    local model = view.state.model or {}
    local load_button = { t"llama.load", style = "primary", on_click = "load" }
    if view.state.over then load_button.confirm = t"llama.over" end
    return ui.vstack {
      ui.button { t"llama.back.library", style = "plain", on_click = "back" },
      ui.when(view.state.error, ui.banner { view.state.error, tint = "danger" }),
      ui.when(view.state.over, ui.banner { t"llama.over", tint = "warning" }),
      ui.text { model_label({ id = view.state.id, display_name = model.display_name }), style = "title" },
      ui.stat { label = t"llama.architecture", value = model.architecture or "" },
      ui.stat { label = t"llama.quantization", value = model.quantization or "" },
      ui.stat { label = t"llama.size", value = format_bytes(model.size_bytes) },
      ui.stat { label = t"llama.ram", value = format_bytes(model.estimated_ram_bytes) },
      ui.hstack {
        ui.button(load_button),
        ui.button { t"llama.configure", on_click = "configure" },
        ui.button { t"llama.remove", tint = "danger", confirm = t"llama.remove.confirm", on_click = "remove" },
      },
      ui.when(view.state.loading, ui.interval { every = "2s", on_tick = "poll" }),
    }
  end,
  actions = {
    back = function(view) view:go(store_view) end,
    load = function(view, ctx)
      local _, failure = errors.try(function()
        ctx:lock("llama-load", "30s", function()
          local model = find_model(ctx, view.state.id)
          if not model then error(errors.model_not_found("model not found")) end
          start_server(ctx, model)
          ctx.storage("server"):set("loading", view.state.id)
          ctx.storage("server"):delete("loaded")
          view.state.loading = true
          view.state.error = nil
          ctx:status { text = t"llama.status.load", tint = "info", detail = model_label(model) }
        end)
      end)
      if failure then fail_view(view, failure) end
    end,
    poll = function(view, ctx)
      local model = view.state.model
      local container = server(ctx, model)
      if health_ok(container) then
        ctx.storage("server"):set("loaded", view.state.id)
        ctx.storage("server"):delete("loading")
        view.state.loading = false
        view.state.loaded = true
        ctx:status(nil)
      elseif container:status().state == "exited" then
        view.state.error = view:t("llama.error.load") .. " " .. log_excerpt(container)
        view.state.loading = false
        ctx.storage("server"):delete("loading")
        ctx:status(nil)
      end
    end,
    configure = function(view) view:go(configure_view, { id = view.state.id }) end,
    remove = function(view, ctx)
      local _, failure = errors.try(function()
        ctx:lock("llama-load", "30s", function()
          if stored_loaded_id(ctx) == view.state.id or stored_loading_id(ctx) == view.state.id then
            stop_server(ctx)
          end
          manager_json(ctx, "DELETE", "/models/" .. view.state.id)
        end)
      end)
      if failure then fail_view(view, failure) return end
      view:go(store_view)
    end,
  },
})

configure_view = ui.view("configure", {
  init = function(ctx, props)
    local model = find_model(ctx, props.id) or {}
    local runtime = runtime_of(model)
    runtime.threads = runtime.threads or server_cpu(ctx)
    return {
      id = props.id, model = model, loaded = loaded_id(ctx) == props.id,
      ctx = runtime.ctx, ngl = tostring(runtime.ngl), threads = runtime.threads,
      batch = runtime.batch, ubatch = runtime.ubatch, parallel = runtime.parallel,
      flash = runtime.flash, cache_k = runtime.cache_k, cache_v = runtime.cache_v,
      mmap = runtime.mmap, template = runtime.template, error = nil,
    }
  end,
  render = function(view)
    local state = view.state
    return ui.vstack {
      ui.button { t"llama.back.model", style = "plain", on_click = "back" },
      ui.text { view:t("llama.configure") .. " " .. model_label({ id = state.id, display_name = state.model.display_name }), style = "title" },
      ui.when(state.loaded, ui.banner { t"llama.recreate", tint = "info" }),
      ui.when(state.error, ui.banner { state.error, tint = "danger" }),
      ui.number { bind = "ctx", label = t"llama.ctx", min = context_bounds(state.model) },
      ui.input { bind = "ngl", label = t"llama.ngl" },
      ui.number { bind = "threads", label = t"llama.threads", min = 1 },
      ui.number { bind = "batch", label = t"llama.batch", min = 1 },
      ui.number { bind = "ubatch", label = t"llama.ubatch", min = 1 },
      ui.section { title = t"llama.advanced",
        ui.number { bind = "parallel", label = t"llama.parallel", min = 1 },
        ui.select { bind = "flash", label = t"llama.flash", options = { "auto", "on", "off" } },
        ui.select { bind = "cache_k", label = t"llama.cache.k", options = { "f16", "q8_0", "q4_0" } },
        ui.select { bind = "cache_v", label = t"llama.cache.v", options = { "f16", "q8_0", "q4_0" } },
        ui.switch { bind = "mmap", label = t"llama.mmap" },
        ui.input { bind = "template", label = t"llama.template" },
      },
      ui.when(state.loaded, ui.button { t"llama.save", style = "primary", confirm = t"llama.recreate", on_click = "save" }),
      ui.when(not state.loaded, ui.button { t"llama.save", style = "primary", on_click = "save" }),
    }
  end,
  actions = {
    back = function(view) view:go(detail_view, { id = view.state.id }) end,
    save = function(view, ctx)
      local problem = validate_runtime(view, ctx)
      if problem then
        view.state.error = view:t(problem)
        return
      end
      local state = view.state
      local _, failure = errors.try(function()
        manager_json(ctx, "PUT", "/models/" .. state.id .. "/runtime", { json = {
          ctx = state.ctx, ngl = state.ngl, threads = state.threads, batch = state.batch,
          ubatch = state.ubatch, parallel = state.parallel, flash = state.flash,
          cache_k = state.cache_k, cache_v = state.cache_v, mmap = state.mmap, template = state.template,
        } })
        if state.loaded then
          ctx:lock("llama-load", "30s", function()
            local model = find_model(ctx, state.id)
            if not model then error(errors.model_not_found("model not found")) end
            start_server(ctx, model)
            ctx.storage("server"):set("loading", state.id)
            ctx.storage("server"):delete("loaded")
            ctx:status { text = t"llama.status.load", tint = "info", detail = model_label(model) }
          end)
        end
      end)
      if failure then fail_view(view, failure) return end
      view:go(detail_view, { id = state.id })
    end,
  },
})

repo_view = ui.view("repo", {
  init = function(ctx, props)
    local options = hub_options(ctx)
    local info = ctx.http:get("https://huggingface.co/api/models/" .. props.repo, options)
    if info.status == 401 or info.status == 403 then
      return { repo = props.repo, files = {}, gated = true, commit = "", has_token = nonempty(ctx.provider.settings.hf_token) }
    end
    if not info.ok then error(errors.unavailable("repository not found")) end
    local body = info:json()
    local commit = body.sha or ""
    local tree = ctx.http:get("https://huggingface.co/api/models/" .. props.repo .. "/tree/" .. commit, {
      query = { recursive = "true" }, timeout = "30s",
      bearer = options.bearer,
    })
    local files = {}
    if tree.ok then
      for _, item in ipairs(tree:json()) do
        if item.type == "file" and is_gguf(item.path) then
          files[#files + 1] = { path = item.path, size = item.size or 0, sha256 = item.lfs and item.lfs.oid or nil }
        end
      end
    end
    return {
      repo = props.repo, files = files, gated = body.gated and true or false, commit = commit,
      selected = files[1] and files[1].path or "", error = nil,
      has_token = nonempty(ctx.provider.settings.hf_token),
    }
  end,
  render = function(view)
    local options = {}
    for _, file in ipairs(view.state.files) do
      options[#options + 1] = { file.path, file.path .. " (" .. format_bytes(file.size) .. ")" }
    end
    local blocked = view.state.gated and not view.state.has_token
    return ui.vstack {
      ui.button { t"llama.back.catalog", style = "plain", on_click = "back" },
      ui.text { view.state.repo, style = "title" },
      ui.when(view.state.gated, ui.banner { t"llama.gated", tint = "warning" }),
      ui.when(view.state.error, ui.banner { view.state.error, tint = "danger" }),
      ui.select { bind = "selected", label = t"llama.files", options = options },
      ui.button { t"llama.download", style = "primary", on_click = "download", disabled = blocked },
    }
  end,
  actions = {
    back = function(view) view:go(store_view) end,
    download = function(view, ctx)
      if view.state.gated and not nonempty(ctx.provider.settings.hf_token) then
        view.state.error = view:t("llama.gated")
        return
      end
      if #(view.state.commit or "") ~= 40 or not string.match(view.state.commit, "^%x+$") then
        view.state.error = view:t("llama.error.commit")
        return
      end
      local files, problem = download_selection(view.state.files, view.state.selected)
      if problem then
        view.state.error = view:t(problem)
        return
      end
      if not files or #files == 0 then
        view.state.error = "no files to download"
        return
      end
      local prefix = shard_parts(view.state.selected)
      local model_id = slug(prefix or view.state.selected)
      local job, failure = errors.try(function()
        return manager_json(ctx, "POST", "/downloads", { json = {
          source = "huggingface", repo = view.state.repo, commit = view.state.commit,
          token = ctx.provider.settings.hf_token, files = files, model_id = model_id,
        } })
      end)
      if failure then fail_view(view, failure) return end
      ctx.storage("downloads"):set("job", job.id)
      ctx:status { text = t"llama.status.download", tint = "info" }
      view:go(store_view)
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
    local body = response:json()
    local vectors = {}
    for index, item in ipairs(body.data or {}) do vectors[index] = item.embedding end
    return { vectors = vectors, usage = { input_tokens = body.usage and body.usage.prompt_tokens or 0 } }
  end,
  test_model = function(ctx, model)
    if model.family == "embeddings" then
      local response, failure = errors.try(function()
        return server_request(ctx, model.name, "POST", "/v1/embeddings", {
          json = { model = model.name, input = { "hi" } }, timeout = "2m",
        })
      end)
      if failure then return "unhealthy", failure.message end
      if not response.ok then return "unhealthy", response.body end
      local body = response:json()
      local vector = body.data and body.data[1] and body.data[1].embedding
      return "healthy", nil, vector and tostring(#vector) or ""
    end
    local response, failure = errors.try(function()
      return server_request(ctx, model.name, "POST", "/v1/chat/completions", {
        json = { model = model.name, messages = { { role = "user", content = "hi" } }, max_tokens = 8 },
        timeout = "2m",
      })
    end)
    if failure then return "unhealthy", failure.message end
    if not response.ok then return "unhealthy", response.body end
    local body = response:json()
    local choice = body.choices and body.choices[1]
    return "healthy", nil, choice and choice.message and choice.message.content or ""
  end,
  lifecycle = {
    start = function(ctx) manager_up(ctx, "20s") end,
  },
})
