local M = {}
local method = "textDocument/publishDiagnostics"
local unsupported_do = "^sql parser error: Expected: an SQL statement, found: [Dd][Oo] at Line: %d+, Column: %d+$"

-- PostgreSQL allows LANGUAGE before or after the dollar-quoted body.
local function language_end(sql, pos)
  local keyword, after = sql:match("^(%a+)%s+[%a_][%w_]*()", pos)
  if keyword and keyword:lower() == "language" then
    return after
  end
end

-- LazyDB 0.3.7 rejects DO even in postgres mode. Only recognize the outer
-- statement here. The first identical dollar tag closes the quoted body.
local function is_do_block(sql, pos)
  local start = sql:match("^[Dd][Oo]%s+()", pos)
  if not start then
    return false
  end

  local language = language_end(sql, start)
  local opening = language and sql:match("^%s+()", language) or start
  local tag, body = sql:match("^(%$[%w_]*%$)()", opening)
  if not tag or tag:match("^%$%d") then
    return false
  end

  local _, close = sql:find(tag, body, true)
  if not close then
    return false
  end
  local tail = sql:match("^%s*()", close + 1)
  if not language then
    tail = language_end(sql, tail) or tail
  end
  local next_char = sql:match("^%s*(.?)", tail)
  return next_char == ";" or next_char == ""
end

local function filter(buf, diagnostics, encoding)
  local lines, sql
  return vim.tbl_filter(function(d)
    if d.source ~= "lazydb" or d.code ~= "sql-parser" or not d.message:match(unsupported_do) then
      return true
    end
    if not lines then
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      sql = table.concat(lines, "\n")
    end
    local pos = d.range.start
    local line = lines[pos.line + 1]
    if not line then
      return true
    end
    local col = vim.str_byteindex(line, encoding, pos.character, false)
    return not is_do_block(sql, vim.api.nvim_buf_get_offset(buf, pos.line) + col + 1)
  end, diagnostics)
end

function M.attach(client)
  if not client or client.name ~= "lazydb" or client.handlers[method] then
    return
  end

  -- SQL and MyBatis XML buffers may share the same client.
  client.handlers[method] = function(err, params, ctx, ...)
    if not err and params and #params.diagnostics > 0 then
      local buf = vim.uri_to_bufnr(params.uri)
      if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "sql" then
        params.diagnostics = filter(buf, params.diagnostics, client.offset_encoding)
      end
    end
    return vim.lsp.handlers[method](err, params, ctx, ...)
  end
end

return M
