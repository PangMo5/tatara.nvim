-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only
local api = vim.api
local M = {}
local preview_characters = 4096
local preview_rows = 16
local function known(x)
  return x ~= nil and x ~= vim.NIL
end
local function wrap(text, width, limit)
  limit = limit or math.huge
  local lines = {}
  for source in (text .. '\n'):gmatch('(.-)\n') do
    if #lines == limit then
      return lines, true
    end
    local line = ''
    for _, char in ipairs(vim.fn.split(source, [[\zs]])) do
      if vim.fn.strdisplaywidth(line .. char) > width then
        if line ~= '' then
          lines[#lines + 1] = line
        end
        if #lines == limit or vim.fn.strdisplaywidth(char) > width then
          return lines, true
        end
        line = ''
      end
      line = line .. char
    end
    lines[#lines + 1] = line
  end
  return lines, false
end
local function preview(title, body, pending, width)
  if width == 1 then
    return { { { vim.fn.strdisplaywidth('…') == 1 and '…' or '.', 'TataraText' } } }, 0, 0
  end
  local prefix = '  │ '
  local prefix_width = vim.fn.strdisplaywidth(prefix)
  if width >= prefix_width + 2 then
    width = width - prefix_width
  else
    prefix = ''
    prefix_width = 0
  end
  local lines = {}
  local function add_rows(text_rows, highlight)
    for _, text in ipairs(text_rows) do
      lines[#lines + 1] = { { prefix, 'TataraBorder' }, { text, highlight } }
    end
  end
  add_rows(wrap(title, width), pending and 'TataraPending' or 'DiagnosticHint')
  add_rows({ '' }, 'TataraBorder')
  local body_offset = #lines
  local excerpt = vim.fn.strcharpart(body, 0, preview_characters, 1)
  local text_rows, truncated = wrap(excerpt:gsub('\r\n', '\n'):gsub('\t', '    '), width, preview_rows)
  add_rows(text_rows, 'TataraText')
  if truncated or #excerpt < #body then
    add_rows(wrap(pending and '… :Tatara drafts' or '… :Tatara discussion', width), 'TataraText')
  end
  add_rows({ '' }, 'TataraBorder')
  lines[#lines + 1] = { { '', 'Normal' } }
  return lines, body_offset, prefix_width
end
local function render(s, group, selected)
  if not api.nvim_buf_is_valid(group.buf) then
    return
  end
  local lines = {}
  for _, part in ipairs(group.parts) do
    for i = part.first, part.first + (part.visible or part.length) - 1 do
      local line = group.lines[i]
      if part == selected and i == part.first then
        selected.screen_offset = #lines
        line = vim.tbl_map(function(chunk)
          return { chunk[1], 'TataraSelected' }
        end, line)
        if line[1][1]:sub(1, 2) == '  ' then
          line[1][1] = '>' .. line[1][1]:sub(2)
        end
      end
      lines[#lines + 1] = line
    end
  end
  group.visible_rows = #lines
  group.mark = api.nvim_buf_set_extmark(group.buf, s.conversation_ns, group.row, 0, {
    id = group.mark,
    virt_lines = lines,
    virt_lines_above = group.above,
    virt_lines_leftcol = true,
  })
end

-- Neovim keeps its real cursor visible. A taller-than-window group can put a
-- virtual card beyond both adjacent source lines. Collapse neighbors in place
-- and mirror the same height changes so the selected card stays reachable.
local function compact(group, card, height)
  local affected = { [group] = true }
  local limit = height and math.max(1, height - 4)
  local collapse = card and #group.lines > limit
  local neighbors = collapse and math.max(0, limit - card.length)
  for _, part in ipairs(group.parts) do
    local visible
    if collapse then
      if part == card then
        visible = math.min(limit, part.length)
      elseif part.index and math.abs(part.index - card.index) <= math.floor(neighbors / 2) then
        visible = 1
      else
        visible = 0
      end
    end
    part.visible = visible
    if part.mirror then
      part.mirror.visible = visible
      affected[part.mirror.group] = true
    end
  end
  return affected
end

local function selected(s)
  local focus = s.comment_focus
  if focus and api.nvim_win_is_valid(focus.win) and api.nvim_win_get_buf(focus.win) == focus.buf then
    return focus
  end
end

function M.focused(s)
  local focus = selected(s)
  if not focus then
    return
  end
  local current = api.nvim_get_current_win()
  if
    current == focus.reader
    or (current == focus.win and vim.deep_equal(api.nvim_win_get_cursor(focus.win), focus.cursor))
  then
    return focus.card.comment
  end
end

function M.clear_focus(s)
  local focus = s.comment_focus
  s.comment_focus = nil
  if focus then
    if focus.reader and api.nvim_win_is_valid(focus.reader) then
      if api.nvim_get_current_win() == focus.reader and api.nvim_win_is_valid(focus.win) then
        api.nvim_set_current_win(focus.win)
      end
      api.nvim_win_close(focus.reader, true)
    end
    local index = s.comment_cards and s.comment_cards[focus.buf]
    if index and index.by_key[focus.card.comment.key] == focus.card then
      for group in pairs(compact(focus.card.group)) do
        render(s, group)
      end
    end
  end
  if s.comment_action_request then
    s:cancel(s.comment_action_request)
    s.comment_action_request = nil
  end
end

local function card_rows(win, card)
  local group = card.group
  local pos = vim.fn.screenpos(win, group.row + 1, 1)
  if pos.row == 0 then
    return
  end
  local height = api.nvim_win_text_height(win, { start_row = group.row, end_row = group.row, start_vcol = 0 })
  local header = group.above and pos.row - group.visible_rows or pos.row + height.all - height.fill
  header = header + card.screen_offset
  local visible = card.visible or card.length
  local body = header + math.min(card.body_offset, visible - 1)
  local last = math.max(body, header + visible - 2)
  return body, last
end

local function pane_rows(win)
  local position = api.nvim_win_get_position(win)
  local first = position[1] + (vim.wo[win].winbar ~= '' and 2 or 1)
  return first, first + api.nvim_win_get_height(win) - 1, position[2]
end

local function reader_buffer(s)
  if s.comment_reader_buf and api.nvim_buf_is_valid(s.comment_reader_buf) then
    return s.comment_reader_buf
  end
  local buf = api.nvim_create_buf(false, true)
  s.comment_reader_buf = buf
  api.nvim_buf_set_name(buf, 'tatara://' .. s.id .. '/inline-comment')
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].swapfile = false
  vim.bo[buf].readonly = true
  vim.bo[buf].modifiable = false
  vim.bo[buf].tabstop = 4
  s:install_comment_maps(buf)
  s:map(buf, 'n', 'comment_escape', function()
    if vim.v.hlsearch == 1 then
      vim.cmd.nohlsearch()
    elseif M.focused(s) then
      M.clear_focus(s)
      require('tatara.chrome').refresh(s, false)
    end
  end)
  local actions = {
    open = function()
      s:inline_comment_action()
    end,
    refresh = function()
      s:inline_comment_action('r')
    end,
    previous_comment = function()
      s:jump_comment(-1)
    end,
    next_comment = function()
      s:jump_comment(1)
    end,
    comments = function()
      s:comments(true)
    end,
    close = function()
      M.clear_focus(s)
      require('tatara.chrome').refresh(s, false)
    end,
  }
  for action, callback in pairs(actions) do
    s:map(buf, 'n', action, callback)
  end
  return buf
end

-- The border and highlighted title are the original card. Its body is a
-- native read-only window occupying that card's existing rows in the diff.
function M.update_reader(s, enter, at_end)
  local focus = selected(s)
  if not focus then
    if s.comment_focus then
      M.clear_focus(s)
    end
    return
  end
  local win, card = focus.win, focus.card
  local body, last = card_rows(win, card)
  local first, bottom, left = pane_rows(win)
  if not body or body > bottom or last < first then
    if not enter then
      M.clear_focus(s)
    end
    return
  end
  local col = math.min(card.body_column, api.nvim_win_get_width(win) - 1)
  local config = {
    relative = 'editor',
    anchor = 'NW',
    row = math.max(first, body) - 1,
    col = left + col,
    height = math.min(last, bottom) - math.max(first, body) + 1,
    width = api.nvim_win_get_width(win) - col,
    border = 'none',
    zindex = 35,
  }
  if focus.reader and api.nvim_win_is_valid(focus.reader) then
    if not vim.deep_equal(focus.reader_config, config) then
      api.nvim_win_set_config(focus.reader, config)
      focus.reader_config = config
    end
    return
  end
  if not enter then
    return
  end
  local buf = reader_buffer(s)
  vim.bo[buf].readonly = false
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(card.comment.body:gsub('\r\n', '\n'), '\n', { plain = true }))
  vim.bo[buf].modified = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
  local reader = api.nvim_open_win(buf, false, vim.tbl_extend('force', config, { style = 'minimal' }))
  s:own_child_window(reader)
  focus.reader = reader
  focus.reader_config = config
  vim.wo[reader].wrap = true
  vim.wo[reader].linebreak = false
  vim.wo[reader].smoothscroll = true
  vim.wo[reader].scrolloff = 0
  vim.wo[reader].cursorline = true
  vim.wo[reader].fillchars = 'eob: '
  vim.wo[reader].winhl = 'Normal:TataraText,NormalFloat:TataraText,CursorLine:TataraTreeSelection'
  api.nvim_set_current_win(reader)
  api.nvim_win_set_cursor(reader, { 1, 0 })
  if at_end then
    vim.cmd('normal! G$')
  end
  api.nvim_create_autocmd('WinClosed', {
    group = s.group,
    pattern = tostring(reader),
    once = true,
    callback = function()
      vim.schedule(function()
        if s.comment_focus == focus then
          M.clear_focus(s)
        end
      end)
    end,
  })
end

local function select_card(s, win, card, at_end)
  local previous = selected(s)
  if previous and previous.card == card and previous.reader and api.nvim_win_is_valid(previous.reader) then
    api.nvim_set_current_win(previous.reader)
    return
  end
  local group = card.group
  local anchor = group.row + 1
  local column = previous and previous.column or api.nvim_win_get_cursor(win)[2]
  M.clear_focus(s)
  api.nvim_set_current_win(win)
  local length = #api.nvim_buf_get_lines(group.buf, anchor - 1, anchor, true)[1]
  api.nvim_win_set_cursor(win, { anchor, math.min(column, length) })
  api.nvim_win_call(win, function()
    vim.cmd('normal! zv')
  end)
  for changed in pairs(compact(group, card, api.nvim_win_get_height(win))) do
    render(s, changed, changed == group and card or nil)
  end
  local body, last = card_rows(win, card)
  local top, bottom = pane_rows(win)
  if not group.above and (not body or last > bottom) then
    api.nvim_win_call(win, function()
      vim.cmd('normal! zt')
    end)
  elseif group.above and body and body < top then
    api.nvim_win_call(win, function()
      vim.cmd('normal! ' .. (top - body) .. vim.keycode('<C-y>'))
    end)
  end
  s.comment_focus = { win = win, buf = group.buf, card = card, column = column, cursor = api.nvim_win_get_cursor(win) }
  M.update_reader(s, true, at_end)
end

function M.focus(s, win, key, anchor)
  local buf = api.nvim_win_get_buf(win)
  local cards = s.comment_cards and s.comment_cards[buf]
  local card = cards and cards.by_key[key]
  if not card then
    return false
  end
  local doc = anchor and require('tatara.diff').document(buf)
  if doc then
    local location = doc.locations[card.group.row + 1]
    local alternate = location and location.alternate
    if
      not location
      or location.path ~= anchor.path
      or not (
        (location.side == anchor.side and location.line == anchor.line)
        or (alternate and alternate.side == anchor.side and alternate.line == anchor.line)
      )
    then
      return false
    end
  end
  select_card(s, win, card)
  return true
end

local function step_once(s, direction, motion)
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local focus = M.focused(s) and s.comment_focus
  if focus then
    if win == focus.reader then
      local cursor = api.nvim_win_get_cursor(win)
      vim.cmd('normal! g' .. motion)
      if not vim.deep_equal(cursor, api.nvim_win_get_cursor(win)) then
        return
      end
    end
    local card = focus.card
    local group = card.group
    local neighbor = group.cards[card.index + direction]
    if neighbor then
      select_card(s, focus.win, neighbor, direction < 0)
      return
    end
    M.clear_focus(s)
    local anchor = group.row + 1
    local length = #api.nvim_buf_get_lines(group.buf, anchor - 1, anchor, true)[1]
    api.nvim_win_set_cursor(focus.win, { anchor, math.min(focus.column, length) })
    if (direction > 0 and not group.above) or (direction < 0 and group.above) then
      vim.cmd('normal! ' .. motion)
    end
    return
  end
  local row = api.nvim_win_get_cursor(win)[1]
  local index = s.comment_cards and s.comment_cards[buf]
  if not index then
    vim.cmd('normal! ' .. motion)
  elseif direction > 0 then
    local group = index.after[row]
    if group and #group.cards > 0 then
      select_card(s, win, group.cards[1])
    else
      vim.cmd('normal! j')
    end
  else
    vim.cmd('normal! k')
    local previous = api.nvim_win_get_cursor(win)[1]
    local group = previous ~= row and index.after[previous] or row == 1 and index.above
    if group and #group.cards > 0 then
      select_card(s, win, group.cards[#group.cards], true)
    end
  end
end

function M.step(s, direction)
  local motion = direction > 0 and 'j' or 'k'
  local count = vim.v.count1
  local index = s.comment_cards and s.comment_cards[api.nvim_get_current_buf()]
  if not M.focused(s) and (not index or next(index.by_key) == nil) then
    vim.cmd('normal! ' .. count .. motion)
    return
  end
  for _ = 1, count do
    step_once(s, direction, motion)
  end
end

function M.paint(s, results, buffers, projections)
  s.conversation_ns = s.conversation_ns or api.nvim_create_namespace('tatara.conversations.' .. s.id)
  local map, headers, opposite = { LEFT = {}, RIGHT = {} }, { LEFT = {}, RIGHT = {} }, { LEFT = {}, RIGHT = {} }
  local current_focus = selected(s)
  local indexes = {}
  s.comment_cards = s.comment_cards or {}
  local allowed = {}
  for _, result in ipairs(results) do
    allowed[result.path] = true
  end
  for side, buf in pairs(buffers) do
    indexes[buf] = { by_key = {}, after = {} }
    s.comment_cards[buf] = indexes[buf]
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_clear_namespace(buf, s.conversation_ns, 0, -1)
    end
    if projections then
      local doc = require('tatara.diff').document(buf)
      for row, location in pairs(doc.locations) do
        map[location.side][location.path .. ':' .. location.line] = { buf = buf, row = row }
        if location.alternate then
          map[location.alternate.side][location.path .. ':' .. location.alternate.line] = { buf = buf, row = row }
        end
      end
      for row, path in pairs(doc.headers) do
        headers[side][path] = { buf = buf, row = row }
        if not buffers.LEFT then
          headers.LEFT[path] = { buf = buf, row = row }
        end
      end
    else
      for _, result in ipairs(results) do
        headers[side][result.path] = { buf = buf, row = 0 }
      end
    end
  end
  for _, result in ipairs(results) do
    local previous = { 0, 0 }
    for _, pair in ipairs(known(result.diff) and known(result.diff.alignment) and result.diff.alignment or {}) do
      for i = 1, 2 do
        if known(pair[i]) then
          previous[i] = pair[i]
        end
      end
      for i, side in ipairs({ 'LEFT', 'RIGHT' }) do
        if known(pair[i]) then
          opposite[side][result.path .. ':' .. pair[i]] = previous[i == 1 and 2 or 1]
        end
      end
    end
  end
  local rows = {}
  local function append(target, lines)
    if not target or not target.buf then
      return
    end
    rows[target.buf] = rows[target.buf] or {}
    local index = rows[target.buf]
    index[target.row] = index[target.row] or { buf = target.buf, lines = {}, cards = {}, parts = {} }
    local group = index[target.row]
    local part = { group = group, first = #group.lines + 1, length = #lines }
    group.parts[#group.parts + 1] = part
    vim.list_extend(group.lines, lines)
    return part
  end
  local function add(path, side, line, title, body, pending, outdated, comment)
    if not allowed[path] then
      return
    end
    local target
    if projections then
      target = map[side][path .. ':' .. tostring(line)]
    elseif buffers[side] and known(line) then
      target = { buf = buffers[side], row = line }
    end
    if outdated or not target then
      target = headers[side][path]
    end
    if not target then
      return
    end
    local win = s.right_win
    if buffers.LEFT and target.buf == buffers.LEFT then
      win = s.left_win
    end
    local width = win and api.nvim_win_is_valid(win) and api.nvim_win_get_width(win) or 60
    local lines, body_offset, body_column = preview(title, body, pending, width)
    local part = append(target, lines)
    if comment and comment.key then
      part.comment = comment
      part.body_offset, part.body_column = body_offset, body_column
      part.index = #part.group.cards + 1
      part.group.cards[part.index] = part
      indexes[target.buf].by_key[comment.key] = part
    end
    if buffers.LEFT and buffers.RIGHT and buffers.LEFT ~= buffers.RIGHT then
      local other = side == 'LEFT' and 'RIGHT' or 'LEFT'
      local n = opposite[side][path .. ':' .. tostring(line)] or 0
      local counterpart
      if projections then
        counterpart = { buf = buffers[other], row = target.row }
      else
        counterpart = { buf = buffers[other], row = n }
      end
      local blank = {}
      for _ = 1, #lines do
        blank[#blank + 1] = { { '', 'Normal' } }
      end
      local mirror = append(counterpart, blank)
      if mirror then
        part.mirror, mirror.mirror = mirror, part
      end
    end
  end
  for _, item in ipairs(s.draft) do
    add(
      item.path,
      item.side,
      item.line,
      require('tatara.config').text('Pending review') .. ' · ' .. item.side .. ':' .. item.line,
      item.body,
      true,
      false
    )
  end
  for _, item in ipairs(s.detail.comments) do
    local a = item.anchor
    if known(a) and a.subjectType == 'file' then
      add(
        a.path,
        'RIGHT',
        nil,
        '@' .. item.author .. ' · ' .. require('tatara.config').text('File comment'),
        item.body,
        false,
        true,
        item
      )
    elseif known(a) and known(a.side) then
      local old = not known(a.line)
      add(
        a.path,
        a.side,
        known(a.line) and a.line or 1,
        '@'
          .. item.author
          .. ' · '
          .. a.side
          .. ':'
          .. (known(a.line) and a.line or a.originalLine or '—')
          .. (old and (' · ' .. require('tatara.config').text('Outdated')) or ''),
        item.body,
        false,
        old,
        item
      )
    end
  end
  for buf, entries in pairs(rows) do
    local count = api.nvim_buf_line_count(buf)
    for row, group in pairs(entries) do
      group.row = math.max(0, math.min(count, row) - 1)
      group.above = row == 0
      if group.above then
        indexes[buf].above = group
      else
        indexes[buf].after[group.row + 1] = group
      end
    end
  end
  local focus_card = current_focus
    and indexes[current_focus.buf]
    and indexes[current_focus.buf].by_key[current_focus.card.comment.key]
  if focus_card then
    current_focus.card = focus_card
    compact(focus_card.group, focus_card, api.nvim_win_get_height(current_focus.win))
  elseif current_focus and indexes[current_focus.buf] then
    M.clear_focus(s)
  end
  for _, entries in pairs(rows) do
    for _, group in pairs(entries) do
      render(s, group, focus_card and focus_card.group == group and focus_card or nil)
    end
  end
  if s.comment_focus then
    M.update_reader(s)
  end
end
return M
