--- Inline completion orchestrator shared by standalone ghost mode and `blink.cmp`.
--- Manages the LRU cache, debounce/cooldown timer, in-flight cancellation, type-ahead
--- reuse, notifications, spinner/thinking feedback, and session statistics.

local config = require("antigravity.config")
local Cache = require("antigravity.cache")
local summary = require("antigravity.summary")
local context = require("antigravity.context")
local backend = require("antigravity.backend")
local ghost = require("antigravity.ghost")
local spinner = require("antigravity.spinner")
local thinking = require("antigravity.thinking")
local treesitter = require("antigravity.treesitter")

local M = {}

local cache = Cache.new(config.get().completion.cache_size)
local in_flight = nil
local timer = nil
local request_id = 0
local last_auto_ms = 0
-- Guards against re-triggering `TextChangedI` when `accept()` mutates the buffer.
local suppress_next_trigger = false
local enabled = config.get().completion.enabled
local last_edit_row = nil
local last_edit_len = nil

-- Cumulative session counters reported by `:AntigravityStats`.
local stats = {
  requests = 0,
  cache_hits = 0,
  typeahead_hits = 0,
  cancelled = 0,
  errors = 0,
  approx_prompt_tokens = 0,
  approx_output_tokens = 0,
}

--- Stop and close the active auto-trigger debounce timer if any.
local function stop_timer()
  if timer then
    pcall(function()
      timer:stop()
      timer:close()
    end)
    timer = nil
  end
end

--- Advance `request_id` and cancel any currently running standalone request.
local function cancel_in_flight()
  request_id = request_id + 1
  if in_flight then
    local job = in_flight
    in_flight = nil
    job.cancel()
  end
end

--- Return true if `bufnr` is a valid, modifiable normal buffer allowed by `filetypes`.
---@param bufnr integer
---@return boolean
local function is_buffer_allowed(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  if vim.bo[bufnr].buftype ~= "" then
    return false
  end
  if not vim.bo[bufnr].modifiable then
    return false
  end
  local ft = vim.bo[bufnr].filetype or ""
  local allowed = config.get().completion.filetypes
  if type(allowed) ~= "table" then
    return true
  end
  if allowed[ft] ~= nil then
    return allowed[ft] == true
  end
  return allowed["*"] ~= false
end

--- Return true when inline completions are enabled.
---@return boolean
function M.is_enabled()
  return enabled == true
end

--- Enable inline completions.
function M.enable()
  enabled = true
end

--- Disable inline completions and clear all pending timers, jobs, and overlays.
function M.disable()
  enabled = false
  stop_timer()
  cancel_in_flight()
  spinner.stop()
  thinking.clear()
  ghost.clear()
end

--- Toggle inline completions on or off and return the new enabled state.
---@return boolean
function M.toggle()
  if enabled then
    M.disable()
  else
    M.enable()
  end
  return enabled
end

--- Accept the full standalone ghost suggestion while suppressing `TextChangedI` re-triggers.
---@return boolean
function M.accept()
  if not ghost.has_suggestion() then
    return false
  end
  suppress_next_trigger = true
  local ok = ghost.accept()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local line = vim.api.nvim_get_current_line()
  last_edit_row = cursor[1] - 1
  last_edit_len = #line
  vim.schedule(function()
    suppress_next_trigger = false
  end)
  return ok
end

--- Accept only the next word-sized chunk of the standalone ghost suggestion.
---@return boolean
function M.accept_word()
  if not ghost.has_suggestion() then
    return false
  end
  suppress_next_trigger = true
  local ok = ghost.accept_word()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local line = vim.api.nvim_get_current_line()
  last_edit_row = cursor[1] - 1
  last_edit_len = #line
  vim.schedule(function()
    suppress_next_trigger = false
  end)
  return ok
end

--- Cancel timers/requests and clear spinner, thinking lines, and ghost text.
function M.dismiss()
  stop_timer()
  cancel_in_flight()
  spinner.stop()
  thinking.clear()
  ghost.clear()
end

--- Shared async completion pipeline used by both `M.trigger()` and `antigravity.blink`.
--- Handles allowlist checks, LRU caching, optional `cache_only` mode, notifications,
--- spinner/thinking UI, response cleaning, and session stats.
--- Returns a handle with an idempotent `cancel()` method when a backend call is launched.
---@param opts? { bufnr?: integer, cursor?: integer[], manual?: boolean, cache_only?: boolean }
---@param callback fun(text: string|nil, ctx: table|nil, err: string|nil)
---@return { cancel: fun() }|nil
function M.request(opts, callback)
  opts = opts or {}
  local cfg = config.get().completion
  local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()

  if not M.is_enabled() then
    if opts.manual then
      vim.notify("antigravity.nvim completions are disabled (:AntigravityToggle)", vim.log.levels.INFO, {
        title = "antigravity.nvim",
      })
    end
    callback(nil, nil, nil)
    return nil
  end

  if not is_buffer_allowed(bufnr) then
    if opts.manual and cfg.notify then
      vim.notify("Skipped completion for this buffer/filetype", vim.log.levels.INFO, {
        title = "antigravity.nvim",
      })
    end
    callback(nil, nil, nil)
    return nil
  end

  local cursor = opts.cursor or vim.api.nvim_win_get_cursor(0)
  local ctx = context.extract(bufnr, cursor)

  local cached = cache:get(ctx.cache_key)
  if cached ~= nil then
    stats.cache_hits = stats.cache_hits + 1
    if opts.manual and cfg.notify then
      vim.notify("Suggestion loaded from cache (0 tokens)", vim.log.levels.INFO, {
        title = "antigravity.nvim",
      })
    end
    callback(cached, ctx, nil)
    return nil
  end

  if opts.cache_only then
    callback(nil, ctx, nil)
    return nil
  end

  local proj_summary = summary.get(bufnr)
  local prompt, prompt_tokens = context.build_prompt(ctx, proj_summary)

  stats.requests = stats.requests + 1
  stats.approx_prompt_tokens = stats.approx_prompt_tokens + prompt_tokens
  if not opts.manual then
    last_auto_ms = vim.uv.now()
  end

  if cfg.notify then
    vim.notify(
      string.format("Requesting %s (~%d prompt tokens)...", config.get().backend.cmd, prompt_tokens),
      vim.log.levels.INFO,
      { title = "antigravity.nvim" }
    )
  end

  local cancelled = false
  local finished = false
  thinking.clear()
  local spin_id = spinner.start(bufnr, ctx.row)
  local job = backend.complete(prompt, { cwd = ctx.root }, function(stdout, err, meta)
    vim.schedule(function()
      if cancelled then
        return
      end
      finished = true
      spinner.stop(spin_id)

      if meta and meta.thinking and vim.trim(meta.thinking) ~= "" and vim.api.nvim_get_current_buf() == bufnr then
        thinking.show(bufnr, ctx.row, meta.thinking)
      end

      if err then
        stats.errors = stats.errors + 1
        if opts.manual then
          vim.notify("Completion error: " .. tostring(err), vim.log.levels.WARN, {
            title = "antigravity.nvim",
          })
        end
        callback(nil, ctx, err)
        return
      end

      local cleaned = backend.clean_completion(stdout, ctx, cfg.max_completion_lines)
      if cleaned and cleaned ~= "" then
        cache:set(ctx.cache_key, cleaned)
        stats.approx_output_tokens = stats.approx_output_tokens + math.ceil(#cleaned / 4)
        callback(cleaned, ctx, nil)
        return
      end

      if opts.manual and cfg.notify then
        vim.notify("No suggestion returned", vim.log.levels.INFO, {
          title = "antigravity.nvim",
        })
      end
      callback(nil, ctx, nil)
    end)
  end)

  return {
    cancel = function()
      if cancelled or finished then
        return
      end
      cancelled = true
      stats.cancelled = stats.cancelled + 1
      spinner.stop(spin_id)
      job.cancel()
    end,
  }
end

--- Trigger a completion request for standalone ghost-text mode.
--- Discards stale results if the buffer, changedtick, or cursor changed while waiting.
---@param opts? { manual?: boolean, force?: boolean }
function M.trigger(opts)
  opts = opts or {}
  local bufnr = vim.api.nvim_get_current_buf()

  stop_timer()
  cancel_in_flight()

  local my_id = request_id
  local expected_tick = vim.api.nvim_buf_get_changedtick(bufnr)
  local cursor = vim.api.nvim_win_get_cursor(0)

  in_flight = M.request({
    bufnr = bufnr,
    cursor = cursor,
    manual = opts.manual,
  }, function(cleaned, ctx, err)
    if my_id ~= request_id then
      return
    end
    in_flight = nil

    if err or not cleaned or not ctx then
      return
    end

    if not opts.force then
      if vim.api.nvim_get_current_buf() ~= bufnr then
        return
      end
      if vim.api.nvim_buf_get_changedtick(bufnr) ~= expected_tick then
        return
      end
      local cur = vim.api.nvim_win_get_cursor(0)
      if cur[1] - 1 ~= ctx.row or cur[2] ~= ctx.col then
        return
      end
    end

    ghost.show(bufnr, ctx.row, ctx.col, cleaned)
  end)
end

--- Return a snapshot copy of session counters including current LRU cache size.
---@return table
function M.get_stats()
  local copy = vim.deepcopy(stats)
  copy.cache_entries = cache:size()
  return copy
end

--- Reset timers, in-flight jobs, UI overlays, LRU cache, and session stats.
function M.reset_state()
  stop_timer()
  cancel_in_flight()
  spinner.stop()
  thinking.clear()
  ghost.clear()
  cache:clear()
  last_auto_ms = 0
  suppress_next_trigger = false
  last_edit_row = nil
  last_edit_len = nil
  stats = {
    requests = 0,
    cache_hits = 0,
    typeahead_hits = 0,
    cancelled = 0,
    errors = 0,
    approx_prompt_tokens = 0,
    approx_output_tokens = 0,
  }
end

--- Handle `TextChangedI`: trim matching type-ahead ghost text locally, cancel stale
--- requests, and optionally schedule a debounced/cooled-down auto-trigger.
---@param bufnr integer
function M.on_text_changed_i(bufnr)
  if suppress_next_trigger then
    suppress_next_trigger = false
    return
  end

  if ghost.try_typeahead(bufnr) then
    stats.typeahead_hits = stats.typeahead_hits + 1
    local cursor = vim.api.nvim_win_get_cursor(0)
    last_edit_row = cursor[1] - 1
    last_edit_len = #(vim.api.nvim_get_current_line())
    return
  end

  stop_timer()
  cancel_in_flight()

  local cursor = vim.api.nvim_win_get_cursor(0)
  local row = cursor[1] - 1
  local line_len = #(vim.api.nvim_get_current_line())
  local shrank = (last_edit_row == row and last_edit_len ~= nil and line_len < last_edit_len)
  last_edit_row = row
  last_edit_len = line_len

  local cfg = config.get().completion
  if not cfg.auto_trigger or not M.is_enabled() then
    return
  end
  if not is_buffer_allowed(bufnr) then
    return
  end
  if vim.fn.pumvisible() == 1 then
    return
  end
  if shrank then
    return
  end

  if cfg.treesitter and cfg.treesitter.enabled and (cfg.treesitter.skip_in_comments or cfg.treesitter.skip_in_strings) then
    local flags = treesitter.cursor_flags(bufnr, row, cursor[2])
    if (cfg.treesitter.skip_in_comments and flags.in_comment) or (cfg.treesitter.skip_in_strings and flags.in_string) then
      return
    end
  end

  local now = vim.uv.now()
  local elapsed = now - last_auto_ms
  local delay = math.max(cfg.debounce_ms, cfg.cooldown_ms - elapsed)

  local new_timer = vim.uv.new_timer()
  if not new_timer then
    return
  end
  timer = new_timer
  new_timer:start(delay, 0, function()
    stop_timer()
    vim.schedule(function()
      if vim.fn.mode():sub(1, 1) == "i" then
        M.trigger({ manual = false })
      end
    end)
  end)
end

--- Register completion autocmds and standalone Insert-mode keymaps from `config`.
function M.setup()
  local opts = config.get()
  enabled = opts.completion.enabled
  cache = Cache.new(opts.completion.cache_size)

  local group = vim.api.nvim_create_augroup("AntigravityCompletion", { clear = true })

  vim.api.nvim_create_autocmd("TextChangedI", {
    group = group,
    callback = function(args)
      M.on_text_changed_i(args.buf)
    end,
  })

  vim.api.nvim_create_autocmd("CursorMovedI", {
    group = group,
    callback = function()
      if suppress_next_trigger then
        return
      end
      local st = ghost.get_state()
      if not st then
        return
      end
      local cur = vim.api.nvim_win_get_cursor(0)
      if cur[1] - 1 ~= st.row or cur[2] ~= st.col then
        stop_timer()
        cancel_in_flight()
        ghost.clear()
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "InsertLeave", "BufLeave" }, {
    group = group,
    callback = function()
      stop_timer()
      cancel_in_flight()
      ghost.clear()
      last_edit_row = nil
      last_edit_len = nil
    end,
  })

  local km = opts.keymaps or {}
  if km.trigger then
    local trigger_cb = function()
      M.trigger({ manual = true })
    end
    vim.keymap.set("i", km.trigger, trigger_cb, {
      silent = true,
      noremap = true,
      desc = "Antigravity: Trigger inline completion",
    })
    -- Also bind `<C-@>` because many Linux terminals emit NUL for Ctrl+Space.
    if km.trigger == "<C-Space>" then
      vim.keymap.set("i", "<C-@>", trigger_cb, {
        silent = true,
        noremap = true,
        desc = "Antigravity: Trigger inline completion",
      })
    end
  end

  -- Defer buffer mutations with `vim.schedule` inside `expr = true` keymaps to avoid E565 textlock.
  if km.accept then
    vim.keymap.set("i", km.accept, function()
      if ghost.has_suggestion(0) then
        vim.schedule(function()
          M.accept()
        end)
        return ""
      end
      return km.accept
    end, { expr = true, replace_keycodes = true, silent = true, noremap = true, desc = "Antigravity: Accept completion" })
  end

  if km.accept_word then
    vim.keymap.set("i", km.accept_word, function()
      if ghost.has_suggestion(0) then
        vim.schedule(function()
          M.accept_word()
        end)
        return ""
      end
      return km.accept_word
    end, {
      expr = true,
      replace_keycodes = true,
      silent = true,
      noremap = true,
      desc = "Antigravity: Accept next word",
    })
  end

  if km.dismiss then
    vim.keymap.set("i", km.dismiss, function()
      if ghost.has_suggestion(0) then
        M.dismiss()
        return ""
      end
      return km.dismiss
    end, {
      expr = true,
      replace_keycodes = true,
      silent = true,
      noremap = true,
      desc = "Antigravity: Dismiss completion",
    })
  end
end

return M
