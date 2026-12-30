-- Prompt-based tool calling for chat backends without native tool schemas:
-- schema normalization, prompt formatting, streaming content extraction,
-- JSON envelope parsing, and corrective steering retries.
local library = require("library")
local errors = require("errors")
local json = require("json")
local crypto = require("crypto")

library.manifest {
  id = "theslopmachine/prompt-tools",
  version = "1.0.0",
  api = "3.0",
  description = "Prompt-based tool calling, streaming content extraction, and steering retries.",
  license = "MIT",
}

local prompt_tools = {}

local MAX_STEERING_RETRIES = 1
local MAX_STEERING_EXCERPT_BYTES = 4000

-- Empty Lua tables encode as JSON objects; JSON Schema array keywords must stay arrays.
local SCHEMA_ARRAY_KEYS = {
  required = true, enum = true, anyOf = true, oneOf = true,
  allOf = true, prefixItems = true, examples = true, type = true,
}

local ROLE_LABELS = {
  system = "System",
  developer = "System",
  user = "User",
  assistant = "Assistant",
  tool = "Tool result",
}

local SIMPLE_ESCAPES = {
  ['"'] = '"', ["\\"] = "\\", ["/"] = "/",
  b = "\b", f = "\f", n = "\n", r = "\r", t = "\t",
}

local function trim(value)
  if type(value) ~= "string" then return "" end
  return (string.gsub(value, "^%s*(.-)%s*$", "%1"))
end

local function excerpt(text, size)
  return string.sub(text or "", 1, size or 500)
end

local function contains(text, needle)
  return string.find(text, needle, 1, true) ~= nil
end

local function decode_json(text)
  local decoded_ok, decoded = pcall(json.decode, text or "")
  if decoded_ok and type(decoded) == "table" then return decoded end
  return nil
end

local function is_empty_table(value)
  return type(value) == "table" and next(value) == nil
end

-- ---------------------------------------------------------------------------
-- Schema and tool normalization
-- ---------------------------------------------------------------------------

local function normalize_schema(schema)
  if type(schema) ~= "table" then return schema end
  local result = {}
  for key, value in pairs(schema) do
    if SCHEMA_ARRAY_KEYS[key] and is_empty_table(value) then
      result[key] = json.array({})
    elseif type(value) == "table" then
      result[key] = normalize_schema(value)
    else
      result[key] = value
    end
  end
  return result
end

local function object_schema(parameters)
  local schema = normalize_schema(parameters or {})
  if schema.type == nil then schema.type = "object" end
  if schema.type == "object" and schema.properties == nil then schema.properties = json.object() end
  return schema
end

local function normalize_tools(raw_tools)
  local tools, tool_map = {}, {}
  for index, tool in ipairs(raw_tools or {}) do
    local specification = tool["function"] or {}
    if type(specification.name) ~= "string" or specification.name == "" then
      error(errors.invalid_request("tool at index " .. tostring(index - 1) .. " is missing a name", { param = "tools" }))
    end
    local entry = {
      name = specification.name,
      description = type(specification.description) == "string" and specification.description or nil,
      parameters = object_schema(specification.parameters),
    }
    tools[#tools + 1] = entry
    tool_map[entry.name] = entry
  end
  return tools, tool_map
end

local function normalize_tool_choice(raw_choice, tools, tool_map)
  if raw_choice == nil or raw_choice == "auto" then return { mode = "auto" } end
  if raw_choice == "none" then return { mode = "none" } end
  if raw_choice == "required" then
    if #tools == 0 then
      error(errors.invalid_request("tool_choice 'required' requires at least one tool", { param = "tool_choice" }))
    end
    return { mode = "required" }
  end
  if type(raw_choice) == "table" and raw_choice.type == "function" then
    local name = type(raw_choice["function"]) == "table" and raw_choice["function"].name or nil
    if type(name) ~= "string" or name == "" then
      error(errors.invalid_request("tool_choice type 'function' requires a tool name", { param = "tool_choice" }))
    end
    if tool_map[name] == nil then
      error(errors.invalid_request("tool_choice references unknown tool: " .. name, { param = "tool_choice" }))
    end
    return { mode = "function", forced_name = name }
  end
  error(errors.invalid_request("unsupported tool_choice value", { param = "tool_choice" }))
end

function prompt_tools.prepare(request)
  local tools, tool_map = normalize_tools(request.tools)
  local choice = normalize_tool_choice(request.tool_choice, tools, tool_map)
  if #tools == 0 then return nil end
  return {
    tools = tools,
    tool_map = tool_map,
    mode = choice.mode,
    forced_name = choice.forced_name,
    allow_parallel = request.parallel_tool_calls ~= false,
  }
end

-- ---------------------------------------------------------------------------
-- Prompt formatting
-- ---------------------------------------------------------------------------

local function text_of(content)
  if type(content) == "string" then return content end
  if type(content) ~= "table" then return "" end
  local pieces = {}
  for _, part in ipairs(content) do
    if part.type == "text" and type(part.text) == "string" then pieces[#pieces + 1] = part.text end
  end
  return table.concat(pieces, "\n")
end

local function tool_instructions_block(tool_context, options)
  local prefer_fenced = type(options) == "table" and options.prefer_fenced_json == true
  local lines = {
    "Tool Calling Instructions:",
    "You have access to the following tools (JSON Schema definitions):",
    json.encode(json.array(tool_context.tools)),
    "",
    "Structured Output Contract:",
    prefer_fenced
      and "Respond ONLY with a single valid JSON object inside a ```json fenced code block (no commentary outside the fence) matching one of these forms:"
      or "Respond ONLY with a single valid JSON object (no markdown fences, no commentary outside the JSON object) matching one of these forms:",
    '- To call one or more tools: {"tool_calls":[{"name":"<tool_name>","arguments":{<JSON object matching parameters>}}]}',
    '  (Include "content":"<brief message>" before "tool_calls" only when user-facing text accompanies the call; otherwise omit "content" or set it to null.)',
  }
  if tool_context.mode == "auto" then
    lines[#lines + 1] = '- To reply directly without calling any tool: {"content":"<your full response>"}'
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "Rules:"
  lines[#lines + 1] = prefer_fenced
    and "1. Output a single ```json fenced block containing valid JSON only. Escape all newlines, quotes, and backslashes inside strings."
    or "1. Output raw valid JSON only. Escape all newlines, quotes, and backslashes inside strings."
  lines[#lines + 1] = '2. Each "name" must match a declared tool name exactly.'
  lines[#lines + 1] = '3. Each "arguments" value must be a JSON object satisfying the tool parameters schema (use {} if none).'
  if tool_context.mode == "function" then
    lines[#lines + 1] = '4. You MUST call the tool "' .. tool_context.forced_name .. '" (and only that tool). "tool_calls" must be non-empty.'
  elseif tool_context.mode == "required" then
    lines[#lines + 1] = '4. You MUST call at least one tool. "tool_calls" must be non-empty.'
  else
    lines[#lines + 1] = '4. Decide whether to call tool(s) or answer directly with "content".'
  end
  if not tool_context.allow_parallel then
    lines[#lines + 1] = '5. Parallel tool calls are disabled: include AT MOST ONE entry in "tool_calls".'
  else
    lines[#lines + 1] = '5. You may include multiple calls in "tool_calls" when helpful.'
  end
  lines[#lines + 1] = "6. Do not invoke built-in or native tools or emit XML <tool_call> tags; express tool calls only in the JSON object above."
  return table.concat(lines, "\n")
end

local function format_assistant_turn(message, structured_tools)
  local text = text_of(message.content)
  local tool_calls = message.tool_calls or {}
  if structured_tools and #tool_calls > 0 then
    local serialized = {}
    for _, tool_call in ipairs(tool_calls) do
      local called = tool_call["function"] or {}
      local arguments_value = decode_json(called.arguments)
      if arguments_value == nil then arguments_value = called.arguments or json.object() end
      serialized[#serialized + 1] = { id = tool_call.id, name = called.name, arguments = arguments_value }
    end
    return json.encode({ content = text ~= "" and text or json.null, tool_calls = serialized })
  end
  for _, tool_call in ipairs(tool_calls) do
    local called = tool_call["function"] or {}
    local identifier = type(tool_call.id) == "string" and tool_call.id ~= "" and (" [" .. tool_call.id .. "]") or ""
    text = text .. "\nTool call" .. identifier .. ": " .. tostring(called.name) .. "(" .. tostring(called.arguments) .. ")"
  end
  return trim(text)
end

local function tool_result_label(message)
  local details = {}
  if type(message.tool_call_id) == "string" and message.tool_call_id ~= "" then
    details[#details + 1] = "tool_call_id: " .. message.tool_call_id
  end
  if type(message.name) == "string" and message.name ~= "" then
    details[#details + 1] = "name: " .. message.name
  end
  if #details == 0 then return "Tool result" end
  return "Tool result (" .. table.concat(details, ", ") .. ")"
end

-- Formats a conversation as one user prompt. A single user message passes
-- through unchanged unless tools are attached.
function prompt_tools.format_messages(messages, tool_context, options)
  if tool_context == nil and #messages == 1 and messages[1].role == "user" then
    return text_of(messages[1].content)
  end
  local structured_tools = tool_context ~= nil and tool_context.mode ~= "none"
  local blocks = {}
  if structured_tools then
    blocks[#blocks + 1] = tool_instructions_block(tool_context, options)
  end
  for _, message in ipairs(messages) do
    if message.role == "assistant" then
      blocks[#blocks + 1] = "Assistant:\n" .. format_assistant_turn(message, structured_tools)
    elseif message.role == "tool" then
      local content = trim(text_of(message.content))
      if content == "" then content = "(empty)" end
      blocks[#blocks + 1] = tool_result_label(message) .. ":\n" .. content
    else
      blocks[#blocks + 1] = (ROLE_LABELS[message.role] or "User") .. ":\n" .. trim(text_of(message.content))
    end
  end
  if tool_context ~= nil and tool_context.mode == "none" then
    blocks[#blocks + 1] = "System:\nTools are disabled for this turn (tool_choice is none). Answer directly in plain text without calling tools or emitting tool-call JSON."
  elseif structured_tools then
    if tool_context.mode == "function" then
      blocks[#blocks + 1] = 'Respond now by calling "' .. tool_context.forced_name .. '" using only the required JSON object format (no built-in/native tool calls or XML <tool_call> tags).'
    else
      blocks[#blocks + 1] = "Respond now using only the required JSON object format (no built-in/native tool calls or XML <tool_call> tags)."
    end
  end
  return table.concat(blocks, "\n\n")
end

function prompt_tools.build_steering_request(base_request, raw_answer, failure_reason, tool_context, content_already_streamed, disable_thinking)
  local relevant_tools = tool_context.tools
  if tool_context.mode == "function" and tool_context.tool_map[tool_context.forced_name] ~= nil then
    relevant_tools = { tool_context.tool_map[tool_context.forced_name] }
  end
  local instructions = {
    "Your previous response did not satisfy the required structured tool-call format (" .. failure_reason .. ").",
  }
  if content_already_streamed then
    instructions[#instructions + 1] = "Your text reply was already sent to the user; output ONLY the tool calls now."
  end
  if tool_context.mode == "function" then
    instructions[#instructions + 1] = 'You MUST call the tool "' .. tool_context.forced_name .. '".'
  elseif tool_context.mode == "required" then
    instructions[#instructions + 1] = "You MUST call at least one declared tool."
  end
  if not tool_context.allow_parallel then
    instructions[#instructions + 1] = "Include at most one tool call."
  end
  instructions[#instructions + 1] = "Tool definition(s):"
  instructions[#instructions + 1] = json.encode(json.array(relevant_tools))
  instructions[#instructions + 1] = "Reply ONLY with a ```tools fenced block containing a valid JSON object matching:"
  instructions[#instructions + 1] = '```tools\n{"tool_calls":[{"name":"<tool_name>","arguments":{...}}]}\n```'

  local messages = {}
  for _, message in ipairs(base_request.messages or {}) do
    messages[#messages + 1] = message
  end
  messages[#messages + 1] = { role = "assistant", content = excerpt(raw_answer, MAX_STEERING_EXCERPT_BYTES) }
  messages[#messages + 1] = { role = "user", content = table.concat(instructions, "\n") }

  local copy = {}
  for key, value in pairs(base_request) do copy[key] = value end
  copy.messages = messages
  if disable_thinking then copy.reasoning_effort = "none" end
  return copy
end

-- ---------------------------------------------------------------------------
-- Response parsing
-- ---------------------------------------------------------------------------

local function codepoint_to_utf8(codepoint)
  if codepoint <= 0x7F then
    return string.char(codepoint)
  elseif codepoint <= 0x7FF then
    return string.char(0xC0 + math.floor(codepoint / 0x40), 0x80 + (codepoint % 0x40))
  elseif codepoint <= 0xFFFF then
    return string.char(
      0xE0 + math.floor(codepoint / 0x1000),
      0x80 + (math.floor(codepoint / 0x40) % 0x40),
      0x80 + (codepoint % 0x40)
    )
  elseif codepoint <= 0x10FFFF then
    return string.char(
      0xF0 + math.floor(codepoint / 0x40000),
      0x80 + (math.floor(codepoint / 0x1000) % 0x40),
      0x80 + (math.floor(codepoint / 0x40) % 0x40),
      0x80 + (codepoint % 0x40)
    )
  end
  return ""
end

local function is_envelope_table(decoded, tool_map)
  if type(decoded) ~= "table" then return false end
  if decoded.tool_calls ~= nil or decoded.tool_call ~= nil or decoded.content ~= nil then return true end
  if type(decoded.name) == "string" and tool_map[decoded.name] ~= nil then return true end
  return false
end

local function strip_outer_fence(text)
  local inner = string.match(text, "^```[A-Za-z0-9_%-]*[ \t]*\r?\n(.*)\r?\n[ \t]*```$")
  if inner ~= nil then return inner end
  return string.match(text, "^```[A-Za-z0-9_%-]*[ \t]*\r?\n(.*)```$")
end

local function find_fenced_tool_blocks(text, tool_map)
  local search_start = 1
  while search_start <= #text do
    local fence_start, body_start, tag = string.find(text, "```([A-Za-z0-9_%-]*)[ \t]*\r?\n", search_start)
    if fence_start == nil then break end
    local at_line_start = fence_start == 1 or string.sub(text, fence_start - 1, fence_start - 1) == "\n"
    local normalized_tag = string.lower(tag or "")
    if at_line_start and (normalized_tag == "" or normalized_tag == "json" or normalized_tag == "tools") then
      -- Try matching closing fences from the end backwards so triple backticks
      -- inside JSON string arguments do not prematurely cut the block.
      local close_candidates = {}
      local scan = body_start + 1
      while scan <= #text do
        local close_start, close_end = string.find(text, "\r?\n[ \t]*```", scan)
        if close_start == nil then break end
        close_candidates[#close_candidates + 1] = close_start
        scan = close_end + 1
      end
      for index = #close_candidates, 1, -1 do
        local candidate = string.sub(text, body_start + 1, close_candidates[index] - 1)
        local decoded = decode_json(trim(candidate))
        if type(decoded) == "table" and (
          type(decoded.tool_calls) == "table"
          or type(decoded.tool_call) == "table"
          or (type(decoded.name) == "string" and tool_map[decoded.name] ~= nil)
        ) then
          return decoded
        end
      end
    end
    search_start = body_start + 1
  end
  return nil
end

local function extract_envelope(raw_text, tool_map)
  local trimmed = trim(raw_text)
  if trimmed == "" then return nil end
  local decoded = decode_json(trimmed)
  if is_envelope_table(decoded, tool_map) then return decoded end
  local unfenced = strip_outer_fence(trimmed)
  if unfenced ~= nil then
    decoded = decode_json(trim(unfenced))
    if is_envelope_table(decoded, tool_map) then return decoded end
  end
  return find_fenced_tool_blocks(trimmed, tool_map)
end

local function looks_like_broken_tool_call(raw_text)
  local trimmed = trim(raw_text)
  local first = string.sub(trimmed, 1, 1)
  if first ~= "{" and first ~= "`" then return false end
  return contains(trimmed, '"tool_calls"') or contains(trimmed, '"tool_call"')
end

local function normalize_arguments_json(raw_arguments)
  if raw_arguments == nil then return "{}", nil end
  if type(raw_arguments) == "table" then
    if #raw_arguments > 0 then return nil, "arguments must be a JSON object" end
    return json.encode(json.object(raw_arguments)), nil
  end
  if type(raw_arguments) == "string" then
    local trimmed = trim(raw_arguments)
    if trimmed == "" then return "{}", nil end
    if string.sub(trimmed, 1, 1) ~= "{" then
      return nil, "arguments must be a valid JSON object"
    end
    local decoded = decode_json(trimmed)
    if type(decoded) == "table" and #decoded == 0 then
      return json.encode(json.object(decoded)), nil
    end
    return nil, "arguments must be a valid JSON object"
  end
  return nil, "arguments must be a JSON object"
end

function prompt_tools.parse_response(raw_text, tool_context)
  local envelope = extract_envelope(raw_text, tool_context.tool_map)
  if envelope == nil then
    if tool_context.mode == "required" or tool_context.mode == "function" then
      return nil, "response is not valid tool-call JSON"
    end
    if looks_like_broken_tool_call(raw_text) then
      return nil, "malformed tool_calls JSON"
    end
    return { content = raw_text, tool_calls = {} }, nil
  end

  local content = ""
  if envelope.content ~= nil then
    if type(envelope.content) == "string" then
      content = envelope.content
    elseif type(envelope.content) == "table" then
      content = json.encode(envelope.content)
    else
      content = tostring(envelope.content)
    end
  end

  local raw_calls = {}
  if envelope.tool_calls ~= nil then
    if type(envelope.tool_calls) ~= "table" then
      return nil, "tool_calls must be an array"
    end
    if type(envelope.tool_calls.name) == "string" then
      raw_calls = { envelope.tool_calls }
    else
      raw_calls = envelope.tool_calls
    end
  elseif type(envelope.tool_call) == "table" then
    raw_calls = { envelope.tool_call }
  elseif type(envelope.name) == "string" and tool_context.tool_map[envelope.name] ~= nil then
    raw_calls = { envelope }
  end

  local calls = {}
  for _, entry in ipairs(raw_calls) do
    if type(entry) ~= "table" then
      return nil, "each tool call must be an object"
    end
    local function_part = type(entry["function"]) == "table" and entry["function"] or entry
    local name = type(function_part.name) == "string" and function_part.name or entry.name
    if type(name) ~= "string" or name == "" then
      return nil, "tool call is missing a function name"
    end
    if tool_context.mode == "function" and name ~= tool_context.forced_name then
      return nil, "expected tool " .. tool_context.forced_name .. ", got " .. name
    end
    local raw_arguments = function_part.arguments
    if raw_arguments == nil then raw_arguments = entry.arguments end
    local arguments_json, arguments_error = normalize_arguments_json(raw_arguments)
    if arguments_error ~= nil then
      return nil, "invalid arguments for tool " .. name .. ": " .. arguments_error
    end
    calls[#calls + 1] = { id = "call_" .. crypto.random(12, "hex"), name = name, arguments = arguments_json }
  end

  if not tool_context.allow_parallel and #calls > 1 then
    calls = { calls[1] }
  end

  if (tool_context.mode == "required" or tool_context.mode == "function") and #calls == 0 then
    if tool_context.mode == "function" then
      return nil, "required tool " .. tool_context.forced_name .. " was not called"
    end
    return nil, "at least one tool call is required"
  end

  return { content = content, tool_calls = calls }, nil
end

-- ---------------------------------------------------------------------------
-- Streaming answer extraction
-- ---------------------------------------------------------------------------

-- Streams plain prose or the JSON "content" string field incrementally under
-- tool_choice=auto, while buffering "tool_calls" until complete JSON arrives.
function prompt_tools.new_answer_streamer(emit_content)
  local state = "detect"
  local raw_parts = {}
  local detect_buffer = ""
  local parse_buffer = ""
  local current_key = nil
  local content_streamed = false
  local content_closed = false
  local after_content = ""

  local function emit_piece(text)
    if text ~= "" then
      content_streamed = true
      emit_content(text)
    end
  end

  local function flush_passthrough()
    emit_piece(detect_buffer)
    detect_buffer = ""
    state = "passthrough"
  end

  local function step_json()
    while true do
      if state == "seek_key" then
        local next_position = string.find(parse_buffer, "[^%s,]")
        if next_position == nil then
          parse_buffer = ""
          break
        end
        parse_buffer = string.sub(parse_buffer, next_position)
        if string.sub(parse_buffer, 1, 1) ~= '"' then
          state = "buffer"
          break
        end
        local position, escaped, key_end = 2, false, nil
        while position <= #parse_buffer do
          local character = string.sub(parse_buffer, position, position)
          if escaped then
            escaped = false
          elseif character == "\\" then
            escaped = true
          elseif character == '"' then
            key_end = position
            break
          end
          position = position + 1
        end
        if key_end == nil then break end
        current_key = string.sub(parse_buffer, 2, key_end - 1)
        parse_buffer = string.sub(parse_buffer, key_end + 1)
        state = "seek_colon"
      elseif state == "seek_colon" then
        local next_position = string.find(parse_buffer, "%S")
        if next_position == nil then
          parse_buffer = ""
          break
        end
        parse_buffer = string.sub(parse_buffer, next_position)
        if string.sub(parse_buffer, 1, 1) == ":" then
          parse_buffer = string.sub(parse_buffer, 2)
          state = "seek_value"
        else
          state = "buffer"
          break
        end
      elseif state == "seek_value" then
        local next_position = string.find(parse_buffer, "%S")
        if next_position == nil then
          parse_buffer = ""
          break
        end
        parse_buffer = string.sub(parse_buffer, next_position)
        if current_key == "content" then
          local first = string.sub(parse_buffer, 1, 1)
          if first == '"' then
            parse_buffer = string.sub(parse_buffer, 2)
            state = "in_content_string"
          elseif first == "n" then
            if #parse_buffer < 4 then
              if string.sub("null", 1, #parse_buffer) == parse_buffer then break end
              state = "buffer"
              break
            end
            if string.sub(parse_buffer, 1, 4) == "null" then
              parse_buffer = string.sub(parse_buffer, 5)
              state = "seek_key"
            else
              state = "buffer"
              break
            end
          else
            state = "buffer"
            break
          end
        else
          state = "buffer"
          break
        end
      elseif state == "in_content_string" then
        local pieces = {}
        local position = 1
        local length = #parse_buffer
        local waiting = false
        while position <= length do
          local special = string.find(parse_buffer, '[\\"]', position)
          if special == nil then
            pieces[#pieces + 1] = string.sub(parse_buffer, position)
            position = length + 1
            break
          end
          if special > position then
            pieces[#pieces + 1] = string.sub(parse_buffer, position, special - 1)
          end
          local character = string.sub(parse_buffer, special, special)
          if character == '"' then
            emit_piece(table.concat(pieces))
            content_closed = true
            after_content = string.sub(parse_buffer, special + 1)
            parse_buffer = ""
            state = "buffer"
            return
          end
          -- Backslash escape sequence; wait if incomplete across delta boundaries.
          if special == length then
            parse_buffer = string.sub(parse_buffer, special)
            waiting = true
            break
          end
          local escape = string.sub(parse_buffer, special + 1, special + 1)
          if escape == "u" then
            if special + 5 > length then
              parse_buffer = string.sub(parse_buffer, special)
              waiting = true
              break
            end
            local hex4 = string.sub(parse_buffer, special + 2, special + 5)
            local codepoint = tonumber(hex4, 16)
            if codepoint == nil then
              pieces[#pieces + 1] = "\\u"
              position = special + 2
            elseif codepoint >= 0xD800 and codepoint <= 0xDBFF then
              local rest = string.sub(parse_buffer, special + 6)
              if #rest < 6 and (rest == "" or rest == "\\" or string.sub(rest, 1, 2) == "\\u") then
                parse_buffer = string.sub(parse_buffer, special)
                waiting = true
                break
              end
              local low_hex = string.match(string.sub(rest, 1, 6), "^\\u(%x%x%x%x)$")
              local low_codepoint = low_hex and tonumber(low_hex, 16) or nil
              if low_codepoint ~= nil and low_codepoint >= 0xDC00 and low_codepoint <= 0xDFFF then
                local combined = 0x10000 + (codepoint - 0xD800) * 0x400 + (low_codepoint - 0xDC00)
                pieces[#pieces + 1] = codepoint_to_utf8(combined)
                position = special + 12
              else
                pieces[#pieces + 1] = codepoint_to_utf8(codepoint)
                position = special + 6
              end
            else
              pieces[#pieces + 1] = codepoint_to_utf8(codepoint)
              position = special + 6
            end
          else
            pieces[#pieces + 1] = SIMPLE_ESCAPES[escape] or escape
            position = special + 2
          end
        end
        emit_piece(table.concat(pieces))
        if not waiting then parse_buffer = "" end
        break
      else
        break
      end
    end
  end

  return {
    push = function(text)
      raw_parts[#raw_parts + 1] = text
      if state == "passthrough" then
        emit_piece(text)
        return
      end
      if state == "buffer" then
        if content_closed then after_content = after_content .. text end
        return
      end
      if state == "detect" then
        detect_buffer = detect_buffer .. text
        local start = string.find(detect_buffer, "%S")
        if start == nil then return end
        local first_character = string.sub(detect_buffer, start, start)
        if first_character == "{" then
          parse_buffer = string.sub(detect_buffer, start + 1)
          detect_buffer = ""
          state = "seek_key"
        elseif first_character == "`" then
          local tail = string.sub(detect_buffer, start)
          if #tail < 3 then
            if string.match(tail, "^`+$") then return end
            flush_passthrough()
            return
          end
          if string.sub(tail, 1, 3) ~= "```" then
            flush_passthrough()
            return
          end
          local newline_position = string.find(tail, "\n", 4, true)
          if newline_position == nil then
            if #tail > 32 then flush_passthrough() end
            return
          end
          local tag = string.lower(trim(string.sub(tail, 4, newline_position - 1)))
          if tag ~= "" and tag ~= "json" and tag ~= "tools" then
            flush_passthrough()
            return
          end
          local after_fence = string.find(tail, "%S", newline_position + 1)
          if after_fence == nil then return end
          if string.sub(tail, after_fence, after_fence) == "{" then
            parse_buffer = string.sub(tail, after_fence + 1)
            detect_buffer = ""
            state = "seek_key"
          else
            flush_passthrough()
            return
          end
        else
          flush_passthrough()
          return
        end
      else
        parse_buffer = parse_buffer .. text
      end
      step_json()
    end,
    finish = function()
      if state == "in_content_string" and parse_buffer ~= "" and not content_closed then
        emit_piece(parse_buffer)
        parse_buffer = ""
      end
    end,
    raw = function() return table.concat(raw_parts) end,
    mode = function() return state end,
    has_trailing_tool_calls = function()
      return contains(after_content, '"tool_calls"') or contains(after_content, '"tool_call"')
    end,
  }
end

-- ---------------------------------------------------------------------------
-- Chat runner
-- ---------------------------------------------------------------------------

local function default_write_usage(reply, raw)
  if type(raw) ~= "table" then return end
  reply:usage {
    input_tokens = raw.input_tokens or raw.prompt_tokens or 0,
    output_tokens = raw.output_tokens or raw.completion_tokens or 0,
    cached_tokens = (raw.prompt_tokens_details or {}).cached_tokens or 0,
    reasoning_tokens = (raw.output_tokens_details or {}).reasoning_tokens or 0,
  }
end

local function add_usage(total, raw)
  if type(raw) ~= "table" then return total end
  if total == nil then return raw end
  return {
    input_tokens = (total.input_tokens or total.prompt_tokens or 0) + (raw.input_tokens or raw.prompt_tokens or 0),
    output_tokens = (total.output_tokens or total.completion_tokens or 0) + (raw.output_tokens or raw.completion_tokens or 0),
  }
end

-- A stream writes to reply as text arrives; a unary answer buffers, so a
-- failed attempt leaves nothing behind.
local function output_of(reply, stream, on_content)
  local buffered = { reasoning = {} }
  local output = {}
  function output.sink(kind, text)
    if kind == "reasoning" then
      if stream then reply:reasoning(text) else buffered.reasoning[#buffered.reasoning + 1] = text end
    else
      on_content(text)
    end
  end
  function output.delivered()
    return stream and reply.started
  end
  function output.reset() end
  function output.flush_reasoning()
    if #buffered.reasoning > 0 then reply:reasoning(table.concat(buffered.reasoning)) end
    buffered.reasoning = {}
  end
  return output
end

function prompt_tools.run_chat(ctx, request, reply, options)
  local stream = request.stream == true
  local write_usage = options.write_usage or default_write_usage
  local max_steering_retries = options.max_steering_retries
  if max_steering_retries == nil then max_steering_retries = MAX_STEERING_RETRIES end
  local provider_name = options.provider_name or "upstream"
  local tool_context = prompt_tools.prepare(request)

  if tool_context == nil or tool_context.mode == "none" then
    local content = {}
    local output = output_of(reply, stream, function(text)
      if stream then reply:text(text) else content[#content + 1] = text end
    end)
    output.reset = function()
      if not stream then content = {} end
    end
    local usage = options.execute(request, output, tool_context)
    output.flush_reasoning()
    if not stream then reply:text(table.concat(content)) end
    write_usage(reply, usage)
    reply:finish("stop")
    return
  end

  local current_request = request
  local total_usage = nil
  local content_streamed = false
  local last_reason = "response is not valid tool-call JSON"
  local last_raw = nil
  for attempt_number = 0, max_steering_retries do
    -- Plain prose streams as it arrives on the first round under auto;
    -- every other round buffers until the tool calls parse.
    local use_streamer = stream and attempt_number == 0 and tool_context.mode == "auto"
    local streamer, buffered = nil, {}
    local function reset_round()
      buffered = {}
      if use_streamer then
        streamer = prompt_tools.new_answer_streamer(function(piece)
          content_streamed = true
          reply:text(piece)
        end)
      end
    end
    reset_round()
    local output = output_of(reply, stream, function(text)
      if use_streamer then streamer.push(text) else buffered[#buffered + 1] = text end
    end)
    output.reset = function()
      if not reply.started then reset_round() end
    end
    total_usage = add_usage(total_usage, options.execute(current_request, output, tool_context))
    output.flush_reasoning()

    if use_streamer then
      streamer.finish()
      if streamer.mode() == "passthrough" then
        write_usage(reply, total_usage)
        reply:finish("stop")
        return
      end
    end

    local raw_answer = use_streamer and streamer.raw() or table.concat(buffered)
    local parsed, parse_error = prompt_tools.parse_response(raw_answer, tool_context)
    if parsed ~= nil then
      if not content_streamed and parsed.content ~= "" then reply:text(parsed.content) end
      for _, call in ipairs(parsed.tool_calls) do
        reply:tool_call { id = call.id, name = call.name, arguments = call.arguments }
      end
      write_usage(reply, total_usage)
      reply:finish(#parsed.tool_calls > 0 and "tool_calls" or "stop")
      return
    end

    if use_streamer and content_streamed and not streamer.has_trailing_tool_calls() then
      write_usage(reply, total_usage)
      reply:finish("stop")
      return
    end

    last_reason = parse_error
    last_raw = raw_answer
    if attempt_number < max_steering_retries then
      ctx.log:info("steering malformed tool response", { attempt = attempt_number + 1, reason = parse_error })
      current_request = prompt_tools.build_steering_request(request, raw_answer, parse_error, tool_context, content_streamed, reply.started)
    end
  end
  local raw_text = last_raw or ""
  ctx.log:warn("tool call parsing fails", {
    reason = last_reason,
    raw_length = #raw_text,
    raw_head = string.sub(raw_text, 1, 400),
    raw_tail = #raw_text > 400 and string.sub(raw_text, -300) or "",
  })
  error(errors.upstream(provider_name .. " did not return valid tool calls: " .. last_reason))
end

return prompt_tools
