-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local config = require('tatara.config')
local RPC = {}
RPC.__index = RPC
local frame_limit = 16 * 1024 * 1024
local request_limit = 32

local function valid_id(id)
  return type(id) == 'number' and id >= 1 and id % 1 == 0 and id <= 9007199254740991
end

local function receive(self, line)
  local ok, message = pcall(vim.json.decode, line)
  if not ok or type(message) ~= 'table' or message.jsonrpc ~= '2.0' then
    return self:fail('Invalid backend response')
  end
  if message.method == 'progress' then
    local params = message.params
    if type(params) ~= 'table' or not valid_id(params.id) or type(params.message) ~= 'string' then
      return self:fail('Invalid backend progress')
    end
    if self.progress and self.pending[params.id] then
      self.progress(params)
    end
    return
  end
  local err = message.error
  if err ~= nil and (type(err) ~= 'table' or type(err.message) ~= 'string') then
    return self:fail('Invalid backend error')
  end
  if not valid_id(message.id) or (message.result == nil) == (err == nil) then
    return self:fail(err and err.message or 'Invalid backend response')
  end
  local callback = self.pending[message.id]
  self.pending[message.id] = nil
  if callback then
    callback(message.result, err)
  end
end

-- jobstart splits at newlines. Its first and last entries can be partial
-- frames, including a split within a UTF-8 sequence.
function RPC:read(lines)
  for i, part in ipairs(lines) do
    if self.closed then
      return
    end
    self.bytes = self.bytes + #part
    if self.bytes > frame_limit then
      return self:fail('Backend response exceeds 16 MiB')
    end
    if #part > 0 then
      self.parts[#self.parts + 1] = part
    end
    if i < #lines and self.bytes > 0 then
      local line = #self.parts == 1 and self.parts[1] or table.concat(self.parts)
      self.parts, self.bytes = {}, 0
      receive(self, line)
    end
  end
end

function RPC.new(cwd, progress)
  local self =
    setmetatable({ pending = {}, next_id = 0, parts = {}, bytes = 0, closed = false, progress = progress }, RPC)
  local command = config.backend()
  command = type(command) == 'table' and vim.deepcopy(command) or { command }
  command[#command + 1] = 'serve'
  self.job = vim.fn.jobstart(command, {
    cwd = cwd,
    on_stdout = function(_, lines)
      self:read(lines)
    end,
    on_stderr = function(_, lines)
      local message = table.concat(lines, '\n'):gsub('^%s+', ''):gsub('%s+$', '')
      if message ~= '' and not self.closed then
        config.notify(message:sub(1, 8192), vim.log.levels.ERROR)
      end
    end,
    on_exit = function(_, code)
      if not self.closed then
        self:fail('Tatara backend stopped (' .. code .. ')')
      end
    end,
  })
  assert(self.job > 0, 'Could not start the Tatara backend: ' .. table.concat(command, ' '))
  return self
end

local function send(self, line)
  local ok, bytes = pcall(vim.fn.chansend, self.job, line .. '\n')
  if not ok or bytes == 0 then
    self:fail('Could not send the request to the Tatara backend.')
  end
end

function RPC:request(method, params, callback)
  if self.closed then
    config.notify('Tatara backend is closed', vim.log.levels.ERROR)
    return
  end
  self.next_id = self.next_id + 1
  local id = self.next_id
  local line = vim.json.encode({ jsonrpc = '2.0', id = id, method = method, params = params or {} })
  if #line > frame_limit or vim.tbl_count(self.pending) >= request_limit then
    local message = #line > frame_limit and 'Backend request exceeds 16 MiB' or 'Too many pending requests'
    vim.schedule(function()
      if not self.closed then
        callback(nil, { message = message })
      end
    end)
    return id
  end
  self.pending[id] = callback
  send(self, line)
  return id
end

function RPC:cancel(id)
  if not id or self.closed or not self.pending[id] then
    return
  end
  self.pending[id] = nil
  send(self, vim.json.encode({ jsonrpc = '2.0', method = '$/cancelRequest', params = { id = id } }))
end

function RPC:fail(message)
  if self.closed then
    return
  end
  local callbacks = self.pending
  self:close()
  for _, callback in pairs(callbacks) do
    callback(nil, { message = message })
  end
  config.notify(message, vim.log.levels.ERROR)
end

function RPC:close()
  if self.closed then
    return
  end
  self.closed = true
  self.pending, self.parts, self.bytes = {}, {}, 0
  -- on_exit can fire after Neovim has already closed the channel.
  pcall(vim.fn.chanclose, self.job, 'stdin')
end

return RPC
