--- Frozen, disk-cached, timestamp-free project summary generator.
--- Keeping bytes stable across calls lets repeated completions benefit from prefix caching.

local config = require("antigravity.config")
local backend = require("antigravity.backend")
local treesitter = require("antigravity.treesitter")

local M = {}

-- Files searched upward by `vim.fs.root` to identify the project root.
local ROOT_MARKERS = { ".git", "package.json", "pyproject.toml", "Cargo.toml", "go.mod", "Makefile" }
-- Directories skipped by the fallback filesystem walk when `git ls-files` is unavailable.
local SKIP_DIRS = {
  [".git"] = true,
  node_modules = true,
  target = true,
  dist = true,
  build = true,
  [".venv"] = true,
}

-- Per-root in-memory cache so repeated completions never touch disk.
---@type table<string, string>
local mem_cache = {}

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

--- Write `content` to `path`, creating parent directories as needed.
---@param path string
---@param content string
---@return boolean
local function write_file(path, content)
  local dir = vim.fs.dirname(path)
  if dir and dir ~= "" then
    vim.fn.mkdir(dir, "p")
  end
  local fd = vim.uv.fs_open(path, "w", 420)
  if not fd then
    return false
  end
  local ok = vim.uv.fs_write(fd, content, 0) ~= nil
  vim.uv.fs_close(fd)
  return ok
end

--- Return `tbl`'s keys sorted lexicographically for deterministic output.
---@param tbl table|nil
---@return string[]
local function sorted_keys(tbl)
  local keys = {}
  if type(tbl) ~= "table" then
    return keys
  end
  for k in pairs(tbl) do
    table.insert(keys, tostring(k))
  end
  table.sort(keys)
  return keys
end

--- Return up to the first `limit` trimmed non-empty lines from `text`.
---@param text string
---@param limit integer
---@return string[]
local function first_non_empty_lines(text, limit)
  local out = {}
  for _, line in ipairs(vim.split(text:gsub("\r\n", "\n"), "\n", { plain = true })) do
    local trimmed = vim.trim(line)
    if trimmed ~= "" then
      table.insert(out, trimmed)
      if #out >= limit then
        break
      end
    end
  end
  return out
end

--- Extract compact metadata hints from common manifests and `README.md`.
---@param root string
---@return string[]
local function collect_metadata(root)
  local meta = {}

  local pkg_path = vim.fs.joinpath(root, "package.json")
  local pkg_raw = read_file(pkg_path)
  if pkg_raw then
    local ok, pkg = pcall(vim.json.decode, pkg_raw)
    if ok and type(pkg) == "table" then
      table.insert(meta, "### package.json")
      if pkg.name then
        table.insert(meta, "- name: " .. tostring(pkg.name))
      end
      if pkg.description then
        table.insert(meta, "- description: " .. tostring(pkg.description))
      end
      local deps = sorted_keys(pkg.dependencies)
      if #deps > 0 then
        table.insert(meta, "- dependencies: " .. table.concat(deps, ", "))
      end
      local dev_deps = sorted_keys(pkg.devDependencies)
      if #dev_deps > 0 then
        table.insert(meta, "- devDependencies: " .. table.concat(dev_deps, ", "))
      end
      local scripts = sorted_keys(pkg.scripts)
      if #scripts > 0 then
        table.insert(meta, "- scripts: " .. table.concat(scripts, ", "))
      end
    end
  end

  for _, name in ipairs({ "pyproject.toml", "Cargo.toml", "go.mod", "README.md" }) do
    local content = read_file(vim.fs.joinpath(root, name))
    if content then
      local lines = first_non_empty_lines(content, 12)
      if #lines > 0 then
        table.insert(meta, "### " .. name)
        for _, line in ipairs(lines) do
          table.insert(meta, line)
        end
      end
    end
  end

  return meta
end

--- Bounded recursive directory walk used when `git ls-files` is unavailable or empty.
---@param root string
---@param max_files integer
---@return string[]
local function scan_files_fallback(root, max_files)
  local files = {}
  local max_scan = math.max(max_files * 4, 200)

  local function walk(dir, rel_prefix)
    if #files >= max_scan then
      return
    end
    local iter = vim.fs.dir(dir)
    if not iter then
      return
    end
    local entries = {}
    for name, entry_type in iter do
      table.insert(entries, { name = name, entry_type = entry_type })
    end
    table.sort(entries, function(a, b)
      return a.name < b.name
    end)
    for _, entry in ipairs(entries) do
      if #files >= max_scan then
        return
      end
      local rel = rel_prefix == "" and entry.name or (rel_prefix .. "/" .. entry.name)
      if entry.entry_type == "directory" then
        if not SKIP_DIRS[entry.name] then
          walk(vim.fs.joinpath(dir, entry.name), rel)
        end
      elseif entry.entry_type == "file" then
        table.insert(files, rel)
      end
    end
  end

  walk(root, "")
  table.sort(files)
  return files
end

--- Collect a sorted, capped list of project file paths (`git ls-files` with walk fallback).
---@param root string
---@param max_files integer
---@return string[]
local function collect_files(root, max_files)
  local files = {}
  local ok, res = pcall(function()
    return vim.system({ "git", "-C", root, "ls-files" }, { text = true }):wait()
  end)
  if ok and res and res.code == 0 and res.stdout and vim.trim(res.stdout) ~= "" then
    for _, line in ipairs(vim.split(res.stdout:gsub("\r\n", "\n"), "\n", { plain = true })) do
      if line ~= "" then
        table.insert(files, line)
      end
    end
    table.sort(files)
  end

  if #files == 0 then
    files = scan_files_fallback(root, max_files)
  end

  if #files > max_files then
    local trimmed = {}
    for i = 1, max_files do
      trimmed[i] = files[i]
    end
    table.insert(trimmed, string.format("... (%d more files)", #files - max_files))
    return trimmed
  end
  return files
end

--- Truncate `text` to at most `max_chars` bytes.
---@param text string
---@param max_chars integer
---@return string
local function truncate(text, max_chars)
  if #text <= max_chars then
    return text
  end
  return text:sub(1, max_chars)
end

--- Resolve the project root for `bufnr`, falling back to the current working directory.
---@param bufnr? integer
---@return string
function M.get_root(bufnr)
  bufnr = bufnr or 0
  local root = vim.fs.root(bufnr, ROOT_MARKERS)
  if root and root ~= "" then
    return root
  end
  return vim.fn.getcwd()
end

--- Compute the deterministic disk cache path for a project root.
---@param root string
---@return string
function M.cache_path(root)
  local cfg = config.get().summary
  local hash = vim.fn.sha256(root):sub(1, 16)
  return vim.fs.joinpath(cfg.cache_dir, hash .. ".md")
end

--- Build a 0-token, deterministic Markdown project snapshot (no timestamps).
---@param root string
---@return string
function M.build_deterministic(root)
  local cfg = config.get().summary
  local project_name = vim.fs.basename(root)
  local parts = { "# Project: " .. project_name }

  local meta = collect_metadata(root)
  if #meta > 0 then
    table.insert(parts, "")
    table.insert(parts, "## Metadata")
    for _, line in ipairs(meta) do
      table.insert(parts, line)
    end
  end

  local files = collect_files(root, cfg.max_files)
  if #files > 0 then
    table.insert(parts, "")
    table.insert(parts, "## Files")
    for _, f in ipairs(files) do
      table.insert(parts, "- " .. f)
    end
  end

  -- Append key symbols after `## Files` so `max_chars` truncation preserves the file list.
  if cfg.include_symbols and #files > 0 then
    local max_symbol_files = cfg.max_symbol_files or 12
    local symbol_lines = {}
    local scanned = 0
    for _, rel in ipairs(files) do
      if scanned >= max_symbol_files then
        break
      end
      if rel:sub(1, 4) ~= "... " then
        local full_path = vim.fs.joinpath(root, rel)
        -- Skip oversized files and the synthetic "... (N more files)" summary line.
        local stat = vim.uv.fs_stat(full_path)
        if stat and stat.type == "file" and stat.size > 0 and stat.size <= 32768 then
          local ft = vim.filetype.match({ filename = rel })
          local lang = nil
          if ft and ft ~= "" then
            local ok_lang, resolved = pcall(vim.treesitter.language.get_lang, ft)
            if ok_lang and resolved and resolved ~= "" then
              lang = resolved
            end
          end
          if lang then
            local content = read_file(full_path)
            if content then
              local syms = treesitter.extract_symbols_from_string(content, lang, 6, 220)
              if #syms > 0 then
                local flat = {}
                for _, s in ipairs(syms) do
                  table.insert(flat, vim.trim(s))
                end
                table.insert(symbol_lines, "- " .. rel .. ": " .. table.concat(flat, "; "))
                scanned = scanned + 1
              end
            end
          end
        end
      end
    end
    if #symbol_lines > 0 then
      table.insert(parts, "")
      table.insert(parts, "## Key Symbols")
      for _, line in ipairs(symbol_lines) do
        table.insert(parts, line)
      end
    end
  end

  return truncate(table.concat(parts, "\n"), cfg.max_chars)
end

--- Return the cached summary for `bufnr`'s project (memory -> disk -> deterministic build).
---@param bufnr? integer
---@return string
function M.get(bufnr)
  local cfg = config.get().summary
  if not cfg.enabled then
    return ""
  end
  local root = M.get_root(bufnr)
  if mem_cache[root] ~= nil then
    return mem_cache[root]
  end

  local path = M.cache_path(root)
  local cached = read_file(path)
  if cached and cached ~= "" then
    mem_cache[root] = cached
    return cached
  end

  local built = M.build_deterministic(root)
  write_file(path, built)
  mem_cache[root] = built
  return built
end

--- Rebuild the cached project summary.
--- When `opts.use_llm` is true, sends the deterministic snapshot to `agy` for compression.
---@param bufnr? integer
---@param opts? { use_llm?: boolean, on_done?: fun(text: string|nil, err: string|nil) }
---@return string|table|nil
function M.refresh(bufnr, opts)
  opts = opts or {}
  local cfg = config.get().summary
  local root = M.get_root(bufnr)
  local path = M.cache_path(root)
  local snapshot = M.build_deterministic(root)

  if not opts.use_llm then
    write_file(path, snapshot)
    mem_cache[root] = snapshot
    if opts.on_done then
      opts.on_done(snapshot, nil)
    end
    return snapshot
  end

  local prompt = table.concat({
    "Compress the following project snapshot into a concise Markdown summary (~300 tokens max).",
    "Include only: stack/language, architecture bullets, module/file map, and key conventions.",
    "Do NOT call any tools. Do NOT include timestamps or filler prose. Output raw Markdown only.",
    "",
    snapshot,
  }, "\n")

  return backend.complete(prompt, { cwd = root, raw = true }, function(stdout, err)
    vim.schedule(function()
      if err or not stdout or vim.trim(stdout) == "" then
        if opts.on_done then
          opts.on_done(nil, err or "empty summary response")
        end
        return
      end
      local compressed = truncate(vim.trim(stdout:gsub("\r\n", "\n")), cfg.max_chars)
      write_file(path, compressed)
      mem_cache[root] = compressed
      if opts.on_done then
        opts.on_done(compressed, nil)
      end
    end)
  end)
end

--- Open a scratch Markdown split displaying the cached summary and approx token count.
---@param bufnr? integer
---@return integer
function M.show(bufnr)
  bufnr = bufnr or 0
  local root = M.get_root(bufnr)
  local path = M.cache_path(root)
  local text = M.get(bufnr)
  local approx_tokens = math.ceil(#text / 4)

  local lines = {
    "<!-- root: " .. root .. " -->",
    "<!-- cache: " .. path .. " -->",
    string.format("<!-- approx tokens: %d (%d chars) -->", approx_tokens, #text),
    "",
  }
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    table.insert(lines, line)
  end

  vim.cmd("botright split")
  local scratch = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(0, scratch)
  vim.api.nvim_buf_set_lines(scratch, 0, -1, false, lines)
  vim.bo[scratch].buftype = "nofile"
  vim.bo[scratch].bufhidden = "wipe"
  vim.bo[scratch].swapfile = false
  vim.bo[scratch].filetype = "markdown"
  vim.bo[scratch].modifiable = false
  return scratch
end

--- Clear the in-memory summary cache (disk cache files remain untouched).
function M.clear_memory()
  mem_cache = {}
end

return M
