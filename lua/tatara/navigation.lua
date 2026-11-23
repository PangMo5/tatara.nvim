-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local api = vim.api
local diff = require('tatara.diff')
local M = {}
local document_modes = { overview = true, discussion = true, checks = true, drafts = true, saved_reviews = true }

local function valid(win)
  return win and api.nvim_win_is_valid(win)
end

function M.mark(s, win)
  if not valid(win) then
    return
  end
  api.nvim_win_call(win, function()
    local buf = api.nvim_get_current_buf()
    local view = vim.fn.winsaveview()
    local history = s.jump_views or {}
    s.jump_views = history
    for index, jump in ipairs(history) do
      if jump.buf == buf and jump.view.lnum == view.lnum and jump.view.col == view.col then
        table.remove(history, index)
        break
      end
    end
    table.insert(history, 1, {
      buf = buf,
      view = view,
      head = s:revision().head,
      base = s:revision().mergeBase,
      number = s.detail.item.id.number,
      mode = document_modes[s.mode] and s.mode or nil,
    })
    if #history > 100 then
      table.remove(history)
    end
    vim.cmd("normal! m'")
  end)
end

function M.mark_panes(s)
  M.mark(s, s.right_win)
  M.mark(s, s.left_win)
end

function M.matches(s, jump)
  return jump.number == s.detail.item.id.number
    and jump.head == s:revision().head
    and jump.base == s:revision().mergeBase
end

function M.find(s, win, buf)
  if not s.detail or not valid(win) then
    return
  end
  local cursor = api.nvim_win_get_cursor(win)
  for _, jump in ipairs(s.jump_views or {}) do
    if jump.buf == buf and jump.view.lnum == cursor[1] and jump.view.col == cursor[2] and M.matches(s, jump) then
      return jump
    end
  end
end

function M.restore(s, win, buf)
  local jump = M.find(s, win, buf)
  if jump then
    api.nvim_win_call(win, function()
      vim.fn.winrestview(jump.view)
    end)
  end
end

function M.restore_document(s, win, buf)
  local cursor = api.nvim_win_get_cursor(win)
  local jump = M.find(s, win, buf)
  if not jump or not jump.mode then
    return
  end
  s:cancel_files()
  s.mode = jump.mode
  if valid(s.left_win) and win == s.right_win then
    s:close_content_window(s.left_win, true)
    s.left_win = nil
  end
  vim.wo[win].diff = false
  vim.wo[win].scrollbind = false
  require('tatara.prose').render(buf, win)
  s:layout()
  api.nvim_win_set_cursor(win, cursor)
  M.restore(s, win, buf)
  require('tatara.chrome').refresh(s, true)
end

function M.return_from_external(s, win, buf)
  local destination = s.external_navigation and s.external_navigation[win]
  if not destination or buf ~= destination.origin.buf then
    return false
  end
  vim.schedule(function()
    local origin = destination.origin
    if
      s.closed
      or api.nvim_get_current_win() ~= win
      or api.nvim_win_get_buf(win) ~= buf
      or not valid(origin.win)
      or api.nvim_win_get_buf(origin.win) ~= buf
      or not api.nvim_buf_is_valid(destination.buf)
      or not M.find(s, win, buf)
    then
      return
    end
    api.nvim_win_set_buf(win, destination.buf)
    api.nvim_win_call(win, function()
      vim.fn.winrestview(destination.view)
    end)
    api.nvim_set_current_win(origin.win)
    api.nvim_win_set_cursor(origin.win, origin.cursor)
    M.restore(s, origin.win, buf)
  end)
  return true
end

function M.saved_projection(s, buf)
  for index, pair in ipairs(s.projection_jumps or {}) do
    if pair.buffers.LEFT == buf or pair.buffers.RIGHT == buf then
      return pair, index
    end
  end
end

function M.keep_projection(s)
  if not s.projection_buffers then
    return
  end
  s.projection_jumps = s.projection_jumps or {}
  table.insert(s.projection_jumps, 1, { buffers = s.projection_buffers, paired = s.projection_paired })
  s.projection_buffers = nil
  if #s.projection_jumps > 3 then
    for _, buf in pairs(table.remove(s.projection_jumps).buffers) do
      diff.forget(buf)
      s.owned_maps[buf] = nil
      if api.nvim_buf_is_valid(buf) and #vim.fn.win_findbuf(buf) == 0 then
        api.nvim_buf_delete(buf, {})
      end
    end
  end
end

function M.reinstate_projection(s, buf, doc)
  local pair, index = M.saved_projection(s, buf)
  if pair then
    table.remove(s.projection_jumps, index)
    M.keep_projection(s)
    s.projection_buffers, s.projection_paired = pair.buffers, pair.paired
    s.projection_results, s.projection_wide = doc.results, doc.wide
  end
end

return M
