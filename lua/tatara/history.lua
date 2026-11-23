-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local api = vim.api
local C = require('tatara.config')
local t = C.text
local M = {}
local sections = { overview = true, discussion = true, checks = true }
local views = { combined = true, unified = true, diff = true, source = true }

local function valid(win)
  return win and api.nvim_win_is_valid(win)
end

local function checkpoint(s)
  local mode = s.mode
  if not sections[mode] and not views[mode] then
    return
  end
  local win = api.nvim_get_current_win()
  if win ~= s.left_win and win ~= s.right_win then
    win = valid(s.active_source_win) and s.active_source_win or s.right_win
  end
  if not valid(win) or vim.b[api.nvim_win_get_buf(win)].tatara_dialog then
    return
  end
  return api.nvim_win_call(win, function()
    local ctx, view = s:context(), vim.fn.winsaveview()
    local source = views[mode] and s:source_at_cursor()
    return {
      number = ctx.number,
      head = ctx.head,
      mergeBase = ctx.merge_base,
      position = {
        view = mode,
        path = source and source.path or s.path,
        side = source and source.side or (win == s.left_win and 'LEFT' or 'RIGHT'),
        sourceLine = not not source,
        directory = mode == 'combined' and s.preview_directory or nil,
        sourceContext = mode == 'source' and s.current_result and s.current_result.path or nil,
        line = source and ctx.line or view.lnum,
        column = source and ctx.column or view.col,
        topLine = view.topline,
        leftColumn = view.leftcol,
        paired = valid(s.left_win) == true,
      },
    }
  end)
end

function M.save(s)
  if s.restoring_visit and s.restoring_visit.generation ~= s.file_generation then
    s.restoring_visit = nil
  end
  if
    not s.history_enabled
    or s.closed
    or s.opening
    or s.restoring_visit
    or not s.detail
    or s.detail.item.kind ~= 'pullRequest'
    or s.rpc.closed
  then
    return
  end
  local value = checkpoint(s)
  if not value or vim.deep_equal(value, s.saved_checkpoint) then
    return
  end
  s.saved_checkpoint = value
  local seconds, micros = vim.uv.gettimeofday()
  local payload = vim.tbl_extend('force', value, { visitedAt = seconds + micros / 1000000 })
  s.visit_request = s.rpc:request('review.visit', payload, function(_, err)
    if err and not s.closed then
      if s.saved_checkpoint == value then
        s.saved_checkpoint = nil
      end
      C.notify(t(err.message) .. ' ' .. ((err.data or {}).detail or ''), vim.log.levels.WARN)
    end
  end)
end

function M.flush(s)
  M.save(s)
  local id = s.visit_request
  if id and s.rpc.pending[id] then
    vim.wait(250, function()
      return not s.rpc.pending[id]
    end, 10)
  end
end

function M.attach(s)
  api.nvim_create_autocmd({ 'CursorMoved', 'WinEnter', 'WinScrolled' }, {
    group = s.group,
    callback = function()
      if s.closed or not s.detail or s.history_scheduled or not s:owns_window(api.nvim_get_current_win()) then
        return
      end
      s.history_scheduled = true
      vim.defer_fn(function()
        s.history_scheduled = nil
        if not s.closed and api.nvim_get_current_tabpage() == s.tab then
          M.save(s)
        end
      end, 250)
    end,
  })
  api.nvim_create_autocmd('TabLeave', {
    group = s.group,
    callback = function()
      if api.nvim_get_current_tabpage() == s.tab then
        M.save(s)
      end
    end,
  })
end

local function label(item)
  local visit, drafts = item.visit, item.drafts
  local position = visit.position
  local parts = { '#' .. visit.identity.number .. ' ' .. visit.title }
  if position.path then
    parts[#parts + 1] = position.path .. ':' .. position.line
  end
  if drafts > 0 then
    parts[#parts + 1] = t('Draft') .. ' ' .. drafts
  end
  return table.concat(parts, ' · ')
end

function M.start(s, resume_only)
  local generation = s.list_generation
  local function present(callback)
    s:present_file_view(s.file_generation, function()
      if generation == s.list_generation then
        callback()
      end
    end)
  end
  local function resume(item)
    s:open_item(item.visit.identity.number, 'pullRequest', item.visit)
  end
  s:call('review.history', {}, function(visits)
    if generation ~= s.list_generation then
      return
    end
    if #visits == 0 then
      present(function()
        s:open_item()
      end)
      return
    end
    if resume_only then
      present(function()
        resume(visits[1])
      end)
      return
    end
    local function choose(current)
      present(function()
        local options = { { action = 'resume', label = t('Resume review') .. ' · ' .. label(visits[1]) } }
        if current and current ~= vim.NIL then
          options[#options + 1] = {
            action = 'current',
            label = t('Open current branch PR') .. ' · #' .. current.id.number .. ' ' .. current.title,
          }
        end
        vim.list_extend(options, {
          { action = 'recent', label = t('Recently viewed pull requests') },
          { action = 'list', label = t('Pull requests') },
        })
        local function selected(option)
          if api.nvim_get_current_tabpage() ~= s.tab then
            return
          end
          if not option then
            s:close()
            if s.closed and api.nvim_tabpage_is_valid(s.previous_tab) then
              api.nvim_set_current_tabpage(s.previous_tab)
            end
          elseif option.action == 'resume' then
            resume(visits[1])
          elseif option.action == 'current' then
            s:open_item(current.id.number)
          elseif option.action == 'list' then
            s:list({ kind = 'pullRequest' })
          else
            s:select(visits, {
              prompt = t('Recently viewed pull requests'),
              kind = 'tatara.recent_reviews',
              format_item = label,
            }, function(item)
              if api.nvim_get_current_tabpage() == s.tab then
                if item then
                  resume(item)
                else
                  choose(current)
                end
              end
            end)
          end
        end
        s:select(options, {
          prompt = t('Open a pull request'),
          kind = 'tatara.resume_review',
          format_item = function(option)
            return option.label
          end,
        }, selected)
      end)
    end
    s:call('review.current', {}, choose, false, function(message)
      C.notify(message, vim.log.levels.WARN)
      choose()
      return true
    end)
  end, false)
end

function M.restore_view(s, position)
  local win = position.side == 'LEFT' and valid(s.left_win) and s.left_win or s.right_win
  if not valid(win) or s.mode ~= position.view then
    return
  end
  local count = api.nvim_buf_line_count(api.nvim_win_get_buf(win))
  local cursor = api.nvim_win_get_cursor(win)
  if sections[position.view] or not position.path or position.sourceLine == false then
    local line = math.min(position.line, count)
    local text = api.nvim_buf_get_lines(api.nvim_win_get_buf(win), line - 1, line, false)[1]
    cursor = { line, math.min(position.column, #text) }
  end
  api.nvim_set_current_win(win)
  api.nvim_win_set_cursor(win, cursor)
  if position.paired == (valid(s.left_win) == true) then
    api.nvim_win_call(win, function()
      local view = vim.fn.winsaveview()
      view.topline, view.leftcol = math.min(position.topLine, count), position.leftColumn
      vim.fn.winrestview(view)
    end)
  end
  if valid(s.left_win) then
    local buffers = s.mode == 'diff' and s.current_buffers or s.projection_buffers
    if buffers then
      require('tatara.diff').sync(buffers, { s.left_win, s.right_win }, win)
    end
  end
  s:update_sticky()
end

function M.restore(s, visit)
  local identity, position = visit.identity, visit.position
  if identity.head ~= s:revision().head or identity.mergeBase ~= s:revision().mergeBase then
    C.notify(t('The pull request changed since your last visit. Earlier drafts are in Saved reviews.'))
    return false
  end
  if sections[position.view] then
    s[position.view](s)
    M.restore_view(s, position)
  else
    s.restoring_visit = { position = position, generation = s.file_generation + 1 }
    local target = vim.tbl_extend('force', position, { record_jump = false, native = position.view ~= 'unified' })
    if position.sourceLine == false then
      target.line = nil
    end
    if position.view == 'combined' then
      s:combined(false, position.directory, false, target)
    elseif position.view == 'unified' and position.path then
      s:show_file_projection(position.path, target, true)
    elseif position.view == 'diff' and position.path then
      s:open_file(position.path, target)
    elseif position.view == 'source' and position.sourceContext and position.path then
      target.visit_source = position
      s:open_file(position.sourceContext, target)
    else
      s.restoring_visit = nil
      return false
    end
  end
  return true
end

function M.finish(s)
  local pending = s.restoring_visit
  if pending then
    s.restoring_visit = nil
    if pending.generation == s.file_generation then
      M.restore_view(s, pending.position)
    end
  end
  M.save(s)
end

return M
