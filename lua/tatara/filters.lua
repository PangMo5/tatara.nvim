-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only
local api = vim.api
local C = require('tatara.config')
local t = C.text
return function(Session)
  function Session:filters()
    if not self.repository or self.opening or (self.form and self.form.kind == 'filters') then
      return
    end
    local kind = self.list_kind or 'pullRequest'
    local generation, mode, detail = self.list_generation, self.mode, self.detail
    local origin, origin_buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
    self:cancel(self.filter_request)
    self.filter_request = self:call('filters', { kind = kind }, function(data)
      self.filter_request = nil
      if
        self.opening
        or generation ~= self.list_generation
        or mode ~= self.mode
        or detail ~= self.detail
        or api.nvim_get_current_win() ~= origin
        or api.nvim_get_current_buf() ~= origin_buf
      then
        return
      end
      if mode == 'list' then
        self:cancel(self.list_request)
        self:cancel_list_check()
      end
      local form
      form = require('tatara.forms').open(
        self,
        'filters',
        t('Filters and presets'),
        self.forge_query or '',
        'query',
        function(query)
          require('tatara.forms').close(self, mode == 'list')
          self.composer_drafts[form.cache] = nil
          self:list({ kind = kind, query = query:match('^%s*(.-)%s*$') })
        end
      )
      form.data = data
      local function query()
        return table.concat(api.nvim_buf_get_lines(form.buf, 0, -1, false), ' ')
      end
      local function active()
        return not self.closed and self.form == form and self.mode == 'filters' and api.nvim_buf_is_valid(form.buf)
      end
      local function show_labels()
        if not active() or not form.labels_buf or not api.nvim_buf_is_valid(form.labels_buf) then
          return
        end
        local value = query()
        self:cancel(form.labels_request)
        local function show(labels)
          if not active() or query() ~= value or not api.nvim_buf_is_valid(form.labels_buf) then
            return
          end
          local selected = {}
          for _, label in ipairs(labels) do
            selected[label] = true
          end
          local buf = form.labels_buf
          vim.bo[buf].modifiable = true
          for index, label in ipairs(form.data.labels) do
            local line = (selected[label] and '✓ ' or '  ') .. label
            api.nvim_buf_set_lines(buf, index - 1, index, false, { line })
          end
          vim.bo[buf].modified = false
          vim.bo[buf].modifiable = false
        end
        if value:find('label:', 1, true) then
          form.labels_request = self:call('filter.labels', { query = value }, show, false)
        else
          show({})
        end
      end
      local function set_query(value)
        if self.form ~= form then
          return
        end
        api.nvim_buf_set_lines(form.buf, 0, -1, false, { value })
        vim.bo[form.buf].modified = true
        show_labels()
      end
      local function toggle_label(label)
        form.queue = form.queue or {}
        if label then
          form.queue[#form.queue + 1] = label
        end
        if form.pending or #form.queue == 0 or not active() then
          return
        end
        local tick = api.nvim_buf_get_changedtick(form.buf)
        local next_label = table.remove(form.queue, 1)
        form.pending = self:call(
          'filter.label',
          { label = next_label, query = query() },
          function(value)
            form.pending = nil
            if not active() or tick ~= api.nvim_buf_get_changedtick(form.buf) then
              form.queue = {}
              return
            end
            set_query(value)
            toggle_label()
          end,
          false,
          function()
            form.pending, form.queue = nil, {}
          end
        )
      end
      local function reload(selected)
        if not active() then
          return
        end
        self:cancel(form.reload_request)
        form.reload_request = self:call('filters', { kind = kind }, function(value)
          if not active() then
            return
          end
          form.data = value
          form.selected = selected
          form.render()
        end, false)
      end
      local function render()
        if self.form ~= form then
          return
        end
        for _, name in ipairs({ 'presets', 'labels' }) do
          local items = form.data[name]
          if not form[name .. '_buf'] then
            local buf = api.nvim_create_buf(false, true)
            api.nvim_buf_set_name(buf, 'tatara://' .. self.id .. '/filter-' .. name)
            form[name .. '_buf'] = buf
          end
          local buf = form[name .. '_buf']
          local lines = {}
          for _, item in ipairs(items) do
            if name == 'presets' then
              local label = item.id:match('^builtin:') and t(item.name) or item.name
              lines[#lines + 1] = label .. '  ' .. item.query
            else
              lines[#lines + 1] = '  ' .. item
            end
          end
          if #lines == 0 then
            lines = { t(name == 'labels' and 'No labels.' or 'No matches.') }
          end
          vim.bo[buf].modifiable = true
          api.nvim_buf_set_lines(buf, 0, -1, false, lines)
          vim.bo[buf].modifiable = false
          if not form.windows[name] or not api.nvim_win_is_valid(form.windows[name]) then
            form.windows[name] = api.nvim_open_win(buf, false, {
              split = name == 'presets' and 'below' or 'right',
              win = name == 'presets' and self.right_win or form.windows.presets,
            })
          end
          api.nvim_win_set_buf(form.windows[name], buf)
          local win = form.windows[name]
          vim.wo[win].number = false
          vim.wo[win].relativenumber = false
          vim.wo[win].wrap = false
          vim.wo[win].cursorline = true
          local hints = 'Enter · '
            .. t(name == 'presets' and 'Apply' or 'Toggle label')
            .. (name == 'presets' and ('  d · ' .. t('Delete preset')) or '')
          require('tatara.chrome').panel(self, win, t(name == 'presets' and 'Presets' or 'Labels'), hints)
          vim.keymap.set('n', { '<Esc>', 'q' }, function()
            require('tatara.forms').close(self, true)
          end, { buffer = buf, desc = 'Tatara: close filters' })
          vim.keymap.set('n', '<CR>', function()
            local item = items[api.nvim_win_get_cursor(0)[1]]
            if not item then
              return
            end
            if name == 'presets' then
              form.selected = item
              set_query(item.query)
            else
              toggle_label(item)
            end
          end, { buffer = buf, desc = 'Tatara: select filter option' })
          if name == 'presets' then
            vim.keymap.set('n', 'd', function()
              local item = items[api.nvim_win_get_cursor(0)[1]]
              if not item or item.id:match('^builtin:') then
                return
              end
              self:select({ t('Cancel'), t('Delete') }, {
                kind = 'tatara.delete_preset',
                prompt = t('Delete preset') .. ' · ' .. item.name,
              }, function(choice)
                if
                  choice ~= t('Delete')
                  or not active()
                  or form.data.presets ~= items
                  or api.nvim_get_current_buf() ~= buf
                then
                  return
                end
                self:call('filter.delete', { id = item.id }, function()
                  local selected = form.selected
                  reload(selected and selected.id ~= item.id and selected or nil)
                end, false)
              end)
            end, { buffer = buf, desc = 'Tatara: delete local preset' })
          end
        end
        api.nvim_win_resize(self.right_win, -1, 3, {})
        show_labels()
      end
      api.nvim_create_autocmd('BufLeave', { buffer = form.buf, callback = show_labels })
      -- Create the lower-left list first; labels are a real sibling split.
      form.render = render
      render()
      vim.b[form.buf].tatara_dialog = {
        title = t('GitHub search query'),
        hints = ':write · ' .. t('Apply') .. '   <LocalLeader>s · ' .. t('Save preset') .. '   <C-w> · ' .. t(
          'Move'
        ) .. '   Esc/q · ' .. t('Back'),
      }
      vim.keymap.set('n', '<LocalLeader>s', function()
        local tick, selected = api.nvim_buf_get_changedtick(form.buf), form.selected
        vim.ui.input({
          prompt = t('Preset name') .. ': ',
          default = form.selected and not form.selected.id:match('^builtin:') and form.selected.name or '',
        }, function(name)
          if
            not name
            or not active()
            or api.nvim_buf_get_changedtick(form.buf) ~= tick
            or form.selected ~= selected
            or api.nvim_get_current_buf() ~= form.buf
          then
            return
          end
          local id = form.selected and not form.selected.id:match('^builtin:') and form.selected.id
            or self.id .. ':' .. vim.uv.hrtime()
          local preset = { id = id, name = vim.trim(name), query = query() }
          self:call('filter.save', { preset = preset }, function()
            if active() then
              reload(form.selected == selected and preset or form.selected)
              C.notify(t('Saved') .. ' · ' .. preset.name)
            end
          end, false)
        end)
      end, { buffer = form.buf, desc = 'Tatara: save local filter preset' })
      require('tatara.chrome').refresh(self, true)
    end, false)
  end
end
