-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only
local api, D = vim.api, require('tatara.diff')
local cases = {
  { path = 'asset.bin', binary = true, diff = vim.NIL },
  { path = 'new.txt', previousPath = 'old.txt', diff = { status = 'unchanged', rows = {}, alignment = vim.NIL } },
  { path = 'unavailable.txt', error = 'Immutable source could not be read.\nBackend detail.', diff = vim.NIL },
}
local function run()
  D.highlights()
  local buffers, windows = {}, {}
  for _, side in ipairs({ 'LEFT', 'RIGHT' }) do
    local doc = D.projection(cases, side)
    assert(next(doc.locations) == nil, 'Non-source rows acquired review anchors')
    local buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_lines(buf, 0, -1, false, doc.lines)
    buffers[side] = buf
    windows[side] = side == 'LEFT' and api.nvim_get_current_win()
      or api.nvim_open_win(buf, false, { split = 'right', win = windows.LEFT })
    api.nvim_win_set_buf(windows[side], buf)
    D.paint_projection(buf, doc)
    local text = table.concat(doc.lines, '\n')
    assert(
      text:find('Binary file', 1, true)
        and text:find('new.txt ← old.txt', 1, true)
        and text:find(cases[3].error, 1, true),
      'Projection hid non-source file context'
    )
  end
  D.align_projections(cases, buffers, { windows.LEFT, windows.RIGHT })
  local function line(number, text, role)
    return { number = number, spans = { { text = text, role = role } } }
  end
  local variants = {
    {
      path = 'modified.swift',
      diff = {
        status = 'changed',
        alignment = { { 1, 1 } },
        rows = {
          { left = line(1, 'let old = 1', 'removed'), right = line(1, 'let new = 2', 'added') },
        },
      },
    },
    {
      path = 'created.swift',
      diff = {
        status = 'created',
        alignment = vim.NIL,
        rows = {
          { left = vim.NIL, right = line(1, 'let 새파일 = 1', 'added') },
          { left = vim.NIL, right = line(2, '', 'added') },
        },
      },
    },
    {
      path = 'deleted.swift',
      diff = {
        status = 'deleted',
        alignment = vim.NIL,
        rows = {
          { left = line(1, 'let old = 1', 'removed'), right = vim.NIL },
        },
      },
    },
    {
      path = 'unchanged.swift',
      diff = {
        status = 'unchanged',
        alignment = vim.NIL,
        rows = {
          { left = line(8, 'let same = 1', 'unchanged'), right = line(8, 'let same = 1', 'unchanged') },
        },
      },
    },
  }
  -- Repeatedly replace the actual paired preview, just as rapid Files movement does.
  for iteration = 1, 16 do
    local result = variants[(iteration - 1) % #variants + 1]
    for _, side in ipairs({ 'LEFT', 'RIGHT' }) do
      local doc = D.projection({ result }, side)
      api.nvim_buf_set_lines(buffers[side], 0, -1, false, doc.lines)
      D.paint_projection(buffers[side], doc)
      for _, p in pairs(doc.locations) do
        assert(p.path == result.path, 'Preview retained a previous file identity')
      end
    end
    D.align_projections({ result }, buffers, { windows.LEFT, windows.RIGHT })
  end
  local invalid = {
    path = 'invalid.swift',
    diff = {
      status = 'changed',
      alignment = vim.NIL,
      rows = {
        { left = line(1, 'a', 'removed'), right = line(1, 'b', 'added') },
      },
    },
  }
  assert(
    not pcall(D.align_projections, { invalid }, buffers, { windows.LEFT, windows.RIGHT }),
    'Missing modified-file alignment was silently accepted'
  )
  local added = { path = 'long-new.swift', diff = { status = 'created', rows = {} } }
  for n = 1, 140 do
    added.diff.rows[n] = { right = line(n, ('let value%d = %q'):format(n, string.rep('x', 48)), 'added') }
  end
  local reviews = { variants[1], added, variants[4] }
  for _, side in ipairs({ 'LEFT', 'RIGHT' }) do
    local doc = D.projection(reviews, side)
    api.nvim_buf_set_lines(buffers[side], 0, -1, false, doc.lines)
    D.paint_projection(buffers[side], doc)
    vim.wo[windows[side]].scrollbind = true
    vim.wo[windows[side]].wrap = true
  end
  local pair = { windows.LEFT, windows.RIGHT }
  D.align_projections(reviews, buffers, pair)
  api.nvim_set_current_win(windows.RIGHT)
  local function display_top(win)
    local view = api.nvim_win_call(win, vim.fn.winsaveview)
    return api.nvim_win_text_height(win, { end_row = view.topline - 1, end_vcol = 0 }).all - view.topfill
  end
  for _, row in ipairs({ 28, 75, 123, 68, 26 }) do
    assert(not D.document(buffers.LEFT).locations[row] and D.document(buffers.RIGHT).locations[row].path == added.path)
    api.nvim_win_set_cursor(windows.RIGHT, { row, 0 })
    vim.cmd('normal! zt')
    D.sync(buffers, pair, windows.RIGHT)
    assert(display_top(windows.LEFT) == display_top(windows.RIGHT), 'A long added file desynchronized the display rows')
  end
  for _, side in ipairs({ 'LEFT', 'RIGHT' }) do
    local doc = D.projection(cases, side)
    api.nvim_buf_set_lines(buffers[side], 0, -1, false, doc.lines)
    D.paint_projection(buffers[side], doc)
  end
  require('tatara.conversations').paint({
    id = 'projection-test',
    left_win = windows.LEFT,
    right_win = windows.RIGHT,
    draft = {},
    detail = {
      comments = {
        {
          author = 'reviewer',
          body = 'File-wide feedback',
          anchor = { path = 'asset.bin', subjectType = 'file', line = vim.NIL, side = vim.NIL },
        },
      },
    },
  }, cases, buffers, true)
  local ns = api.nvim_get_namespaces()['tatara.conversations.projection-test']
  local found = false
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buffers.RIGHT, ns, 0, -1, { details = true })) do
    for _, line in ipairs(mark[4].virt_lines or {}) do
      for _, chunk in ipairs(line) do
        if chunk[1]:find('File comment', 1, true) then
          found = true
        end
      end
    end
  end
  assert(
    found and next(D.document(buffers.RIGHT).locations) == nil,
    'File comment lost its header or acquired a fabricated source line'
  )

  local comment_path = variants[1].path
  local long_line = string.rep('설정 status **é** 🙂 ', 11) .. '본문 끝'
  local body = '> Review\n\n#3 (P1)\n\n' .. long_line
  local comments = {
    { author = 'reviewer', body = body, anchor = { path = comment_path, side = 'RIGHT', line = 1 } },
    { author = 'reviewer', body = 'Reply ends here.', anchor = { path = comment_path, side = 'RIGHT', line = 1 } },
  }
  local session = {
    id = 'comment-wrap-test',
    left_win = windows.LEFT,
    right_win = windows.RIGHT,
    draft = {},
    detail = { comments = comments },
  }
  local results = { variants[1] }
  for side, buf in pairs(buffers) do
    local doc = D.projection(results, side)
    api.nvim_buf_set_lines(buf, 0, -1, false, doc.lines)
    D.paint_projection(buf, doc)
  end
  local function preview(width)
    api.nvim_win_resize(windows.RIGHT, width, -1, {})
    require('tatara.conversations').paint(session, results, buffers, true)
    local function marks(side)
      return api.nvim_buf_get_extmarks(buffers[side], session.conversation_ns, 0, -1, { details = true })
    end
    local left, right = marks('LEFT'), marks('RIGHT')
    assert(#left == 1 and #right == 1 and left[1][2] == right[1][2], 'Comment anchor rows differ')
    local rows = right[1][4].virt_lines
    assert(#rows == #left[1][4].virt_lines, 'Comment rows were not mirrored')
    local text = {}
    for _, row in ipairs(rows) do
      local chunks = vim.tbl_map(function(chunk)
        return chunk[1]
      end, row)
      assert(vim.fn.strdisplaywidth(table.concat(chunks)) <= api.nvim_win_get_width(windows.RIGHT), 'Comment row clips')
      for _, chunk in ipairs(row) do
        if chunk[2] == 'TataraText' then
          text[#text + 1] = chunk[1]
        end
      end
    end
    return table.concat(text, '\n'), table.concat(text)
  end
  for _, width in ipairs({ 41, 26 }) do
    local rows, text = preview(width)
    assert(rows:find('> Review\n\n#3 (P1)\n\n', 1, true), 'Preview changed the comment Markdown')
    assert(text:find(long_line, 1, true), 'Preview dropped text from a wrapped comment')
    assert(text:find(comments[2].body, 1, true), 'Wrapping displaced the reply')
  end
  comments[1].body = string.rep('다음 문단\n', 25)
  assert(preview(41):find('… :Tatara discussion', 1, true), 'Oversized comment has no route to the full body')
  comments[1].body = string.rep('한', 467)
  local _, text = preview(72)
  assert(text:find(comments[1].body, 1, true), 'Preview clipped a comment at the old byte limit')
  assert(preview(1) == '…\n…', 'A one-column pane should use a compact continuation marker')

  print('Neovim projection passed: non-source cases, preview transitions, alignment and inline comment wrapping.')
end
local ok, err = xpcall(run, debug.traceback)
if not ok then
  io.stderr:write(err .. '\n')
  vim.cmd('cq!')
else
  vim.cmd('qa!')
end
