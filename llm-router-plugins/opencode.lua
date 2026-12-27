-- The free OpenCode models through the official OpenCode in a container.
--
-- The asterisk bridge (github.com/TheSlopMachine/llm-router-asterisk-bridge)
-- runs OpenCode and keeps one live OpenCode per conversation, so a continued
-- conversation sends only its new messages. Client tools reach OpenCode
-- through a relay MCP server; every built-in tool of OpenCode is denied. The
-- free models need no sign-in, so the provider has no credentials. Their
-- usage limit counts for every model of one exit at once: when it hits, the
-- container moves to another exit and the request runs once more.
local plugin = require("plugin")
local ui = require("ui")
local bridge_client = require("theslopmachine/bridge-client")
local t = ui.t

plugin.manifest {
  id = "theslopmachine/opencode",
  name = "OpenCode",
  version = "2.1.0",
  api = "3.0",
  description = "The free OpenCode models through the official OpenCode in a container. No key required.",
  license = "MIT",
  homepage = "https://github.com/TheSlopMachine/llm-router-store",
  hosts = { "opencode.ai", "models.opencode.ai", "models.dev" },
  icon = "https://opencode.ai/favicon.ico",
  docker = {
    images = {
      bridge = "ghcr.io/theslopmachine/asterisk-opencode:v0.5.0@sha256:86c90e7e00c92083ef6497c9bd2481ed1d14377dd23d12b99738d20819581ac9",
    },
    limits = { memory = "3GiB", cpu = 2, pids = 1024, containers = 1 },
  },
  libraries = { ["theslopmachine/bridge-client"] = "^1.0" },
}

plugin.locales {
  en = {
    ["opencode.settings.anonymize_tools"] = "Anonymize tool names",
    ["opencode.settings.anonymize_tools_hint"] = "Replace tool names sent to OpenCode with neutral aliases (tool_01, tool_02, ...).",
  },
  ru = {
    ["opencode.settings.anonymize_tools"] = "Анонимизировать имена инструментов",
    ["opencode.settings.anonymize_tools_hint"] = "Заменять имена инструментов, отправляемых в OpenCode, на нейтральные псевдонимы (tool_01, tool_02, ...).",
  },
}

local bridge = bridge_client.new {
  label = "opencode",
  image = "bridge",
  -- The bridge account of the free models.
  account = "free",
  anonymize_tools = function(ctx)
    return ctx.provider.settings.anonymize_tools == true
  end,
  -- The free limit binds to the exit. OpenCode also answers a client it
  -- rejects, such as an outdated one, with the same error, so the plugin
  -- keeps no limit of its own: it moves the container to another exit and
  -- sends once more. A direct connection has no other exit.
  on_rate_limit = function(ctx, try, routed, wait)
    -- An exit parks for at most one day.
    wait = math.min(wait, 86400)
    if try.number == 1 and ctx.docker:park_exit(wait) then
      ctx.log:info("free limit reached, exit parked", { wait = wait })
      return try:retry()
    end
    return try:fail(routed)
  end,
}

plugin.provider("opencode", {
  billing = "free",
  proxy = { auto_pool = false },

  settings = {
    view = ui.settings_form {
      ui.switch {
        bind = "anonymize_tools",
        label = t"opencode.settings.anonymize_tools",
        hint = t"opencode.settings.anonymize_tools_hint",
      },
    },
    defaults = { anonymize_tools = false },
    validate = function(_, values)
      return { anonymize_tools = values.anonymize_tools == true }
    end,
  },

  models = function(ctx)
    return bridge.models(ctx)
  end,
  chat = bridge.chat,
  test_model = bridge.test_model,

  jobs = {
    bridge = bridge.keep_running(),
  },
})
