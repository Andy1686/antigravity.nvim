--- Saved `agy` conversation history browser (`:AntigravityHistory`).
--- Parses `agy conversations list`, reads local JSONL transcripts, renders Markdown,
--- and uses `Snacks.picker` (with `vim.ui.select` fallback) when multiple exist.

local config = require("antigravity.config")

local M = {}

--- Read an entire file synchronously using libuv, returning nil if missing or empty.
---@param path string
---@return string|nil
local function read_file(path)
  local fd = vim.uv.fs_open(path, "r", 438)
  if not fd then
    return nil
  end
  local stat = vim.uv.fs_fstat(fd)
  if not stat or stat.size == 0 then
    vim.uv.fs_close(fd)
    return nil
  end
  local data = vim.uv.fs_read(fd, stat.size, 0)
  vim.uv.fs_close(fd)
  return data
end

--- Parse tabular output from `agy conversations list` and sort newest-first.
---@param stdout? string
---@return table[]
function M.parse_list_output(stdout)
  local convs = {}
  if not stdout or stdout == "" then
    return convs
  end

  local idx = 0
  for _, line in ipairs(vim.split(stdout:gsub("\r\n", "\n"), "\n", { plain = true })) do
    local id, size, modified, status, title =
      line:match("^([%w%-]+)%s%s+(%S+%s*%S*)%s%s+(%d%d%d%d%-%d%d%-%d%d%s+%d%d:%d%d)%s%s+(%S+)%s*(.*)$")
    if id and id ~= "ID" then
      idx = idx + 1
      table.insert(convs, {
        id = id,
        size = vim.trim(size or ""),
        modified = vim.trim(modified or ""),
        status = vim.trim(status or ""),
        title = vim.trim(title or ""),
        _idx = idx,
      })
    end
  end

  table.sort(convs, function(a, b)
    if a.modified ~= b.modified then
      return a.modified > b.modified
    end
    return a._idx < b._idx
  end)

  for _, c in ipairs(convs) do
    c._idx = nil
  end

  return convs
end

--- Locate a conversation's JSONL transcript across configured `brain_dirs`.
---@param id string
---@return string|nil
function M.find_transcript_path(id)
  if not id or id == "" then
    return nil
  end
  local dirs = (config.get().history and config.get().history.brain_dirs) or {}
  for _, dir in ipairs(dirs) do
    for _, rel in ipairs({
      ".system_generated/logs/transcript.jsonl",
      ".system_generated/logs/transcript_full.jsonl",
    }) do
      local path = vim.fs.joinpath(dir, id, rel)
      if vim.fn.filereadable(path) == 1 then
        return path
      end
    end
  end
  return nil
end

--- Decode each non-empty line of a JSONL transcript, skipping malformed lines safely.
---@param path string
---@return table[]
function M.parse_transcript(path)
  local steps = {}
  local raw = read_file(path)
  if not raw then
    return steps
  end
  for _, line in ipairs(vim.split(raw:gsub("\r\n", "\n"), "\n", { plain = true })) do
    if vim.trim(line) ~= "" then
      local ok, decoded = pcall(vim.json.decode, line)
      if ok and type(decoded) == "table" then
        table.insert(steps, decoded)
      end
    end
  end
  return steps
end

--- Extract the inner `<USER_REQUEST>` body and strip internal metadata XML blocks.
---@param content string
---@return string
local function clean_user_content(content)
  local extracted = content:match("<USER_REQUEST>%s*\n?(.-)\n?%s*</USER_REQUEST>")
  if extracted then
    return vim.trim(extracted)
  end
  local cleaned = content:gsub("<ADDITIONAL_METADATA>.-</ADDITIONAL_METADATA>", "")
  cleaned = cleaned:gsub("<USER_SETTINGS_CHANGE>.-</USER_SETTINGS_CHANGE>", "")
  return vim.trim(cleaned)
end

--- Split multi-line `text` and append each line to `lines`.
---@param lines string[]
---@param text string
local function append_text_lines(lines, text)
  for _, line in ipairs(vim.split(text:gsub("\r\n", "\n"), "\n", { plain = true })) do
    table.insert(lines, line)
  end
end

--- Render a conversation's metadata, token totals, and transcript steps as Markdown lines.
---@param conv table
---@return string[]
function M.format_conversation(conv)
  local title = (conv.title and conv.title ~= "") and conv.title or conv.id
  local transcript_path = M.find_transcript_path(conv.id)
  local steps = transcript_path and M.parse_transcript(transcript_path) or {}

  local total_in = 0
  local total_cache = 0
  local total_out = 0
  for _, step in ipairs(steps) do
    total_in = total_in + (tonumber(step.input_tokens) or 0)
    total_cache = total_cache + (tonumber(step.cache_read_tokens) or 0)
    total_out = total_out + (tonumber(step.output_tokens) or 0)
  end

  local lines = {
    "# " .. title,
    "",
    "- **ID**: `" .. tostring(conv.id or "") .. "`",
    "- **Modified**: " .. tostring(conv.modified or "unknown"),
    "- **Size**: " .. tostring(conv.size or "unknown"),
    "- **Status**: " .. tostring(conv.status or "unknown"),
    string.format("- **Tokens**: %d input (%d cache read), %d output", total_in, total_cache, total_out),
    "- **Transcript**: " .. (transcript_path and ("`" .. transcript_path .. "`") or "_not found on disk_"),
  }

  if not transcript_path then
    table.insert(lines, "")
    table.insert(lines, "_No transcript file found for this conversation._")
    return lines
  end

  if #steps == 0 then
    table.insert(lines, "")
    table.insert(lines, "_Transcript file is empty._")
    return lines
  end

  for _, step in ipairs(steps) do
    local stype = step.type or ""
    local source = step.source or ""
    local ts = step.created_at and tostring(step.created_at) or ""

    if stype == "USER_INPUT" or source == "USER_EXPLICIT" then
      table.insert(lines, "")
      table.insert(lines, ts ~= "" and ("## User (" .. ts .. ")") or "## User")
      table.insert(lines, "")
      local content = type(step.content) == "string" and clean_user_content(step.content) or ""
      if content ~= "" then
        append_text_lines(lines, content)
      end
    elseif stype == "PLANNER_RESPONSE" or source == "MODEL" then
      local meta = {}
      if step.model and step.model ~= "" then
        table.insert(meta, tostring(step.model))
      end
      if step.input_tokens or step.output_tokens then
        table.insert(
          meta,
          string.format(
            "in:%d out:%d",
            tonumber(step.input_tokens) or 0,
            tonumber(step.output_tokens) or 0
          )
        )
      end
      if ts ~= "" then
        table.insert(meta, ts)
      end
      table.insert(lines, "")
      table.insert(lines, #meta > 0 and ("## Assistant (" .. table.concat(meta, ", ") .. ")") or "## Assistant")

      if type(step.thinking) == "string" and vim.trim(step.thinking) ~= "" then
        table.insert(lines, "")
        table.insert(lines, "### Thinking")
        table.insert(lines, "")
        for _, tline in ipairs(vim.split(vim.trim(step.thinking):gsub("\r\n", "\n"), "\n", { plain = true })) do
          table.insert(lines, "> " .. tline)
        end
      end

      if type(step.content) == "string" and vim.trim(step.content) ~= "" then
        table.insert(lines, "")
        append_text_lines(lines, vim.trim(step.content))
      end
    elseif stype == "ERROR_MESSAGE" or (type(step.error) == "string" and step.error ~= "") then
      table.insert(lines, "")
      table.insert(lines, ts ~= "" and ("## Error (" .. ts .. ")") or "## Error")
      table.insert(lines, "")
      local err_text = (type(step.error) == "string" and step.error ~= "") and step.error or tostring(step.content or "")
      append_text_lines(lines, vim.trim(err_text))
    elseif type(step.content) == "string" and vim.trim(step.content) ~= "" then
      local heading = (stype ~= "" and stype) or (source ~= "" and source) or "Message"
      table.insert(lines, "")
      table.insert(lines, ts ~= "" and ("## " .. heading .. " (" .. ts .. ")") or ("## " .. heading))
      table.insert(lines, "")
      append_text_lines(lines, vim.trim(step.content))
    end
  end

  return lines
end

--- Open a read-only Markdown scratch split for `conv` (`q` to close).
---@param conv table
---@return integer
function M.open_viewer(conv)
  local lines = M.format_conversation(conv)

  vim.cmd("botright split")
  local win = vim.api.nvim_get_current_win()
  local scratch = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(win, scratch)
  vim.api.nvim_buf_set_lines(scratch, 0, -1, false, lines)

  vim.bo[scratch].buftype = "nofile"
  vim.bo[scratch].bufhidden = "wipe"
  vim.bo[scratch].swapfile = false
  vim.bo[scratch].filetype = "markdown"
  vim.bo[scratch].modifiable = false
  vim.wo[win].wrap = true

  vim.keymap.set("n", "q", "<cmd>close<cr>", {
    buffer = scratch,
    silent = true,
    noremap = true,
    desc = "Close Antigravity history viewer",
  })

  return scratch
end

--- Present `conversations` in `Snacks.picker` with live Markdown preview,
--- falling back to `vim.ui.select` when Snacks is not installed.
---@param conversations table[]
function M.pick(conversations)
  local snacks = _G.Snacks
  if not (snacks and snacks.picker and snacks.picker.pick) then
    local ok, mod = pcall(require, "snacks")
    if ok and mod and mod.picker and mod.picker.pick then
      snacks = mod
    else
      snacks = nil
    end
  end

  if snacks then
    local items = {}
    for _, conv in ipairs(conversations) do
      table.insert(items, {
        text = string.format("%s %s %s %s", conv.modified, conv.status, conv.title, conv.id),
        conv = conv,
      })
    end

    return snacks.picker.pick({
      title = "Antigravity Conversations",
      items = items,
      format = function(item)
        local c = item.conv
        return {
          { c.modified .. " ", "Comment" },
          { "[" .. c.status .. "] ", "DiagnosticInfo" },
          { c.size .. " ", "Comment" },
          { c.title ~= "" and c.title or c.id },
        }
      end,
      preview = function(ctx)
        local c = ctx.item.conv
        ctx.preview:reset()
        ctx.preview:set_title(c.title ~= "" and c.title or c.id)
        ctx.preview:set_lines(M.format_conversation(c))
        ctx.preview:highlight({ ft = "markdown" })
      end,
      confirm = function(picker, item)
        picker:close()
        if item and item.conv then
          vim.schedule(function()
            M.open_viewer(item.conv)
          end)
        end
      end,
    })
  end

  vim.ui.select(conversations, {
    prompt = "Antigravity Conversations",
    format_item = function(c)
      return string.format("%s [%s] %s %s", c.modified, c.status, c.size, c.title ~= "" and c.title or c.id)
    end,
  }, function(choice)
    if choice then
      M.open_viewer(choice)
    end
  end)
end

--- Fetch saved conversations asynchronously via `agy conversations list`.
---@param callback fun(convs: table[]|nil, err: string|nil)
function M.list(callback)
  local cfg = config.get()
  local hist_cfg = cfg.history or {}
  local argv = {
    cfg.backend.cmd,
    "conversations",
    "list",
    "--sort",
    tostring(hist_cfg.sort or "age"),
    "--limit",
    tostring(hist_cfg.limit or 50),
  }

  vim.system(argv, {
    stdin = "",
    text = true,
    timeout = cfg.backend.timeout_ms,
  }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        local err = (res.stderr and res.stderr ~= "") and res.stderr or ("exit code " .. tostring(res.code))
        callback(nil, err)
        return
      end
      callback(M.parse_list_output(res.stdout), nil)
    end)
  end)
end

--- Entry point for `:AntigravityHistory`: notify if empty, open directly if one,
--- or open the picker if multiple conversations exist.
function M.open()
  M.list(function(convs, err)
    if err then
      vim.notify("Failed to list agy conversations: " .. tostring(err), vim.log.levels.WARN, {
        title = "antigravity.nvim",
      })
      return
    end
    if not convs or #convs == 0 then
      vim.notify("No saved agy conversations found", vim.log.levels.INFO, {
        title = "antigravity.nvim",
      })
      return
    end
    if #convs == 1 then
      M.open_viewer(convs[1])
      return
    end
    M.pick(convs)
  end)
end

return M
