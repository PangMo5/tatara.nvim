-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local api = vim.api
local C = require('tatara.config')
local t = C.text

local function merge_items(previous, page)
  local items, indices = {}, {}
  for _, records in ipairs({ previous, page }) do
    for _, item in ipairs(records) do
      local id = item.id.number
      local index = indices[id] or #items + 1
      items[index], indices[id] = item, index
    end
  end
  return items, indices
end

local function empty_preview(self)
  local keys = C.get().keymaps
  local lines = { t('No matches.'), '' }
  if self.forge_query ~= '' then
    lines[#lines + 1] = t('Search') .. ' · ' .. self.forge_query
    if keys.clear_search then
      lines[#lines + 1] = keys.clear_search .. ' · ' .. t('Clear search')
    end
  end
  for _, action in ipairs({ { 'find_files', 'Search' }, { 'filters', 'Filters and presets' }, { 'refresh', 'Refresh' } }) do
    if keys[action[1]] then
      lines[#lines + 1] = keys[action[1]] .. ' · ' .. t(action[2])
    end
  end
  return lines
end

return function(Session, scratch, replace, valid)
  local function show_initial_error(self, message)
    if not self.detail and self.mode ~= 'list' then
      replace(self.files_buf, vim.split(message, '\n', { plain = true }))
    end
  end
  function Session:cancel_cache_check()
    if self.cache_check then
      self:cancel(self.cache_check)
      self.cache_check = nil
    end
    if self.cache_state == 'checking' then
      self.cache_state = 'cached'
    end
  end
  function Session:check_cached_review()
    local function checked(state)
      self.cache_check = nil
      self.cache_state = state
      require('tatara.chrome').refresh(self, false)
    end
    self.cache_check = self:call(
      'open.check',
      {},
      function(value)
        checked(value.changed and 'update' or nil)
      end,
      true,
      function()
        checked('unverified')
      end
    )
  end
  function Session:cancel_list_check()
    if self.list_check then
      self:cancel(self.list_check)
      self.list_check = nil
    end
    if self.list_cache_state == 'checking' then
      self.list_cache_state = 'cached'
    end
    self.list_enriching = nil
  end
  function Session:open_item(number, kind, visit)
    if self.writing then
      C.notify(t('Submitting…'))
      return
    end
    for _, win in ipairs(api.nvim_tabpage_list_wins(self.tab)) do
      if vim.bo[api.nvim_win_get_buf(win)].modified then
        C.notify(t('Finish or close modified review buffers before switching pull requests.'), vim.log.levels.WARN)
        return
      end
    end
    local history = require('tatara.history')
    history.save(self)
    self.restoring_visit = nil
    self.picker_generation = (self.picker_generation or 0) + 1
    self.list_generation = self.list_generation + 1
    local generation = self.list_generation
    self:cancel(self.list_request)
    self:cancel(self.open_request)
    self:cancel(self.refresh_request)
    self:cancel_cache_check()
    self:cancel_list_check()
    self.opening = true
    self:cancel_files()
    local function opened(detail)
      if generation ~= self.list_generation then
        return
      end
      self.opening = false
      self.detail = detail
      self.cache_state = detail.cached == true and 'checking' or nil
      require('tatara.loading').refresh(self)
      self.draft, self.collapsed, self.diagnostic_counts = detail.drafts or {}, {}, {}
      self:apply_review_state(detail.reviewState)
      self.mark_queue, self.mark_saving = {}, false
      self.current_result, self.current_buffers = nil, nil
      self.last_diff_mode, self.view_position = nil, nil
      self.path = nil
      self:render_files()
      if valid(self.files_win) then
        api.nvim_win_set_cursor(self.files_win, { self.root_row, 0 })
      end
      self:overview()
      local resumed = visit and history.restore(self, visit)
      if not resumed and detail.item.kind ~= 'issue' and #detail.files > 0 and C.get().initial_view == 'diff' then
        self:combined(true, nil, true)
      end
      self:emit('Ready', self:context())
      if self.cache_state == 'checking' then
        self:check_cached_review()
      end
    end
    local function failed(message, err)
      if generation ~= self.list_generation then
        return true
      end
      if not number and err.data and err.data.kind == 'noCurrentPullRequest' then
        if not self.detail and self.mode ~= 'list' then
          replace(self.files_buf, { message })
        end
        if generation == self.list_generation then
          self:list({ kind = 'pullRequest', notice = message })
        end
        return true
      end
      show_initial_error(self, message)
    end
    self.open_request = self:call('open', {
      number = number,
      kind = kind or 'pullRequest',
      fresh = visit ~= nil,
    }, opened, false, failed)
  end
  function Session:quick_list(opts)
    if not self.opts.local_base and (not rawget(_G, 'MiniPick') or C.get().select) then
      self:list(vim.tbl_extend('force', opts, { quick = false }))
      return
    end
    self.list_generation = self.list_generation + 1
    local generation = self.list_generation
    self:cancel(self.list_request)
    self:cancel_list_check()
    local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
    self.list_request = self:call('pulls', {
      page = 1,
      kind = opts.kind or 'pullRequest',
      query = opts.query or '',
      quick = true,
    }, function(page)
      if
        generation ~= self.list_generation
        or api.nvim_get_current_win() ~= win
        or api.nvim_get_current_buf() ~= buf
      then
        return
      end
      local function accept(item)
        if not self.opts.local_base then
          self:open_item(item.id.number, item.kind)
          return
        end
        local repo = item.id.repository
        require('tatara').start({
          cwd = self.opts.cwd,
          repository = repo.owner .. '/' .. repo.name,
          host = repo.host,
          number = item.id.number,
          kind = item.kind,
        })
      end
      require('tatara.picker').pulls(self, page.items, page.cached == true, accept)
    end, false)
  end
  function Session:list(opts)
    opts = opts or {}
    if self.opening or self.writing then
      return
    end
    if opts.quick then
      self:quick_list(opts)
      return
    end
    require('tatara.history').save(self)
    self.list_generation = self.list_generation + 1
    local generation = self.list_generation
    local kind = opts.kind or self.list_kind or 'pullRequest'
    local query = opts.query or self.forge_query or ''
    self:cancel(self.list_request)
    self:cancel_list_check()
    local function listed(page, keep_focus)
      if generation ~= self.list_generation or (keep_focus and self.mode ~= 'list') then
        return
      end
      self.next_page = page.nextPage ~= vim.NIL and page.nextPage or nil
      local owner = table.concat({ self.repository, kind, query }, '\0')
      local same_list = self.items_owner == owner
      local selected = same_list and self.mode == 'list' and self.preview_selected
      local previous = opts.page and same_list and self.items or {}
      self.items, self.item_indices = merge_items(previous, page.items)
      self.items_owner, self.list_kind, self.forge_query = owner, kind, query
      if not opts.page then
        self.list_cache_state = page.cached == true and 'checking' or nil
      end
      self.list_enriching = page.partial == true or nil
      local preview_view = selected and api.nvim_win_call(self.right_win, vim.fn.winsaveview)
      if not self.selection_origin or self.mode ~= 'list' then
        self.selection_origin = require('tatara.forms').origin(self)
      end
      if self.form then
        require('tatara.forms').close(self, false)
      end
      self:cancel_files()
      if valid(self.summary_win) then
        self.internal_layout = true
        api.nvim_win_close(self.summary_win, true)
        self.internal_layout = false
        self.summary_win = nil
      end
      if valid(self.left_win) then
        self:close_content_window(self.left_win, true)
        self.left_win = nil
      end
      self.list_buf = self.list_buf or scratch('tatara://' .. self.id .. '/pull-requests', 'tatara')
      if not valid(self.files_win) then
        self.files_win = api.nvim_open_win(self.list_buf, false, { split = 'left', win = self.right_win })
      end
      api.nvim_win_set_buf(self.files_win, self.list_buf)
      vim.wo[self.files_win].number = false
      vim.wo[self.files_win].relativenumber = false
      vim.wo[self.files_win].wrap = false
      local lines = opts.notice and { opts.notice, '' } or {}
      self.item_rows, self.item_offsets, self.item_ends = {}, {}, {}
      for index, item in ipairs(self.items) do
        local info = item.github ~= vim.NIL and item.github or {}
        local state = item.isDraft and 'Draft'
          or item.state == 'merged' and 'Merged'
          or item.state == 'closed' and 'Closed'
          or 'Open'
        local icon = ({ Draft = '◌', Merged = '◆', Closed = '×', Open = '○' })[state]
        self.item_offsets[index] = #lines + 1
        lines[#lines + 1] = icon .. ' #' .. item.id.number .. ' ' .. item.title
        lines[#lines + 1] = '  @' .. item.author .. ' · ' .. t(state)
        local details = {}
        if info.headBranch then
          details[#details + 1] = info.headBranch .. (info.baseBranch and (' → ' .. info.baseBranch) or '')
        end
        if info.changedFiles then
          details[#details + 1] = t('Files') .. ' ' .. info.changedFiles
        end
        if info.commentCount then
          details[#details + 1] = t('Comments') .. ' ' .. info.commentCount
        end
        if #details > 0 then
          lines[#lines + 1] = '  ' .. table.concat(details, ' · ')
        end
        self.item_ends[index] = #lines
        if index < #self.items then
          lines[#lines + 1] = ''
        end
        for row = self.item_offsets[index], #lines do
          self.item_rows[row] = item
        end
      end
      if #self.item_offsets == 0 then
        lines[#lines + 1] = t('No matches.')
      end
      replace(self.list_buf, lines)
      self:common_maps(self.list_buf)
      local function back()
        if self.opening then
          return
        end
        self.list_generation = self.list_generation + 1
        self:cancel(self.list_request)
        self:cancel_list_check()
        if self.detail then
          self:render_files()
          require('tatara.forms').restore(self, self.selection_origin)
        else
          self:close()
        end
      end
      vim.keymap.set('n', '<Esc>', back, { buffer = self.list_buf, desc = 'Tatara: cancel item selection' })
      local function open_selected()
        local item = self.item_rows[api.nvim_win_get_cursor(self.files_win)[1]]
        if item then
          self:open_item(item.id.number, item.kind)
        end
      end
      self:map(self.list_buf, 'n', 'open', open_selected)
      self:map(self.list_buf, 'n', 'find_files', function()
        local version, current_kind = self.list_generation, self.list_kind
        vim.ui.input({ prompt = t('GitHub search query') .. ': ', default = self.forge_query }, function(value)
          if
            value == nil
            or self.closed
            or self.mode ~= 'list'
            or self.list_generation ~= version
            or api.nvim_get_current_tabpage() ~= self.tab
            or api.nvim_get_current_buf() ~= self.list_buf
          then
            return
          end
          self:list({ kind = current_kind, query = vim.trim(value) })
        end)
      end)
      self:map(self.list_buf, 'n', 'clear_search', function()
        if self.forge_query ~= '' then
          self:list({ query = '' })
        end
      end)
      self:map(self.list_buf, 'n', 'more', function()
        if self.next_page then
          self:list({ page = self.next_page })
        end
      end)
      self:map(self.list_buf, 'n', 'kind', function()
        self:list({ kind = self.list_kind == 'issue' and 'pullRequest' or 'issue' })
      end)
      local function move(delta)
        local row = api.nvim_win_get_cursor(self.files_win)[1]
        local item = self.item_rows[row]
        local current = item and self.item_indices[item.id.number] or 0
        local next_index = math.max(1, math.min(#self.item_offsets, current + delta * vim.v.count1))
        if self.item_offsets[next_index] then
          api.nvim_win_set_cursor(self.files_win, { self.item_offsets[next_index], 0 })
          self:preview_selected_item()
        end
      end
      vim.keymap.set('n', 'j', function()
        move(1)
      end, { buffer = self.list_buf, desc = 'Tatara: next pull request' })
      vim.keymap.set('n', 'k', function()
        move(-1)
      end, { buffer = self.list_buf, desc = 'Tatara: previous pull request' })
      if not self.list_cursor_group then
        self.list_cursor_group = true
        api.nvim_create_autocmd('CursorMoved', {
          group = self.group,
          buffer = self.list_buf,
          callback = function()
            if self.mode == 'list' and api.nvim_get_current_buf() == self.list_buf then
              self:preview_selected_item()
            end
          end,
        })
      end
      self.mode = 'list'
      self.preview_selected = nil
      if not keep_focus then
        api.nvim_set_current_win(self.files_win)
      end
      local selected_row = self.item_offsets[self.item_indices[selected] or 1] or 1
      self.selection_range = nil
      api.nvim_buf_clear_namespace(self.list_buf, self.namespace, 0, -1)
      require('tatara.presentation').items(self, lines)
      api.nvim_win_set_cursor(self.files_win, { selected_row, 0 })
      require('tatara.loading').refresh(self)
      self:layout()
      self:preview_selected_item()
      self:map(self.selection_preview_buf, 'n', 'open', open_selected)
      vim.keymap.set(
        'n',
        '<Esc>',
        back,
        { buffer = self.selection_preview_buf, desc = 'Tatara: cancel item selection' }
      )
      if preview_view and self.preview_selected == selected then
        api.nvim_win_call(self.right_win, function()
          vim.fn.winrestview(preview_view)
        end)
      end
      if self.list_cache_state == 'checking' or self.list_enriching then
        local function checked(state)
          if generation == self.list_generation then
            self.list_check = nil
            self.list_cache_state = state
            self.list_enriching = nil
            require('tatara.chrome').refresh(self, false)
          end
        end
        self.list_check = self:call(
          'pulls.check',
          { page = 1, kind = kind, query = query },
          function(live)
            if generation ~= self.list_generation then
              return
            end
            if page.partial == true then
              checked(nil)
              listed(live, true)
            else
              local changed = not vim.deep_equal(live.items, page.items) or live.nextPage ~= page.nextPage
              checked(changed and 'update' or nil)
            end
          end,
          false,
          function()
            checked(page.cached == true and 'unverified' or nil)
          end
        )
      end
    end
    self.list_request = self:call(
      'pulls',
      {
        page = opts.page or 1,
        kind = kind,
        query = query,
        fresh = opts.fresh == true or opts.page ~= nil,
        preferCached = not opts.page,
      },
      listed,
      false,
      function(message)
        show_initial_error(self, message)
      end
    )
  end
  function Session:selection_lines(item)
    local lines = self:summary_lines(item)
    local summary_end = #lines
    vim.list_extend(lines, vim.split('\n' .. (item.body or ''), '\n', { plain = true }))
    return lines, summary_end
  end
  function Session:preview_selected_item()
    if self.mode ~= 'list' or not valid(self.files_win) then
      return
    end
    local item = self.item_rows[api.nvim_win_get_cursor(self.files_win)[1]]
    if item and self.preview_selected == item.id.number then
      return
    end
    self.preview_selected = item and item.id.number
    local buf = self.selection_preview_buf or scratch('tatara://' .. self.id .. '/pull-request-preview', 'markdown')
    self.selection_preview_buf = buf
    local lines, summary_end
    if item then
      lines, summary_end = self:selection_lines(item)
    else
      lines = empty_preview(self)
    end
    replace(buf, lines)
    self.applying_file = true
    if api.nvim_win_get_buf(self.right_win) ~= buf then
      api.nvim_win_set_buf(self.right_win, buf)
    end
    api.nvim_win_set_cursor(self.right_win, { 1, 0 })
    self.applying_file = false
    vim.wo[self.right_win].number = false
    vim.wo[self.right_win].relativenumber = false
    vim.wo[self.right_win].wrap = true
    vim.wo[self.right_win].scrollbind = false
    self.content_titles = nil
    self.content_title = item and '#' .. item.id.number .. ' · ' .. t('Preview') or t('Preview')
    self:layout()
    require('tatara.prose').render(buf, self.right_win)
    require('tatara.presentation').summary(buf, summary_end or 1)
    local ns = self.namespace
    if self.selection_range then
      api.nvim_buf_clear_namespace(self.list_buf, ns, self.selection_range[1] - 1, self.selection_range[2])
      self.selection_range = nil
    end
    if item then
      local index = self.item_indices[item.id.number]
      local first, last = self.item_offsets[index], self.item_ends[index]
      self.selection_range = { first, last }
      for row = first, last do
        api.nvim_buf_set_extmark(self.list_buf, ns, row - 1, 0, { line_hl_group = 'TataraTreeSelection' })
      end
    end
  end

  function Session:find_files()
    if self.detail then
      require('tatara.picker').files(self)
    end
  end
  function Session:grep(mode, query)
    if not self.detail then
      return
    end
    mode = mode or 'plain'
    if not query and require('tatara.picker').content(self, mode) then
      return
    end
    local head, base, number = self:revision().head, self:revision().mergeBase, self.detail.item.id.number
    local view = self.file_generation
    local function search(value)
      if
        value == nil
        or self.closed
        or head ~= self:revision().head
        or base ~= self:revision().mergeBase
        or number ~= self.detail.item.id.number
        or view ~= self.file_generation
        or api.nvim_get_current_tabpage() ~= self.tab
      then
        return
      end
      self:cancel(self.search_request)
      self.search_generation = (self.search_generation or 0) + 1
      local generation = self.search_generation
      self.search_request = self:call(
        'search.content',
        { query = value, mode = mode, paths = self:search_paths() },
        function(items)
          if generation ~= self.search_generation then
            return
          end
          self:present_file_view(view, function()
            if generation == self.search_generation then
              require('tatara.search_results').open(self, items, t('Search file contents') .. ' · ' .. value)
            end
          end)
        end
      )
    end
    if query then
      search(query)
    else
      vim.ui.input({ prompt = t('Search file contents') .. ': ' }, search)
    end
  end
end
