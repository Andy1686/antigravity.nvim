--- `blink.cmp` source adapter (compatible with v1 and v2).
--- Reuses `antigravity.completion.request()` so blink completions share the same
--- Treesitter context, cached project summary, LRU cache, spinner, and stats.

local completion = require("antigravity.completion")

---@class antigravity.BlinkSource
---@field opts { manual_only: boolean, max_label_len: integer, kind_icon: string }
local source = {}
source.__index = source

--- Create a new source instance for `blink.cmp`.
---@param opts? table
---@param _provider_config? table
---@return antigravity.BlinkSource
function source.new(opts, _provider_config)
  local merged = vim.tbl_deep_extend("force", {
    manual_only = true,
    max_label_len = 50,
    kind_icon = "󰚩",
  }, opts or {})

  return setmetatable({
    opts = merged,
  }, source)
end

--- Report whether inline completions are currently enabled (`:AntigravityToggle`).
---@return boolean
function source:enabled()
  return completion.is_enabled()
end

--- Trim and ellipsis-truncate the first line for the completion menu label.
---@param text string
---@param max_len integer
---@return string
local function make_label(text, max_len)
  local trimmed = vim.trim(text)
  if #trimmed > max_len then
    return trimmed:sub(1, math.max(1, max_len - 3)) .. "..."
  end
  return trimmed
end

--- Fetch completions for `blink.cmp`.
--- When `manual_only` is true (default), non-manual triggers only check the 0-token cache.
--- Returns a cancellation callback when an async `agy` process is started.
---@param ctx table
---@param callback fun(response: table)
---@return (fun(): nil)|nil
function source:get_completions(ctx, callback)
  local is_manual = (ctx and ctx.trigger and ctx.trigger.kind == "manual") == true
  local cache_only = (self.opts.manual_only ~= false) and not is_manual
  local bufnr = (ctx and ctx.bufnr) or vim.api.nvim_get_current_buf()
  local cursor = (ctx and ctx.cursor) or vim.api.nvim_win_get_cursor(0)

  local handle = completion.request({
    bufnr = bufnr,
    cursor = cursor,
    manual = is_manual,
    cache_only = cache_only,
  }, function(text, ag_ctx, err)
    if err or not text or text == "" then
      -- Mark incomplete so blink.cmp re-queries when the user later triggers manually.
      callback({
        items = {},
        is_incomplete_forward = true,
        is_incomplete_backward = true,
      })
      return
    end

    -- Prepend the typed keyword prefix so blink.cmp's fuzzy matcher keeps the item.
    local row = cursor[1] - 1
    local col = cursor[2]
    local line = (ctx and ctx.line) or vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
    local kw_start = math.max(0, math.min(((ctx and ctx.bounds and ctx.bounds.start_col) or (col + 1)) - 1, col))
    local kw_prefix = line:sub(kw_start + 1, col)
    local full_text = kw_prefix .. text
    local first_line = vim.split(full_text, "\n", { plain = true })[1] or full_text
    local text_first_line = vim.split(text, "\n", { plain = true })[1] or text
    local filetype = (ag_ctx and ag_ctx.filetype) or vim.bo[bufnr].filetype or ""

    local item = {
      label = make_label(first_line, self.opts.max_label_len),
      filterText = kw_prefix .. text_first_line,
      kind = vim.lsp.protocol.CompletionItemKind.Text,
      kind_icon = self.opts.kind_icon,
      -- Use PlainText so literal `$` or `{}` in generated code is not parsed as snippets.
      insertTextFormat = vim.lsp.protocol.InsertTextFormat.PlainText,
      textEdit = {
        newText = full_text,
        range = {
          start = { line = row, character = kw_start },
          ["end"] = { line = row, character = col },
        },
      },
      documentation = {
        kind = "markdown",
        value = "```" .. (filetype ~= "" and filetype or "text") .. "\n" .. full_text .. "\n```",
      },
    }

    callback({
      items = { item },
      is_incomplete_forward = false,
      is_incomplete_backward = false,
    })
  end)

  if handle then
    return function()
      handle.cancel()
    end
  end
  return nil
end

return source
