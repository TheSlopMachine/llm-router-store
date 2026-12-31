local test = require("test")

local VERIFY_URL = "http://gemini:8791/verify"
local CHAT_URL = "http://gemini:8791/chat"
local DELETE_URL = "http://gemini:8791/delete"

local ACCOUNT = {
  psid = "psid-value-123456",
  psidts = "psidts-value-abcdef",
  extra_cookies = { SAPISID = "sapi-1" },
  account_label = "test@example.com",
}

local TINY_PNG =
  "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

test.case("sign_in view verifies Cookie header through egress container", function(t)
  local view = t:open_view("gemini-web", "sign_in")
  view:set("cookie_header", "Cookie: __Secure-1PSID=psid-999999; __Secure-1PSIDTS=ts-old; SAPISID=sapi-1")
  t.http:on("POST", VERIFY_URL):reply(200, { json = {
    signed_in = true,
    models = { "Auto" },
    cookies = {
      { name = "__Secure-1PSID", value = "psid-999999", domain = ".google.com", path = "/", secure = true },
      { name = "__Secure-1PSIDTS", value = "ts-rotated", domain = ".google.com", path = "/", secure = true },
    },
  } })

  view:click("sign_in")

  t:equal(view.saved_credential.psid, "psid-999999")
  t:equal(view.saved_credential.psidts, "ts-rotated")
  t:equal(view.saved_credential.extra_cookies.SAPISID, "sapi-1")
  t:equal(t.http.calls[1].json.fresh, true)
  t:equal(t.http.calls[1].json.discover_models, false)
  t.http:expect_done()
end)

test.case("sign_in view parses Copy as cURL (cmd) with -b and ignores URL params", function(t)
  local view = t:open_view("gemini-web", "sign_in")
  view:set("cookie_header", table.concat({
    'curl.exe ^"https://gemini.google.com/_/BardChatUi/data/batchexecute?rpcids=ESY5D^&hl=ru^" ^',
    '  -H ^"sec-ch-ua: ^\\^"Chromium^\\^";v=^\\^"136^\\^"^" ^',
    '  -b ^"SID=sid-1; __Secure-1PSID=psid-cmd-1; __Secure-1PSIDTS=ts-cmd-1; SAPISID=sapi-cmd^" ^',
    '  -H ^"x-same-domain: 1^"',
  }, "\n"))
  t.http:on("POST", VERIFY_URL):reply(200, { json = { signed_in = true, cookies = {} } })

  view:click("sign_in")

  t:equal(view.saved_credential.psid, "psid-cmd-1")
  t:equal(view.saved_credential.psidts, "ts-cmd-1")
  t:equal(view.saved_credential.extra_cookies.SID, "sid-1")
  t:equal(view.saved_credential.extra_cookies.SAPISID, "sapi-cmd")
  t:equal(view.saved_credential.extra_cookies.hl, nil)
  t:equal(view.saved_credential.extra_cookies.rpcids, nil)
  t.http:expect_done()
end)

test.case("sign_in view parses Copy as cURL (bash) with -H cookie header", function(t)
  local view = t:open_view("gemini-web", "sign_in")
  view:set("cookie_header", table.concat({
    "curl 'https://gemini.google.com/_/BardChatUi/data/batchexecute?rpcids=ESY5D' \\",
    "  -H 'accept: */*' \\",
    "  -H 'cookie: SID=sid-bash; __Secure-1PSID=psid-bash-1; __Secure-1PSIDTS=ts-bash-1'",
  }, "\n"))
  t.http:on("POST", VERIFY_URL):reply(200, { json = { signed_in = true, cookies = {} } })

  view:click("sign_in")

  t:equal(view.saved_credential.psid, "psid-bash-1")
  t:equal(view.saved_credential.psidts, "ts-bash-1")
  t:equal(view.saved_credential.extra_cookies.SID, "sid-bash")
  t.http:expect_done()
end)

test.case("sign_in view rejects curl command without cookies", function(t)
  local view = t:open_view("gemini-web", "sign_in")
  view:set("cookie_header", 'curl.exe ^"https://gemini.google.com/app?__Secure-1PSID=fake^"')

  view:click("sign_in")

  t:equal(view.saved_credential, nil)
  t:contains(view:text(), "missing cookie header in curl command")
end)

test.case("sign_in view reports timeout instead of network block", function(t)
  local view = t:open_view("gemini-web", "sign_in")
  view:set("cookie_header", "__Secure-1PSID=psid-timeout-1; SID=sid-1")
  t.http:on("POST", VERIFY_URL):reply(504, {
    headers = { ["x-egress-error"] = "timeout" },
    json = { error = { code = "timeout", message = "Gemini prompt input did not appear" } },
  })

  view:click("sign_in")

  t:equal(view.saved_credential, nil)
  t:contains(view:text(), "too long to load")
  t.http:expect_done()
end)

test.case("sign_in view rejects missing __Secure-1PSID", function(t)
  local view = t:open_view("gemini-web", "sign_in")
  view:set("cookie_header", "NID=abc; SID=def")

  view:click("sign_in")

  t:equal(view.saved_credential, nil)
  t:contains(view:text(), "__Secure-1PSID")
end)

test.case("chat streams reasoning and content then deletes conversation", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", CHAT_URL):reply(200, { events = {
    { event = "meta", data = { conversation_id = "c_99", conversation_url = "https://gemini.google.com/app/c_99" } },
    { event = "reasoning", data = { delta = "Thinking " } },
    { event = "reasoning", data = { delta = "step" } },
    { event = "content", data = { delta = "Hello " } },
    { event = "content", data = { delta = "world" } },
    { event = "done", data = { finished = true, cookies = {} } },
  } })
  t.http:on("POST", DELETE_URL):reply(202, { json = { status = "accepted" } })

  local result = t:chat("gemini-web", {
    model = "gemini-helium",
    reasoning_effort = "high",
    stream = true,
    messages = { { role = "user", content = "Say hello" } },
  })

  local choice = result.choices[1]
  t:equal(choice.finish_reason, "stop")
  t:equal(choice.message.reasoning_content, "Thinking step")
  t:equal(choice.message.content, "Hello world")
  t:equal(t.http.calls[1].json.model, "gemini-helium")
  t:equal(t.http.calls[1].json.reasoning_effort, "high")
  t.http:expect_done()
end)

test.case("chat forwards image and file attachments and rejects remote URL", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", CHAT_URL):reply(200, { events = {
    { event = "content", data = { delta = "Got both" } },
    { event = "done", data = { finished = true } },
  } })

  local result = t:chat("gemini-web", {
    model = "gemini-auto",
    messages = { {
      role = "user",
      content = {
        { type = "text", text = "Describe" },
        { type = "image_url", image_url = { url = TINY_PNG } },
        { type = "file", file = { file_data = "data:application/pdf;base64,JVBERi0xLjQK", filename = "notes.pdf" } },
      },
    } },
  })

  t:equal(result.choices[1].message.content, "Got both")
  t:equal(#t.http.calls[1].json.attachments, 2)
  t:equal(t.http.calls[1].json.attachments[2].filename, "notes.pdf")
  t:raises("invalid_request_error", function()
    t:chat("gemini-web", {
      model = "gemini-auto",
      messages = { {
        role = "user",
        content = { { type = "image_url", image_url = { url = "https://example.com/cat.png" } } },
      } },
    })
  end)
  t.http:expect_done()
end)

test.case("chat supports prompt-based tool calling via prompt-tools", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", CHAT_URL):reply(200, { events = {
    { event = "content", data = { delta = '{"content":"Checking","tool_calls":[{"name":"get_time","arguments":{"tz":"UTC"}}]}' } },
    { event = "done", data = { finished = true } },
  } })

  local result = t:chat("gemini-web", {
    model = "gemini-auto",
    stream = true,
    tools = { {
      type = "function",
      ["function"] = {
        name = "get_time",
        parameters = { type = "object", properties = { tz = { type = "string" } }, required = { "tz" } },
      },
    } },
    messages = { { role = "user", content = "Time in UTC?" } },
  })

  local choice = result.choices[1]
  t:equal(choice.finish_reason, "tool_calls")
  t:equal(choice.message.content, "Checking")
  t:equal(choice.message.tool_calls[1]["function"].name, "get_time")
  t:equal(choice.message.tool_calls[1]["function"].arguments, '{"tz":"UTC"}')
  t.http:expect_done()
end)

test.case("model_limit meter skips only limited model", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", CHAT_URL):reply(200, { events = {
    { event = "error", data = { code = "model_limit", message = "Daily limit reached for Pro" } },
  } })

  t:raises("rate_limit", function()
    t:chat("gemini-web", { model = "gemini-neon", messages = { { role = "user", content = "hi" } } })
  end)

  t:equal(t:credential("a"):blocked(), nil)
  t:equal(t:meter("daily_model", { credential = "a", model = "gemini-neon" }).exhausted, true)
  t.http:expect_done()
end)

test.case("models_per_credential discovers unlocked models and updates billing tier", function(t)
  t:credentials {
    { id = "free", data = { psid = "psid-free-123456" } },
    { id = "pro", data = { psid = "psid-pro-123456" } },
  }
  t.http:on("POST", VERIFY_URL)
    :reply(200, { json = { signed_in = true, tier = "free", models = { "gemini-auto" }, cookies = {} } })
    :reply(200, { json = { signed_in = true, tier = "subscription", models = { "gemini-auto", "gemini-helium", "gemini-neon" }, cookies = {} } })

  local models = t:models("gemini-web")

  t:equal(#models, 3)
  for _, model in ipairs(models) do
    t:equal(model.output_modalities, { "text" })
  end
  local billings = { [t:credential("free").billing] = true, [t:credential("pro").billing] = true }
  t:truthy(billings["free"])
  t:truthy(billings["subscription"])
  t:equal(t.http.calls[1].json.discover_models, true)
  t.http:expect_done()
end)

test.case("test_credential reports unhealthy on auth_required and healthy on signed_in", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", VERIFY_URL)
    :reply(401, { headers = { ["x-egress-error"] = "auth_required" }, json = { error = { code = "auth_required", message = "signed out" } } })
    :reply(200, { json = { signed_in = true, models = { "Auto" }, cookies = {} } })

  t:equal(t:test_credential("a").status, "unhealthy")
  t:equal(t:test_credential("a").status, "healthy")
  t:equal(t.http.calls[1].json.discover_models, false)
  t.http:expect_done()
end)

test.case("sign_in retries once on early_eof transport failure", function(t)
  -- Warm up the container so the first /verify call reaches the running container and hits early_eof.
  local warmup = t:open_view("gemini-web", "sign_in")
  warmup:set("cookie_header", "__Secure-1PSID=psid-warm-1; __Secure-1PSIDTS=ts-warm-1")
  t.http:on("POST", VERIFY_URL)
    :reply(200, { json = { signed_in = true, cookies = {} } })
    :fail("early_eof")
    :reply(200, { json = { signed_in = true, cookies = {} } })
  warmup:click("sign_in")

  local view = t:open_view("gemini-web", "sign_in")
  view:set("cookie_header", "__Secure-1PSID=psid-eof-1; __Secure-1PSIDTS=ts-eof-1")
  view:click("sign_in")

  t:equal(view.saved_credential.psid, "psid-eof-1")
  t:equal(#t.http.calls, 3)
  t.http:expect_done()
end)

test.case("chat does not retry on early_eof transport failure", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", CHAT_URL):fail("early_eof")

  t:raises("upstream_error", function()
    t:chat("gemini-web", { model = "gemini-auto", messages = { { role = "user", content = "hi" } } })
  end)

  t:equal(#t.http.calls, 1)
  t.http:expect_done()
end)

test.case("models caches per credential and refresh_models job refreshes it", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", VERIFY_URL)
    :reply(200, { json = { signed_in = true, tier = "free", models = { "gemini-auto" }, cookies = {} } })
    :reply(200, { json = { signed_in = true, tier = "subscription", models = { "gemini-auto", "gemini-helium", "gemini-neon" }, cookies = {} } })

  local first = t:models("gemini-web")
  t:equal(#first, 1)
  t:equal(#t.http.calls, 1)

  -- Second lookup reads from model_catalog storage without calling /verify again.
  local second = t:models("gemini-web")
  t:equal(#second, 1)
  t:equal(#t.http.calls, 1)

  -- Background refresh job bypasses cache and updates billing tier + models.
  t:run_job("gemini-web", "refresh_models")
  t:equal(#t.http.calls, 2)
  t:equal(t:credential("a").billing, "subscription")
  local third = t:models("gemini-web")
  t:equal(#third, 3)
  t:equal(#t.http.calls, 2)
  t.http:expect_done()
end)

test.case("auth_required invalidates cached model catalog", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", VERIFY_URL)
    :reply(200, { json = { signed_in = true, tier = "subscription", models = { "gemini-auto", "gemini-neon" }, cookies = {} } })
    :reply(401, { headers = { ["x-egress-error"] = "auth_required" }, json = { error = { code = "auth_required", message = "signed out" } } })
    :reply(200, { json = { signed_in = true, tier = "free", models = { "gemini-auto" }, cookies = {} } })

  t:equal(#t:models("gemini-web"), 2)
  t:equal(t:test_credential("a").status, "unhealthy")
  local refreshed = t:models("gemini-web")
  t:equal(#refreshed, 1)
  t:equal(t:credential("a").billing, "free")
  t.http:expect_done()
end)

test.case("sign_in uses account_key matching post-save calls", function(t)
  local view = t:open_view("gemini-web", "sign_in")
  view:set("cookie_header", "__Secure-1PSID=psid-same-key-999999; __Secure-1PSIDTS=ts-1")
  t.http:on("POST", VERIFY_URL)
    :reply(200, { json = { signed_in = true, cookies = {} } })
    :reply(200, { json = { signed_in = true, tier = "free", models = { "gemini-auto" }, cookies = {} } })

  view:click("sign_in")
  local sign_in_account = t.http.calls[1].json.account
  t:equal(t.http.calls[1].json.discover_models, false)

  t:models("gemini-web")
  t:equal(t.http.calls[2].json.account, sign_in_account)
  t.http:expect_done()
end)
