local M = {}

---@class AntigravityLRUCache
---@field max_size integer
---@field entries table<string, any>
---@field order string[]
local Cache = {}
Cache.__index = Cache

---@param max_size? integer
---@return AntigravityLRUCache
function M.new(max_size)
  return setmetatable({
    max_size = max_size or 64,
    entries = {},
    order = {},
  }, Cache)
end

---@param order string[]
---@param key string
local function remove_from_order(order, key)
  for i = #order, 1, -1 do
    if order[i] == key then
      table.remove(order, i)
      return
    end
  end
end

---@param key string
---@return any
function Cache:get(key)
  local value = self.entries[key]
  if value == nil then
    return nil
  end
  remove_from_order(self.order, key)
  table.insert(self.order, key)
  return value
end

---@param key string
---@param value any
function Cache:set(key, value)
  if self.max_size <= 0 then
    return
  end
  if value == nil then
    self.entries[key] = nil
    remove_from_order(self.order, key)
    return
  end
  if self.entries[key] ~= nil then
    remove_from_order(self.order, key)
  end
  self.entries[key] = value
  table.insert(self.order, key)
  while #self.order > self.max_size do
    local evicted = table.remove(self.order, 1)
    if evicted ~= nil then
      self.entries[evicted] = nil
    end
  end
end

function Cache:clear()
  self.entries = {}
  self.order = {}
end

---@return integer
function Cache:size()
  return #self.order
end

return M
