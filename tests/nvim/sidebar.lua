-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only
local api, T, D = vim.api, require('tatara'), require('tatara.diff')
local errors = {}
T.setup({
  backend = vim.env.TATARA_TEST_BACKEND or vim.uv.cwd() .. '/.artifacts/products/release-arm64/tatara',
  layout = { stacked_below = 1 },
  reduce_motion = true,
  notify = function(m, l)
    if l == vim.log.levels.ERROR then
      errors[#errors + 1] = m
    end
  end,
})
local function wait(label, fn)
  assert(
    vim.wait(15000, function()
      assert(#errors == 0, table.concat(errors, '\n'))
      return fn()
    end, 10),
    label
  )
end
local function key(lhs)
  assert(vim.fn.maparg(lhs, 'n', false, true).callback)()
end
local function input(lhs)
  api.nvim_feedkeys(vim.keycode(lhs), 'mx', false)
end

local function check_paging(win, keycode, native)
  local origin = api.nvim_get_current_win()
  local selected = api.nvim_win_get_cursor(origin)
  local scroll = vim.wo[win].scroll
  local expected = api.nvim_win_call(win, function()
    local start = vim.fn.winsaveview()
    vim.cmd('normal! ' .. vim.keycode(native))
    local view = vim.fn.winsaveview()
    assert(view.topline ~= start.topline, 'Paging fixture did not scroll')
    vim.fn.winrestview(start)
    return view
  end)
  input(keycode)
  local actual = api.nvim_win_call(win, vim.fn.winsaveview)
  assert(actual.topline == expected.topline and actual.lnum == expected.lnum, 'Paging differs from ' .. native)
  assert(vim.wo[win].scroll == scroll, 'Uncounted paging changed the target scroll distance')
  assert(api.nvim_get_current_win() == origin and vim.deep_equal(api.nvim_win_get_cursor(origin), selected))
end

local function check_pair(w, left, right, unpaired)
  local function cursor(win, row)
    api.nvim_win_set_cursor(win, { row, 0 })
  end
  api.nvim_set_current_win(w.right)
  cursor(w.left, 1)
  cursor(w.right, right)
  input('<C-h>')
  assert(
    api.nvim_get_current_win() == w.left and api.nvim_win_get_cursor(w.left)[1] == left,
    'Left cursor missed the corresponding line'
  )
  cursor(w.right, 1)
  input('<C-l>')
  assert(
    api.nvim_get_current_win() == w.right and api.nvim_win_get_cursor(w.right)[1] == right,
    'Right cursor missed the corresponding line'
  )
  cursor(w.left, 1)
  cursor(w.right, unpaired)
  input('<C-h>')
  assert(
    api.nvim_get_current_win() == w.left and api.nvim_win_get_cursor(w.left)[1] == 1,
    'Movement invented a counterpart for an added line'
  )
end

local function run()
  vim.keymap.set('n', '<C-h>', '<C-w>h')
  vim.keymap.set('n', '<C-l>', '<C-w>l')
  vim.keymap.set('n', '<C-d>', '<C-d>zz')
  vim.keymap.set('n', '<C-u>', '<C-u>zz')
  T.open({ demo = true })
  wait('root', function()
    local w = T.get_context().windows
    return w.left and D.document(api.nvim_win_get_buf(w.right))
  end)
  local w = T.get_context().windows
  local files = api.nvim_win_get_buf(w.files)
  local rows = {}
  for i, line in ipairs(api.nvim_buf_get_lines(files, 0, -1, false)) do
    if line:find('ReviewQueue.swift', 1, true) then
      rows.review = i
    end
    if line:find('Selection.swift', 1, true) then
      rows.selection = i
    end
  end
  local ns = api.nvim_get_namespaces()['tatara.sidebar']
  local groups = {}
  for _, buf in ipairs({ files, api.nvim_win_get_buf(w.summary) }) do
    for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      groups[mark[4].hl_group] = true
    end
  end
  assert(
    groups.TataraPositive and groups.TataraNegative and groups.TataraPath and groups.TataraWarning,
    'Missing semantic sidebar colors'
  )
  local function select(row)
    api.nvim_set_current_win(w.files)
    api.nvim_win_set_cursor(w.files, { row, 0 })
    api.nvim_exec_autocmds('CursorMoved', { buffer = files })
  end
  select(rows.review)
  select(rows.selection)
  wait('latest focus preview', function()
    local doc = D.document(api.nvim_win_get_buf(T.get_context().windows.right))
    return doc and #doc.results == 1 and doc.results[1].path == 'Sources/Selection.swift'
  end)
  assert(api.nvim_get_current_win() == w.files, 'Preview stole Files focus')
  local selected = api.nvim_win_get_cursor(w.files)
  local function top()
    return api.nvim_win_call(T.get_context().windows.right, vim.fn.winsaveview).topline
  end
  local before = top()
  input('<C-f>')
  assert(top() > before, 'Files Ctrl-f did not page the diff')
  assert(
    api.nvim_get_current_win() == w.files and vim.deep_equal(selected, api.nvim_win_get_cursor(w.files)),
    'Paging moved Files focus/selection'
  )
  input('<C-b>')
  assert(top() <= before, 'Files Ctrl-b did not page back')
  vim.wo[w.files].scroll = 1
  input('<C-u>')
  assert(
    api.nvim_get_current_win() == w.files and api.nvim_win_get_cursor(w.files)[1] == rows.review,
    'Files Ctrl-u did not move to the previous file'
  )
  api.nvim_exec_autocmds('CursorMoved', { buffer = files })
  wait('Files Ctrl-u previews the selected file', function()
    local doc = D.document(api.nvim_win_get_buf(T.get_context().windows.right))
    return doc and #doc.results == 1 and doc.results[1].path == 'Sources/ReviewQueue.swift'
  end)
  input('<C-d>')
  assert(
    api.nvim_get_current_win() == w.files and api.nvim_win_get_cursor(w.files)[1] == rows.selection,
    'Files Ctrl-d did not move to the next file'
  )
  api.nvim_exec_autocmds('CursorMoved', { buffer = files })
  wait('Files Ctrl-d previews the selected file', function()
    local doc = D.document(api.nvim_win_get_buf(T.get_context().windows.right))
    return doc and #doc.results == 1 and doc.results[1].path == 'Sources/Selection.swift'
  end)
  w = T.get_context().windows
  local left_doc = D.document(api.nvim_win_get_buf(w.left))
  local right_doc = D.document(api.nvim_win_get_buf(w.right))
  local shifted, added
  for _, pair in ipairs(right_doc.results[1].diff.alignment) do
    if pair[1] ~= vim.NIL and pair[2] ~= vim.NIL and pair[1] ~= pair[2] then
      shifted = pair
    end
    if pair[1] == vim.NIL and pair[2] ~= vim.NIL then
      added = pair[2]
    end
  end
  assert(shifted and added, 'Fixture must include a shifted pair and an added line')
  local function projected(doc, line)
    for row, location in pairs(doc.locations) do
      if location.line == line then
        return row
      end
    end
    error('No projection for source line ' .. line)
  end
  check_pair(w, projected(left_doc, shifted[1]), projected(right_doc, shifted[2]), projected(right_doc, added))
  select(2)
  wait('directory preview', function()
    local doc = D.document(api.nvim_win_get_buf(T.get_context().windows.right))
    return T.get_context().view == 'combined' and doc and #doc.results == 2
  end)
  assert(api.nvim_get_current_win() == w.files, 'Directory preview stole focus')
  select(rows.selection)
  wait('file after directory', function()
    local doc = D.document(api.nvim_win_get_buf(T.get_context().windows.right))
    return doc and #doc.results == 1
  end)
  _G.__tatara_view_click(1)
  assert(T.get_context().view == 'overview')
  _G.__tatara_view_click(2)
  wait('returning from Overview restores the file projection', function()
    local current = T.get_context()
    local doc = D.document(api.nvim_win_get_buf(current.windows.right))
    return current.view == 'unified' and doc and #doc.results == 1 and doc.results[1].path == 'Sources/Selection.swift'
  end)
  _G.__tatara_view_click(1)
  api.nvim_set_current_win(T.get_context().windows.right)
  select(rows.selection)
  wait('selecting a Files row from Overview uses the projection', function()
    local current = T.get_context()
    return current.view == 'unified' and vim.bo[api.nvim_win_get_buf(current.windows.right)].filetype == 'tatara-diff'
  end)
  key('<CR>')
  wait('native source', function()
    return vim.bo.buftype == '' and T.get_context().path == 'Sources/Selection.swift'
  end)
  w = T.get_context().windows
  for _, win in ipairs({ w.left, w.right }) do
    assert(not vim.wo[win].foldenable, 'Review opened folded')
    assert(vim.wo[win].foldexpr == "v:lua.require'tatara.diff'.fold(v:lnum)", 'Tree folding replaced review context')
  end
  check_pair(w, shifted[1], shifted[2], added)
  key('g]')
  assert(T.get_context().view == 'discussion', 'Next section did not open Discussion')
  key('<LocalLeader>1')
  assert(T.get_context().view == 'overview', 'Overview shortcut did not work')
  w = T.get_context().windows
  local paging_buf = api.nvim_win_get_buf(w.right)
  local paging_lines = {}
  for i = 1, 120 do
    paging_lines[i] = 'Paging line ' .. i
  end
  vim.bo[paging_buf].modifiable = true
  api.nvim_buf_set_lines(paging_buf, 0, -1, false, paging_lines)
  vim.bo[paging_buf].modifiable = false
  local layout = require('tatara.config').get().layout
  layout.preview_on_focus = false
  api.nvim_win_call(w.right, function()
    api.nvim_win_set_cursor(w.right, { 50, 0 })
    vim.cmd('normal! zt')
  end)
  vim.wo[w.right].scroll = math.max(2, math.floor(api.nvim_win_get_height(w.right) / 2))
  api.nvim_set_current_win(w.files)
  check_paging(w.right, '<C-f>', '<C-d>')
  check_paging(w.right, '<C-b>', '<C-u>')
  api.nvim_set_current_win(w.summary)
  check_paging(w.right, '<C-d>', '<C-d>')
  check_paging(w.right, '<C-u>', '<C-u>')
  layout.preview_on_focus = true
  T.list()
  wait('detailed PR preview', function()
    local context = T.get_context()
    return context.view == 'list'
      and api.nvim_buf_get_name(api.nvim_win_get_buf(context.windows.right)):find('pull-request-preview', 1, true)
  end)
  w = T.get_context().windows
  local preview = api.nvim_win_get_buf(w.right)
  local body = { '# Review preview', '', '**Bold** and [a link](https://example.com)', '' }
  for i = 1, 100 do
    body[#body + 1] = 'Preview paragraph ' .. i
  end
  vim.bo[preview].modifiable = true
  api.nvim_buf_set_lines(preview, 0, -1, false, body)
  vim.bo[preview].modifiable = false
  api.nvim_win_set_cursor(w.right, { 1, 0 })
  local prose = require('tatara.prose')
  prose.render(preview, w.right)
  if vim.env.TATARA_TEST_MARKVIEW_RTP then
    local markview_ns = assert(api.nvim_get_namespaces()['markview/markdown'])
    local inline_ns = assert(api.nvim_get_namespaces()['markview/inline'])
    local initial = #api.nvim_buf_get_extmarks(preview, markview_ns, 0, -1, {})
    assert(
      initial > 0 and #api.nvim_buf_get_extmarks(preview, inline_ns, 0, -1, {}) > 0,
      'Markview did not render headings and inline Markdown'
    )
    prose.render(preview, w.right)
    assert(
      #api.nvim_buf_get_extmarks(preview, markview_ns, 0, -1, {}) == initial,
      'Re-render duplicated Markview decorations'
    )
    assert(vim.deep_equal(api.nvim_buf_get_lines(preview, 0, -1, false), body), 'Markview changed the preview source')
  end
  local list_cursor, preview_top = api.nvim_win_get_cursor(w.files), top()
  input('<C-f>')
  assert(top() > preview_top, 'PR list Ctrl-f did not page the preview')
  input('<C-b>')
  assert(top() == preview_top, 'PR list Ctrl-b did not page back')
  assert(
    api.nvim_get_current_win() == w.files and vim.deep_equal(api.nvim_win_get_cursor(w.files), list_cursor),
    'Preview paging moved PR list focus or selection'
  )
  T.close()
  print(
    'Neovim sidebar passed: Files and PR preview paging, paired source movement, Markdown preview and native section navigation.'
  )
end
local ok, err = xpcall(run, debug.traceback)
if not ok then
  io.stderr:write(err .. '\n')
  vim.cmd('cq!')
else
  vim.cmd('qa!')
end
