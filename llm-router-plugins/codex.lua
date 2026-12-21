-- OpenAI models with your own ChatGPT plan. The official Codex runs in a
-- container.
--
-- The asterisk bridge (github.com/TheSlopMachine/llm-router-asterisk-bridge)
-- runs the official Codex app server signed in with a ChatGPT account. The
-- bridge keeps one live Codex per conversation, so a continued conversation
-- sends only its new messages. Client tools reach Codex through a relay MCP
-- server; the built-in tools of Codex are off. Each credential is one bridge
-- account. Codex reports two usage windows per account, which become the
-- meters primary and secondary.
local plugin = require("plugin")
local ui = require("ui")
local bridge_client = require("theslopmachine/bridge-client")
local t = ui.t

plugin.manifest {
  id = "theslopmachine/codex",
  name = "Codex",
  version = "2.0.0",
  api = "3.0",
  description = "OpenAI models with your own ChatGPT plan. The official Codex runs in a container.",
  license = "MIT",
  homepage = "https://github.com/TheSlopMachine/llm-router-store",
  hosts = { "chatgpt.com", "auth.openai.com", "api.openai.com", "openai.com" },
  icon = "https://openai.com/favicon.ico",
  docker = {
    images = {
      bridge = "ghcr.io/theslopmachine/asterisk-codex:v0.4.0@sha256:45278e43106aface268333137537c3c2d742481cc976cbdc5dafd0a70b529e81",
    },
    limits = { memory = "3GiB", cpu = 2, pids = 1024, containers = 1 },
  },
  libraries = { ["theslopmachine/bridge-client"] = "^1.0" },
}

plugin.locales {
  en = {
    ["codex.sign_in"] = "Sign in with ChatGPT",
    ["codex.sign_in.subtitle"] = "Codex signs in with your account. The sign-in stays in its container.",
    ["codex.sign_in.own_use"] = "Use only your own plan, for yourself. Do not give other people access to this provider.",
    ["codex.meter.primary"] = "Short window",
    ["codex.meter.secondary"] = "Weekly window",
  },
  ru = {
    ["codex.sign_in"] = "Вход через ChatGPT",
    ["codex.sign_in.subtitle"] = "Codex входит в ваш аккаунт. Вход остается в его контейнере.",
    ["codex.sign_in.own_use"] = "Используйте только свой план и только для себя. Не давайте другим людям доступ к этому провайдеру.",
    ["codex.meter.primary"] = "Короткое окно",
    ["codex.meter.secondary"] = "Недельное окно",
  },
}

local bridge = bridge_client.new {
  label = "codex",
  image = "bridge",
  billing = "subscription",
  meters = {
    primary = { meter = "primary", reads = { "used_percent", "rejected" } },
    secondary = { meter = "secondary", reads = { "used_percent", "rejected" } },
  },
}

local credentials = bridge.credentials {
  method = "codex.sign_in",
  title = "codex.sign_in.subtitle",
  own_use = "codex.sign_in.own_use",
}
credentials.billing = "subscription"

plugin.provider("codex", {
  credentials = credentials,

  models_per_credential = true,
  models = bridge.models,

  meters = {
    primary = { title = t"codex.meter.primary", unit = "percent", scope = "credential", window = "5h" },
    secondary = { title = t"codex.meter.secondary", unit = "percent", scope = "credential", window = "7d" },
  },

  chat = bridge.chat,
  test_credential = bridge.test_credential,
  test_model = bridge.test_model,

  jobs = {
    bridge = bridge.keep_running(),
  },
})
