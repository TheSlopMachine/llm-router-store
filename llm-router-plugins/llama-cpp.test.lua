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
  t:equal(models[1].input_modalities, { "text" })
  t:equal(models[1].output_modalities, { "text" })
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
  t:equal(rows[1].context, "—")
  t:equal(rows[1].modalities.type, "modalities")
  t:contains(rows[1].size, "B")
  t:equal(rows[1].state, "Idle")
end)

test.case("library rows use a unique name when GGUF name is llama", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  mock_library(t)

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("library")

  t:equal(rows[1].name, "tiny")
  t:equal(rows[1].context, "2k")
  t:equal(rows[1].modalities.input, { "text" })
  t:equal(rows[1].modalities.output, { "text" })
  t:equal(rows[1].size, "1.0 MiB")
end)

local function find_node(nodes, kind, key)
  if type(nodes) ~= "table" then return nil end
  for _, item in pairs(nodes) do
    if type(item) == "table" then
      if item.type == kind and (key == nil or item.key == key) then return item end
      local found = find_node(item.children, kind, key)
      if found then return found end
    end
  end
  return nil
end

test.case("saving the token via the catalog settings modal does not keep it in view state", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })

  local view = t:open_view("llama-cpp", "store")
  view:click("open_hf")
  view:set("hf_token", "hf_secret")
  view:click("Save")

  t:equal(view:text():find("hf_secret"), nil)
  t:equal(find_node(view:tree(), "modal", "hf-settings"), nil)
end)

test.case("catalog search reloads Hugging Face results with metadata", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  t.http:on("GET", HUB):reply(200, { json = {
    {
      id = "org/tiny-gguf", downloads = 1500, likes = 12,
      pipeline_tag = "image-text-to-text",
      tags = { "gguf", "image-text-to-text" },
      gguf = {
        architecture = "qwen4exp",
        context_length = 262144,
        chat_template = "<|vision_start|><tool_call><think>",
      },
    },
  } })

  local view = t:open_view("llama-cpp", "store")
  view:set("catalog_query", "tiny")
  local rows = view:rows("catalog")

  t:equal(#rows, 1)
  t:equal(rows[1].repo, "org/tiny-gguf")
  t:equal(rows[1].name, "org/tiny-gguf")
  t:equal(rows[1].context, "256k")
  t:equal(rows[1].modalities.type, "modalities")
  t:equal(rows[1].modalities.input, { "text", "image" })
  t:equal(rows[1].modalities.output, { "text" })
  t:equal(rows[1].capabilities.type, "hstack")
  t:equal(rows[1].downloads, "1,500")
  t:equal(rows[1].actions.text, "Install")
  t:equal(rows[1].actions.icon, "download")
  t:contains(t.http.calls[#t.http.calls].url, "search=tiny")
end)

test.case("url import accepts arbitrary public hosts and rejects local or private ones", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  t.http:on("POST", MANAGER .. "/downloads"):reply(202, { json = { id = "dl-public" } })

  local view = t:open_view("llama-cpp", "store")
  view:click("Upload")
  view:set("upload_source", "url")
  view:click("Next")

  local blocked = {
    "https://localhost/model.gguf",
    "https://app.localhost/model.gguf",
    "https://nas.local/model.gguf",
    "https://svc.internal/model.gguf",
    "https://router.lan/model.gguf",
    "https://box.home.arpa/model.gguf",
    "https://127.0.0.1/model.gguf",
    "https://10.0.0.1/model.gguf",
    "https://192.168.1.1/model.gguf",
    "https://198.18.0.10/model.gguf",
  }
  for _, bad_url in ipairs(blocked) do
    view:set("url", bad_url)
    view:click("Import")
    t:contains(view:text(), "URL host is not allowed.", bad_url)
  end
  t:equal(#t.http.calls, 1)

  view:set("url", "https://models.example.com/custom.gguf")
  view:click("Import")
  local call = t.http.calls[#t.http.calls]
  t:equal(call.method, "POST")
  t:equal(call.json.url, "https://models.example.com/custom.gguf")
end)

test.case("manager requests send the bearer token", function(t)
  mock_library(t)

  t:models("llama-cpp")

  t:contains(t.http.calls[1].headers.authorization, "Bearer ")
end)

test.case("url import rejects a non-https URL", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })

  local view = t:open_view("llama-cpp", "store")
  view:click("Upload")
  view:set("upload_source", "url")
  view:click("Next")
  view:set("url", "http://huggingface.co/model.gguf")
  view:click("Import")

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
  view:click("Upload")
  view:click("Next")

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

test.case("import errors stay inside the upload wizard modal", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })

  local view = t:open_view("llama-cpp", "store")
  view:click("Upload")
  view:set("upload_source", "url")
  view:click("Next")
  view:set("url", "http://huggingface.co/model.gguf")
  view:click("Import")
  t:contains(view:text(), "URL must use https.")

  view:click("Back")
  t:equal(view:text():find("URL must use https."), nil)
end)

local function tree_has_tab(tree, key)
  if type(tree) ~= "table" then return false end
  if tree.type == "tab" and tree.key == key then return true end
  for _, item in pairs(tree) do
    if tree_has_tab(item, key) then return true end
  end
  return false
end

test.case("settings shows Runtime Library and Catalog tabs with modals", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  mock_library(t)

  local view = t:open_view("llama-cpp", "store")
  local tree = view:tree()

  t:equal(tree_has_tab(tree, "host"), false)
  t:equal(tree_has_tab(tree, "runtime"), true)
  t:equal(tree_has_tab(tree, "library"), true)
  t:equal(tree_has_tab(tree, "catalog"), true)
  t:equal(tree_has_tab(tree, "upload"), false)

  local rt_rows = view:rows("runtime")
  t:equal(#rt_rows, 1)
  t:equal(rt_rows[1].device, "CPU")
  t:equal(rt_rows[1].quantization, "Q4_0")
  t:equal(rt_rows[1].state.type, "status")
  t:equal(rt_rows[1].state.value, "idle")
  t:equal(rt_rows[1].actions.children[1].icon, "play_arrow")
  t:equal(rt_rows[1].actions.children[1].filled, true)

  view:click("open_runtime_settings")
  local rt_modal = find_node(view:tree(), "modal", "runtime-settings")
  t:truthy(rt_modal ~= nil)
  t:equal(rt_modal.title, "Runtime settings")
  view:close_modal()
  t:equal(find_node(view:tree(), "modal", "runtime-settings"), nil)

  view:click("open_hf")
  local hf_modal = find_node(view:tree(), "modal", "hf-settings")
  t:truthy(hf_modal ~= nil)
  t:equal(hf_modal.title, "Hugging Face")
  view:close_modal()
  t:equal(find_node(view:tree(), "modal", "hf-settings"), nil)

  view:click("Upload")
  local modal = find_node(view:tree(), "modal", "upload")
  t:truthy(modal ~= nil)
  t:equal(modal.title, "Add model")
  t:equal(modal.subtitle, "Choose source")
  t:equal(modal.stepper.current, 1)
  t:equal(modal.stepper.labels, { "Choose source", "Upload file" })
  local radio = find_node(modal.children, "radio")
  t:equal(radio.options[1].label, "Upload a file")
  t:equal(radio.options[2].label, "Import from URL")
  t:truthy(radio.options[1].hint ~= nil)
  t:truthy(radio.options[2].hint ~= nil)

  view:set("upload_source", "url")
  modal = find_node(view:tree(), "modal", "upload")
  t:equal(modal.stepper.labels, { "Choose source", "Import from URL" })

  view:click("Next")
  modal = find_node(view:tree(), "modal", "upload")
  t:equal(modal.stepper.current, 2)
  t:equal(modal.subtitle, "Import from URL")

  view:close_modal()
  t:equal(find_node(view:tree(), "modal", "upload"), nil)
end)

test.case("library rows use icon actions and a remove confirm", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  mock_library(t)

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("library")
  local actions = rows[1].actions

  t:equal(actions.type, "hstack")
  t:equal(#actions.children, 2)
  t:equal(actions.children[1].tooltip, "Configure")
  t:equal(actions.children[2].tooltip, "Remove")
  t:equal(actions.children[2].confirm, "Remove this model from the library?")
end)

test.case("configure opens a tabbed modal and saves extended runtime options", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  mock_library(t)
  mock_library(t)
  t.http:on("PUT", MANAGER .. "/models/tiny/runtime"):reply(200, { json = { ok = true } })
  mock_library(t)

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("runtime")
  view:click(rows[1].actions.children[2].on_click)

  local modal = find_node(view:tree(), "modal", "configure")
  t:truthy(modal ~= nil)
  t:equal(modal.title, "tiny")
  t:contains(view:text(), "Context size")
  local tabs = find_node(modal.children, "tabs", "cfg-tabs")
  t:truthy(tabs ~= nil)
  t:equal(#tabs.children, 5)

  local sampling_grid = find_node(tabs.children, "grid", "cfg-sampling-grid")
  t:truthy(sampling_grid ~= nil)
  for _, field in ipairs(sampling_grid.children) do
    if field.bind ~= "top_k" then
      t:equal(field.step, nil, field.bind)
    end
  end

  view:set("reasoning", "on")
  view:set("cache_k", "q8_0")
  view:set("mlock", true)
  view:set("temperature", 0.73)
  view:set("rope_scaling", "linear")
  view:click("Save")

  local call = t.http.calls[#t.http.calls]
  t:equal(call.method, "PUT")
  t:equal(call.json.reasoning, "on")
  t:equal(call.json.cache_k, "q8_0")
  t:equal(call.json.mlock, true)
  t:equal(call.json.temperature, 0.73)
  t:equal(call.json.rope_scaling, "linear")
  t:equal(find_node(view:tree(), "modal", "configure"), nil)
end)

test.case("configure keeps validation errors inside the modal and resets defaults", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  mock_library(t)
  mock_library(t)

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("runtime")
  view:click(rows[1].actions.children[2].on_click)

  view:set("batch", 128)
  view:set("ubatch", 256)
  view:click("Save")
  local modal = find_node(view:tree(), "modal", "configure")
  t:truthy(modal ~= nil)
  t:contains(view:text(), "Micro-batch size is out of range.")

  view:click("Reset defaults")
  modal = find_node(view:tree(), "modal", "configure")
  t:truthy(modal ~= nil)
  t:equal(view:text():find("Micro-batch size is out of range."), nil)

  view:close_modal()
  t:equal(find_node(view:tree(), "modal", "configure"), nil)
end)

test.case("install wizard groups sharded files and downloads one selected mmproj", function(t)
  local sha = string.rep("a", 40)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  t.http:on("GET", HUB):reply(200, { json = {
    { id = "org/tiny-gguf", downloads = 1500, likes = 12, pipeline_tag = "image-text-to-text" },
  } })
  t.http:on("GET", HUB .. "/org/tiny-gguf"):reply(200, { json = { sha = sha, gated = false } })
  t.http:on("GET", HUB .. "/org/tiny-gguf/tree/" .. sha):reply(200, { json = {
    { type = "file", path = "BF16/tiny-BF16-00001-of-00002.gguf", size = 1000, lfs = { oid = "h1" } },
    { type = "file", path = "BF16/tiny-BF16-00002-of-00002.gguf", size = 2000, lfs = { oid = "h2" } },
    { type = "file", path = "parts-0001.gguf", size = 300, lfs = { oid = "p1" } },
    { type = "file", path = "parts-0002.gguf", size = 400, lfs = { oid = "p2" } },
    { type = "file", path = "mmproj-F16.gguf", size = 100, lfs = { oid = "m1" } },
    { type = "file", path = "mmproj-BF16.gguf", size = 120, lfs = { oid = "m2" } },
    { type = "file", path = "MTP/dflash-tiny-Q4_K_M.gguf", size = 50, lfs = { oid = "a1" } },
  } })
  t.http:on("POST", MANAGER .. "/downloads"):reply(200, { json = { id = "job-1" } })

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("catalog")
  view:click(rows[1].actions.on_click)
  local modal = find_node(view:tree(), "modal", "install")
  t:truthy(modal ~= nil)
  t:equal(modal.title, "org/tiny-gguf")
  t:equal(modal.stepper.current, 1)
  local radio = find_node(modal.children, "radio")
  -- 2 grouped variants (parts + BF16); mmproj and MTP/dflash are excluded.
  t:equal(#radio.options, 2)
  t:equal(radio.options[1].label, "parts")
  t:contains(radio.options[1].hint, "2 parts")
  t:equal(radio.options[2].label, "BF16")
  t:contains(radio.options[2].hint, "2 parts")

  view:set("install_variant", radio.options[2].value)
  view:click("Next")
  modal = find_node(view:tree(), "modal", "install")
  t:equal(modal.stepper.current, 2)
  local grid = find_node(modal.children, "grid")
  t:equal(grid.children[1].value, "BF16")
  t:equal(grid.children[2].value, "3")
  t:equal(grid.children[3].value, "3.0 KiB")

  view:click("Install")
  local body = t.http.calls[#t.http.calls].json
  t:equal(#body.files, 3)
  t:equal(body.files[1].path, "BF16/tiny-BF16-00001-of-00002.gguf")
  t:equal(body.files[2].path, "BF16/tiny-BF16-00002-of-00002.gguf")
  t:equal(body.files[3].path, "mmproj-F16.gguf")
  t:equal(find_node(view:tree(), "modal", "install"), nil)
end)

test.case("url import rejects userinfo backslash non-443 port and invalid host labels", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })

  local view = t:open_view("llama-cpp", "store")
  view:click("Upload")
  view:set("upload_source", "url")
  view:click("Next")

  local bad_urls = {
    "https://user:pass@huggingface.co/model.gguf",
    "https://evil.example\\@huggingface.co/model.gguf",
    "https://huggingface.co:8443/model.gguf",
    "https://..huggingface.co/model.gguf",
    "https://.huggingface.co/model.gguf",
  }
  for _, bad_url in ipairs(bad_urls) do
    view:set("url", bad_url)
    view:click("Import")
    t:contains(view:text(), "URL host is not allowed.", bad_url)
  end
  t:equal(#t.http.calls, 1)
end)

test.case("url import trims valid https port 443 URL starts polling and switches to library", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  t.http:on("POST", MANAGER .. "/downloads"):reply(202, { json = { id = "dl-9" } })

  local view = t:open_view("llama-cpp", "store")
  view:click("Upload")
  view:set("upload_source", "url")
  view:click("Next")
  view:set("url", "  https://huggingface.co:443/org/repo/resolve/main/model.gguf  ")
  view:click("Import")

  local call = t.http.calls[#t.http.calls]
  t:equal(call.method, "POST")
  t:equal(call.json.url, "https://huggingface.co:443/org/repo/resolve/main/model.gguf")
  t:equal(find_node(view:tree(), "modal", "upload"), nil)
  t:truthy(find_node(view:tree(), "interval") ~= nil)
  t:contains(view.toasts[#view.toasts], "Download started")
end)

test.case("open_install validates commit before fetching tree and surfaces tree errors", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  t.http:on("GET", HUB):reply(200, { json = {
    { id = "org/bad-commit", downloads = 10, likes = 1 },
    { id = "org/tree-fail", downloads = 9, likes = 1 },
    { id = "org/tree-gated", downloads = 8, likes = 1 },
    { id = "org/..invalid", downloads = 7, likes = 1 },
  } })
  t.http:on("GET", HUB .. "/org/bad-commit"):reply(200, { json = { sha = "not-a-sha", gated = false } })
  local sha = string.rep("b", 40)
  t.http:on("GET", HUB .. "/org/tree-fail"):reply(200, { json = { sha = sha, gated = false } })
  t.http:on("GET", HUB .. "/org/tree-fail/tree/" .. sha):reply(500, { json = { error = "boom" } })
  t.http:on("GET", HUB .. "/org/tree-gated"):reply(200, { json = { sha = sha, gated = false } })
  t.http:on("GET", HUB .. "/org/tree-gated/tree/" .. sha):reply(403, { json = { error = "forbidden" } })

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("catalog")
  -- org/..invalid must be skipped by valid_repo.
  t:equal(#rows, 3)

  view:click(rows[1].actions.on_click)
  t:contains(view:text(), "The repository commit is missing.")
  view:close_modal()

  view:click(rows[2].actions.on_click)
  t:contains(view:text(), "Repository could not be loaded.")
  view:close_modal()

  view:click(rows[3].actions.on_click)
  t:contains(view:text(), "This repository is gated. Add a Hugging Face token.")
  t.http:expect_done()
end)

test.case("install wizard handles invalid shards non-contiguous parts uppercase GGUF and unsafe paths", function(t)
  local sha = string.rep("c", 40)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  t.http:on("GET", HUB):reply(200, { json = {
    { id = "org/edge-gguf", downloads = 50, likes = 2 },
  } })
  t.http:on("GET", HUB .. "/org/edge-gguf"):reply(200, { json = { sha = sha, gated = false } })
  t.http:on("GET", HUB .. "/org/edge-gguf/tree/" .. sha):reply(200, { json = {
    { type = "file", path = "../escape.gguf", size = 100 },
    { type = "file", path = "bad\\slash.gguf", size = 100 },
    { type = "file", path = "zero-00000-of-00000.gguf", size = 100 },
    { type = "file", path = "dup-00001-of-00002.gguf", size = 100 },
    { type = "file", path = "dup-00001-of-00002.gguf", size = 100 },
    { type = "file", path = "gap-0001.gguf", size = 100 },
    { type = "file", path = "gap-0003.gguf", size = 100 },
    { type = "file", path = "sdup-0001.gguf", size = 100 },
    { type = "file", path = "sdup-0001.gguf", size = 100 },
    { type = "file", path = "_Leading-Q4.GGUF", size = 200 },
  } })
  t.http:on("POST", MANAGER .. "/downloads"):reply(202, { json = { id = "dl-edge" } })

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("catalog")
  view:click(rows[1].actions.on_click)
  local modal = find_node(view:tree(), "modal", "install")
  local radio = find_node(modal.children, "radio")
  t:equal(#radio.options, 5)

  local by_label = {}
  for _, opt in ipairs(radio.options) do by_label[opt.label] = opt end
  t:equal(by_label["zero"].disabled, true)
  t:equal(by_label["dup"].disabled, true)
  t:equal(by_label["gap"].disabled, true)
  t:equal(by_label["sdup"].disabled, true)
  t:equal(by_label["_Leading-Q4"].disabled, false)

  view:click("Next")
  view:click("Install")
  local call = t.http.calls[#t.http.calls]
  t:equal(call.json.model_id, "leading-q4")
  t:equal(#call.json.files, 1)
  t:equal(call.json.files[1].path, "_Leading-Q4.GGUF")
end)

test.case("configure normalizes option casing handles zero context_length preserves auto ngl and rejects NUL template", function(t)
  local zero_ctx = {
    id = "zero", display_name = "Zero", context_length = 0, files = { "zero.gguf" },
    size_bytes = 1048576, estimated_ram_bytes = 2097152, quantization = "Q4_0",
  }
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  mock_library(t, { zero_ctx })
  mock_library(t, { zero_ctx })
  t.http:on("PUT", MANAGER .. "/models/zero/runtime"):reply(200, { json = { ok = true } })
  mock_library(t, { zero_ctx })

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("runtime")
  view:click(rows[1].actions.children[2].on_click)

  local modal = find_node(view:tree(), "modal", "configure")
  t:truthy(modal ~= nil)
  local option_labels = {}
  local function collect_labels(nodes)
    if type(nodes) ~= "table" then return end
    for _, item in pairs(nodes) do
      if type(item) == "table" then
        if item.type == "segmented" and type(item.options) == "table" then
          for _, opt in ipairs(item.options) do
            if type(opt) == "table" and type(opt.label) == "string" then
              option_labels[opt.label] = true
            end
          end
        end
        collect_labels(item.children)
      end
    end
  end
  collect_labels(modal.children)
  t:equal(option_labels["Auto"], true)
  t:equal(option_labels["On"], true)
  t:equal(option_labels["Off"], true)
  t:equal(option_labels["DeepSeek"], true)
  t:equal(option_labels["None"], true)
  t:equal(option_labels["Linear"], true)
  t:equal(option_labels["YaRN"], true)
  t:equal(option_labels["on"], nil)
  t:equal(option_labels["off"], nil)
  t:equal(option_labels["deepseek"], nil)
  t:equal(option_labels["none"], nil)

  view:set("template", "bad\0template")
  view:click("Save")
  t:contains(view:text(), "Chat template is too long.")

  view:set("template", "")
  view:set("ctx", 4096)
  view:click("Save")
  local call = t.http.calls[#t.http.calls]
  t:equal(call.method, "PUT")
  t:equal(call.json.ngl, "auto")
  t:equal(call.json.ctx, 4096)
  t:equal(find_node(view:tree(), "modal", "configure"), nil)
end)

test.case("configure on missing model shows error instead of opening empty modal", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  mock_library(t, { TINY })
  mock_library(t, {})

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("runtime")
  view:click(rows[1].actions.children[2].on_click)

  t:equal(find_node(view:tree(), "modal", "configure"), nil)
  t:contains(view:text(), "model not found")
end)

test.case("runtime tab RAM reflects configured ctx and KV cache types", function(t)
  local configured = {
    id = "big", display_name = "Big", context_length = 8192, block_count = 32, embedding_length = 4096,
    files = { "big.gguf" }, size_bytes = 1024 * 1024 * 1024, estimated_ram_bytes = 2 * 1024 * 1024 * 1024,
    runtime = { ctx = 4096, cache_k = "q4_0", cache_v = "q4_0" },
  }
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  mock_library(t, { configured })

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("runtime")
  -- 1 GiB weights + (32 * 4096 * 4096 * 1) KV + 256 MiB overhead = 1.75 GiB -> "1.8 GiB" (not stale 2.0 GiB).
  t:equal(rows[1].ram, "1.8 GiB")
end)

test.case("refresh clears stale 404 download job updates disk text and clamps progress", function(t)
  local sha = string.rep("d", 40)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  t.http:on("GET", HUB):reply(200, { json = { { id = "org/dl-test", downloads = 10, likes = 1 } } })
  t.http:on("GET", HUB .. "/org/dl-test"):reply(200, { json = { sha = sha, gated = false } })
  t.http:on("GET", HUB .. "/org/dl-test/tree/" .. sha):reply(200, { json = {
    { type = "file", path = "dl.gguf", size = 100 },
  } })
  t.http:on("POST", MANAGER .. "/downloads"):reply(202, { json = { id = "dl-1" } })
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 2048, free_bytes = 4096 } })
  t.http:on("GET", MANAGER .. "/downloads/dl-1"):reply(200, { json = { state = "running", file_name = "dl.gguf", done = 250, total = 100 } })
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 4096, free_bytes = 2048 } })
  t.http:on("GET", MANAGER .. "/downloads/dl-1"):reply(404, { json = { error = "download not found" } })

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("catalog")
  view:click(rows[1].actions.on_click)
  view:click("Next")
  view:click("Install")

  t:advance("2s")
  t:contains(view:text(), "2.0 KiB used, 4.0 KiB free")
  local progress = find_node(view:tree(), "progress")
  t:truthy(progress ~= nil)
  t:equal(progress.value, 100)

  t:advance("2s")
  t:contains(view:text(), "4.0 KiB used, 2.0 KiB free")
  t:equal(find_node(view:tree(), "progress"), nil)
  t:equal(find_node(view:tree(), "interval"), nil)
end)

test.case("save_configure reloads loaded model and starts polling timer", function(t)
  mock_library(t)
  mock_health(t)
  t.http:on("POST", SERVER .. "/v1/chat/completions"):reply(200, { json = {
    choices = { { message = { role = "assistant", content = "hello" }, finish_reason = "stop" } },
  } })
  t:chat("llama-cpp", { model = "tiny", messages = { { role = "user", content = "hi" } } })

  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  mock_library(t)
  mock_health(t)
  mock_library(t)
  mock_health(t)
  t.http:on("PUT", MANAGER .. "/models/tiny/runtime"):reply(200, { json = { ok = true } })
  mock_library(t)

  local view = t:open_view("llama-cpp", "store")
  local rows = view:rows("runtime")
  view:click(rows[1].actions.children[2].on_click)
  view:click("Save and reload")

  t:equal(find_node(view:tree(), "modal", "configure"), nil)
  t:truthy(find_node(view:tree(), "interval") ~= nil)
end)

test.case("errors from manager and test_model redact hf_token", function(t)
  local secret = "hf_super_secret_token_value"
  t:settings({ device = "cpu", hf_token = secret })
  mock_library(t)
  mock_health(t)
  t.http:on("POST", SERVER .. "/v1/chat/completions"):reply(500, { body = "upstream echoed " .. secret .. " " .. string.rep("x", 700) })

  local result = t:test_model("llama-cpp", "tiny", "chat")
  t:equal(result.status, "unhealthy")
  t:equal(string.find(result.message, secret, 1, true), nil)
  t:contains(result.message, "[redacted]")
  t:truthy(#result.message <= 500)
end)

test.case("chat fails cleanly when model has no non-mmproj gguf weights", function(t)
  mock_library(t, { {
    id = "empty", display_name = "Empty", context_length = 2048, files = { "mmproj-F16.gguf" },
  } })

  t:raises("unavailable", function()
    t:chat("llama-cpp", { model = "empty", messages = { { role = "user", content = "hi" } } })
  end)
end)

test.case("catalog handles malformed JSON gracefully", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  t.http:on("GET", HUB):reply(200, { body = "not json" })

  local view = t:open_view("llama-cpp", "store")
  local ok, failure = pcall(function()
    view:rows("catalog")
  end)
  t:equal(ok, false)
  t:contains(tostring(failure), "Hugging Face search failed")
end)

test.case("remove stops a loading model and clears polling state", function(t)
  t.http:on("GET", MANAGER .. "/disk"):reply(200, { json = { used_bytes = 0, free_bytes = 1024 } })
  mock_library(t)
  mock_library(t)
  mock_library(t)
  t.http:on("DELETE", MANAGER .. "/models/tiny"):reply(200, { json = { ok = true } })

  local view = t:open_view("llama-cpp", "store")
  local rt_rows = view:rows("runtime")
  view:click(rt_rows[1].actions.children[1].on_click)
  t:truthy(find_node(view:tree(), "interval") ~= nil)

  local lib_rows = view:rows("library")
  view:click(lib_rows[1].actions.children[2].on_click)
  t:equal(find_node(view:tree(), "interval"), nil)
end)

test.case("embeddings fails with upstream error on malformed JSON", function(t)
  mock_library(t, { {
    id = "embed", display_name = "Embed", files = { "embed.gguf" }, embedding = true, context_length = 512,
  } })
  mock_health(t)
  t.http:on("POST", SERVER .. "/v1/embeddings"):reply(200, { body = "not json" })

  t:raises("upstream_error", function()
    t:embeddings("llama-cpp", { model = "embed", input = { "hi" } })
  end)
end)
