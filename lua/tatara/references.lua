-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local C = require('tatara.config')
local t = C.text
local LSP = require('tatara.source_lsp')
local Picker = require('tatara.picker')
local M = {}
local references = 'textDocument/references'
local highlights = 'textDocument/documentHighlight'

local function items_for(results, uri)
  local items, seen, failure = {}, {}, nil
  for id, reply in pairs(results) do
    if reply.err then
      failure = failure or reply.err.message
    elseif type(reply.result) == 'table' then
      local client = vim.lsp.get_client_by_id(id)
      if client then
        local locations = reply.result
        if locations.uri or locations.targetUri then
          locations = { locations }
        end
        if uri then
          locations = vim.tbl_map(function(hit)
            return { uri = uri, range = hit.range }
          end, locations)
        end
        for _, item in ipairs(vim.lsp.util.locations_to_items(locations, client.offset_encoding)) do
          local key = table.concat({ item.filename, item.lnum, item.col }, '\0')
          if not seen[key] then
            seen[key] = true
            items[#items + 1] = item
          end
        end
      end
    end
  end
  table.sort(items, function(a, b)
    if a.filename ~= b.filename then
      return a.filename < b.filename
    end
    if a.lnum ~= b.lnum then
      return a.lnum < b.lnum
    end
    return a.col < b.col
  end)
  return items, failure
end

local function pick(s, items, title, kind, choose)
  local picker = rawget(_G, 'MiniPick')
  if picker and not C.get().select then
    local origin = vim.api.nvim_get_current_win()
    local chosen, destination
    picker.start({
      source = {
        name = title,
        items = vim.tbl_map(function(item)
          return vim.tbl_extend('force', item, {
            text = ('%s:%d:%d  %s'):format(vim.fn.fnamemodify(item.filename, ':t'), item.lnum, item.col, item.text),
          })
        end, items),
        choose = function(item)
          chosen = item
          destination = Picker.split_target(picker, origin)
        end,
      },
    })
    choose(chosen, destination)
  else
    s:select(items, {
      prompt = title,
      kind = kind,
      format_item = function(item)
        return ('%s:%d:%d  %s'):format(vim.fn.fnamemodify(item.filename, ':t'), item.lnum, item.col, item.text)
      end,
    }, function(item)
      choose(item)
    end)
  end
end

local function choose_location(s, items, title, kind, origin, choose)
  pick(s, items, title, kind, function(item, destination)
    if item and LSP.owns_position(s, origin, destination) then
      choose(item, destination)
    end
  end)
end

function M.find(s, buf, position, origin, choose)
  local function finished(items, title, failure)
    if #items == 0 then
      C.notify(
        failure or t('No reference locations returned by the language server.'),
        failure and vim.log.levels.WARN or nil
      )
      return
    end
    choose_location(s, items, title, 'tatara.references', origin, choose)
  end
  LSP.request(s, buf, position, origin, references, function(results)
    local items, failure = items_for(results)
    if #items > 0 or #vim.lsp.get_clients({ bufnr = buf, method = highlights }) == 0 then
      finished(items, t('Find references'), failure)
      return
    end
    -- Some servers can resolve occurrences in the file before their workspace index is ready.
    LSP.request(s, buf, position, origin, highlights, function(local_results)
      local occurrences, local_failure = items_for(local_results, vim.uri_from_bufnr(buf))
      finished(occurrences, t('Symbol locations in this file'), failure or local_failure)
    end)
  end, { context = { includeDeclaration = false } })
end

function M.definition(s, buf, position, origin, choose)
  LSP.request(s, buf, position, origin, 'textDocument/definition', function(results)
    local items, failure = items_for(results)
    if #items == 0 then
      C.notify(failure or t('No definition at this position.'), failure and vim.log.levels.WARN or nil)
    elseif #items == 1 then
      choose(items[1])
    else
      choose_location(s, items, t('Go to definition'), 'tatara.definition', origin, choose)
    end
  end)
end

return M
