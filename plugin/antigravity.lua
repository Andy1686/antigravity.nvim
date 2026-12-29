--- Plugin bootstrap for antigravity.nvim.
--- Registers user commands lazily (requiring `antigravity` inside callbacks)
--- so startup time stays near zero when the plugin is not invoked.

-- Guard against sourcing this plugin file more than once.
if vim.g.loaded_antigravity == 1 then
  return
end
vim.g.loaded_antigravity = 1

-- Manually request an inline completion at the cursor.
vim.api.nvim_create_user_command("AntigravityTrigger", function()
  require("antigravity").trigger({ manual = true })
end, {
  desc = "Manually trigger an inline completion request",
})

-- Enable or disable inline completion handling for the session.
vim.api.nvim_create_user_command("AntigravityToggle", function()
  local enabled = require("antigravity").toggle()
  vim.notify(
    "Inline completions " .. (enabled and "enabled" or "disabled"),
    vim.log.levels.INFO,
    { title = "antigravity.nvim" }
  )
end, {
  desc = "Toggle antigravity.nvim inline completions",
})

-- Open a scratch Markdown split showing the cached project summary.
vim.api.nvim_create_user_command("AntigravitySummaryShow", function()
  require("antigravity").show_summary(0)
end, {
  desc = "Show cached project summary and approximate token count",
})

-- Open a scratch split showing the exact prompt built for the current cursor.
vim.api.nvim_create_user_command("AntigravityContextShow", function()
  require("antigravity").show_context(0)
end, {
  desc = "Show exact completion prompt and context sent to agy",
})

-- Browse saved `agy` conversation transcripts (Snacks picker when multiple exist).
vim.api.nvim_create_user_command("AntigravityHistory", function()
  require("antigravity").history()
end, {
  desc = "Show saved agy conversation history (Snacks picker if multiple)",
})

-- Open interactive `agy` in a right split with a range selection or whole-file link.
vim.api.nvim_create_user_command("AntigravityAsk", function(opts)
  require("antigravity").ask_command(opts)
end, {
  range = true,
  nargs = "?",
  desc = "Prompt agy in a right split with selected lines as context",
})

-- Rebuild the cached project summary (use `!` to compress it with one `agy` call).
vim.api.nvim_create_user_command("AntigravitySummaryRefresh", function(opts)
  local use_llm = opts.bang == true
  if use_llm then
    vim.notify(
      string.format("Requesting %s to compress project summary...", require("antigravity.config").get().backend.cmd),
      vim.log.levels.INFO,
      { title = "antigravity.nvim" }
    )
  end
  require("antigravity").refresh_summary(0, {
    use_llm = use_llm,
    on_done = function(text, err)
      if err then
        vim.notify("Summary refresh failed: " .. tostring(err), vim.log.levels.WARN, {
          title = "antigravity.nvim",
        })
        return
      end
      local approx_tokens = math.ceil(#(text or "") / 4)
      vim.notify(
        string.format(
          "Project summary refreshed (%s, ~%d tokens)",
          use_llm and "LLM-compressed" or "deterministic",
          approx_tokens
        ),
        vim.log.levels.INFO,
        { title = "antigravity.nvim" }
      )
    end,
  })
end, {
  bang = true,
  desc = "Refresh cached project summary (! to compress via agy)",
})

-- Display session counters for requests, cache/type-ahead hits, and approx tokens.
vim.api.nvim_create_user_command("AntigravityStats", function()
  local s = require("antigravity").stats()
  vim.notify(
    string.format(
      "requests=%d cache_hits=%d typeahead_hits=%d cancelled=%d errors=%d cache_entries=%d approx_prompt_tok=%d approx_output_tok=%d",
      s.requests,
      s.cache_hits,
      s.typeahead_hits,
      s.cancelled,
      s.errors,
      s.cache_entries,
      s.approx_prompt_tokens,
      s.approx_output_tokens
    ),
    vim.log.levels.INFO,
    { title = "antigravity.nvim stats" }
  )
end, {
  desc = "Show antigravity.nvim completion session stats",
})
