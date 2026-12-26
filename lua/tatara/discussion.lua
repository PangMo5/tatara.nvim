-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local C = require('tatara.config')
local conversations = require('tatara.conversations')
local api = vim.api
local t = C.text
local function known(x)
  return x ~= nil and x ~= vim.NIL
end
local names = {
  reply = 'Reply',
  edit = 'Edit comment',
  delete = 'Delete comment',
  react = 'React to comment',
  resolve = 'Resolve thread',
  unresolve = 'Reopen thread',
  copy = 'Copy',
  permalink = 'Open in browser',
}
local reactions = { 'THUMBS_UP', 'THUMBS_DOWN', 'LAUGH', 'HOORAY', 'CONFUSED', 'HEART', 'ROCKET', 'EYES' }
return function(Session)
  function Session:render_review_drafts(form)
    if self.form ~= form then
      return
    end
    local title = t(self.opts.local_base and 'Local comments' or 'Pending review')
    local hints = 'Enter · ' .. t('Edit') .. '   d · ' .. t('Remove') .. '   o · ' .. t('Open file')
    if self.opts.local_base then
      hints = hints .. '   y · ' .. t('Copy review for AI')
    end
    if not form.list_buf then
      form.list_buf = api.nvim_create_buf(false, true)
      api.nvim_buf_set_name(form.list_buf, 'tatara://' .. self.id .. '/review-drafts')
      vim.bo[form.list_buf].bufhidden = 'hide'
      vim.b[form.list_buf].tatara_dialog = {
        title = title,
        hints = hints,
      }
      local function current()
        return self.draft[api.nvim_win_get_cursor(0)[1]]
      end
      vim.keymap.set('n', 'd', function()
        local item = current()
        if not item then
          return
        end
        self:select({ t('Cancel'), t('Remove') }, {
          kind = 'tatara.remove_draft',
          prompt = t('Remove pending comment') .. ' · ' .. item.path .. ':' .. item.line,
        }, function(choice)
          if
            choice ~= t('Remove')
            or self.form ~= form
            or api.nvim_get_current_buf() ~= form.list_buf
            or current() ~= item
          then
            return
          end
          self:call('draft.remove', {
            id = item.id,
            expectedBody = item.body,
            head = form.head,
            number = form.number,
            mergeBase = form.mergeBase,
          }, function(items)
            self.draft = items
            self:render_review_drafts(form)
            self:repaint()
            self:render_files()
            self:emit('DraftChanged', { count = #items })
          end)
        end)
      end, { buffer = form.list_buf, desc = 'Tatara: remove pending comment' })
      vim.keymap.set('n', '<CR>', function()
        local item = current()
        if not item then
          return
        end
        self:float(
          vim.split(item.body, '\n', { plain = true }),
          t('Edit comment'),
          true,
          function(body, close)
            local comment = vim.deepcopy(item)
            comment.id = nil
            comment.body = body
            self:call('draft.update', {
              id = item.id,
              comment = comment,
              expectedBody = item.body,
              head = form.head,
              number = form.number,
              mergeBase = form.mergeBase,
            }, function(items)
              self.draft = items
              close(true)
              self:render_review_drafts(form)
              self:repaint()
              self:emit('DraftChanged', { count = #items })
            end)
          end,
          'draft:' .. item.id,
          { parent = form.windows.drafts, footer = ':write · ' .. t('Save') .. '   Esc/q · ' .. t('Back') }
        )
      end, { buffer = form.list_buf, desc = 'Tatara: edit pending comment' })
      vim.keymap.set('n', 'o', function()
        local item = current()
        if not item then
          return
        end
        require('tatara.forms').close(self, false)
        self:open_file(item.path, { side = item.side, line = item.line, native = true })
      end, { buffer = form.list_buf, desc = 'Tatara: pending comment source' })
      if self.opts.local_base then
        vim.keymap.set('n', 'y', function()
          self:export_review('markdown', 'clipboard')
        end, { buffer = form.list_buf, desc = 'Tatara: copy review for AI' })
      end
    end
    local lines = {}
    for _, item in ipairs(self.draft) do
      lines[#lines + 1] = item.path
        .. ':'
        .. (item.start_line and (item.start_line .. '–') or '')
        .. item.line
        .. ' · '
        .. item.side
        .. '  '
        .. require('tatara.chrome').fit(item.body:gsub('\n', ' '), 100)
    end
    if #lines == 0 then
      lines = { t('No pending comments.') }
    end
    vim.bo[form.list_buf].modifiable = true
    api.nvim_buf_set_lines(form.list_buf, 0, -1, false, lines)
    vim.bo[form.list_buf].modifiable = false
    if not form.windows.drafts or not api.nvim_win_is_valid(form.windows.drafts) then
      form.windows.drafts = api.nvim_open_win(form.list_buf, false, { split = 'below', win = self.right_win })
      vim.wo[form.windows.drafts].number = false
      vim.wo[form.windows.drafts].relativenumber = false
      vim.wo[form.windows.drafts].cursorline = true
    end
    api.nvim_win_resize(form.windows.drafts, -1, math.max(3, math.min(7, #lines + 1)), {})
    local win = form.windows.drafts
    require('tatara.chrome').panel(self, win, title .. ' · ' .. #self.draft, hints)
  end
  function Session:review()
    if not self.detail or self.opening then
      return
    end
    if self.form and self.form.kind == 'review' then
      require('tatara.forms').resume(self)
      return
    end
    local form
    form = require('tatara.forms').open(
      self,
      'review',
      t(self.opts.local_base and 'Local comments' or 'Finish review'),
      (self.review_state or {}).summary or '',
      'review',
      function(body, state)
        local event = self.opts.local_base and 'COMMENT' or ({ 'COMMENT', 'APPROVE', 'REQUEST_CHANGES' })[state.event]
        local tick = api.nvim_buf_get_changedtick(state.buf)
        state.edit = (state.edit or 0) + 1
        local edit = state.edit
        local function current()
          return self.form == state
            and self.mode == 'review'
            and state.edit == edit
            and api.nvim_buf_is_valid(state.buf)
            and tick == api.nvim_buf_get_changedtick(state.buf)
            and (self.opts.local_base or event == ({ 'COMMENT', 'APPROVE', 'REQUEST_CHANGES' })[state.event])
        end
        self:call(
          'review.summary',
          { body = body, event = event, head = state.head, number = state.number, mergeBase = state.mergeBase },
          function(saved)
            if not current() then
              return
            end
            self:apply_review_state(saved)
            self:render_review_drafts(state)
            if self.opts.local_base then
              self.composer_drafts[state.cache] = nil
              C.notify(t('Saved'))
              return
            end
            self:call('review.preview', {
              event = event,
              body = body,
              head = state.head,
              number = state.number,
              mergeBase = state.mergeBase,
            }, function(value)
              if current() then
                self:preview(value)
              else
                self:dismiss_preview(value)
              end
            end)
          end
        )
      end
    )
    if self.opts.local_base then
      form.render = function()
        self:render_review_drafts(form)
      end
      form.render()
      vim.b[form.buf].tatara_dialog = {
        title = t('Local comments'),
        hints = ':write · ' .. t('Save') .. '   Esc/q · ' .. t('Back'),
      }
      require('tatara.chrome').refresh(self, true)
      return
    end
    self.review_events = self.review_events or {}
    form.event = self.review_events[form.cache]
      or ({ COMMENT = 1, APPROVE = 2, REQUEST_CHANGES = 3 })[(self.review_state or {}).event]
      or 1
    local function select_event(index)
      if self.form ~= form then
        return
      end
      form.event = index
      self.review_events[form.cache] = index
      require('tatara.chrome').refresh(self, true)
    end
    for index = 1, self.detail.item.kind == 'issue' and 1 or 3 do
      vim.keymap.set('n', 'g' .. index, function()
        select_event(index)
      end, { buffer = form.buf, desc = 'Tatara: select review event' })
    end
    form.set_event = select_event
    form.render = function()
      self:render_review_drafts(form)
    end
    form.render()
    vim.b[form.buf].tatara_dialog = {
      title = t('Finish review'),
      hints = ':write · ' .. t('Preview') .. (self.detail.item.kind == 'issue' and '' or '   g1/g2/g3 · ' .. t(
        'Comment'
      ) .. '/' .. t('Approve') .. '/' .. t('Request changes')) .. '   Esc/q · ' .. t('Back'),
    }
    api.nvim_set_current_win(self.right_win)
    require('tatara.chrome').refresh(self, true)
    vim.cmd.startinsert()
  end
  function Session:drafts()
    if not self.form or self.form.kind ~= 'review' then
      self:review()
    end
    local win = self.form and self.form.windows.drafts
    if win and api.nvim_win_is_valid(win) then
      vim.cmd.stopinsert()
      api.nvim_set_current_win(win)
    end
  end
  function Session:comment_actions(selected, context, view)
    local owner =
      { head = self:revision().head, mergeBase = self:revision().mergeBase, number = self.detail.item.id.number }
    local comment = context.comment
    local function mutation(action, reaction)
      local function preview(body, close)
        self:call('comment.preview', {
          key = selected.key,
          operation = action,
          body = body,
          reaction = reaction,
          expectedBody = comment.body,
          expectedUpdatedAt = comment.updatedAt,
          head = owner.head,
          number = owner.number,
          mergeBase = owner.mergeBase,
        }, function(value)
          if close then
            close()
          end
          if view.before_preview then
            view.before_preview()
          end
          self:preview(value, view.return_to_comment)
        end)
      end
      if action == 'reply' or action == 'edit' then
        self:float(
          vim.split(action == 'edit' and comment.body or '', '\n', { plain = true }),
          t('Write your review'),
          true,
          preview,
          'published:' .. selected.key .. ':' .. action,
          { parent = view.win, footer = ':write · ' .. t('Preview') .. '   Esc/q · ' .. t('Back') }
        )
      else
        preview('')
      end
    end
    local allowed, actions = {}, {}
    for _, action in ipairs(context.actions) do
      allowed[action] = true
    end
    local function add(key, action, run)
      if allowed[action] then
        actions[#actions + 1] = {
          key = key,
          label = t(names[action]),
          run = run or function()
            mutation(action)
          end,
        }
      end
    end
    add('r', 'reply')
    add('e', 'edit')
    add('a', 'react', function()
      self:select(reactions, {
        prompt = t('React to comment'),
        kind = 'tatara.reactions',
        format_item = function(value)
          for _, reaction in ipairs(context.reactions) do
            if value == reaction.content then
              return value .. ' ' .. reaction.count .. (reaction.viewerHasReacted and ' ✓' or '')
            end
          end
          return value
        end,
      }, function(value)
        if value then
          mutation('react', value)
        end
      end)
    end)
    add('s', allowed.resolve and 'resolve' or 'unresolve')
    add('d', 'delete')
    return actions
  end
  function Session:inline_comment_action(key)
    local selected = conversations.focused(self)
    if not selected then
      return false
    end
    if self.comment_action_request then
      self:cancel(self.comment_action_request)
    end
    local focus = self.comment_focus
    self.comment_action_request = self:call(
      'comment.context',
      { key = selected.key },
      function(context)
        self.comment_action_request = nil
        if self.comment_focus ~= focus or not conversations.focused(self) then
          return
        end
        local actions = self:comment_actions(selected, context, { win = focus.win })
        for _, action in ipairs(actions) do
          if action.key == key then
            action.run()
            return
          end
        end
        actions[#actions + 1] = {
          label = t('Copy'),
          run = function()
            vim.fn.setreg('+', context.comment.body)
            C.notify(t('Copied'))
          end,
        }
        if known(context.comment.url) then
          actions[#actions + 1] = {
            label = t('Open in browser'),
            run = function()
              vim.ui.open(context.comment.url)
            end,
          }
        end
        self:select(actions, {
          prompt = t('Comment actions'),
          kind = 'tatara.comment_actions',
          format_item = function(action)
            return action.label
          end,
        }, function(action)
          if action and self.comment_focus == focus then
            action.run()
          end
        end)
      end,
      true,
      function()
        self.comment_action_request = nil
      end
    )
    return true
  end
  function Session:reader(selected, position)
    if not self.detail then
      return
    end
    local comment = selected
    local root = known(comment.replyToID) and comment.replyToID or comment.id
    local thread = {}
    for _, value in ipairs(self.detail.comments) do
      if value.id == root or value.replyToID == root then
        thread[#thread + 1] = value
      end
    end
    if #thread == 0 then
      thread = { comment }
    end
    local lines = { '# @' .. comment.author, '' }
    if known(comment.anchor) and comment.anchor.subjectType == 'file' then
      lines[#lines + 1] = comment.anchor.path .. ' · ' .. t('File comment')
    elseif known(comment.anchor) then
      lines[#lines + 1] = comment.anchor.path
        .. ':'
        .. (known(comment.anchor.line) and comment.anchor.line or '—')
        .. ' · '
        .. (known(comment.anchor.side) and comment.anchor.side or '—')
    end
    local selected_line = 1
    for _, entry in ipairs(thread) do
      vim.list_extend(lines, { '', '## @' .. entry.author, '' })
      if entry.id == selected.id then
        selected_line = #lines + 1
      end
      vim.list_extend(lines, vim.split(entry.body, '\n', { plain = true }))
    end
    local request
    local keys = C.get().keymaps
    local footer = {}
    if keys.previous_comment then
      footer[#footer + 1] = keys.previous_comment .. ' ↑'
    end
    if keys.next_comment then
      footer[#footer + 1] = keys.next_comment .. ' ↓'
    end
    footer[#footer + 1] = 'Esc/q · ' .. t('Back')
    local buf, win, close_reader = self:float(lines, t('Comments'), false, nil, nil, {
      parent = position and position.win or self.right_win,
      anchor = position and position.row,
      footer = table.concat(footer, '   '),
      on_close = function()
        self:cancel(request)
      end,
    })
    api.nvim_win_set_cursor(win, { selected_line, 0 })
    api.nvim_win_call(win, function()
      vim.cmd('normal! zt')
    end)
    for action, direction in pairs({ next_comment = 1, previous_comment = -1 }) do
      if keys[action] then
        vim.keymap.set('n', keys[action], function()
          close_reader()
          self:jump_comment(direction, selected)
        end, { buffer = buf, desc = 'Tatara: ' .. action })
      end
    end
    vim.keymap.set('n', 'o', function()
      if known(comment.url) then
        vim.ui.open(comment.url)
      end
    end, { buffer = buf, desc = 'Tatara: comment permalink' })
    vim.keymap.set('n', 'y', function()
      vim.fn.setreg('+', comment.body)
      C.notify(t('Copied'))
    end, { buffer = buf, desc = 'Tatara: copy comment' })
    vim.keymap.set('n', '<CR>', function()
      local anchor = comment.anchor
      if known(anchor) and known(anchor.line) then
        close_reader()
        self:open_file(anchor.path, { side = anchor.side, line = anchor.line, native = true })
      end
    end, { buffer = buf, desc = 'Tatara: comment source' })

    request = self:call('comment.context', { key = selected.key }, function(context)
      request = nil
      if not api.nvim_win_is_valid(win) then
        return
      end
      comment = context.comment
      local details = { '' }
      if known(context.thread) then
        details[#details + 1] = t(context.thread.isResolved and 'Resolved' or 'Open')
      end
      for _, reaction in ipairs(context.reactions) do
        details[#details + 1] = reaction.content
          .. ' '
          .. reaction.count
          .. (reaction.viewerHasReacted and ' ✓' or '')
      end
      local hints = {}
      for _, action in
        ipairs(self:comment_actions(selected, context, {
          win = position and position.win or self.right_win,
          before_preview = close_reader,
          return_to_comment = function()
            self:reader(selected)
          end,
        }))
      do
        hints[#hints + 1] = action.key .. ' · ' .. action.label
        vim.keymap.set('n', action.key, action.run, { buffer = buf, desc = 'Tatara: ' .. action.label })
      end
      if #hints > 0 then
        details[#details + 1] = table.concat(hints, '   ')
      end
      local body_changed = comment.body ~= selected.body
      if body_changed or #details > 1 then
        vim.bo[buf].modifiable = true
        if body_changed then
          local start = selected_line - 1
          local _, breaks = selected.body:gsub('\n', '')
          api.nvim_buf_set_lines(buf, start, start + breaks + 1, false, vim.split(comment.body, '\n', { plain = true }))
        end
        if #details > 1 then
          api.nvim_buf_set_lines(buf, -1, -1, false, details)
        end
        vim.bo[buf].modified = false
        vim.bo[buf].modifiable = false
      end
    end)
  end
  function Session:comments(at_cursor)
    if not self.detail then
      return
    end
    if self.opts.local_base then
      self:drafts()
      return
    end
    local focused = at_cursor and conversations.focused(self)
    if focused then
      self:reader(focused, { win = self.comment_focus.win })
      return
    end
    local source = at_cursor and self:source_at_cursor()
    if not source then
      self:discussion()
      return
    end
    local line = source.line or api.nvim_win_get_cursor(0)[1]
    local nearest, distance
    for _, comment in ipairs(self.detail.comments) do
      local anchor = comment.anchor
      if known(anchor) and anchor.path == source.path and anchor.side == source.side and known(anchor.line) then
        local delta = math.abs(anchor.line - line)
        if not distance or delta < distance then
          nearest, distance = comment, delta
        end
      end
    end
    if nearest then
      self:reader(nearest)
    else
      self:discussion()
    end
  end
  function Session:discussion()
    if not self.detail then
      return
    end
    if self.opts.local_base then
      self:drafts()
      return
    end
    local lines = { '# ' .. t('Discussion') .. ' · ' .. #self.detail.comments, '' }
    local rows = {}
    if #self.detail.comments == 0 then
      lines[#lines + 1] = t('No comments yet.')
    end
    for _, comment in ipairs(self.detail.comments) do
      local start = #lines + 1
      local heading = '## @' .. comment.author
      local anchor = comment.anchor
      if known(anchor) and known(anchor.path) then
        heading = heading
          .. ' · '
          .. anchor.path
          .. (known(anchor.line) and (':' .. anchor.line) or '')
          .. (known(anchor.side) and (' · ' .. anchor.side) or '')
      end
      vim.list_extend(lines, { heading, '' })
      vim.list_extend(lines, vim.split(comment.body, '\n', { plain = true }))
      lines[#lines + 1] = ''
      for i = start, #lines do
        rows[i] = comment
      end
    end
    -- document() preserves Markdown as native prose; Enter opens the chosen reader.
    self:document(lines, 'discussion')
    local buf = api.nvim_win_get_buf(self.right_win)
    self.discussion_rows = rows
    if #self.detail.comments > 0 then
      api.nvim_win_set_cursor(self.right_win, { 3, 0 })
    end
    self:map(buf, 'n', 'open', function()
      local comment = self.discussion_rows[api.nvim_win_get_cursor(0)[1]]
      if comment then
        self:reader(comment)
      end
    end)
    api.nvim_set_current_win(self.right_win)
  end
  function Session:focus_visible_comment(comment)
    local anchor = comment.anchor
    for _, win in pairs({ right = self.right_win, left = self.left_win }) do
      if api.nvim_win_is_valid(win) and conversations.focus(self, win, comment.key, anchor) then
        require('tatara.chrome').refresh(self, false)
        return true
      end
    end
    return false
  end
  function Session:focus_comment(comment)
    require('tatara.navigation').mark_panes(self)
    if self:focus_visible_comment(comment) then
      return
    end
    local anchor = comment.anchor
    if
      not known(anchor.line)
      or not known(anchor.side)
      or not vim.iter(self.detail.files):any(function(file)
        return file.path == anchor.path
      end)
    then
      self:reader(comment)
      return
    end
    self:show_file_projection(
      anchor.path,
      { path = anchor.path, line = anchor.line, side = anchor.side, comment = comment },
      true
    )
  end
  function Session:jump_comment(direction, selected)
    if not self.detail then
      return
    end
    local source = self:source_at_cursor()
    local items, order = {}, {}
    for index, comment in ipairs(self.detail.comments) do
      if known(comment.anchor) and known(comment.anchor.line) and known(comment.anchor.side) then
        items[#items + 1] = comment
        order[comment.key] = index
      end
    end
    table.sort(items, function(a, b)
      if a.anchor.path == b.anchor.path then
        if a.anchor.line == b.anchor.line then
          return order[a.key] < order[b.key]
        end
        return a.anchor.line < b.anchor.line
      end
      return a.anchor.path < b.anchor.path
    end)
    if #items == 0 then
      return
    end
    local index = direction > 0 and 1 or #items
    selected = selected or conversations.focused(self)
    if selected then
      for i, item in ipairs(items) do
        if item.key == selected.key then
          self:focus_comment(items[(i + direction - 1) % #items + 1])
          return
        end
      end
    end
    if source then
      local line = source.line or api.nvim_win_get_cursor(0)[1]
      if direction > 0 then
        for i, comment in ipairs(items) do
          if
            comment.anchor.path > source.path or (comment.anchor.path == source.path and comment.anchor.line >= line)
          then
            index = i
            break
          end
        end
      else
        for i = #items, 1, -1 do
          local a = items[i].anchor
          if a.path < source.path or (a.path == source.path and a.line <= line) then
            index = i
            break
          end
        end
      end
    end
    self:focus_comment(items[index])
  end
end
