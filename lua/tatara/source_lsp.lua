-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local api = vim.api
local C = require('tatara.config')
local M = {}

function M.owns_position(s, origin, destination)
  local win = destination or origin.win
  return not s.closed
    and origin.generation == s.file_generation
    and origin.head == s:revision().head
    and origin.merge_base == s:revision().mergeBase
    and api.nvim_win_is_valid(origin.win)
    and api.nvim_get_current_win() == win
    and api.nvim_win_get_buf(origin.win) == origin.buf
    and vim.deep_equal(api.nvim_win_get_cursor(origin.win), origin.cursor)
end

-- A projection supplies coordinates and an owner. Neovim's existing client
-- attaches to the immutable file buffer, which can remain off-screen.
function M.request(s, buf, position, origin, method, done, extra)
  if not M.owns_position(s, origin) then
    return
  end
  if s.cancel_source_action then
    s.cancel_source_action()
  end
  local line = api.nvim_buf_get_lines(buf, position.line - 1, position.line, false)[1]
  if not line then
    return
  end
  local uri = vim.uri_from_bufnr(buf)
  local autocmds, timer, cancel_request = {}, nil, nil
  local waiting = true
  local function cancel()
    if s.cancel_source_action ~= cancel then
      return
    end
    s.cancel_source_action = nil
    if cancel_request then
      cancel_request()
    end
    for _, id in ipairs(autocmds) do
      api.nvim_del_autocmd(id)
    end
    if timer and not timer:is_closing() then
      timer:stop()
      timer:close()
    end
  end
  s.cancel_source_action = cancel
  local function start()
    if
      not waiting
      or s.cancel_source_action ~= cancel
      or not M.owns_position(s, origin)
      or #vim.lsp.get_clients({ bufnr = buf, method = method }) == 0
    then
      return
    end
    waiting = false
    cancel_request = vim.lsp.buf_request_all(buf, method, function(client)
      return vim.tbl_extend('force', extra or {}, {
        textDocument = { uri = uri },
        position = {
          line = position.line - 1,
          character = vim.str_utfindex(line, client.offset_encoding, position.column or 0, false),
        },
      })
    end, function(results)
      if s.cancel_source_action ~= cancel then
        return
      end
      cancel_request = nil
      cancel()
      if M.owns_position(s, origin) then
        done(results)
      end
    end)
  end
  autocmds[1] = api.nvim_create_autocmd('LspAttach', {
    group = s.group,
    buffer = buf,
    callback = function()
      vim.schedule(start)
    end,
  })
  autocmds[2] = api.nvim_create_autocmd({ 'CursorMoved', 'WinLeave', 'BufLeave' }, {
    group = s.group,
    buffer = origin.buf,
    callback = function(event)
      if event.event ~= 'CursorMoved' or not M.owns_position(s, origin) then
        cancel()
      end
    end,
  })
  timer = vim.defer_fn(function()
    cancel()
    if M.owns_position(s, origin) then
      C.notify(
        C.text(waiting and 'No language server is ready for this source.' or 'The request timed out. Try again.'),
        vim.log.levels.WARN
      )
    end
  end, 10000)
  start()
end

function M.hover(s, buf, position, origin)
  M.request(s, buf, position, origin, 'textDocument/hover', function(results)
    local lines, failure = {}, nil
    for _, reply in pairs(results) do
      if reply.err then
        failure = failure or reply.err.message
      elseif type(reply.result) == 'table' and reply.result.contents then
        vim.list_extend(lines, vim.lsp.util.convert_input_to_markdown_lines(reply.result.contents))
      end
    end
    if not vim.iter(lines):any(function(line)
      return line:find('%S') ~= nil
    end) then
      C.notify(failure or C.text('No hover information at this position.'), failure and vim.log.levels.WARN or nil)
      return
    end
    local _, win = vim.lsp.util.open_floating_preview(lines, 'markdown', {
      focus_id = 'textDocument/hover',
      border = vim.o.winborder ~= '' and vim.o.winborder or nil,
    })
    if win and api.nvim_win_is_valid(win) then
      s:own_child_window(win)
    end
  end)
end

return M
