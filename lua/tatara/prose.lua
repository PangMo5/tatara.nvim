-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only
local M = {}
local warned = false

function M.markview()
  local ok, plugin = pcall(require, 'markview')
  if ok and type(plugin) == 'table' and type(plugin.render) == 'function' then
    return plugin
  end
end

function M.render(buf, win)
  if vim.bo[buf].filetype ~= 'markdown' then
    vim.bo[buf].filetype = 'markdown'
  end
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].breakindent = true
  vim.wo[win].conceallevel = 3
  vim.wo[win].concealcursor = 'nc'
  vim.wo[win].foldenable = false
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = 'no'
  vim.wo[win].statuscolumn = ''
  vim.wo[win].cursorline = false
  vim.treesitter.start(buf, 'markdown')
  local plugin = M.markview()
  if plugin then
    plugin.render(buf, { enable = true, hybrid_mode = false })
  elseif not warned then
    warned = true
    local C = require('tatara.config')
    C.notify(C.text('Markview is unavailable. See :help tatara-install.'), vim.log.levels.WARN)
  end
end
return M
