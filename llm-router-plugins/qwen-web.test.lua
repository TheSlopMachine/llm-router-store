local test = require("test")

local AUTH = "https://auth.qwen.ai/api/v2/auths/signin"
local EGRESS = "http://qwen:8790/fetch"
-- Unsigned JWT with {"exp":4102444800} (2100-01-01).
local TOKEN = "eyJhbGciOiJub25lIn0.eyJleHAiOjQxMDI0NDQ4MDB9.sig"
local ACCOUNT = {
  email = "qwen@example.com",
  password_hash = string.rep("a", 64),
}

test.case("models signs in and fetches the list through the egress container", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS):reply(200, { json = {
    data = {
      data = {
        { id = "qwen3.7-plus", name = "Qwen3.7 Plus", info = { is_active = true, meta = { chat_type = { "t2t" }, max_context_length = 1000000, max_summary_generation_length = 65536, capabilities = { vision = true, audio = true, video = true, document = true, thinking = true } } } },
        { id = "qwen3.7-max", name = "Qwen3.7 Max", info = { is_active = true, meta = { chat_type = { "t2t" }, max_context_length = 1000000, max_summary_generation_length = 65536, capabilities = { document = true, thinking = true } } } },
        { id = "qwen3.8-omni-flash", name = "Qwen3.8 Omni Flash", info = { is_active = true, meta = { chat_type = { "t2t" }, max_context_length = 1000000, max_generation_length = 131076, capabilities = { vision = true, audio = true, video = true, document = true, thinking = true } } } },
      },
    },
  } })

  local models = t:models("qwen-web")

  t:equal(#models, 5)
  t:equal(models[1].input_modalities, { "text", "image", "audio", "video", "file" })
  t:equal(models[1].max_tokens, 65536)
  t:equal(models[2].input_modalities, { "text", "file" })
  t:equal(models[3].max_tokens, 131076)
  t:equal(models[4].name, "qwen-image-3.0")
  t:equal(models[4].endpoints, { "images/generations" })
  t:equal(models[5].name, "happywan")
  t:equal(models[5].endpoints, { "videos" })
  t:equal(t.http.calls[2].json.path, "/api/v2/models/")
  t.http:expect_done()
end)

test.case("a daily model limit keeps the account for other models", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { success = true } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = { { data = {
      response_id = "r1",
      choices = { { delta = { phase = "answer", content = "You've reached today's Qwen3-Max limit", extra = { update_member = true } } } },
    } } } })
    :reply(202, { json = {} })
  local request = { model = "qwen3-max", messages = { { role = "user", content = "hi" } } }

  t:raises("rate_limit", function() t:chat("qwen-web", request) end)

  t:equal(t:credential("a"):blocked(), nil)
  t:equal(t:credential("a").billing, "free")
  t:equal(t:meter("daily_model", { credential = "a", model = "qwen3-max" }).exhausted, true)
  request.model = "qwen3-max-search"
  local failure = t:raises("rate_limit", function() t:chat("qwen-web", request) end)
  t:contains(failure.message, "today's limit")
  t.http:expect_done()
end)

test.case("test_credential reports invalid credentials unhealthy", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(400, { json = {
    data = { code = "Unauthorized", details = "bad password" },
  } })

  local result = t:test_credential("a")

  t:equal(result.status, "unhealthy")
  t:contains(result.message, "bad password")
end)

test.case("test_credential succeeds after sign-in", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })

  t:equal(t:test_credential("a").status, "healthy")
  t.http:expect_done()
end)

local TOOLS = {
  {
    type = "function",
    ["function"] = {
      name = "lookup_weather",
      description = "Gets weather",
      parameters = {
        type = "object",
        properties = { city = { type = "string" } },
        required = { "city" },
      },
    },
  },
}

local function qwen_stream_events(chunks)
  local events = {}
  for index, chunk in ipairs(chunks) do
    local delta = { phase = "answer", content = chunk }
    if index == #chunks then delta.status = "finished" end
    events[#events + 1] = { data = { response_id = "r1", choices = { { delta = delta } } } }
  end
  return events
end

test.case("streaming tool_choice=auto extracts content and tool_calls from split JSON", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = qwen_stream_events({
      '{"content":"Checking ',
      '\\u0050aris\\n',
      'now","tool_calls":[{"name":"lookup_weather","arguments":{"city":"Paris"}}]}',
    }) })
    :reply(202, { json = {} })

  local result = t:chat("qwen-web", {
    model = "qwen3-max",
    stream = true,
    tools = TOOLS,
    tool_choice = "auto",
    messages = { { role = "user", content = "Weather in Paris?" } },
  })

  local choice = result.choices[1]
  t:equal(choice.finish_reason, "tool_calls")
  t:equal(choice.message.content, "Checking Paris\nnow")
  t:equal(#choice.message.tool_calls, 1)
  t:equal(choice.message.tool_calls[1]["function"].name, "lookup_weather")
  t:equal(choice.message.tool_calls[1]["function"].arguments, '{"city":"Paris"}')
  t.http:expect_done()
end)

test.case("streaming tool_choice=auto passes plain prose through", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = qwen_stream_events({ "Hello ", "world" }) })
    :reply(202, { json = {} })

  local result = t:chat("qwen-web", {
    model = "qwen3-max",
    stream = true,
    tools = TOOLS,
    tool_choice = "auto",
    messages = { { role = "user", content = "Say hi" } },
  })

  local choice = result.choices[1]
  t:equal(choice.finish_reason, "stop")
  t:equal(choice.message.content, "Hello world")
  t:equal(choice.message.tool_calls, nil)
  t.http:expect_done()
end)

test.case("tool_choice=required retries once when first response is malformed", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = qwen_stream_events({ "not json at all" }) })
    :reply(202, { json = {} })
    :reply(200, { json = { success = true, data = { id = "chat-2" } } })
    :reply(200, { events = qwen_stream_events({ '```tools\n{"tool_calls":[{"name":"lookup_weather","arguments":{"city":"Berlin"}}]}\n```' }) })
    :reply(202, { json = {} })

  local result = t:chat("qwen-web", {
    model = "qwen3-max",
    tools = TOOLS,
    tool_choice = "required",
    parallel_tool_calls = false,
    messages = { { role = "user", content = "Weather in Berlin?" } },
  })

  local choice = result.choices[1]
  t:equal(choice.finish_reason, "tool_calls")
  t:equal(#choice.message.tool_calls, 1)
  t:equal(choice.message.tool_calls[1]["function"].name, "lookup_weather")
  t:equal(choice.message.tool_calls[1]["function"].arguments, '{"city":"Berlin"}')
  t.http:expect_done()
end)

test.case("revised thinking_summary with multi-byte UTF-8 and invalid bytes stay valid UTF-8", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  local em_dash = string.char(0xe2, 0x80, 0x94)
  local replacement = string.char(0xef, 0xbf, 0xbd)
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, {
      headers = { ["content-type"] = "text/event-stream" },
      body = 'data: {"response_id":"r1","choices":[{"delta":{"phase":"thinking_summary","extra":{"summary_title":{"content":["Step 1"]},"summary_thought":{"content":["abc"]}}}}]}\n\n'
        .. 'data: {"response_id":"r1","choices":[{"delta":{"phase":"thinking_summary","extra":{"summary_title":{"content":["Step 1"]},"summary_thought":{"content":["ab' .. em_dash .. 'def"]}}}}]}\n\n'
        .. 'data: {"response_id":"r1","choices":[{"delta":{"phase":"think","content":"ok' .. string.char(0xff) .. '!"}}]}\n\n'
        .. 'data: {"response_id":"r1","choices":[{"delta":{"phase":"answer","content":"done","status":"finished"}}]}\n\n',
    })
    :reply(202, { json = {} })

  local result = t:chat("qwen-web", {
    model = "qwen3.7-plus",
    stream = true,
    messages = { { role = "user", content = "hi" } },
  })

  local choice = result.choices[1]
  t:equal(choice.message.content, "done")
  t:contains(choice.message.reasoning_content, "Step 1")
  t:contains(choice.message.reasoning_content, "def")
  t:contains(choice.message.reasoning_content, "ok" .. replacement .. "!")
  t.http:expect_done()
end)

test.case("native tool rejection without usage returns upstream error", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = qwen_stream_events({ "Tool ", "Bash ", "does not exists." }) })
    :reply(202, { json = {} })

  local failure = t:raises("upstream_error", function()
    t:chat("qwen-web", {
      model = "qwen3.7-plus",
      stream = true,
      tools = TOOLS,
      tool_choice = "auto",
      messages = { { role = "user", content = "hi" } },
    })
  end)

  t:contains(failure.message, "Tool Bash does not exists.")
  t.http:expect_done()
end)

test.case("native tool rejection with zeroed usage returns upstream error", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  local events = qwen_stream_events({ "Tool ", "exec_command ", "does not exists." })
  events[#events].data.usage = { input_tokens = 0, output_tokens = 0 }
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = events })
    :reply(202, { json = {} })

  local failure = t:raises("upstream_error", function()
    t:chat("qwen-web", {
      model = "qwen3.7-plus",
      stream = true,
      tools = TOOLS,
      tool_choice = "auto",
      messages = { { role = "user", content = "hi" } },
    })
  end)

  t:contains(failure.message, "Tool exec_command does not exists.")
  t.http:expect_done()
end)

test.case("normal answer starting with Tool flushes intact", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-1" } } })
    :reply(200, { events = qwen_stream_events({ "Tool ", "ready." }) })
    :reply(202, { json = {} })

  local result = t:chat("qwen-web", {
    model = "qwen3.7-plus",
    stream = true,
    tools = TOOLS,
    tool_choice = "auto",
    messages = { { role = "user", content = "hi" } },
  })

  t:equal(result.choices[1].message.content, "Tool ready.")
  t.http:expect_done()
end)

local function sts_reply(file_id, file_path)
  return {
    json = {
      success = true,
      data = {
        access_key_id = "STS.testkey",
        access_key_secret = "testsecret",
        security_token = "testtoken",
        file_id = file_id,
        file_path = file_path,
        file_url = "https://qwen-webui-prod.oss-accelerate.aliyuncs.com/" .. file_path .. "?sig=1",
        bucketname = "qwen-webui-prod",
        region = "oss-ap-southeast-1",
        endpoint = "oss-accelerate.aliyuncs.com",
      },
    },
  }
end

test.case("image attachment uploads to OSS with V4 auth and preserves usage past empty image_search frame", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-img" } } })
    :reply(200, { json = { data = { features = { limits = { image_max_size = 20, image_max_count = 5 } } } } })
    :reply(200, sts_reply("f-img", "user-1/f-img_image.png"))
    :reply(200, {
      events = {
        { data = { response_id = "r1", choices = { { delta = { phase = "thinking_summary", extra = { summary_title = { content = { "Look" } }, summary_thought = { content = { "Red." } } } } } }, usage = { input_tokens = 120, output_tokens = 20, input_tokens_details = { image_tokens = 80 }, prompt_tokens_details = { cached_tokens = 10 }, output_tokens_details = { reasoning_tokens = 5 } } } },
        { data = { response_id = "r1", choices = { { delta = { phase = "image_search", status = "finished" } } }, usage = {} } },
        { data = { response_id = "r1", choices = { { delta = { phase = "answer", content = "Red pixel", status = "finished" } } } } },
      },
    })
    :reply(200, { json = {} })
  t.http:on("PUT", "https://qwen-webui-prod.oss-accelerate.aliyuncs.com:443/user-1/f-img_image.png"):reply(200, { body = "" })

  local result = t:chat("qwen-web", {
    model = "qwen3.7-plus",
    messages = { { role = "user", content = {
      { type = "image_url", image_url = { url = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==" } },
    } } },
  })

  t:equal(result.choices[1].message.content, "Red pixel")
  t:equal(result.usage.prompt_tokens_details.image_tokens, 80)
  t:equal(result.usage.prompt_tokens_details.cached_tokens, 10)
  local sts_call = t.http.calls[5]
  t:contains(sts_call.json.body, '"filesize":"70"')
  local put_call = t.http.calls[6]
  t:contains(put_call.headers["authorization"], "OSS4-HMAC-SHA256 Credential=STS.testkey/")
  t:equal(string.find(put_call.headers["authorization"], "AdditionalHeaders=", 1, true), nil)
  t.http:expect_done()
end)

test.case("document with Cyrillic filename encodes OSS path and polls batched parse status", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-doc" } } })
    :reply(200, { json = { data = { features = { limits = { doc_max_size = 20, doc_max_count = 5 } } } } })
    :reply(200, sts_reply("f-doc", "user-1/f-doc_документ [1].md"))
    :reply(200, { json = { success = true, data = { file_id = "f-doc" } } })
    :reply(200, { json = { success = true, data = { { file_id = "f-doc", status = "success" } } } })
    :reply(200, { events = qwen_stream_events({ "Parsed OK" }) })
    :reply(200, { json = {} })
  t.http:on("PUT", "^https://qwen%-webui%-prod%.oss%-accelerate%.aliyuncs%.com:443/user%-1/f%-doc_%%"):reply(200, { body = "" })

  local result = t:chat("qwen-web", {
    model = "qwen3.7-max",
    messages = { { role = "user", content = {
      { type = "text", text = "Summarize" },
      { type = "file", file = { filename = "документ [1].md", file_data = "data:text/markdown;base64,IyBoZWxsbw==" } },
    } } },
  })

  t:equal(result.choices[1].message.content, "Parsed OK")
  t:contains(t.http.calls[9].json.body, '"parse_status":"success"')
  t.http:expect_done()
end)

test.case("video and audio skip parse and report exact Qwen metadata and tokens", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-av" } } })
    :reply(200, { json = { data = { features = { limits = { video_max_size = 2000, video_max_count = 1, audio_max_size = 2000, audio_max_count = 1 } } } } })
    :reply(200, sts_reply("f-vid", "user-1/f-vid_video.mp4"))
    :reply(200, sts_reply("f-aud", "user-1/f-aud_audio.mp3"))
    :reply(200, {
      events = {
        { data = { response_id = "r1", choices = { { delta = { phase = "answer", content = "Seen and heard", status = "finished" } } }, usage = { input_tokens = 200, output_tokens = 12, input_tokens_details = { video_tokens = 120, audio_tokens = 30 } } } },
      },
    })
    :reply(200, { json = {} })
  t.http:on("PUT", "https://qwen-webui-prod.oss-accelerate.aliyuncs.com:443/user-1/f-vid_video.mp4"):reply(200, { body = "" })
  t.http:on("PUT", "https://qwen-webui-prod.oss-accelerate.aliyuncs.com:443/user-1/f-aud_audio.mp3"):reply(200, { body = "" })

  local result = t:chat("qwen-web", {
    model = "qwen3.7-plus",
    messages = { { role = "user", content = {
      { type = "video_url", video_url = { url = "data:video/mp4;base64,AAAA" } },
      { type = "input_audio", input_audio = { data = "BBBB", format = "mp3" } },
    } } },
  })

  t:equal(result.choices[1].message.content, "Seen and heard")
  t:equal(result.usage.prompt_tokens_details.video_tokens, 120)
  t:equal(result.usage.prompt_tokens_details.audio_tokens, 30)
  local comp_body = t.http.calls[9].json.body
  t:contains(comp_body, '"showType":"file"')
  t:contains(comp_body, '"greenNet":"greening"')
  t:contains(comp_body, '"showType":"audio"')
  t:contains(comp_body, '"durationMs":0')
  t.http:expect_done()
end)

test.case("images generate and edit use t2i chat_type and return CDN url", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { success = true, data = { id = "chat-t2i" } } })
    :reply(200, {
      events = {
        { data = { response_id = "r1", choices = { { delta = { phase = "image_gen", status = "finished", content = "https://cdn.qwenlm.ai/output/t2i/tsk_1.png?key=k" } } } } },
      },
    })
    :reply(200, { json = {} })

  local result = t:images("qwen-web", { model = "qwen-image-3.0", prompt = "a red circle", size = "1024x1024" })
  t:equal(result.data[1].url, "https://cdn.qwenlm.ai/output/t2i/tsk_1.png?key=k")
  t:contains(t.http.calls[3].json.body, '"chat_type":"t2i"')
  t.http:expect_done()
end)

test.case("videos create, poll, and stream content", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { success = true, data = { access = true, willDeduct = true } } })
    :reply(200, { json = { success = true, data = { id = "chat-t2v" } } })
    :reply(200, { json = { success = true, data = { messages = { { extra = { tool_result = { record_id = "zds_123" }, quota = { consume_amount = 15 } } } } } } })
    :reply(200, { json = { success = true, data = { task_status = "success", media_status = "ready", content = "https://cdn.qwenlm.ai/output/t2v/zds_123.mp4?key=v" } } })
    :reply(200, { json = {} })
  t.http:on("GET", "https://cdn.qwenlm.ai/output/t2v/zds_123.mp4?key=v"):reply(200, { headers = { ["content-type"] = "video/mp4" }, body = "MP4DATA" })

  local created = t:videos("qwen-web", "create", { model = "happywan", prompt = "bouncing ball", duration = 2, resolution = "480P" })
  t:equal(created.id, "zds_123")
  t:equal(created.status, "in_progress")

  local polled = t:videos("qwen-web", "poll", { model = "happywan", job_id = "zds_123" })
  t:equal(polled.status, "completed")
  t:equal(polled.unsigned_urls, { "https://cdn.qwenlm.ai/output/t2v/zds_123.mp4?key=v" })

  local content = t:videos("qwen-web", "content", { model = "happywan", job_id = "zds_123" })
  t:equal(content.data, "MP4DATA")
  t:equal(content.content_type, "video/mp4")
  t.http:expect_done()
end)

test.case("remote URL fetch respects router_settings toggle", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-url" } } })
    :reply(200, { json = {} })

  t:router_settings { fetch_remote_urls = false }
  local failure = t:raises("invalid_request_error", function()
    t:chat("qwen-web", {
      model = "qwen3.7-plus",
      messages = { { role = "user", content = {
        { type = "image_url", image_url = { url = "https://images.example/cat.png" } },
      } } },
    })
  end)
  t:contains(failure.message, "disabled")
end)

test.case("test_model sends image probe when input is image", function(t)
  t:credentials { { id = "a", data = ACCOUNT } }
  t.http:on("POST", AUTH):reply(200, { json = {
    data = { access_token = TOKEN, refresh_token = "refresh-000000000000" },
  } })
  t.http:on("POST", EGRESS)
    :reply(200, { json = { data = { memory = { enable_memory = false, enable_history_memory = false } } } })
    :reply(200, { json = { success = true, data = { id = "chat-probe" } } })
    :reply(200, { json = { data = { features = { limits = { image_max_size = 20, image_max_count = 5 } } } } })
    :reply(200, sts_reply("f-probe", "user-1/f-probe_probe.png"))
    :reply(200, { events = qwen_stream_events({ "Red" }) })
    :reply(200, { json = {} })
  t.http:on("PUT", "https://qwen-webui-prod.oss-accelerate.aliyuncs.com:443/user-1/f-probe_probe.png"):reply(200, { body = "" })

  local result = t:test_model("qwen-web", "qwen3.7-plus", "chat", "image")

  t:equal(result.status, "healthy")
  t:equal(result.sample, "Red")
  t:contains(t.http.calls[7].json.body, '"file_class":"vision"')
  t.http:expect_done()
end)

test.case("test_model reports skipped for image and video models", function(t)
  local image_result = t:test_model("qwen-web", "qwen-image-3.0", "images")
  t:equal(image_result.status, "skipped")
  t:contains(image_result.message, "no probe for images")

  local video_result = t:test_model("qwen-web", "happywan", "videos")
  t:equal(video_result.status, "skipped")
  t:contains(video_result.message, "no probe for videos")
end)
