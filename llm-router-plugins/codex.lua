-- OpenAI models with your own ChatGPT plan. The official Codex runs in a
-- container.
--
-- The asterisk bridge (github.com/TheSlopMachine/llm-router-asterisk-bridge)
-- runs the official Codex app server signed in with a ChatGPT account. The
-- bridge keeps one live Codex per conversation, so a continued conversation
-- sends only its new messages. Client tools reach Codex through a relay MCP
-- server; the built-in tools of Codex are off. Each credential is one bridge
-- account. Codex reports up to two usage windows per account, primary and
-- secondary. Their length depends on the plan, so the length picks the meter.
local plugin = require("plugin")
local ui = require("ui")
local bridge_client = require("theslopmachine/bridge-client")
local t = ui.t

plugin.manifest {
  id = "theslopmachine/codex",
  name = "Codex",
  version = "2.0.5",
  api = "3.0",
  description = "OpenAI models with your own ChatGPT plan. The official Codex runs in a container.",
  license = "MIT",
  homepage = "https://github.com/TheSlopMachine/llm-router-store",
  hosts = { "chatgpt.com", "auth.openai.com", "api.openai.com", "openai.com" },
  icon = "https://openai.com/favicon.ico",
  docker = {
    images = {
      bridge = "ghcr.io/theslopmachine/asterisk-codex:v0.5.0@sha256:f414e7b2cedeac48ab60d0f1d4cf1f63f8534a8b7059776dea4d1a3ec548011b",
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
    ["codex.meter.five_hour"] = "5-hour limit",
    ["codex.meter.weekly"] = "Weekly limit",
    ["codex.meter.monthly"] = "Monthly limit",
    ["codex.meter.other"] = "Usage limit",
  },
  ru = {
    ["codex.sign_in"] = "Вход через ChatGPT",
    ["codex.sign_in.subtitle"] = "Codex входит в ваш аккаунт. Вход остается в его контейнере.",
    ["codex.sign_in.own_use"] = "Используйте только свой план и только для себя. Не давайте другим людям доступ к этому провайдеру.",
    ["codex.meter.five_hour"] = "Лимит на 5 часов",
    ["codex.meter.weekly"] = "Недельный лимит",
    ["codex.meter.monthly"] = "Месячный лимит",
    ["codex.meter.other"] = "Лимит использования",
  },
}

local HOUR = 60
local DAY = 24 * HOUR

-- The meter of a window by its length. The ranges leave room for a reported
-- length that is slightly off.
local function meter_of(window)
  local minutes = window.window_minutes or 0
  local meter = "other"
  if minutes > 4 * HOUR and minutes <= 6 * HOUR then
    meter = "five_hour"
  elseif minutes > 6 * DAY and minutes <= 8 * DAY then
    meter = "weekly"
  elseif minutes >= 27 * DAY and minutes <= 32 * DAY then
    meter = "monthly"
  end
  return { meter = meter, reads = { "used_percent", "rejected" } }
end

local bridge = bridge_client.new {
  label = "codex",
  image = "bridge",
  billing = "subscription",
  meters = meter_of,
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
    five_hour = { title = t"codex.meter.five_hour", unit = "percent", scope = "credential", window = "5h" },
    weekly = { title = t"codex.meter.weekly", unit = "percent", scope = "credential", window = "7d" },
    monthly = { title = t"codex.meter.monthly", unit = "percent", scope = "credential", window = "30d" },
    other = { title = t"codex.meter.other", unit = "percent", scope = "credential", window = "none" },
  },

  chat = bridge.chat,
  test_credential = bridge.test_credential,
  test_model = bridge.test_model,

  jobs = {
    bridge = bridge.keep_running(),
  },
})
