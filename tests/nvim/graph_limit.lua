-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local T = require('tatara')
local prompts, errors = {}, {}
local reason = 'Text (exceeded DFT_GRAPH_LIMIT)'

T.setup({
  backend = vim.env.TATARA_TEST_BACKEND or vim.uv.cwd() .. '/.artifacts/products/release-arm64/tatara',
  diff = { graph_limit = 1 },
  layout = { stacked_below = 1 },
  reduce_motion = true,
  select = function(items, opts, done)
    assert(opts.kind == 'tatara.graph_limit')
    prompts[#prompts + 1] = { items = items, done = done }
  end,
  notify = function(message, level)
    if level == vim.log.levels.ERROR then
      errors[#errors + 1] = message
    end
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

local function run()
  assert(not pcall(T.setup, { diff = { graph_limit = 0 } }))
  assert(require('tatara.config').get().diff.graph_limit == 1)
  local tab = T.open({ demo = true })
  local session = assert(require('tatara.chrome').sessions[tab])
  wait('The combined comparison did not offer a graph limit choice', function()
    return #prompts == 1
  end)
  assert(T.get_context().view == 'combined' and #prompts[1].items >= 2)
  local path = assert(prompts[1].items[2].path)
  prompts[1].done(prompts[1].items[1], 1)
  assert(T.get_context().view == 'combined' and not next(session.rpc.pending))

  T.open_file(path)
  wait('Opening the file did not offer its graph limit choice', function()
    return #prompts == 2
  end)
  T.overview()
  prompts[2].done(prompts[2].items[2], 2)
  assert(T.get_context().view == 'overview' and not next(session.rpc.pending), 'A stale prompt started a retry')

  T.open_file(path)
  wait('The line comparison did not finish', function()
    return #prompts == 3 and session.current_result.diff.language == reason
  end)
  prompts[3].done(prompts[3].items[2], 2)
  wait('The confirmed file did not switch to a structural comparison', function()
    return not next(session.rpc.pending) and session.current_result.diff.language == 'Swift'
  end)
  assert(T.get_context().path == path and #prompts == 3)
  assert(require('tatara.config').get().diff.graph_limit == 1, 'Retry changed the configured limit')
  T.close()
  print('Neovim graph limit passed: combined prompt, cancellation, stale choice and confirmed file-only retry.')
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
  io.stderr:write(err .. '\n')
  vim.cmd('cq!')
else
  vim.cmd('qa!')
end
