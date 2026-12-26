-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local T, api = require('tatara'), vim.api
local transport, errors = nil, {}
package.loaded['tatara.rpc'] = {
  new = function()
    transport = { next_id = 0, pending = {} }
    function transport:request(method, params, done)
      self.next_id = self.next_id + 1
      self.pending[self.next_id] = { method = method, params = params, done = done }
      return self.next_id
    end
    function transport:cancel(id)
      if id then
        self.pending[id] = nil
      end
    end
    function transport:close()
      self.pending = {}
    end
    function transport:complete(method, value, err)
      local request = assert(self.pending[self.next_id], 'Expected request ' .. method)
      assert(request.method == method, 'Expected ' .. method .. ', got ' .. request.method)
      self.pending[self.next_id] = nil
      request.done(value, err)
      return request.params
    end
    return transport
  end,
}
T.setup({
  backend = vim.v.progpath,
  reduce_motion = true,
  language = 'en',
  notify = function(message, level)
    if level == vim.log.levels.ERROR then
      errors[#errors + 1] = message
    end
  end,
})

local function files()
  local win = T.get_context().windows.files
  return api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)
end

local function run()
  local notice = 'No pull request for this branch.'
  T.open()
  transport:complete('initialize', { repository = 'github.com/owner/repo' })
  transport:complete('open', nil, { message = notice, data = { kind = 'noCurrentPullRequest', detail = '' } })
  assert(files()[1] == notice)
  local page = {
    cached = true,
    items = {
      {
        id = { number = 42 },
        title = 'Review this change',
        body = 'Preview the loaded description immediately.',
        author = 'contributor',
        state = 'open',
        kind = 'pullRequest',
      },
    },
    nextPage = vim.NIL,
  }
  transport:complete('pulls', page)
  assert(#errors == 0)
  assert(T.get_context().view == 'list' and files()[1] == notice)
  assert(vim.fn.getline('.'):find('#42 Review this change', 1, true))
  assert(transport.pending[transport.next_id].method == 'pulls.check')
  assert(vim.o.tabline:find('Cached list', 1, true), 'Cached list is not visible in chrome')
  local preview = api.nvim_win_get_buf(T.get_context().windows.right)
  assert(table.concat(api.nvim_buf_get_lines(preview, 0, -1, false), '\n'):find(page.items[1].body, 1, true))
  local fresh = vim.deepcopy(page)
  fresh.items[1].title = 'Updated pull request'
  transport:complete('pulls.check', fresh)
  assert(vim.o.tabline:find('Update available', 1, true))
  assert(
    vim.fn.getline('.'):find('#42 Review this change', 1, true),
    'The background check changed the selected snapshot'
  )
  vim.fn.maparg('r', 'n', false, true).callback()
  assert(transport.pending[transport.next_id].params.fresh == true)
  fresh.cached = nil
  transport:complete('pulls', fresh)
  assert(vim.fn.getline('.'):find('#42 Updated pull request', 1, true))
  vim.fn.maparg('<CR>', 'n', false, true).callback()
  assert(transport.pending[transport.next_id].params.number == 42)
  T.close()

  T.open({ list = true })
  transport:complete('initialize', { repository = 'github.com/owner/repo' })
  local cold = { partial = true, items = page.items }
  transport:complete('pulls', cold)
  assert(vim.o.tabline:find('Loading details', 1, true) and not vim.o.tabline:find('Cached list', 1, true))
  local right = T.get_context().windows.right
  api.nvim_set_current_win(right)
  transport:complete('pulls.check', fresh)
  assert(api.nvim_get_current_win() == right and T.get_context().selection.preview == 42)
  assert(not vim.o.tabline:find('Loading details', 1, true))
  local listing = T.get_context().windows.files
  local preview_buf = api.nvim_win_get_buf(right)
  api.nvim_set_current_win(listing)
  vim.fn.maparg('f', 'n', false, true).callback()
  local options = { presets = { { id = 'builtin:open', name = 'Open', query = 'is:open' } }, labels = { 'bug' } }
  transport:complete('filters', options)
  assert(vim.bo.buftype == 'acwrite' and T.get_context().view == 'filters')
  vim.fn.maparg('<Esc>', 'n', false, true).callback()
  assert(T.get_context().view == 'list' and T.get_context().selection.preview == 42)
  assert(api.nvim_get_current_win() == listing and api.nvim_win_get_buf(right) == preview_buf)
  assert(next(transport.pending) == nil, 'Closing filters reloaded the list')
  vim.fn.maparg('f', 'n', false, true).callback()
  transport:complete('filters', options)
  api.nvim_buf_set_lines(0, 0, -1, false, { 'is:open label:"bug"' })
  vim.cmd.write()
  assert(T.get_context().view == 'list' and T.get_context().selection.preview == 42)
  assert(transport.pending[transport.next_id].params.query == 'is:open label:"bug"')
  transport:complete('pulls', fresh)
  assert(T.get_context().selection.query == 'is:open label:"bug"')
  T.close()

  local personal_tab = api.nvim_get_current_tabpage()
  T.open({ list = true })
  transport:complete('initialize', { repository = 'github.com/owner/repo' })
  local review_tab = api.nvim_get_current_tabpage()
  api.nvim_set_current_tabpage(personal_tab)
  local first = vim.deepcopy(fresh.items[1])
  local second = vim.deepcopy(first)
  second.id.number, second.title = 43, 'Another item'
  transport:complete('pulls', { items = { first, second }, nextPage = 2 })
  assert(api.nvim_get_current_tabpage() == personal_tab, 'An inactive list stole the editor tab')
  api.nvim_set_current_tabpage(review_tab)
  assert(vim.wait(1000, function()
    return T.get_context().view == 'list'
  end))
  local function action(lhs)
    local map = vim.fn.maparg(lhs, 'n', false, true)
    assert(map.callback, 'Missing ' .. lhs)
    map.callback()
  end
  action('j')
  assert(T.get_context().selection.preview == 43)
  action('L')
  assert(transport.pending[transport.next_id].params.page == 2)
  local repeated, third = vim.deepcopy(second), vim.deepcopy(second)
  repeated.title = 'Moved on the next page'
  third.id.number = 44
  transport:complete('pulls', { items = { repeated, third } })
  assert(T.get_context().selection.count == 3 and T.get_context().selection.preview == 43)
  assert(vim.fn.getline('.'):find(repeated.title, 1, true), 'Overlapping pages duplicated or lost the selected PR')
  action('j')
  assert(T.get_context().selection.preview == 44)
  action('I')
  assert(transport.pending[transport.next_id].params.kind == 'issue')
  local issue = vim.deepcopy(first)
  issue.kind = 'issue'
  transport:complete('pulls', { items = { issue } })
  assert(vim.wo.winbar:find('Issues', 1, true))
  action('I')
  assert(transport.pending[transport.next_id].params.kind == 'pullRequest')
  transport:complete('pulls', fresh)
  local input, answer = vim.ui.input
  vim.ui.input = function(_, done)
    answer = done
  end
  action('/')
  answer('  is:open label:"needs review"   ')
  assert(transport.pending[transport.next_id].params.query == 'is:open label:"needs review"')
  transport:complete('pulls', { items = {} })
  local empty = api.nvim_win_get_buf(T.get_context().windows.right)
  assert(table.concat(api.nvim_buf_get_lines(empty, 0, -1, false), '\n'):find('Clear search', 1, true))
  action('/')
  local delayed = answer
  action('<BS>')
  assert(transport.pending[transport.next_id].params.query == '')
  transport:complete('pulls', fresh)
  delayed('late answer')
  assert(next(transport.pending) == nil and T.get_context().selection.query == '')
  vim.ui.input = input
  action('f')
  local custom = { id = 'custom:1', name = 'Saved user query', query = 'draft:true' }
  transport:complete('filters', { presets = { options.presets[1], custom }, labels = { 'bug' } })
  local query = api.nvim_get_current_buf()
  local labels, presets
  for _, window in ipairs(api.nvim_tabpage_list_wins(0)) do
    local name = api.nvim_buf_get_name(api.nvim_win_get_buf(window))
    if name:match('filter%-labels$') then
      labels = window
    elseif name:match('filter%-presets$') then
      presets = window
    end
  end
  api.nvim_set_current_win(assert(labels))
  action('<CR>')
  api.nvim_buf_set_lines(query, 0, -1, false, { 'is:merged' })
  transport:complete('filter.label', 'label:"bug"')
  assert(api.nvim_buf_get_lines(query, 0, 1, false)[1] == 'is:merged', 'Late toggle overwrote an edit')
  api.nvim_set_current_win(assert(presets))
  local original_select, confirm = vim.ui.select
  vim.ui.select = function(choices, opts, done)
    assert(opts.kind == 'tatara.delete_preset' and opts.prompt:find(custom.name, 1, true))
    assert(choices[1] == 'Cancel')
    confirm = done
  end
  action('d')
  assert(not confirm, 'A built-in preset can be deleted')
  api.nvim_win_set_cursor(0, { 2, 0 })
  action('d')
  confirm('Cancel', 1)
  assert(not next(transport.pending))
  action('d')
  confirm('Delete', 2)
  assert(transport:complete('filter.delete', true).id == custom.id)
  transport:complete('filters', options)
  vim.ui.select = original_select
  action('<Esc>')
  T.close()

  T.open({ number = 404 })
  transport:complete('initialize', { repository = 'github.com/owner/repo' })
  transport:complete('open', nil, {
    message = 'Could not load the data. Check the details and try again.',
    data = { kind = 'commandFailed', detail = 'HTTP 404' },
  })
  assert(#errors == 1 and errors[1]:find('HTTP 404', 1, true))
  assert(files()[2] == 'HTTP 404' and next(transport.pending) == nil)
  T.close()
  local original_tab = api.nvim_get_current_tabpage()
  local previous = transport
  local select = vim.ui.select
  local presented
  vim.ui.select = function(items, opts, choose)
    presented = { items = items, kind = opts.kind, choose = choose }
  end
  T.command({ fargs = {} })
  assert(vim.wait(1000, function()
    return transport ~= previous
  end))
  transport:complete('initialize', { repository = 'github.com/owner/repo', reviewHistory = '1' })
  local history = {
    {
      visit = { identity = { number = 42 }, title = 'Recent review', position = { path = 'recent.lua', line = 7 } },
      drafts = 1,
    },
  }
  transport:complete('review.history', history)
  transport:complete('review.current', { id = { number = 57 }, title = 'Current branch' })
  assert(presented.kind == 'tatara.resume_review' and #presented.items == 4)
  assert(presented.items[1].label:find('#42 Recent review · recent.lua:7', 1, true))
  presented.choose(nil)
  assert(api.nvim_get_current_tabpage() == original_tab and #api.nvim_list_tabpages() == 1)
  previous = transport
  T.command({ fargs = { 'resume' } })
  assert(vim.wait(1000, function()
    return transport ~= previous
  end))
  transport:complete('initialize', { repository = 'github.com/owner/repo', reviewHistory = '1' })
  transport:complete('review.history', history)
  local resumed = transport.pending[transport.next_id]
  assert(resumed.method == 'open' and resumed.params.number == 42 and resumed.params.fresh == true)
  vim.ui.select = select
  T.close()
  local link = 'https://github.com/another/repo/pull/123/files?diff=split#diff-example'
  for _, invocation in ipairs({ link, '--number=123 --repo another/repo' }) do
    previous = transport
    vim.cmd('Tatara ' .. invocation)
    assert(vim.wait(1000, function()
      return transport ~= previous
    end))
    local url = invocation == link and link or nil
    local init =
      transport:complete('initialize', { repository = 'github.com/another/repo', targetNumber = url and 123 })
    assert(init.pullRequestURL == url and init.repository == (not url and 'another/repo' or nil))
    assert(init.resolveCurrentPullRequest == false)
    local request = transport.pending[transport.next_id]
    assert(request.method == 'open' and request.params.number == 123)
    T.close()
  end
  print(
    'Neovim startup passed: cached list, explicit PR failures, recent review selection, cancellation and resume command.'
  )
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
  io.stderr:write(err .. '\n')
  vim.cmd('cq!')
else
  vim.cmd('qa!')
end
