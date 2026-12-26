-- SPDX-FileCopyrightText: 2026 PangMo5 and contributors
-- SPDX-License-Identifier: AGPL-3.0-only

local api, uv = vim.api, vim.uv
local M = {}
local leases, timer, group = {}, nil, nil
local ffi

local function inside(root, path)
  return type(path) == 'string' and (path == root or vim.startswith(path, root .. '/'))
end

local function touch(entry)
  local now = os.time()
  uv.fs_utime(entry.path, now, now)
end

local function sweep()
  local buffers, clients = api.nvim_list_bufs(), vim.lsp.get_clients()
  for path, entry in pairs(leases) do
    local live = false
    for _, buf in ipairs(buffers) do
      if api.nvim_buf_is_loaded(buf) and inside(entry.root, api.nvim_buf_get_name(buf)) then
        live = true
        break
      end
    end
    if not live then
      for _, client in ipairs(clients) do
        if entry.clients[client.id] or inside(entry.root, client.root_dir) then
          live = true
          break
        end
        for _, folder in ipairs(client.workspace_folders or {}) do
          if vim.startswith(folder.uri, 'file:') and inside(entry.root, vim.uri.to_fname(folder.uri)) then
            live = true
            break
          end
        end
        if live then
          break
        end
      end
    end
    if not live then
      touch(entry)
      ffi.C.close(entry.fd)
      leases[path] = nil
    end
  end
  if not next(leases) then
    timer:stop()
    timer:close()
    timer = nil
  end
end

function M.retain(workspace)
  local path = workspace.lease
  if type(path) ~= 'string' or leases[path] then
    return
  end
  if not ffi then
    ffi = require('ffi')
    ffi.cdef([[
      int open(const char *path, int flags, ...);
      int flock(int fd, int operation);
      int close(int fd);
    ]])
  end
  -- Darwin O_CLOEXEC | O_NOFOLLOW and LOCK_SH | LOCK_NB. The backend
  -- already holds a shared lease during the handoff.
  local fd = ffi.C.open(path, 0x01000100)
  if fd < 0 or ffi.C.flock(fd, 5) ~= 0 then
    if fd >= 0 then
      ffi.C.close(fd)
    end
    error('Could not retain the analysis worktree while opening a source buffer.')
  end
  local entry = { path = path, root = uv.fs_realpath(workspace.root) or workspace.root, fd = fd, clients = {} }
  touch(entry)
  leases[path] = entry
  if not group then
    group = api.nvim_create_augroup('TataraWorktreeLeases', { clear = true })
    api.nvim_create_autocmd('LspAttach', {
      group = group,
      callback = function(event)
        local name = api.nvim_buf_get_name(event.buf)
        for _, lease in pairs(leases) do
          if inside(lease.root, name) then
            lease.clients[event.data.client_id] = true
          end
        end
      end,
    })
    api.nvim_create_autocmd('VimLeavePre', {
      group = group,
      callback = function()
        for _, lease in pairs(leases) do
          touch(lease)
        end
        -- Keep descriptors locked through Neovim and LSP shutdown.
      end,
    })
  end
  if not timer then
    timer = uv.new_timer()
    timer:unref()
    timer:start(
      2000,
      2000,
      vim.schedule_wrap(function()
        if timer then
          sweep()
        end
      end)
    )
  end
end

-- The demo backend owns a unique temporary repository and removes it on
-- EOF. Release its hidden sources first, after restoring their user options.
-- A buffer retained by a personal split or unsaved edit keeps the files live.
function M.close_demo(rpc, buffers)
  local live = 0
  for buf in pairs(buffers) do
    if api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == '' then
      if not vim.bo[buf].modified and #vim.fn.win_findbuf(buf) == 0 then
        api.nvim_buf_delete(buf, { unload = true })
      end
      if api.nvim_buf_is_loaded(buf) then
        live = live + 1
        api.nvim_create_autocmd('BufUnload', {
          buffer = buf,
          once = true,
          callback = function()
            live = live - 1
            if live == 0 then
              rpc:close()
            end
          end,
        })
      end
    end
  end
  if live == 0 then
    rpc:close()
  end
end

return M
