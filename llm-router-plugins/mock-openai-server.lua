-- Mock OpenAI API in a Docker container: chat, streaming, embeddings,
-- images, speech, transcription. freakynit/mock-openai-server is built from
-- a pinned commit. The container listens on 8080 and accepts the API keys
-- of its bundled config.yaml.
local plugin = require("plugin")
local errors = require("errors")

plugin.manifest {
  id = "theslopmachine/mock-openai-server",
  name = "Mock OpenAI Server",
  version = "2.0.0",
  api = "3.0",
  description = "Mock OpenAI API in a Docker container: chat, streaming, embeddings, images, speech, transcription",
  license = "MIT",
  hosts = { "codeload.github.com" },
  docker = {
    builds = {
      mock = { url = "https://codeload.github.com/freakynit/mock-openai-server/tar.gz/20d1a0fac8c56b39e512a74d44f9d2bdf8363d83", dockerfile = "Dockerfile" },
    },
    limits = { memory = "512MiB", cpu = 1, containers = 1 },
  },
}

local PORT = 8080
local API_KEY = "key-1"

local SPEC = {
  build = "mock",
  ports = { PORT },
  restart = "on_failure",
  health = {
    command = { "node", "-e", "require('net').connect(8080,'127.0.0.1').on('connect',()=>process.exit(0)).on('error',()=>process.exit(1))" },
    interval = "5s", timeout = "3s", start_period = "10s", retries = 6,
  },
}

-- Families per model of the bundled config. Unknown models serve chat.
local SERVES = {
  ["dall-e-2"] = { "images" },
  ["dall-e-3"] = { "images" },
  ["tts-1"] = { "speech" },
  ["tts-1-hd"] = { "speech" },
  ["whisper-1"] = { "transcriptions", "translations" },
  ["text-embedding-ada-002"] = { "embeddings" },
}

local function server(ctx)
  return ctx.docker:container("mock", SPEC)
end

-- One request to the container. A stopped container starts once and the
-- request repeats.
local function send(ctx, method, path, options)
  local container = server(ctx)
  options.bearer = API_KEY
  options.timeout = options.timeout or "2m"
  local response, failure = errors.try(function()
    return container:http(PORT):request(method, path, options)
  end)
  if failure then
    if not (errors.is(failure, "docker") and (failure.reason == "not_running" or failure.reason == "not_found")) then
      error(failure)
    end
    container:up { port = PORT, timeout = "30s" }
    response = container:http(PORT):request(method, path, options)
  end
  if not response.ok then error(errors.from_response(response)) end
  return response
end

local function chat(ctx, request, reply)
  local response = send(ctx, "POST", "/v1/chat/completions", {
    json = {
      model = request.model, messages = request.messages, tools = request.tools, tool_choice = request.tool_choice,
      max_tokens = request.max_tokens, max_completion_tokens = request.max_completion_tokens,
      temperature = request.temperature, top_p = request.top_p, stop = request.stop, response_format = request.response_format,
      stream = request.stream or nil, stream_options = request.stream and { include_usage = true } or nil,
    },
    stream = request.stream == true,
    timeout = request.stream and "15m" or "2m",
  })
  if not request.stream then
    reply:response(response:json())
    return
  end
  for event in response:events("sse") do
    if event.data == "[DONE]" then break end
    if event.data ~= "" then reply:chunk(event:json()) end
  end
end

local function test_model(ctx, model)
  if model.family ~= "chat" then
    local response = errors.try(function() return send(ctx, "GET", "/v1/models/" .. model.name, { timeout = "30s" }) end)
    if response then return "healthy", nil, "listed" end
    return "unhealthy", "model not configured"
  end
  local response, failure = errors.try(function()
    return send(ctx, "POST", "/v1/chat/completions", {
      json = { model = model.name, messages = { { role = "user", content = "hi" } }, max_tokens = 8 }, timeout = "30s",
    })
  end)
  if failure then
    if failure.status == 400 then return "unhealthy", failure.message end
    return "unknown", failure.message
  end
  local body = response:json()
  local choice = body.choices and body.choices[1]
  local raw_usage = type(body.usage) == "table" and body.usage or nil
  local usage = raw_usage and {
    input_tokens = tonumber(raw_usage.prompt_tokens) or 0,
    output_tokens = tonumber(raw_usage.completion_tokens) or 0,
  } or nil
  return "healthy", nil, choice and choice.message and choice.message.content or "", usage
end

plugin.provider("mock-openai-server", {
  models = function(ctx)
    local cards = {}
    for _, entry in ipairs(send(ctx, "GET", "/v1/models", { timeout = "30s" }):json().data or {}) do
      cards[#cards + 1] = { name = entry.id, serves = SERVES[entry.id] }
    end
    return cards
  end,

  chat = chat,

  embeddings = function(ctx, request)
    local body = send(ctx, "POST", "/v1/embeddings", {
      json = { model = request.model, input = request.input, encoding_format = "float", dimensions = request.dimensions },
    }):json()
    local vectors = {}
    for index, item in ipairs(body.data or {}) do vectors[index] = item.embedding end
    return { vectors = vectors, usage = { input_tokens = body.usage and body.usage.prompt_tokens or 0 } }
  end,

  images = function(ctx, request)
    local body = send(ctx, "POST", "/v1/images/generations", {
      json = { model = request.model, prompt = request.prompt, n = request.n, size = request.size,
        quality = request.quality, style = request.style, response_format = "b64_json" },
    }):json()
    local images = {}
    for _, item in ipairs(body.data or {}) do
      if item.b64_json then
        images[#images + 1] = { data = require("encoding").base64.decode(item.b64_json), revised_prompt = item.revised_prompt }
      elseif item.url then
        images[#images + 1] = { url = item.url }
      end
    end
    return { images = images }
  end,

  speech = function(ctx, request)
    local format = request.format or "mp3"
    local response = send(ctx, "POST", "/v1/audio/speech", {
      json = { model = request.model, input = request.input, voice = request.voice or "alloy", response_format = format, speed = request.speed },
    })
    return { audio = response.body, format = format }
  end,

  transcriptions = function(ctx, request)
    local path = request.task == "translate" and "/v1/audio/translations" or "/v1/audio/transcriptions"
    local parts = {
      { name = "file", data = request.file, filename = request.file_name or "audio.wav", content_type = request.content_type },
      { name = "model", value = request.model },
      { name = "response_format", value = "json" },
    }
    if request.language and request.task ~= "translate" then parts[#parts + 1] = { name = "language", value = request.language } end
    return { text = send(ctx, "POST", path, { multipart = parts }):json().text }
  end,

  test_model = test_model,

  jobs = {
    keep_running = {
      every = "1m",
      on_start = true,
      timeout = "2m",
      run = function(ctx)
        local _, failure = errors.try(function() server(ctx):up { port = PORT, timeout = "90s" } end)
        if failure and failure.reason ~= "preparing" then
          ctx.log:warn("mock server not running", { reason = failure.reason, detail = failure.message })
        end
      end,
    },
  },
})
