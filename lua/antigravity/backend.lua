local config = require("antigravity.config")
local history = require("antigravity.history")

local M = {}

---@param raw? string
---@param ctx? table
---@param max_lines? integer
---@return string|nil
function M.clean_completion(raw, ctx, max_lines)
  if not raw or raw == "" then
    return nil
  end

  local text = raw:gsub("\r\n", "\n")

  local fenced = text:match("^%s*```[^\n]*\n(.-)\n```%s*$")
  if fenced then
    text = fenced
  end

  if vim.trim(text) == "NO_COMPLETION" then
    return nil
  end

  text = text:gsub("<CURSOR>", "")

  local lines = vim.split(text, "\n", { plain = true })
  while #lines > 0 and vim.trim(lines[#lines]) == "" do
    table.remove(lines)
  end
  if #lines == 0 then
    return nil
  end

  text = table.concat(lines, "\n")

  if ctx and ctx.line_before and ctx.line_before ~= "" then
    local lb = ctx.line_before
    if text:sub(1, #lb) == lb then
      text = text:sub(#lb + 1)
    else
      local trimmed_lb = lb:match("^%s*(.-)$")
      if trimmed_lb and trimmed_lb ~= "" and text:sub(1, #trimmed_lb) == trimmed_lb then
        text = text:sub(#trimmed_lb + 1)
      end
    end
  end

  lines = vim.split(text, "\n", { plain = true })
  if max_lines and max_lines > 0 and #lines > max_lines then
    local capped = {}
    for i = 1, max_lines do
      capped[i] = lines[i]
    end
    lines = capped
  end

  while #lines > 0 and vim.trim(lines[#lines]) == "" do
    table.remove(lines)
  end

  local result = table.concat(lines, "\n")
  if vim.trim(result) == "" then
    return nil
  end

  return result
end

---@param conversation_id string
---@return string|nil
function M.extract_thinking_from_transcript(conversation_id)
  if not conversation_id or conversation_id == "" then
    return nil
  end
  local path = history.find_transcript_path(conversation_id)
  if not path then
    return nil
  end
  local steps = history.parse_transcript(path)
  for i = #steps, 1, -1 do
    local t = steps[i].thinking
    if type(t) == "string" and vim.trim(t) ~= "" then
      return vim.trim(t)
    end
  end
  return nil
end

---@param stdout? string
---@return string text
---@return { thinking?: string|nil, conversation_id?: string|nil, usage?: table|nil, status?: string|nil } meta
function M.parse_response(stdout)
  local trimmed = vim.trim(stdout or "")
  if trimmed ~= "" then
    local ok, decoded = pcall(vim.json.decode, trimmed)
    if ok and type(decoded) == "table" and (decoded.response ~= nil or decoded.conversation_id ~= nil or decoded.status ~= nil) then
      local text = type(decoded.response) == "string" and decoded.response or ""
      local thinking = (type(decoded.thinking) == "string" and vim.trim(decoded.thinking) ~= "")
          and vim.trim(decoded.thinking)
        or nil
      if not thinking and type(decoded.conversation_id) == "string" then
        thinking = M.extract_thinking_from_transcript(decoded.conversation_id)
      end
      return text, {
        thinking = thinking,
        conversation_id = decoded.conversation_id,
        usage = decoded.usage,
        status = decoded.status,
      }
    end
  end
  return stdout or "", {}
end

---@param prompt string
---@param opts? { cwd?: string, raw?: boolean }
---@param on_done fun(stdout: string|nil, err: string|nil, meta?: table)
---@return { cancel: fun() }
function M.complete(prompt, opts, on_done)
  opts = opts or {}
  local cfg = config.get().backend
  local timeout_s = math.max(1, math.floor((cfg.timeout_ms or 15000) / 1000))

  local argv = {
    cfg.cmd,
    "--output-format",
    "json",
    "--disable-slash-commands",
    "--print-timeout",
    tostring(timeout_s) .. "s",
  }

  if cfg.model and cfg.model ~= "" then
    table.insert(argv, "--model")
    table.insert(argv, cfg.model)
  end
  if cfg.effort and cfg.effort ~= "" then
    table.insert(argv, "--effort")
    table.insert(argv, cfg.effort)
  end
  if type(cfg.extra_args) == "table" then
    for _, arg in ipairs(cfg.extra_args) do
      table.insert(argv, arg)
    end
  end
  table.insert(argv, "-p=" .. prompt)

  local cancelled = false
  local obj = vim.system(argv, {
    stdin = "",
    text = true,
    cwd = opts.cwd,
    timeout = cfg.timeout_ms,
  }, function(res)
    if cancelled then
      return
    end
    vim.schedule(function()
      if cancelled then
        return
      end
      if res.code == 0 then
        local text, meta = M.parse_response(res.stdout)
        on_done(text, nil, meta)
      else
        local _, meta = M.parse_response(res.stdout)
        local err = (res.stderr and res.stderr ~= "") and res.stderr or ("exit code " .. tostring(res.code))
        on_done(nil, err, meta)
      end
    end)
  end)

  return {
    cancel = function()
      cancelled = true
      pcall(function()
        obj:kill(15)
      end)
    end,
  }
end

return M
