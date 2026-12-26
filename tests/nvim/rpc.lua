-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local config = require('tatara.config')
local RPC = require('tatara.rpc')
local notices, progress = {}, {}
config.setup({
  backend = vim.v.progpath,
  notify = function(message)
    notices[#notices + 1] = message
  end,
})
local function transport()
  return setmetatable({
    job = -1,
    pending = {},
    parts = {},
    bytes = 0,
    progress = function(params)
      progress[#progress + 1] = params.message
    end,
  }, RPC)
end

local rpc = transport()
local seen = {}
rpc.pending[1] = function(result)
  seen[#seen + 1] = result
end
rpc.pending[2] = function(result)
  seen[#seen + 1] = result
end
local first = vim.json.encode({ jsonrpc = '2.0', id = 1, result = '😀 한국어' })
local second = vim.json.encode({ jsonrpc = '2.0', id = 2, result = vim.NIL })
local update = vim.json.encode({ jsonrpc = '2.0', method = 'progress', params = { id = 1, message = 'Loading…' } })
rpc:read({ update, '' })
for byte = 1, #first do
  rpc:read({ first:sub(byte, byte) })
end
rpc:read({ '', first, update, second, '' })
assert(vim.deep_equal(progress, { 'Loading…' }))
assert(vim.deep_equal(seen, { '😀 한국어', vim.NIL }) and not next(rpc.pending))
assert(rpc.bytes == 0 and #rpc.parts == 0 and #notices == 0)

local prefix = '{"jsonrpc":"2.0","id":7,"result":"'
local large = prefix .. ('x'):rep(8 * 1024 * 1024) .. '"}'
rpc:read({ large, large, '' })
assert(not rpc.closed, 'Two valid frames were counted as one oversized response')
rpc:read({ large })
rpc:read({ large })
assert(rpc.closed and rpc.bytes == 0 and #rpc.parts == 0 and #notices == 1)
for _, line in ipairs({
  'null',
  '{}',
  'invalid',
  '{"jsonrpc":"2.0","method":"progress","params":null}',
  '{"jsonrpc":"2.0","id":2}',
  '{"jsonrpc":"2.0","id":1,"result":true,"error":{"message":"conflict"}}',
}) do
  local invalid = transport()
  local count = 0
  invalid.pending[1] = function(value, err)
    assert(value == nil and type(err.message) == 'string')
    count = count + 1
  end
  invalid:read({ line, first, '' })
  invalid:read({ line, '' })
  assert(invalid.closed and count == 1 and not next(invalid.pending), line)
end
print('Editor RPC passed: fragmented Unicode, per-frame budgets, progress ownership and malformed responses.')
