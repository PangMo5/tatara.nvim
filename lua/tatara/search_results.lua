-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local api = vim.api
local M = {}

local function find_list(win, buf)
  local count = vim.fn.getloclist(win, { nr = '$' }).nr
  for index = 1, count do
    local list = vim.fn.getloclist(win, { nr = index, id = 0, context = 0 })
    if type(list.context) == 'table' and list.context.buf == buf then
      return list
    end
  end
end

function M.sync(s, selection)
  local left, right = s.left_win, s.right_win
  if not left or not api.nvim_win_is_valid(left) then
    return
  end
  local count = vim.fn.getloclist(right, { nr = '$' }).nr
  for index = 1, count do
    local context = vim.fn.getloclist(right, { nr = index, context = 0 }).context
    local options = type(context) == 'table' and context.session == s.id and s.search_result_lists[context.buf]
    if options and not find_list(left, context.buf) then
      vim.fn.setloclist(left, {}, ' ', options)
    end
  end
  for _, win in ipairs({ left, right }) do
    local list = find_list(win, selection.buf)
    if list then
      local current = vim.fn.getloclist(win, { nr = 0 }).nr
      if current ~= list.nr then
        api.nvim_win_call(win, function()
          local command = list.nr < current and vim.cmd.lolder or vim.cmd.lnewer
          command({ count = math.abs(list.nr - current), mods = { silent = true } })
        end)
      end
      vim.fn.setloclist(win, {}, 'a', { id = list.id, idx = selection.index })
    end
  end
end

function M.open(s, items, title)
  local win = s.right_win
  if s.closed or not api.nvim_win_is_valid(win) then
    return
  end
  local matches, entries, lines = {}, {}, {}
  for _, item in ipairs(items) do
    if s:file_visible(item.location.path) then
      matches[#matches + 1] = item
    end
  end
  if #matches == 0 then
    local config = require('tatara.config')
    config.notify(config.text('No matches.'))
    return
  end
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_name(buf, 'tatara://' .. s.id .. '/search/' .. tostring(vim.uv.hrtime()))
  local head, merge_base, number = s:revision().head, s:revision().mergeBase, s.detail.item.id.number
  for index, hit in ipairs(matches) do
    local location = hit.location
    local label = location.path .. ':' .. location.line .. ' · ' .. location.side
    lines[index] = label .. ' │ ' .. hit.excerpt
    entries[index] = { bufnr = buf, lnum = index, col = 1, text = lines[index], valid = 1 }
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true

  -- A location list can jump synchronously. Its result buffer provides real
  -- rows immediately, then the selected row resolves to the immutable diff.
  local scheduled
  api.nvim_create_autocmd({ 'BufEnter', 'CursorMoved' }, {
    group = s.group,
    buffer = buf,
    callback = function()
      local target = api.nvim_get_current_win()
      if (target ~= s.right_win and target ~= s.left_win) or scheduled then
        return
      end
      scheduled = true
      vim.schedule(function()
        scheduled = false
        if s.closed or not api.nvim_win_is_valid(target) or api.nvim_win_get_buf(target) ~= buf then
          return
        end
        local previous = s.pane_views[target]
        if previous and api.nvim_buf_is_valid(previous.buf) and previous.buf ~= buf then
          api.nvim_win_call(target, function()
            vim.cmd.buffer({
              args = { tostring(previous.buf) },
              mods = { hide = true, keepalt = true, keepjumps = true },
            })
            vim.fn.winrestview(previous.view)
          end)
        end
        if
          s.opening
          or number ~= s.detail.item.id.number
          or head ~= s:revision().head
          or merge_base ~= s:revision().mergeBase
          or api.nvim_get_current_win() ~= target
        then
          return
        end
        local active = vim.fn.getloclist(target, { context = 0, idx = 0 })
        local hit = type(active.context) == 'table' and active.context.buf == buf and matches[active.idx]
        if hit then
          s:open_file(hit.location.path, {
            side = hit.location.side,
            line = hit.location.line,
            column = hit.column,
            encoding = 'utf-16',
            ranges = hit.ranges,
            search_list = { buf = buf, index = active.idx },
          })
        end
      end)
    end,
  })
  local options = {
    title = title,
    items = entries,
    context = { buf = buf, session = s.id },
    quickfixtextfunc = function(info)
      local display = {}
      for index = info.start_idx, info.end_idx do
        display[#display + 1] = lines[index]
      end
      return display
    end,
  }
  s.search_result_lists = s.search_result_lists or {}
  s.search_result_lists[buf] = options
  api.nvim_win_call(win, function()
    vim.fn.setloclist(0, {}, ' ', options)
    vim.cmd.lopen()
  end)
  local list = vim.fn.getloclist(win, { winid = 0 })
  if list.winid and list.winid ~= 0 then
    s:own_child_window(list.winid)
    api.nvim_set_current_win(list.winid)
    local list_buf = api.nvim_win_get_buf(list.winid)
    vim.keymap.set('n', { '<Esc>', 'q' }, function()
      local context = vim.fn.getloclist(0, { context = 0 }).context
      if type(context) == 'table' and context.session == s.id then
        vim.cmd.lclose()
      end
    end, { buffer = list_buf, desc = 'Tatara: close search results' })
  end
  s.search_result_buffers = s.search_result_buffers or {}
  s.search_result_buffers[#s.search_result_buffers + 1] = buf
  -- The window's native location stack holds at most ten lists.
  if #s.search_result_buffers > 10 then
    local expired = table.remove(s.search_result_buffers, 1)
    s.search_result_lists[expired] = nil
    if api.nvim_buf_is_valid(expired) and #vim.fn.win_findbuf(expired) == 0 then
      api.nvim_buf_delete(expired, {})
    end
  end
end

return M
