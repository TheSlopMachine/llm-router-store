local test = require("test")

local MANAGER = "http://manager:8090"
local SERVER = "http://server:8080"
local HUB = "https://huggingface.co/api/models"

local TINY = {
  id = "tiny", display_name = "llama", context_length = 2048, files = { "tiny.gguf" },
  size_bytes = 1048576, estimated_ram_bytes = 2097152, architecture = "llama", quantization = "Q4_0",
}

local function mock_library(t, models)
  t.http:on("GET", MANAGER .. "/models"):reply(200, { json = { models = models or { TINY } } })
end

local function mock_health(t)
  t.http:on("GET", SERVER .. "/health"):reply(200, { json = { status = "ok" } })
end

test.case("models lists the manager library", function(t)
  mock_library(t)

  local models = t:models("llama-cpp")

  t:equal(#models, 1)
  t:equal(models[1].name, "tiny")
  t:equal(models[1].display_name, "tiny")
  t.http:expect_done()
end)

test.case("models listing fails closed when the manager listing fails", function(t)
  t.http:on("GET", MANAGER .. "/models"):reply(500, { json = { error = "disk unreadable" } })

  t:raises("unavailable", function()
    t:models("llama-cpp")
  end)
end)

test.case("chat loads the model server and returns the answer", function(t)
  mock_library(t)
  mock_health(t)
  t.http:on("POST", SERVER .. "/v1/chat/completions"):reply(200, { json = {
    choices = { { message = { role = "assistant", content = "hello" }, finish_reason = "stop" } },
  } })

  local response = t:chat("llama-cpp", { model = "tiny", messages = { { role = "user", content = "hi" } } })

  t:equal(response.choices[1].message.content, "hello")
  t.http:expect_done()
end)

test.case("embeddings call the embeddings endpoint", function(t)
  mock_library(t, { {
    id = "embed", display_name = "Embed", files = { "embed.gguf" }, embedding = true, context_length = 512,
  } })
  mock_health(t)
  t.http:on("POST", SERVER .. "/v1/embeddings"):reply(200, { json = {
    data = { { embedding = { 0.5, 0.25 } } }, usage = { prompt_tokens = 2 },
  } })

  local response = t:embeddings("llama-cpp", { model = "embed", input = { "hi" } })

  t:equal(response.data[1].embedding, { 0.5, 0.25 })
  t.http:expect_done()
end)

test.case("test_model covers embeddings", function(t)
  mock_library(t, { {
    id = "embed", display_name = "Embed", files = { "embed.gguf" }, embedding = true, context_length = 512,
  } })
  mock_health(t)
  t.http:on("POST", SERVER .. "/v1/embeddings"):reply(200, { json = {
    data = { { embedding = { 0.1, 0.2, 0.3 } } },
  } })

  local result = t:test_model("llama-cpp", "embed", "embeddings")

  t:equal(result.status, "healthy")
  t.http:expect_done()
end)

test.case("library search ignores an empty table search", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 1048576, free_bytes = 2097152 } })
  mock_library(t, {
    TINY,
    { id = "other", display_name = "Other", files = { "other.gguf" }, size_bytes = 10, estimated_ram_bytes = 20 },
  })

  local view = t:open_view("llama-cpp", "store")
  view:set("query", "other")
  local rows = view:rows("library")

  t:equal(#rows, 1)
  t:equal(rows[1].id, "other")
  t:contains(rows[1].name, "other")
  t:contains(rows[1].size, "B")
  t:equal(rows[1].state, "Idle")
end)

test.case("library rows use a unique name when GGUF name is llama", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  mock_library(t)

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("library")

  t:equal(rows[1].name, "tiny")
  t:equal(rows[1].size, "1.0 MiB")
end)

test.case("saving the token does not keep it in view state", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })

  local view = t:open_view("llama-cpp", "store")
  view:set("hf_token", "hf_secret")
  view:click("save_token")

  t:equal(view:text():find("hf_secret"), nil)
end)

test.case("catalog search reloads Hugging Face results", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  t.http:on("GET", HUB):reply(200, { json = {
    { id = "org/tiny-gguf", downloads = 1500, likes = 12 },
  } })

  local view = t:open_view("llama-cpp", "store")
  view:set("catalog_query", "tiny")
  local rows = view:rows("catalog")

  t:equal(#rows, 1)
  t:equal(rows[1].repo, "org/tiny-gguf")
  t:equal(rows[1].downloads, "1,500")
  t:contains(t.http.calls[#t.http.calls].url, "search=tiny")
end)

test.case("url import rejects a host outside the manifest", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })

  local view = t:open_view("llama-cpp", "store")
  view:set("url", "https://evil.example/model.gguf")
  view:click("import_url")

  t:contains(view:text(), "URL host is not allowed.")
end)

test.case("manager requests send the bearer token", function(t)
  mock_library(t)

  t:models("llama-cpp")

  t:contains(t.http.calls[1].headers.authorization, "Bearer ")
end)

test.case("url import rejects a non-https URL", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })

  local view = t:open_view("llama-cpp", "store")
  view:set("url", "http://huggingface.co/model.gguf")
  view:click("import_url")

  t:contains(view:text(), "URL must use https.")
end)

local function tree_has_secret(value)
  if type(value) == "string" then
    return string.find(value, "authorization", 1, true) ~= nil
      or string.find(value, "LLAMA_MANAGER_TOKEN", 1, true) ~= nil
  end
  if type(value) ~= "table" then return false end
  for key, item in pairs(value) do
    if tree_has_secret(key) or tree_has_secret(item) then return true end
  end
  return false
end

test.case("upload tree does not include the manager token", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })

  local view = t:open_view("llama-cpp", "store")
  view:set("tab", "Upload")

  t:equal(tree_has_secret(view:tree()), false)
  t:equal(view:text():find("LLAMA_MANAGER_TOKEN"), nil)
end)

test.case("library shows Loaded only while the server is healthy", function(t)
  mock_library(t)
  mock_health(t)
  t.http:on("POST", SERVER .. "/v1/chat/completions"):reply(200, { json = {
    choices = { { message = { role = "assistant", content = "hello" }, finish_reason = "stop" } },
  } })
  t:chat("llama-cpp", { model = "tiny", messages = { { role = "user", content = "hi" } } })

  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  mock_library(t)
  mock_health(t)
  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("library")
  t:equal(rows[1].state, "Loaded")
end)

test.case("import errors stay on the Upload tab", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })

  local view = t:open_view("llama-cpp", "store")
  view:set("tab", "Upload")
  view:set("url", "http://huggingface.co/model.gguf")
  view:click("import_url")
  t:contains(view:text(), "URL must use https.")

  view:set("tab", "Library")
  t:equal(view:text():find("URL must use https."), nil)

  view:set("tab", "Upload")
  t:contains(view:text(), "URL must use https.")
end)
