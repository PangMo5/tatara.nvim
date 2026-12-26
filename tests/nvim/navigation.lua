-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local api, T = vim.api, require('tatara')
local selection, errors
local original = 'Personal %f'
vim.go.statusline, vim.o.laststatus = original, 2
T.setup({
  backend = vim.env.TATARA_TEST_BACKEND or vim.uv.cwd() .. '/.artifacts/products/release-arm64/tatara',
  chrome = { statusline = false, tabline = false },
  layout = { stacked_below = 1 },
  reduce_motion = true,
  notify = function(message, level)
    if level >= vim.log.levels.WARN and not message:find('Markview is unavailable', 1, true) then
      errors[#errors + 1] = message
    end
  end,
  select = function(items, opts, choose)
    selection = { items = items, opts = opts, choose = choose }
  end,
})
local function wait(label, condition)
  assert(
    vim.wait(15000, function()
      assert(#errors == 0, table.concat(errors, '\n'))
      return condition()
    end, 10),
    label
  )
end
local function feed(key)
  api.nvim_feedkeys(vim.keycode(key), 'mx', false)
end
local function view(win)
  return api.nvim_win_call(win, vim.fn.winsaveview)
end
local function run()
  errors = {}
  local personal = api.nvim_get_current_win()
  local tab = T.open({ demo = true, history = 'ask' })
  local s = require('tatara.chrome').sessions[tab]
  wait('initial review loaded', function()
    return T.get_context().view == 'combined'
  end)
  assert(vim.go.statusline == original and vim.o.laststatus == 2 and T.statusline(personal) == '')
  local right = T.get_context().windows.right
  assert(T.statusline(right) == '#42 · Reviewed 0/' .. T.get_context().review_progress.total .. ' · Draft 0')
  local component =
    api.nvim_eval_statusline([[ %{v:lua.require'tatara'.statusline()}]], { winid = right, maxwidth = 100 })
  assert(component.str:find('#42 · Reviewed', 1, true), component.str)
  api.nvim_set_current_win(right)
  vim.fn.search('guard', 'cw')
  vim.cmd('normal! zt')
  local before = view(right)
  local before_buf = api.nvim_get_current_buf()
  local external_path = vim.fn.tempname() .. '.swift'
  vim.fn.writefile({ 'let external = true' }, external_path)
  external_path = assert(vim.uv.fs_realpath(external_path))
  local source = s:source_at_cursor()
  s:visit_lsp_location({ filename = external_path, lnum = 1, col = 5 }, before_buf, source, {
    win = right,
    buf = before_buf,
    cursor = api.nvim_win_get_cursor(right),
    head = s:revision().head,
    merge_base = s:revision().mergeBase,
  })
  local external_win = api.nvim_get_current_win()
  local external_buf = api.nvim_get_current_buf()
  assert(
    external_win ~= right and vim.uv.fs_realpath(api.nvim_buf_get_name(0)) == external_path,
    api.nvim_buf_get_name(0)
  )
  feed('<C-o>')
  wait('external LSP jump returns to the original review viewport', function()
    return api.nvim_get_current_win() == right and vim.deep_equal(view(right), before)
  end)
  assert(
    api.nvim_win_is_valid(external_win)
      and vim.uv.fs_realpath(api.nvim_buf_get_name(api.nvim_win_get_buf(external_win))) == external_path
  )
  api.nvim_win_close(external_win, false)
  api.nvim_buf_delete(external_buf, {})
  vim.fn.delete(external_path)
  T.grep('plain', 'return')
  wait('native location list', function()
    return vim.bo.buftype == 'quickfix' and #vim.fn.getloclist(right) >= 2
  end)
  local list_win = api.nvim_get_current_win()
  local list = vim.fn.getloclist(right, { id = 0, items = 0 })
  local function at_result(index)
    local path, line, side = list.items[index].text:match('^(.-):(%d+) · (%u+)')
    local context = T.get_context()
    return context.path == path and context.line == tonumber(line) and context.side == side and context.view == 'diff'
  end
  feed('<CR>')
  wait('Enter opens the exact first result', function()
    return at_result(1)
  end)
  feed('<C-o>')
  wait('native back restores the combined diff', function()
    return T.get_context().view == 'combined' and api.nvim_get_current_buf() == before_buf
  end)
  assert(vim.deep_equal(view(right), before), vim.inspect({ before = before, actual = view(right) }))
  vim.cmd.lnext()
  wait('lnext opens the exact second result', function()
    return at_result(2)
  end)
  vim.cmd.lprev()
  wait('lprev opens the exact first result', function()
    return at_result(1)
  end)
  T.grep('plain', 'guard')
  wait('second search in the same list window', function()
    return api.nvim_get_current_win() == list_win and vim.fn.getloclist(right, { id = 0 }).id ~= list.id
  end)
  vim.cmd.lolder()
  assert(vim.fn.getloclist(right, { id = 0 }).id == list.id, 'Location stack did not retain the earlier query')
  feed('<CR>')
  wait('an earlier search result still jumps to its original source', function()
    return at_result(1)
  end)
  api.nvim_set_current_win(list_win)
  feed('<Esc>')
  assert(not api.nvim_win_is_valid(list_win) and api.nvim_tabpage_is_valid(tab))
  require('tatara.search_results').open(s, {
    { location = { path = 'Sources/ReviewQueue.swift', line = 5, side = 'LEFT' }, excerpt = 'files', column = 0 },
    { location = { path = 'Sources/ReviewQueue.swift', line = 6, side = 'RIGHT' }, excerpt = 'return', column = 0 },
  }, 'Both sides')
  feed('<CR>')
  wait('old-side search match', function()
    return T.get_context().side == 'LEFT' and T.get_context().line == 5
  end)
  vim.cmd.lnext()
  wait('native next continues from the old side to the new side', function()
    return T.get_context().side == 'RIGHT' and T.get_context().line == 6
  end)
  local previous_list = vim.fn.getloclist(s.right_win, { id = 0 })
  local original_window = api.nvim_get_current_win()
  require('tatara.search_results').open(s, {}, 'No results')
  assert(original_window == api.nvim_get_current_win())
  assert(
    vim.fn.getloclist(s.right_win, { id = 0 }).id == previous_list.id,
    'An empty result replaced the location list'
  )
  vim.cmd.lclose()
  T.open_file('Sources/ReviewQueue.swift', { side = 'RIGHT', line = 5, column = 7, native = true })
  wait('source checkpoint', function()
    local context = T.get_context()
    return context.line == 5 and context.column == 7 and context.path == 'Sources/ReviewQueue.swift'
  end)
  vim.cmd('normal! zt')
  local checkpoint = view(right)
  require('tatara.history').save(s)
  wait('checkpoint persisted before leaving the review', function()
    return next(s.rpc.pending) == nil
  end)
  T.list()
  wait('PR list', function()
    return T.get_context().view == 'list'
  end)
  require('tatara.history').start(s, false)
  wait('resume choice appears', function()
    return selection and selection.opts.kind == 'tatara.resume_review'
  end)
  assert(selection.items[1].label:find('Sources/ReviewQueue.swift:5', 1, true), selection.items[1].label)
  selection.choose(selection.items[1])
  wait('same revision restores source and column', function()
    local context = T.get_context()
    return context.view == 'diff' and context.line == 5 and context.column == 7
  end)
  assert(view(right).topline == checkpoint.topline)
  feed(']c')
  assert(T.get_context().comment_key)
  feed('q')
  assert(not T.get_context().comment_key and api.nvim_tabpage_is_valid(tab) and T.get_context().view == 'diff')
  local unchanged = vim.fs.joinpath(vim.fs.dirname(api.nvim_buf_get_name(0)), 'Unchanged.swift')
  vim.cmd.edit(unchanged)
  api.nvim_win_set_cursor(0, { 1, 4 })
  assert(T.get_context().view == 'source' and not T.get_context().reviewable)
  require('tatara.history').save(s)
  wait('unchanged source checkpoint persisted', function()
    return next(s.rpc.pending) == nil
  end)
  T.list()
  wait('list after source visit', function()
    return T.get_context().view == 'list'
  end)
  require('tatara.history').start(s, true)
  wait('resumes unchanged source without granting review anchors', function()
    local context = T.get_context()
    return context.view == 'source'
      and context.path == 'Sources/Unchanged.swift'
      and context.column == 4
      and not context.reviewable
  end)
  T.discussion()
  local discussion_buf = api.nvim_get_current_buf()
  local discussion = view(api.nvim_get_current_win())
  local published = vim.iter(s.detail.comments):find(function(comment)
    return type(comment.anchor) == 'table' and comment.anchor.line == 5
  end)
  assert(published)
  s:focus_comment(published)
  wait('discussion opens the source anchor', function()
    return T.get_context().comment_key == published.key
  end)
  feed('q')
  feed('<C-o>')
  wait('native back restores the discussion', function()
    return T.get_context().view == 'discussion' and api.nvim_get_current_buf() == discussion_buf
  end)
  assert(vim.deep_equal(view(api.nvim_get_current_win()), discussion))
  api.nvim_set_current_win(personal)
  T.command({ fargs = {} })
  assert(api.nvim_get_current_tabpage() == tab, 'An open review was replaced instead of focused')
  T.close()
  assert(vim.go.statusline == original and vim.o.laststatus == 2)
  print(
    'Neovim navigation passed: native location stack, jumplist viewport, resume, scoped close and custom statusline.'
  )
end
local ok, err = xpcall(run, debug.traceback)
if not ok then
  io.stderr:write(err .. '\n')
  vim.cmd.cquit(1)
end
vim.cmd.qa({ bang = true })
