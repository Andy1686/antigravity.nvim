--- Interactive selection and whole-file prompting (`<leader>ia` / `:AntigravityAsk`).
--- Opens an interactive `agy` terminal in a right-hand vertical split seeded with the
--- user's prompt, file link, optional LSP diagnostics, Treesitter scope, and unsaved-buffer note.

local config = require("antigravity.config")
local summary = require("antigravity.summary")
local treesitter = require("antigravity.treesitter")

local M = {}

local SEVERITY_NAMES = {
  [vim.diagnostic.severity.ERROR] = "ERROR",
  [vim.diagnostic.severity.WARN] = "WARN",
  [vim.diagnostic.severity.INFO] = "INFO",
  [vim.diagnostic.severity.HINT] = "HINT",
}

--- Collect and format LSP diagnostics overlapping `[start_line, end_line]` (1-indexed).
--- Sorted deterministically and capped at 12 entries / 1200 chars to stay lean.
---@param bufnr integer
---@param start_line integer 1-indexed
---@param end_line integer 1-indexed
---@return string[]
local function collect_diagnostics(bufnr, start_line, end_line)
  local ok, diags = pcall(vim.diagnostic.get, bufnr)
  if not ok or type(diags) ~= "table" or #diags == 0 then
    return {}
  end

  local s0 = math.max(0, start_line - 1)
  local e0 = math.max(s0, end_line - 1)
  local filtered = {}
  for _, d in ipairs(diags) do
    local dl1 = d.lnum or 0
    local dl2 = d.end_lnum or dl1
    if dl2 >= s0 and dl1 <= e0 then
      table.insert(filtered, d)
    end
  end
  if #filtered == 0 then
    return {}
  end

  table.sort(filtered, function(a, b)
    if (a.lnum or 0) ~= (b.lnum or 0) then
      return (a.lnum or 0) < (b.lnum or 0)
    end
    if (a.col or 0) ~= (b.col or 0) then
      return (a.col or 0) < (b.col or 0)
    end
    return (a.severity or 99) < (b.severity or 99)
  end)

  local out = {}
  local total_chars = 0
  for _, d in ipairs(filtered) do
    if #out >= 12 then
      break
    end
    local sev = SEVERITY_NAMES[d.severity] or "DIAG"
    local src = (d.source and d.source ~= "") and (" (" .. tostring(d.source) .. ")") or ""
    local msg = vim.trim(tostring(d.message or ""):gsub("%s+", " "))
    local line = string.format("- [%s] line %d%s: %s", sev, (d.lnum or 0) + 1, src, msg)
    if total_chars + #line > 1200 then
      break
    end
    table.insert(out, line)
    total_chars = total_chars + #line + 1
  end
  return out
end

--- Return `abs_path` relative to `root` when inside it, else its basename or `"[No Name]"`.
---@param abs_path string
---@param root string
---@return string
local function relative_path(abs_path, root)
  if not abs_path or abs_path == "" then
    return "[No Name]"
  end
  local norm_path = vim.fs.normalize(abs_path)
  local norm_root = vim.fs.normalize(root)
  if norm_root ~= "" and norm_path:sub(1, #norm_root + 1) == (norm_root .. "/") then
    return norm_path:sub(#norm_root + 2)
  end
  return vim.fs.basename(abs_path)
end

--- Build a selection context table enriched with modified flag, diagnostics, and scope.
---@param bufnr integer
---@param start_line integer
---@param end_line integer
---@param lines string[]
---@return table
local function build_selection(bufnr, start_line, end_line, lines)
  local ask_cfg = config.get().ask or {}
  local root = summary.get_root(bufnr)
  local abs_path = vim.api.nvim_buf_get_name(bufnr)
  local modified = vim.bo[bufnr].modified == true

  local diagnostics = {}
  if ask_cfg.include_diagnostics ~= false then
    diagnostics = collect_diagnostics(bufnr, start_line, end_line)
  end

  local scopes = {}
  if ask_cfg.include_scope ~= false then
    local first_line = vim.api.nvim_buf_get_lines(bufnr, math.max(0, start_line - 1), start_line, false)[1] or ""
    local first_col = (first_line:find("%S") or 1) - 1
    scopes = treesitter.get_enclosing_scopes(bufnr, math.max(0, start_line - 1), first_col, {
      max_scope_depth = 4,
      max_scope_chars = 300,
    })
  end

  return {
    bufnr = bufnr,
    root = root,
    abs_path = abs_path,
    rel_path = relative_path(abs_path, root),
    filetype = vim.bo[bufnr].filetype or "",
    start_line = start_line,
    end_line = end_line,
    text = table.concat(lines, "\n"),
    modified = modified,
    diagnostics = diagnostics,
    scopes = scopes,
  }
end

--- Format a human-readable line or line-range label (`"line 5"` or `"lines 2-8"`).
---@param sel table
---@return string
local function format_line_ref(sel)
  if sel.start_line == sel.end_line then
    return "line " .. tostring(sel.start_line)
  end
  return string.format("lines %d-%d", sel.start_line, sel.end_line)
end

--- Capture the live Visual selection before exiting Visual mode (using `getpos("v")`
--- and `vim.fn.getregion`, with a linewise fallback for non-visual calls).
---@return table
function M.get_visual_selection()
  local bufnr = vim.api.nvim_get_current_buf()
  local mode = vim.fn.mode()
  local p1 = vim.fn.getpos("v")
  local p2 = vim.fn.getpos(".")
  local start_line = math.min(p1[2], p2[2])
  local end_line = math.max(p1[2], p2[2])

  local lines = {}
  if mode == "v" or mode == "V" or mode == "\22" then
    local ok, region = pcall(vim.fn.getregion, p1, p2, { type = mode })
    if ok and type(region) == "table" then
      lines = region
    end
  end
  if #lines == 0 then
    lines = vim.api.nvim_buf_get_lines(bufnr, start_line - 1, end_line, false)
  end

  return build_selection(bufnr, start_line, end_line, lines)
end

--- Build a line-range selection from 1-indexed `[line1, line2]` in `bufnr`.
---@param bufnr? integer
---@param line1 integer
---@param line2 integer
---@return table
function M.get_range_selection(bufnr, line1, line2)
  bufnr = (bufnr and bufnr ~= 0) and bufnr or vim.api.nvim_get_current_buf()
  local s = math.max(1, math.min(line1, line2))
  local e = math.max(s, math.max(line1, line2))
  local lines = vim.api.nvim_buf_get_lines(bufnr, s - 1, e, false)
  return build_selection(bufnr, s, e, lines)
end

--- Build a whole-file context for `bufnr`.
--- For named files, sets `text = nil` so only the file link (and file-wide diagnostics)
--- are sent; unnamed buffers still include their text since they have no disk path.
---@param bufnr? integer
---@return table
function M.get_file_selection(bufnr)
  bufnr = (bufnr and bufnr ~= 0) and bufnr or vim.api.nvim_get_current_buf()
  local ask_cfg = config.get().ask or {}
  local root = summary.get_root(bufnr)
  local abs_path = vim.api.nvim_buf_get_name(bufnr)
  local modified = vim.bo[bufnr].modified == true

  local diagnostics = {}
  if ask_cfg.include_diagnostics ~= false then
    diagnostics = collect_diagnostics(bufnr, 1, math.max(1, vim.api.nvim_buf_line_count(bufnr)))
  end

  local text = nil
  if not abs_path or abs_path == "" then
    text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
  end

  return {
    bufnr = bufnr,
    root = root,
    abs_path = abs_path,
    rel_path = relative_path(abs_path, root),
    filetype = vim.bo[bufnr].filetype or "",
    whole_file = true,
    text = text,
    modified = modified,
    diagnostics = diagnostics,
    scopes = {},
  }
end

--- Assemble the interactive prompt from user input and selection/file metadata.
---@param user_input string
---@param sel table
---@return string
function M.build_prompt(user_input, sel)
  local file_link
  if sel.whole_file then
    if sel.abs_path and sel.abs_path ~= "" then
      file_link = string.format("File: @%s (full path: `%s`)", sel.rel_path, sel.abs_path)
      if sel.modified then
        file_link = file_link .. " [unsaved buffer changes in Neovim — disk file may differ]"
      end
    else
      file_link = "File: [No Name]"
    end
  else
    local line_ref = format_line_ref(sel)
    if sel.abs_path and sel.abs_path ~= "" then
      file_link = string.format("File: @%s (%s, full path: `%s`)", sel.rel_path, line_ref, sel.abs_path)
      if sel.modified then
        file_link = file_link .. " [unsaved buffer changes in Neovim — disk file may differ]"
      end
    else
      file_link = string.format("File: [No Name] (%s)", line_ref)
    end
  end

  local parts = {
    vim.trim(user_input),
    "",
    file_link,
  }

  if sel.scopes and #sel.scopes > 0 then
    table.insert(parts, "Scope: " .. table.concat(sel.scopes, " > "))
  end

  if sel.diagnostics and #sel.diagnostics > 0 then
    table.insert(parts, "")
    table.insert(parts, "Diagnostics:")
    for _, d in ipairs(sel.diagnostics) do
      table.insert(parts, d)
    end
  end

  if sel.text ~= nil then
    local ft = sel.filetype or ""
    table.insert(parts, "")
    table.insert(parts, "```" .. ft)
    table.insert(parts, sel.text)
    table.insert(parts, "```")
  end

  return table.concat(parts, "\n")
end

--- Build the `agy` CLI argv using `--prompt-interactive=<prompt>` as the final flag.
---@param full_prompt string
---@return string[]
function M.build_argv(full_prompt)
  local cfg = config.get()
  local ask_cfg = cfg.ask or {}
  local argv = { cfg.backend.cmd }

  if ask_cfg.model and ask_cfg.model ~= "" then
    table.insert(argv, "--model")
    table.insert(argv, ask_cfg.model)
  end
  if ask_cfg.effort and ask_cfg.effort ~= "" then
    table.insert(argv, "--effort")
    table.insert(argv, ask_cfg.effort)
  end
  if type(ask_cfg.extra_args) == "table" then
    for _, arg in ipairs(ask_cfg.extra_args) do
      table.insert(argv, arg)
    end
  end

  table.insert(argv, "--prompt-interactive=" .. full_prompt)
  return argv
end

--- Open an interactive `agy` terminal in a right vertical split (`botright vsplit`).
--- Optionally closes on exit code 0 and runs `checktime` to reload disk edits.
---@param full_prompt string
---@param root string
---@return { win: integer, buf: integer, job: integer }
function M.open_split(full_prompt, root)
  local ask_cfg = config.get().ask or {}

  vim.cmd("botright vsplit")
  local win = vim.api.nvim_get_current_win()

  if type(ask_cfg.split_width) == "number" and ask_cfg.split_width > 0 then
    local width = ask_cfg.split_width < 1 and math.floor(vim.o.columns * ask_cfg.split_width)
      or math.floor(ask_cfg.split_width)
    if width >= 10 then
      vim.api.nvim_win_set_width(win, width)
    end
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(win, buf)
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.bo[buf].bufhidden = "wipe"

  local job = vim.fn.jobstart(M.build_argv(full_prompt), {
    term = true,
    cwd = root,
    on_exit = function(_, exit_code)
      vim.schedule(function()
        if ask_cfg.close_on_exit and exit_code == 0 then
          if vim.api.nvim_win_is_valid(win) then
            pcall(vim.api.nvim_win_close, win, true)
          end
          if vim.api.nvim_buf_is_valid(buf) then
            pcall(vim.api.nvim_buf_delete, buf, { force = true })
          end
        end
        if ask_cfg.checktime_on_exit ~= false then
          pcall(vim.cmd, "checktime")
        end
      end)
    end,
  })

  if ask_cfg.start_insert ~= false and #vim.api.nvim_list_uis() > 0 then
    vim.cmd("startinsert")
  end

  return { win = win, buf = buf, job = job }
end

--- Resolve a floating dimension from an integer or `(0, 1)` editor ratio.
---@param val any
---@param total integer
---@param fallback integer
---@param min_val integer
---@param max_val integer
---@return integer
local function resolve_dim(val, total, fallback, min_val, max_val)
  local n = (type(val) == "number" and val > 0) and val or fallback
  if n < 1 then
    n = math.floor(total * n)
  else
    n = math.floor(n)
  end
  return math.max(min_val, math.min(n, max_val))
end

--- Read the full text of a scratch textarea buffer.
---@param buf integer
---@return string
local function read_buf_text(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return ""
  end
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

--- Open a multi-line floating prompt textarea using `Snacks.win` when available,
--- falling back to Neovim's native `nvim_open_win`.
---@param opts { title?: string }
---@param on_submit fun(value: string|nil)
---@return { buf: integer|nil, win: integer|nil, submit: fun(), cancel: fun() }
function M.open_textarea(opts, on_submit)
  opts = opts or {}
  local input_cfg = (config.get().ask and config.get().ask.input) or {}
  local parent_win = vim.api.nvim_get_current_win()
  local max_w = math.max(20, vim.o.columns - 4)
  local max_h = math.max(4, vim.o.lines - 4)
  local width = resolve_dim(input_cfg.width, vim.o.columns, 72, 20, max_w)
  local height = resolve_dim(input_cfg.height, vim.o.lines, 8, 3, max_h)
  local border = input_cfg.border or "rounded"
  local title = " " .. (opts.title or "Antigravity") .. " "
  local footer = " <C-s> / <CR>(n): submit · <CR>(i): newline · q / <Esc>: cancel "

  local done = false
  local buf_id = nil
  local win_id = nil

  local function finish(value, close_fn)
    if done then
      return
    end
    done = true
    vim.cmd.stopinsert()
    if close_fn then
      pcall(close_fn)
    end
    vim.schedule(function()
      if vim.api.nvim_win_is_valid(parent_win) then
        vim.api.nvim_set_current_win(parent_win)
      end
      on_submit(value)
    end)
  end

  local snacks = _G.Snacks
  if not (snacks and snacks.win) then
    local ok, mod = pcall(require, "snacks")
    if ok and mod and mod.win then
      snacks = mod
    else
      snacks = nil
    end
  end

  if snacks then
    local win_obj
    local function submit()
      local target_buf = (win_obj and win_obj.buf) or buf_id
      local text = target_buf and read_buf_text(target_buf) or ""
      finish(text, function()
        if win_obj then
          win_obj:close()
        end
      end)
    end
    local function cancel()
      finish(nil, function()
        if win_obj then
          win_obj:close()
        end
      end)
    end

    local backdrop = input_cfg.backdrop
    if backdrop == true then
      backdrop = 60
    elseif backdrop == nil then
      backdrop = false
    end

    -- Override `q` directly to avoid Snacks.win duplicate-keymap warnings against `defaults.keys.q`.
    win_obj = snacks.win({
      position = "float",
      enter = true,
      minimal = true,
      fixbuf = true,
      backdrop = backdrop,
      border = border,
      width = width,
      height = height,
      title = title,
      title_pos = "center",
      footer = footer,
      footer_pos = "center",
      wo = {
        wrap = true,
        linebreak = true,
        cursorline = false,
        winhighlight = "NormalFloat:SnacksInputNormal,FloatBorder:SnacksInputBorder,FloatTitle:SnacksInputTitle",
      },
      bo = {
        buftype = "nofile",
        bufhidden = "wipe",
        swapfile = false,
        filetype = "markdown",
        modifiable = true,
      },
      b = {
        completion = false,
      },
      keys = {
        q = { "q", cancel, mode = "n", desc = "Cancel prompt" },
        esc = { "<Esc>", cancel, mode = "n", desc = "Cancel prompt" },
        submit_n = { "<CR>", submit, mode = "n", desc = "Submit prompt" },
        submit_cs = { "<C-s>", submit, mode = { "n", "i" }, desc = "Submit prompt" },
        submit_mcr = { "<M-CR>", submit, mode = { "n", "i" }, desc = "Submit prompt" },
      },
      on_close = function()
        finish(nil, nil)
      end,
    })

    buf_id = win_obj and win_obj.buf or nil
    win_id = win_obj and win_obj.win or nil

    if #vim.api.nvim_list_uis() > 0 then
      vim.cmd("startinsert")
    end

    return {
      buf = buf_id,
      win = win_id,
      submit = submit,
      cancel = cancel,
    }
  end

  -- Native Neovim floating window fallback when `snacks.nvim` is not installed.
  buf_id = vim.api.nvim_create_buf(false, true)
  vim.bo[buf_id].buftype = "nofile"
  vim.bo[buf_id].bufhidden = "wipe"
  vim.bo[buf_id].swapfile = false
  vim.bo[buf_id].filetype = "markdown"
  vim.bo[buf_id].modifiable = true
  vim.b[buf_id].completion = false

  win_id = vim.api.nvim_open_win(buf_id, true, {
    relative = "editor",
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    width = width,
    height = height,
    style = "minimal",
    border = border,
    title = title,
    title_pos = "center",
    footer = footer,
    footer_pos = "center",
  })
  vim.wo[win_id].wrap = true
  vim.wo[win_id].linebreak = true
  vim.wo[win_id].cursorline = false

  local function close_native()
    if win_id and vim.api.nvim_win_is_valid(win_id) then
      pcall(vim.api.nvim_win_close, win_id, true)
    end
  end
  local function submit()
    finish(read_buf_text(buf_id), close_native)
  end
  local function cancel()
    finish(nil, close_native)
  end

  local map_opts = { buffer = buf_id, silent = true, noremap = true }
  vim.keymap.set("n", "q", cancel, map_opts)
  vim.keymap.set("n", "<Esc>", cancel, map_opts)
  vim.keymap.set("n", "<CR>", submit, map_opts)
  vim.keymap.set({ "n", "i" }, "<C-s>", submit, map_opts)
  vim.keymap.set({ "n", "i" }, "<M-CR>", submit, map_opts)

  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win_id),
    once = true,
    callback = function()
      finish(nil, nil)
    end,
  })

  if #vim.api.nvim_list_uis() > 0 then
    vim.cmd("startinsert")
  end

  return {
    buf = buf_id,
    win = win_id,
    submit = submit,
    cancel = cancel,
  }
end

--- Prompt the user via textarea (or `vim.ui.input` when configured) and open the split.
---@param sel table
---@param initial_prompt? string
---@return table|nil
function M.prompt_and_open(sel, initial_prompt)
  if initial_prompt and vim.trim(initial_prompt) ~= "" then
    M.open_split(M.build_prompt(initial_prompt, sel), sel.root)
    return nil
  end

  local ask_cfg = config.get().ask or {}
  local title
  if sel.whole_file then
    title = string.format("Antigravity (%s)", sel.rel_path)
  else
    local line_ref = (sel.start_line == sel.end_line) and tostring(sel.start_line)
      or string.format("%d-%d", sel.start_line, sel.end_line)
    title = string.format("Antigravity (%s:%s)", sel.rel_path, line_ref)
  end

  local function handle_input(input)
    if not input or vim.trim(input) == "" then
      return
    end
    M.open_split(M.build_prompt(input, sel), sel.root)
  end

  if ask_cfg.input and ask_cfg.input.style == "ui_input" then
    vim.ui.input({ prompt = title .. ": " }, handle_input)
    return nil
  end

  return M.open_textarea({ title = title }, handle_input)
end

--- Prompt with the current file (whole-file mode; Normal-mode `<leader>ia`).
function M.ask_file()
  M.prompt_and_open(M.get_file_selection(0))
end

--- Capture the active Visual selection, exit Visual mode, and prompt the user.
function M.ask_visual()
  local sel = M.get_visual_selection()
  local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
  vim.api.nvim_feedkeys(esc, "nx", false)
  M.prompt_and_open(sel)
end

--- Handler for `:AntigravityAsk [prompt]` (range = selection, no range = whole file).
---@param opts { line1: integer, line2: integer, range: integer, args?: string }
function M.ask_command(opts)
  opts = opts or {}
  local sel
  if opts.range and opts.range > 0 then
    sel = M.get_range_selection(0, opts.line1, opts.line2)
  else
    sel = M.get_file_selection(0)
  end
  M.prompt_and_open(sel, opts.args)
end

--- Register Normal-mode (whole file) and Visual-mode (selection) `ask.keymap` mappings.
function M.setup()
  local ask_cfg = config.get().ask
  if ask_cfg and ask_cfg.enabled and ask_cfg.keymap then
    vim.keymap.set("x", ask_cfg.keymap, M.ask_visual, {
      silent = true,
      noremap = true,
      desc = "Antigravity: Prompt with selection",
    })
    vim.keymap.set("n", ask_cfg.keymap, M.ask_file, {
      silent = true,
      noremap = true,
      desc = "Antigravity: Prompt with current file",
    })
  end
end

return M
