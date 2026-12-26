-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local root = vim.uv.cwd()
local api = vim.api
local backend = vim.env.TATARA_TEST_BACKEND or (root .. '/.artifacts/products/release-arm64/tatara')
assert(vim.fn.executable(backend) == 1, 'Build the Release backend first')
local errors, events = {}, {}
local original = api.nvim_get_current_buf()
api.nvim_buf_set_lines(original, 0, -1, false, { 'User work must remain intact' })
local original_tab = api.nvim_get_current_tabpage()
local original_windows = api.nvim_tabpage_list_wins(original_tab)
local reference_items, reference_title, choose_reference
vim.keymap.set('n', 'gd', function() end, { desc = 'User definition mapping' })
vim.keymap.set('n', 'gr', function()
  assert(vim.bo.buftype == '', 'References were dispatched from a projection')
end, { nowait = true, desc = 'User references picker' })
local gd = vim.fn.maparg('gd', 'n', false, true)
vim.diagnostic.config({ virtual_text = false, signs = true, underline = true })
local diagnostic_config = vim.deepcopy(vim.diagnostic.config())
api.nvim_create_autocmd('User', {
  pattern = 'Tatara*',
  callback = function(event)
    events[event.match] = event.data
  end,
})
api.nvim_create_autocmd('FileType', {
  pattern = 'swift',
  callback = function(event)
    vim.keymap.set('n', 'c', function() end, { buffer = event.buf, desc = 'User source mapping' })
  end,
})
vim.lsp.config('tatara_user_fixture', {
  cmd = { vim.v.progpath, '--headless', '--clean', '-l', root .. '/tests/nvim/lsp_fixture.lua' },
  filetypes = { 'swift' },
  root_markers = { '.git' },
})
vim.lsp.enable('tatara_user_fixture')
local function wait(label, condition)
  assert(
    vim.wait(15000, function()
      assert(#errors == 0, table.concat(errors, '\n'))
      return condition()
    end, 10),
    'Timed out: ' .. label
  )
end
local function source_win(side, tab)
  for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
    local value = vim.b[api.nvim_win_get_buf(win)].tatara
    if value and value.side == side then
      return win
    end
  end
end
local function lines(buf)
  return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
end
local function check_editor_worktree_lease()
  local root = vim.fn.tempname()
  local checkout, lease, file = root .. '/checkout', root .. '/lease', root .. '/checkout/source.txt'
  vim.fn.mkdir(checkout, 'p')
  vim.fn.writefile({}, lease)
  vim.fn.writefile({ 'A native buffer retains its checkout.' }, file)
  local ok, err = pcall(function()
    require('tatara.worktree_leases').retain({ root = checkout, lease = lease })
    local ffi = require('ffi')
    local function can_collect()
      local fd = ffi.C.open(lease, 0)
      assert(fd >= 0, 'Could not open the fixture lease')
      local locked = ffi.C.flock(fd, 6) == 0 -- LOCK_EX | LOCK_NB
      ffi.C.close(fd)
      return locked
    end
    local buf = vim.fn.bufadd(file)
    vim.fn.bufload(buf)
    assert(not can_collect(), 'A loaded native source buffer did not hold its lease')
    assert(not vim.wait(2200, can_collect, 50), 'The editor released a loaded buffer lease')
    api.nvim_buf_delete(buf, { unload = true })
    assert(vim.wait(4200, can_collect, 50), 'The editor did not release an unused checkout')
  end)
  vim.fn.delete(root, 'rf')
  assert(ok, err)
end
local function run()
  check_editor_worktree_lease()
  local preparations = 0
  require('tatara').setup({
    backend = backend,
    layout = { stacked_below = 1 },
    prepare = function(context, done)
      assert(vim.fn.isdirectory(context.workspace) == 1)
      preparations = preparations + 1
      vim.schedule(function()
        done(nil)
      end)
    end,
    notify = function(message, level)
      if level == vim.log.levels.ERROR then
        errors[#errors + 1] = message
      end
    end,
    select = function(items, opts, done)
      if opts.kind == 'tatara.references' then
        reference_items, reference_title, choose_reference = items, opts.prompt, done
      else
        done(items[1], 1)
      end
    end,
  })
  local tab = require('tatara').open({ demo = true })
  wait('PR ready', function()
    return events.TataraReady ~= nil
  end)
  local T, D = require('tatara'), require('tatara.diff')
  wait('paired projection before references', function()
    local w = T.get_context().windows
    return w.left and D.document(api.nvim_win_get_buf(w.right))
  end)
  local projection = T.get_context().windows
  local projection_right = api.nvim_win_get_buf(projection.right)
  local projection_left = api.nvim_win_get_buf(projection.left)
  local location
  for row, source in pairs(D.document(projection_right).locations) do
    if source.path == 'Sources/ReviewQueue.swift' and source.line == 5 then
      location = { row, source.offset }
      break
    end
  end
  api.nvim_set_current_win(projection.right)
  api.nvim_win_set_cursor(projection.right, assert(location))
  api.nvim_feedkeys('K', 'mx', false)
  local hover
  wait('hover opens over the projected source while the real LSP attaches', function()
    for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
      if
        api.nvim_win_get_config(win).relative ~= ''
        and lines(api.nvim_win_get_buf(win)):find('User LSP hover', 1, true)
      then
        hover = win
        return true
      end
    end
  end)
  assert(
    api.nvim_win_get_buf(projection.right) == projection_right
      and api.nvim_win_get_buf(projection.left) == projection_left
  )
  assert(vim.deep_equal(api.nvim_win_get_cursor(projection.right), location))
  api.nvim_win_close(hover, false)
  api.nvim_feedkeys('gd', 'mx', false)
  wait('definition in another projected file keeps the paired review', function()
    local current = T.get_context()
    return current.view == 'combined' and current.path == 'Sources/Selection.swift' and current.line == 5
  end)
  assert(
    api.nvim_win_get_buf(projection.right) == projection_right
      and api.nvim_win_get_buf(projection.left) == projection_left
  )
  api.nvim_win_set_cursor(projection.right, location)
  api.nvim_feedkeys('gr', 'mx', false)
  wait('project references received both results', function()
    api.nvim_feedkeys('', 'x', false)
    return reference_items and #reference_items == 2
  end)
  assert(reference_title == 'Find references' and T.get_context().view == 'combined')
  assert(
    api.nvim_win_get_buf(projection.left) == projection_left
      and api.nvim_win_get_buf(projection.right) == projection_right
  )
  choose_reference(nil)
  assert(vim.deep_equal(api.nvim_win_get_cursor(projection.right), location))
  local config = require('tatara.config').get()
  local select, prior_picker = config.select, _G.MiniPick
  local destination
  config.select = nil
  _G.MiniPick = {
    get_picker_state = function()
      return { windows = { target = destination } }
    end,
    start = function(opts)
      vim.cmd.vsplit()
      destination = api.nvim_get_current_win()
      opts.source.choose(opts.source.items[1])
    end,
  }
  api.nvim_feedkeys('gr', 'mx', false)
  wait('Choosers can open a native reference in their explicit split', function()
    return destination
      and vim.endswith(api.nvim_buf_get_name(api.nvim_win_get_buf(destination)), '/Sources/ReviewQueue.swift')
  end)
  _G.MiniPick, config.select = prior_picker, select
  assert(api.nvim_get_current_win() == destination and vim.bo.readonly and not vim.bo.modifiable)
  assert(api.nvim_win_get_cursor(destination)[1] == 1)
  assert(
    api.nvim_win_get_buf(projection.right) == projection_right
      and api.nvim_win_get_buf(projection.left) == projection_left
  )
  api.nvim_win_close(destination, false)
  api.nvim_set_current_win(projection.right)
  reference_items = nil
  api.nvim_win_set_cursor(projection.right, { location[1], location[2] + 1 })
  api.nvim_feedkeys('gr', 'mx', false)
  wait('document highlights are offered as a file-scoped result when references are empty', function()
    return reference_items and #reference_items == 2
  end)
  assert(reference_title == 'Symbol locations in this file')
  assert(T.get_context().view == 'combined' and api.nvim_win_get_buf(projection.right) == projection_right)
  location[2] = location[2] + 1
  choose_reference(reference_items[1])
  wait('choosing a location outside the projection opens native source', function()
    return T.get_context().view == 'diff' and T.get_context().line == 1
  end)
  assert(vim.fn.maparg('gr', 'n', false, true).desc == 'User references picker')
  api.nvim_feedkeys(vim.keycode('<C-o>'), 'nx', false)
  wait('native jump back restores both projections', function()
    local context = T.get_context()
    return context.view == 'combined'
      and api.nvim_win_get_buf(context.windows.left) == projection_left
      and api.nvim_win_get_buf(context.windows.right) == projection_right
  end)
  assert(
    vim.deep_equal(api.nvim_win_get_cursor(projection.right), location),
    'Projection jump lost the original cursor'
  )
  api.nvim_feedkeys(vim.keycode('<C-i>'), 'nx', false)
  wait('native jump forward restores both review source buffers', function()
    local context = T.get_context()
    return context.view == 'diff' and source_win('LEFT', tab) and source_win('RIGHT', tab)
  end)
  events.TataraFileOpened = nil
  require('tatara').open_file('Sources/ReviewQueue.swift')
  wait('native source', function()
    return events.TataraFileOpened
      and events.TataraFileOpened.path == 'Sources/ReviewQueue.swift'
      and require('tatara').get_context().windows.left ~= nil
  end)
  local right = assert(source_win('RIGHT', tab))
  local left = assert(source_win('LEFT', tab))
  local buf = api.nvim_win_get_buf(right)
  assert(vim.bo[buf].buftype == '' and vim.bo[buf].filetype == 'swift', 'Head source must be an ordinary file buffer')
  assert(vim.bo[api.nvim_win_get_buf(left)].buftype == '', 'Base source must also use its immutable file path')
  assert(api.nvim_win_get_cursor(right)[1] == 5, 'Initial cursor must select the first change')
  assert(vim.bo[buf].readonly and not vim.bo[buf].modifiable)
  wait('user LSP auto-attachment', function()
    return #vim.lsp.get_clients({ bufnr = buf, name = 'tatara_user_fixture' }) > 0
  end)
  wait('native diagnostics', function()
    return #vim.diagnostic.get(buf) > 0
  end)
  assert(vim.diagnostic.get(buf)[1].message == 'User LSP diagnostic')
  api.nvim_set_current_win(right)
  local unchanged = vim.fs.dirname(api.nvim_buf_get_name(buf)) .. '/Unchanged.swift'
  vim.cmd.edit(vim.fn.fnameescape(unchanged))
  local unchanged_buf = api.nvim_get_current_buf()
  assert(
    vim.bo[unchanged_buf].readonly and not vim.bo[unchanged_buf].modifiable,
    'Native navigation escaped immutable source protection: '
      .. vim.inspect({ name = api.nvim_buf_get_name(unchanged_buf), root = require('tatara').get_context().workspace })
  )
  assert(
    require('tatara').get_context().path == 'Sources/Unchanged.swift' and not require('tatara').get_context().reviewable,
    'Unchanged source acquired a review anchor'
  )
  require('tatara').comment()
  assert(api.nvim_get_current_buf() == unchanged_buf, 'Unchanged source opened a review composer')
  require('tatara').open_file('Sources/ReviewQueue.swift', { line = 5, side = 'RIGHT', native = true })
  wait('return from unchanged source', function()
    return api.nvim_get_current_buf() == buf
  end)
  left = assert(source_win('LEFT', tab))
  assert(vim.deep_equal(diagnostic_config, vim.diagnostic.config()), 'Plugin changed user diagnostics')
  api.nvim_set_current_win(right)
  assert(vim.fn.maparg('gd', 'n', false, true).callback == gd.callback, 'Plugin replaced user gd')
  assert(
    vim.fn.maparg('c', 'n', false, true).desc == 'User source mapping',
    'Plugin replaced a buffer-local user mapping'
  )
  vim.cmd('wincmd h')
  assert(api.nvim_get_current_win() == left, 'Native window movement failed')
  api.nvim_set_current_win(right)
  require('tatara').open_file('Sources/Selection.swift')
  wait('second source', function()
    return require('tatara').get_context().path == 'Sources/Selection.swift'
  end)
  api.nvim_feedkeys(vim.keycode('<C-o>'), 'nx', false)
  wait('native jump back', function()
    return require('tatara').get_context().path == 'Sources/ReviewQueue.swift'
  end)
  api.nvim_feedkeys(vim.keycode('<C-i>'), 'nx', false)
  wait('native jump forward', function()
    return require('tatara').get_context().path == 'Sources/Selection.swift'
  end)
  require('tatara').open_file('Sources/ReviewQueue.swift', { line = 5, column = 0, side = 'RIGHT' })
  wait('exact source restoration', function()
    return require('tatara').get_context().path == 'Sources/ReviewQueue.swift'
  end)
  assert(preparations == 1, 'The same immutable workspace was prepared repeatedly')
  require('tatara.config').get().layout.stacked_below = 100
  api.nvim_exec_autocmds('VimResized', {})
  local windows = require('tatara').get_context().windows
  assert(api.nvim_win_get_width(windows.files) >= 78, 'Narrow Files pane must span the width')
  assert(
    api.nvim_win_get_position(windows.right)[1] > api.nvim_win_get_position(windows.files)[1],
    'Narrow content must stay below Files'
  )
  assert(api.nvim_win_get_cursor(windows.right)[1] == 5, 'Resize changed the source position')
  require('tatara.config').get().layout.stacked_below = 1
  api.nvim_exec_autocmds('VimResized', {})
  api.nvim_set_current_win(windows.right)
  require('tatara').comment()
  local unsaved = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(unsaved, 0, -1, false, { 'Unwritten comment body' })
  vim.cmd.stopinsert()
  require('tatara').close()
  assert(api.nvim_tabpage_is_valid(tab), 'Closing discarded an active modified composer')
  vim.fn.maparg('<Esc>', 'n', false, true).callback()
  require('tatara').comment()
  assert(lines(api.nvim_get_current_buf()) == 'Unwritten comment body', 'Closing the composer discarded its body')
  local composer = api.nvim_get_current_buf()
  assert(vim.bo[composer].buftype == 'acwrite', 'Comment must be a native writable Markdown buffer')
  api.nvim_buf_set_lines(composer, 0, -1, false, { 'A review draft from Neovim.' })
  vim.cmd.stopinsert()
  vim.cmd.write()
  wait('draft saved', function()
    return events.TataraDraftChanged and events.TataraDraftChanged.count == 1
  end)
  require('tatara').review()
  local summary = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(summary, 0, -1, false, { 'Review summary from Neovim.' })
  vim.cmd.stopinsert()
  vim.cmd.write()
  wait('concrete preview', function()
    return lines(api.nvim_get_current_buf()):find('This will be posted to GitHub.', 1, true) ~= nil
  end)
  assert(
    lines(api.nvim_get_current_buf()):find('A review draft from Neovim.', 1, true),
    'Preview lost the inline draft'
  )
  assert(lines(api.nvim_get_current_buf()):find('Review summary from Neovim.', 1, true), 'Preview lost the summary')
  require('tatara').close()
  wait('review closed', function()
    return events.TataraClosed ~= nil
  end)
  assert(api.nvim_tabpage_is_valid(original_tab) and #api.nvim_tabpage_list_wins(original_tab) == #original_windows)
  assert(lines(original) == 'User work must remain intact' and vim.bo[original].modified, 'Plugin modified user work')
  assert(not vim.bo[buf].readonly and vim.bo[buf].modifiable, 'Plugin did not restore existing buffer options')
  assert(not api.nvim_buf_is_loaded(buf), 'A hidden demo source outlived its temporary repository')
  vim.cmd.checktime()
  assert(not vim.fn.execute('messages'):find('E211:', 1, true), 'Closing the demo left a missing file prompt')
  assert(vim.deep_equal(diagnostic_config, vim.diagnostic.config()))
  print(
    'Neovim integration passed: immutable native buffers, editor worktree leases, user LSP references and diagnostics, jumplist restoration, drafts and previews; no forge writes.'
  )
end
local ok, err = xpcall(run, debug.traceback)
for _, client in ipairs(vim.lsp.get_clients()) do
  client:stop(true)
end
if not ok then
  io.stderr:write(err .. '\n')
  vim.cmd('cq!')
else
  vim.cmd('qa!')
end
